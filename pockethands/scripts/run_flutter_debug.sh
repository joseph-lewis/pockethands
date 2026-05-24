#!/usr/bin/env bash
# pockethands/scripts/run_flutter_debug.sh
#
# Build + run the Pockethands Flutter app in debug mode on the WSL2-side
# Android emulator (started by start_emulator.sh), parse the Dart VM service
# URI from Flutter's stdout, write it to /tmp/marionette_vm_uri.txt, and KEEP
# the Flutter process running in the foreground so the marionette MCP can
# connect to the running app.
#
# Designed to run inside the OpenHandApp Ralph loop (task T-MCP-R6a).
# Verified by T-MCP-R6b on a direct-WSL Claude session.
#
# Required preconditions (set up by sibling scripts / runbooks):
#   * Android emulator already running and visible via `adb devices` as
#     emulator-5554 (see start_emulator.sh / T-MCP-R5).
#   * `flutter` on PATH with Dart 3.x (see T-MCP-R1).
#   * ADB_SERVER_SOCKET=tcp:<windows-gateway-ip>:5037 exported per
#     .ralph/docs/wsl-adb-setup.md so adb commands reach the Windows daemon.
#
# Tunables (env overrides):
#   FLUTTER_APP_DIR  — absolute path to the Flutter app dir
#                      (default: $(dirname "$0")/.. — i.e. .../pockethands/)
#   TARGET_DEVICE    — Flutter device id (default: emulator-5554, per PRD §M3)
#   VM_URI_FILE      — file to write the captured ws:// URI to
#                      (default: /tmp/marionette_vm_uri.txt — the path the
#                      marionette E2E runbook reads from)
#   FLUTTER_MODE     — "machine" | "plain" (default: plain)
#                       - plain   = human-readable stdout, "A Dart VM Service
#                                   ... is available at: http://..." line
#                       - machine = `flutter run --machine` JSON event stream
#                                   with explicit "wsUri" fields
#
# Exit codes:
#   0  — flutter exited normally (operator pressed 'q' or sent SIGTERM); a
#         VM service URI was observed and written to VM_URI_FILE before exit.
#   2  — precondition failure (flutter not on PATH, FLUTTER_APP_DIR missing
#         or not a Flutter project).
#   3  — flutter exited before a VM service URI was observed; VM_URI_FILE is
#         empty or absent. Indicates emulator/app failed to start.
#
# behavior: cd-to-app-dir
# behavior: flutter-run-debug
# behavior: parse-vm-uri
# behavior: write-uri-file
# behavior: keep-flutter-running

set -uo pipefail
# Deliberately NOT -e: we want to inspect flutter's exit code explicitly via
# PIPESTATUS, and we don't want a non-matching regex on a stdout line to abort
# the whole script.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLUTTER_APP_DIR="${FLUTTER_APP_DIR:-${SCRIPT_DIR}/..}"
TARGET_DEVICE="${TARGET_DEVICE:-emulator-5554}"
VM_URI_FILE="${VM_URI_FILE:-/tmp/marionette_vm_uri.txt}"
FLUTTER_MODE="${FLUTTER_MODE:-plain}"

log() { printf '[run_flutter_debug] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit "${2:-1}"; }

# --- preconditions ------------------------------------------------------------
if ! command -v flutter >/dev/null 2>&1; then
  die "flutter not on PATH. Install per PRD §M3 / T-MCP-R1 (Dart SDK + Flutter on WSL)." 2
fi
if [[ ! -d "$FLUTTER_APP_DIR" ]]; then
  die "FLUTTER_APP_DIR does not exist: $FLUTTER_APP_DIR" 2
fi
if [[ ! -f "$FLUTTER_APP_DIR/pubspec.yaml" ]]; then
  die "FLUTTER_APP_DIR is not a Flutter project (no pubspec.yaml): $FLUTTER_APP_DIR" 2
fi

# --- behavior: cd-to-app-dir --------------------------------------------------
# Flutter's `run` is path-sensitive — it must execute inside the project dir so
# it can resolve pubspec.yaml + .dart_tool/.
cd "$FLUTTER_APP_DIR"
log "cwd: $(pwd)"
log "device: $TARGET_DEVICE"
log "mode: $FLUTTER_MODE"
log "VM URI sink: $VM_URI_FILE"

# --- behavior: flutter-run-debug ----------------------------------------------
# Pick the flutter invocation per requested mode.
#   --machine emits a stream of JSON event arrays (one per line) where the
#     app.started / app.debugPort event carries an explicit "wsUri" field.
#   plain mode emits human-readable lines; the relevant one is
#     "A Dart VM Service on <device> is available at: http://127.0.0.1:NNNN/TOKEN=/"
# Both forms are matched in the parse step below.
if [[ "$FLUTTER_MODE" == "machine" ]]; then
  FLUTTER_ARGS=(run -d "$TARGET_DEVICE" --debug --machine)
else
  FLUTTER_ARGS=(run -d "$TARGET_DEVICE" --debug)
fi
log "executing: flutter ${FLUTTER_ARGS[*]}"

# Wipe any stale URI from a previous flutter session so a downstream consumer
# (marionette `connect`) cannot accidentally use a dead port.
rm -f "$VM_URI_FILE"

# --- behavior: parse-vm-uri + write-uri-file ----------------------------------
# Stream flutter's combined stdout+stderr through a parser while-loop:
#   * Echo every line through unchanged (so the operator still sees Flutter's
#     normal hot-reload prompt and any errors).
#   * On each line, run two regexes; first match wins, file is written, and the
#     guard flag stops further regex work on subsequent lines.
#   * --machine JSON branch: `"wsUri":"ws://127.0.0.1:NNNN/TOKEN=/ws"`
#   * plain branch: `A Dart VM Service ... is available at: http://...` → flip
#     scheme to ws:// and ensure a trailing /ws path segment (the marionette
#     `connect` tool wants the websocket form per PRD §line 94–96).
#
# The while-loop runs in a subshell because of the pipe; mutations to `captured`
# stay subshell-local, which is fine — the file-write IS the durable side effect.
captured=0
flutter "${FLUTTER_ARGS[@]}" 2>&1 | while IFS= read -r line; do
  printf '%s\n' "$line"
  if (( captured == 0 )); then
    ws_uri=""
    # --machine mode: JSON event with an explicit wsUri field.
    if [[ "$line" =~ \"wsUri\"[[:space:]]*:[[:space:]]*\"(ws://[^\"]+)\" ]]; then
      ws_uri="${BASH_REMATCH[1]}"
    # plain mode: Observatory/VM-service announcement line.
    # Matches e.g. "A Dart VM Service on Pixel 7 is available at: http://127.0.0.1:54321/aBcD1234=/"
    elif [[ "$line" =~ Dart\ VM\ Service.*available\ at:[[:space:]]+(http://127\.0\.0\.1:[0-9]+/[^[:space:]]+) ]]; then
      http_uri="${BASH_REMATCH[1]}"
      ws_uri="${http_uri/#http:\/\//ws:\/\/}"
      # Append /ws iff the URI doesn't already end with /ws — covers both the
      # common trailing-slash form (`.../TOKEN=/`) and the slashless form.
      if [[ ! "$ws_uri" =~ /ws$ ]]; then
        ws_uri="${ws_uri%/}/ws"
      fi
    fi
    if [[ -n "$ws_uri" ]]; then
      printf '%s\n' "$ws_uri" > "$VM_URI_FILE"
      log "captured VM service URI: $ws_uri"
      log "wrote $VM_URI_FILE"
      captured=1
    fi
  fi
done

# --- behavior: keep-flutter-running -------------------------------------------
# Reaching this point means flutter exited (the pipe drained). While flutter is
# alive, the while-loop above blocks here — that IS the "keep running" behavior
# per the T-MCP-R6a spec. Below we just classify the post-exit state.
flutter_rc="${PIPESTATUS[0]}"
log "flutter exited rc=$flutter_rc"
if [[ ! -s "$VM_URI_FILE" ]]; then
  die "flutter exited before a VM service URI was observed; $VM_URI_FILE is empty/missing. Check emulator + app boot." 3
fi
exit "$flutter_rc"

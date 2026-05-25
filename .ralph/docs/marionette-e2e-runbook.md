# Marionette MCP — WSL-side E2E runbook

> Audience: a Claude session running directly inside WSL on the Windows dev box
> with the `marionette` MCP registered (see T-MCP-R3) and a Pockethands Flutter
> debug session already running on the Windows-host Android emulator (see
> T-MCP-R5b / T-MCP-R6b).
>
> Goal: prove the marionette MCP is end-to-end usable from inside a WSL Ralph
> loop — connect to the running Flutter debug VM service, inspect the screen,
> tap a known button, and persist a screenshot.
>
> This document is the Mac-side deliverable for tracker task **T-MCP-R7a**.
> Tracker task **T-MCP-R7b** is the deferred WSL-side execution of the steps
> below; a Mac-side iter cannot exercise the WSL `marionette` MCP, so R7b is
> resolved via the same operational-deferral pattern iter-085 used for R4b and
> iter-088/090 used for R5b/R6b (see `.ralph/guardrails.md` §Project-specific
> rules → MCP connectivity matrix, and the WSL-not-SSH-reachable note that
> closes that table).

---

## Preconditions (verify before §1)

Run these on the WSL host, in order. If any fail, fix that layer first — don't
proceed into marionette while the layer beneath is broken.

```bash
# 1. WSL claude sees the marionette MCP server (T-MCP-R3).
claude mcp list | grep -E '^marionette'
# Expect: marionette: /home/claude/.pub-cache/bin/marionette_mcp - ✓ Connected

# 2. Windows-host adb bridge is up (T-MCP-R4b — wsl-adb-setup.md).
adb devices
# Expect a row like:  emulator-5554   device

# 3. The emulator is fully booted (T-MCP-R5b — start_emulator.sh).
adb shell getprop sys.boot_completed
# Expect: 1

# 4. Pockethands Flutter app is running in debug mode (T-MCP-R6b —
#    run_flutter_debug.sh, foreground in another WSL pane).
test -s /tmp/marionette_vm_uri.txt && cat /tmp/marionette_vm_uri.txt
# Expect a non-empty ws:// URI ending in /ws, e.g.
#   ws://127.0.0.1:54321/aBcD1234=/ws
```

The four preconditions are exactly the §6 / §11 dependency chain documented in
`.ralph/prd.md`. The MCP connectivity matrix in `.ralph/guardrails.md` already
flags `marionette` as "✓ Connected in `claude mcp list` does NOT mean the MCP
is actually usable" — that's why §1's "claude mcp list" check alone is not
sufficient; you also need an emulator + a debug Flutter session + a fresh VM
service URI.

---

## §1 — Read the VM service URI

The marionette MCP's `connect` tool needs a Dart VM service websocket URI.
`pockethands/scripts/run_flutter_debug.sh` (T-MCP-R6a) parses Flutter's stdout
on every boot, captures the URI, and writes it to a well-known sink file:

```bash
VM_URI_FILE="${VM_URI_FILE:-/tmp/marionette_vm_uri.txt}"

if [[ ! -s "$VM_URI_FILE" ]]; then
  echo "ERROR: $VM_URI_FILE is empty or missing." >&2
  echo "Re-run pockethands/scripts/run_flutter_debug.sh and wait for boot." >&2
  exit 2
fi

VM_URI="$(cat "$VM_URI_FILE")"
echo "Will connect marionette to: $VM_URI"
```

The URI form is `ws://127.0.0.1:NNNN/TOKEN=/ws`. Three properties matter:

- **`ws://` scheme.** `run_flutter_debug.sh` flips Flutter's plain-mode
  `http://...` Observatory line to `ws://...` automatically; the
  `--machine`-mode JSON path emits `ws://` natively. Either way, you should
  see a `ws://` prefix in `$VM_URI_FILE`.
- **`127.0.0.1` literal.** The Flutter debug VM service binds inside the
  Android emulator's loopback, which is exposed back to the Windows host via
  the emulator network stack; from WSL we reach it because the Flutter process
  ALSO runs on the WSL side (orchestrating the `emulator-5554` target over the
  WSL→Windows adb bridge from T-MCP-R4b). Do NOT rewrite `127.0.0.1` to a
  gateway IP — that breaks the VM service handshake.
- **Trailing `/ws`.** Marionette's `connect` accepts the websocket form. If
  the URI in the file already ends in `/ws`, leave it; if not, append it (the
  script handles this for you, but it's worth knowing if you ever build the
  URI by hand from a Flutter log).

If the URI is stale (Flutter restarted but the sink wasn't updated), the
`connect` call in §2 will fail with a websocket-handshake error. The fix is
to bounce `run_flutter_debug.sh` so a fresh URI overwrites the file.

---

## §2 — Invoke marionette MCP `connect`

From inside the WSL Claude session — i.e. with the `marionette` MCP available
on your tool list — call the `connect` tool with the URI from §1. The call
must be issued through the MCP transport (the `mcp__marionette__connect` tool
in the agent's tool list), NOT via a separate shell command.

Tool invocation (schema-equivalent):

```json
{
  "tool": "mcp__marionette__connect",
  "arguments": {
    "vmServiceUri": "<paste the contents of /tmp/marionette_vm_uri.txt>"
  }
}
```

In Claude, the tool call looks like:

```
mcp__marionette__connect(vmServiceUri="ws://127.0.0.1:54321/aBcD1234=/ws")
```

Expected outcomes:

- **Success** — the tool returns a session id (or a "connected" acknowledgement
  with the resolved isolate id). Save the returned session id for §3–§5; some
  marionette deployments thread it through as a `session` arg.
- **Failure: websocket handshake** — the URI is stale (Flutter restarted), or
  the Flutter process exited. Re-run `run_flutter_debug.sh` and reread §1.
- **Failure: connection refused** — the URI's port is no longer bound. Same
  fix as the handshake failure: bounce Flutter.
- **Failure: "marionette tool not available"** — the WSL claude session
  doesn't have the MCP registered, or the MCP server failed to start. Re-run
  `claude mcp list | grep marionette` (§Preconditions step 1). If it shows
  `✗ Failed to connect`, re-do T-MCP-R3 (re-register).

Do NOT pass a `vmServiceUri` you fabricated. Always read from
`/tmp/marionette_vm_uri.txt` so you stay in sync with whichever Flutter
process is actually running.

---

## §3 — Call `getScreenDescription`

Once connected, `getScreenDescription` asks marionette to enumerate the
currently-rendered widget tree on the emulator and return a structured
description (widget classes, accessibility labels, key values, text content).
This is the WSL equivalent of `flutter inspector`'s tree dump and is the
canonical "what does the user see right now?" probe.

Tool invocation:

```
mcp__marionette__getScreenDescription()
```

Expected: a JSON-like payload listing the visible widgets on the current
screen. For a fresh Pockethands debug boot, you should see the
`ralph-dashboard-list` ListView (key `ralph-dashboard-list`) and at least the
`ralph-dashboard-stream-btn` / `ralph-dashboard-report-btn` buttons defined
in `pockethands/lib/screens/ralph_dashboard_screen.dart`. The exact JSON
shape depends on the marionette version — version 0.5.x returns a tree of
`{type, key, text, children}` nodes.

Sanity check: confirm the keys `ralph-dashboard-stream-btn` and
`ralph-dashboard-report-btn` both appear in the returned description. If they
don't, either:

- The app isn't on the dashboard screen (a different screen is showing — check
  whether deep-link navigation happened during boot, then issue a system back
  or rerun the app with `flutter run`'s 'R' hot-restart key).
- The widget tree changed since this runbook was written. Cross-reference
  current keys with `grep -n "Key('ralph-dashboard-" pockethands/lib/screens/ralph_dashboard_screen.dart`.

Persist the returned description into the evidence file alongside the
screenshot (see §5).

---

## §4 — Tap a known button

The Pockethands dashboard screen defines two safe, non-destructive buttons:

| Key | What it does | Why it's safe to tap in E2E |
|---|---|---|
| `ralph-dashboard-stream-btn` | Pushes the stream view route | Pure navigation; no Ralph-loop side effect |
| `ralph-dashboard-report-btn` | Pushes the report view route | Pure navigation; no Ralph-loop side effect |

We tap **`ralph-dashboard-stream-btn`** (the first button enumerated in
`ralph_dashboard_screen.dart` at line 519). Do NOT tap
`ralph-dashboard-stop` (line 216) — that triggers a "Stop this Ralph loop?"
confirmation dialog and risks halting an unrelated background loop on the
Mac if any cross-machine state ever leaks.

Tool invocation:

```
mcp__marionette__tap(selector="ralph-dashboard-stream-btn")
```

If the marionette version on WSL expects a different selector shape (e.g.
`{type: "key", value: "ralph-dashboard-stream-btn"}` vs. a bare string), use
the form the tool's input schema documents. The behavior is the same: route
the synthetic touch event at the widget whose `Key` equals the supplied
value.

Expected post-tap state:

- The dashboard's `Navigator` pushes the `StreamScreen` route.
- A subsequent `getScreenDescription` should now show widgets from
  `pockethands/lib/screens/ralph_stream_screen.dart` instead of the
  dashboard's list.

(Optional but useful: re-call `getScreenDescription` after the tap and persist
its diff against §3's pre-tap description into the evidence file — that's the
strongest proof the tap landed on the intended widget.)

---

## §5 — Take a screenshot and save under `.ralph/iterations/wsl-evidence/`

The screenshot is the durable proof-of-life artifact. It goes into the same
evidence directory iter-085 / iter-088 / iter-090 use for R4 / R5 / R6
evidence so all WSL-execution evidence sits in one place.

```bash
EVIDENCE_DIR="$(git rev-parse --show-toplevel)/.ralph/iterations/wsl-evidence"
mkdir -p "$EVIDENCE_DIR"
SCREENSHOT_PATH="$EVIDENCE_DIR/T-MCP-R7-screenshot.png"
echo "Screenshot will be saved to: $SCREENSHOT_PATH"
```

Tool invocation:

```
mcp__marionette__takeScreenshot(outputPath="<SCREENSHOT_PATH from above>")
```

If the marionette version returns a base64-encoded PNG instead of writing the
file itself, decode and persist it:

```bash
# Pseudo-shell flow when the MCP returns base64 in `screenshot_base64`:
echo "<base64 string returned by marionette>" | base64 -d > "$SCREENSHOT_PATH"
```

Verify:

```bash
ls -la "$SCREENSHOT_PATH"
file "$SCREENSHOT_PATH"
# Expect: ... PNG image data, 1080 x 1920, 8-bit/color RGBA, non-interlaced
#         (or whatever resolution Medium_Phone_API_35 boots into)
```

Then write the human-readable evidence transcript at
`.ralph/iterations/wsl-evidence/T-MCP-R7-evidence.md` covering, in order:

1. `claude mcp list | grep marionette` output proving the MCP is connected.
2. `cat /tmp/marionette_vm_uri.txt` output (the URI passed to `connect`).
3. The `mcp__marionette__connect` tool return (success acknowledgement + any
   session id).
4. The `mcp__marionette__getScreenDescription` return — paste the full JSON or
   truncated-with-ellipsis if it's huge, but keep enough that
   `ralph-dashboard-stream-btn` is visibly listed.
5. The `mcp__marionette__tap` return + a second `getScreenDescription`
   showing the post-tap navigation (optional but encouraged).
6. The `mcp__marionette__takeScreenshot` return + the `ls -la` + `file`
   output for the saved PNG.

The PNG itself lives at `T-MCP-R7-screenshot.png`; the markdown file
`T-MCP-R7-evidence.md` references it via a relative link
(`![](T-MCP-R7-screenshot.png)`).

That combo — the transcript + the PNG — is the verification artifact for
T-MCP-R7b.

---

## §6 — Teardown

When the E2E pass succeeds:

```bash
# Leave Flutter running ONLY if the next Ralph task will exercise marionette
# again immediately. Otherwise, free the emulator + Flutter process so a fresh
# boot doesn't inherit stale VM state:
#   In the run_flutter_debug.sh pane: press 'q' to quit Flutter cleanly.
#   The script wipes /tmp/marionette_vm_uri.txt on its next start, so leaving
#   the stale URI on disk is harmless across sessions but confusing.

rm -f /tmp/marionette_vm_uri.txt   # optional hygiene
```

You can leave the emulator running between marionette E2E passes — booting it
is the most expensive step. `start_emulator.sh` is idempotent (T-MCP-R5a),
so a stale emulator is no obstacle to re-running this runbook.

---

## Evidence for T-MCP-R7b

When the WSL-side iter executes this runbook, capture artifacts at:

```
.ralph/iterations/wsl-evidence/T-MCP-R7-evidence.md
.ralph/iterations/wsl-evidence/T-MCP-R7-screenshot.png
```

Include, in order (mirrors §5's transcript checklist):

1. The four precondition probes from the §Preconditions block (especially the
   `cat /tmp/marionette_vm_uri.txt` output).
2. The `mcp__marionette__connect` call + its return.
3. The `mcp__marionette__getScreenDescription` call + (excerpt of) its return,
   showing the `ralph-dashboard-stream-btn` key.
4. The `mcp__marionette__tap` call + its return, plus a follow-up
   `getScreenDescription` proving the navigation happened.
5. The `mcp__marionette__takeScreenshot` call + the saved PNG's `ls -la` and
   `file` output.

Those two files are the verification artifact for T-MCP-R7b. If WSL is not
SSH-reachable when R7b is picked, R7b's verify-clause OR-branch (the same
deferral-as-completion pattern iter-085 used for R4b, iter-088 used for R5b,
and iter-090 used for R6b) accepts a journal entry that documents the
"WSL host not SSH-reachable" rationale instead.

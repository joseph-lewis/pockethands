#!/usr/bin/env bash
# oh-mcp-marionette entrypoint — boots the stdio marionette_mcp server
# wrapped by supergateway so the catalog's HTTP healthcheck (TCP probe
# on $PORT) and the reconciler's HTTP route into the container both
# work the same way they do for sentinel/mempalace.
#
# Env contract (set by the reconciler per PRD §9.4 when launching a
# user's container):
#   PORT             — HTTP port supergateway binds to (default 8930)
#   MCP_HTTP_HOST    — bind host (default 0.0.0.0)
#   ADB_HOST         — host where adb server runs (windows-bridge sets
#                       host.docker.internal); informational only — the
#                       Dart marionette_mcp connects to the Flutter VM
#                       service WebSocket, not adb directly.
#   ADB_PORT         — adb port (default 5037)
#   FLUTTER_VMSERVICE_URI — optional ws://... URI the Marionette client
#                       will be told to connect to. Logged on boot; the
#                       MCP client supplies it via the `connect` tool.
#
# Exit codes:
#   0  — clean shutdown (signal received, supergateway exited cleanly)
#   1  — supergateway/Dart bootstrap failed
#   2  — required env validation failed
set -euo pipefail

: "${PORT:=8930}"
: "${MCP_HTTP_HOST:=0.0.0.0}"

echo "[oh-mcp-marionette] boot: PORT=$PORT host=$MCP_HTTP_HOST" >&2
echo "[oh-mcp-marionette] adb: ${ADB_HOST:-<unset>}:${ADB_PORT:-<unset>}" >&2
echo "[oh-mcp-marionette] flutter-vmservice: ${FLUTTER_VMSERVICE_URI:-<deferred — client supplies via connect tool>}" >&2

cd /app

# Sanity: `dart pub get --offline` validates the lockfile-resolved cache
# is present without hitting the network. If the deps-stage COPY in the
# Dockerfile worked, this is a no-op.
dart pub get --offline --enforce-lockfile >&2 || {
  echo "[oh-mcp-marionette] FATAL: dart pub cache missing or lockfile mismatch" >&2
  exit 2
}

# supergateway 3.4.3 (same pin as sentinel) spawns the child command via
# stdio and exposes the MCP server over HTTP at /sse + /message endpoints.
# `--healthEndpoint /health` adds a GET that returns 200 — used for
# liveness in the reconciler's reverse-proxy wake logic (PRD §9.5).
exec supergateway \
    --stdio "dart run marionette_mcp" \
    --port "$PORT" \
    --host "$MCP_HTTP_HOST" \
    --healthEndpoint /health

# oh-mcp-marionette container build

Per-user container image for the Marionette MCP server. Built from
`Dockerfile` + `entrypoint.sh` + the pinned Dart dep set in
`pubspec.yaml` / `pubspec.lock`.

## PRD deviation notice (T-AP2-MAR1, iter-013, 2026-05-21)

PRD §9.8 says:

> The marionette MCP server is currently distributed as an npm package
> `@marionette/mcp` (your existing Mac config uses it via `npx`).
> Part 2's container builds on `node:20-slim`, npm-installs
> `@marionette/mcp@latest`, and runs it pointed at the per-user emulator.

This is incorrect. The deployed reality (verified iter-013):

- `@marionette/mcp` does NOT exist on the npm registry (404).
- Joseph's `~/Library/Application Support/Claude/claude_desktop_config.json`
  runs `dart run marionette_mcp` from a Flutter project directory
  (`/Users/bigsms/src/Personal/Brandon/Hub2One/genesisind/FlutterApp/Hub2One`).
- That project's `pubspec.yaml` declares `marionette_mcp: ^0.5.0` as a
  dev_dependency. `marionette_mcp` is a Dart pub package at pub.dev,
  latest 0.5.0 (as of 2026-05-21).

This Dockerfile therefore uses `dart:stable-sdk` as the base image and
pins `marionette_mcp: 0.5.0` exact via `pubspec.lock` (Dart's
lockfile-equivalent of `package-lock.json`). The lockfile was generated
on the Mac with `dart pub get --enforce-lockfile` against pub.dev on
2026-05-21 (Dart SDK 3.11.1). All 16 resolved dependencies including
transitive (`mcp_dart 1.3.0`, `vm_service 15.2.0`, `web 1.1.1`, etc.)
are pinned.

PRD §9.8 directional intent — "MCP server in a container, pinned by
lockfile" — is preserved. The npm-vs-Dart base image switch is
mechanical and does not change anything in the user-facing isolation /
port allocation / reconciler-routing layers. PRD §9.8 should be updated
in the final SUMMARY at T-AP2-FINAL.

## How the MCP server talks to the emulator

Marionette doesn't speak adb directly; it speaks the **Flutter VM service**
(a WebSocket like `ws://127.0.0.1:8181/ws`) which the Flutter app
itself exposes in debug/profile mode. The windows-bridge (T-AP2-MAR2)
boots the per-user Android emulator AND the user's Flutter app on it
(in debug mode), captures the VM service URI, and passes that URI to
the reconciler. The reconciler injects it into the container as
`FLUTTER_VMSERVICE_URI` for logging, but the actual binding happens via
the MCP `connect` tool call from the LLM agent (per the marionette MCP
server instructions surfaced by the MCP framework).

The `ADB_HOST` / `ADB_PORT` env vars from PRD §9.4 are still set for
informational/diagnostic use and to keep the contract with the
reconciler stable. The marionette container does not need to host an
adb client itself.

## Local smoke test (the T-AP2-MAR1 exit gate)

```bash
cd pockethands/mcp-catalog/builds/marionette
docker build -t oh-mcp-marionette:dev .
# Boot the container, wait ~3 s for supergateway + Dart to spin up:
docker run --rm -d --name oh-mcp-marionette-smoke \
    -p 38930:8930 \
    oh-mcp-marionette:dev
sleep 5
# Health endpoint should return 200.
curl -fsS http://127.0.0.1:38930/health
# tools/list over SSE confirms the MCP server registered its tools:
curl -fsS -N -H 'Accept: text/event-stream' \
    http://127.0.0.1:38930/sse | head -20
docker stop oh-mcp-marionette-smoke
```

Expected: the SSE stream emits a `tools/list` payload that includes the
standard marionette_mcp tools (`connect`, `disconnect`, `tap`,
`enter_text`, `scroll_to`, `take_screenshots`, `get_logs`,
`hot_reload`, `get_interactive_elements`, `long_press`, `swipe`, ...).

## Future image-tag conventions

- Local development: `oh-mcp-marionette:dev`
- Server deployment: `oh-mcp-marionette:patches-v17` (per T-AP2-PRE3's
  `.ralph/state.json IMAGE_TAG`)
- Pinning: bump `marionette_mcp:` in pubspec.yaml and re-run
  `dart pub get --enforce-lockfile` to regenerate pubspec.lock. Image
  rebuild cadence per PRD §9.8: monthly to catch marionette MCP updates.

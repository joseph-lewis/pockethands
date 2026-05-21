# mempalace_bridge — per-user MemPalace HTTP shim

Per-user multiplexer in front of the stdio `mempalace.mcp_server`. Reads
`X-User-Id` on every call, lazily spawns one MCP subprocess per user, keeps
each subprocess warm for 5 minutes idle, reaps idle sessions every 60 s.

Reference: `.ralph/prd.md` §4.2 lines 140–148.

## Endpoints

| Method | Path        | Auth                | Description |
|--------|-------------|---------------------|-------------|
| GET    | `/health`   | none                | Liveness probe. |
| GET    | `/sessions` | `X-User-Id` header  | Per-user session status — returns ONLY the caller's own session(s). |
| POST   | `/mcp`      | `X-User-Id` header  | Forwards the JSON body to the user's subprocess and returns the JSON-RPC response. |

`X-User-Id` is validated against the **T-AP-E5** safe-id rule — must match
`^[A-Za-z0-9][A-Za-z0-9-]{0,31}$`, must not be `.`, `..`, empty, or contain
`/` / `\`. Missing → 401. Malformed → 400.

## Deployment guard (security boundary)

> This bridge accepts `X-User-Id` as **identity without authenticating the
> header itself**. It MUST listen on `127.0.0.1` only, INSIDE the OpenHands
> MCP container, behind the OpenHands MCP client which strips any
> caller-supplied `X-User-Id` and injects the safe session-derived value.
> Exposing this port outside the container is identity spoofing.

Recommended container CMD (replaces the single-tenant
`mcpo --port 8765 -- python -m mempalace.mcp_server --palace /data`):

```bash
uvicorn mempalace_bridge.main:app --host 127.0.0.1 --port 8765
```

Environment overrides (all optional, used by the Docker image):

| Variable | Default | Notes |
|---|---|---|
| `MEMPALACE_BRIDGE_PALACE_ROOT` | `/data/mempalace` | Root for per-user palace.db files. |
| `MEMPALACE_BRIDGE_PYTHON`      | `python`          | Python interpreter to spawn. |
| `MEMPALACE_BRIDGE_MODULE`      | `mempalace.mcp_server` | Module path for the stdio MCP server. |

## Smoke recipe

Bring the bridge up against a writable palace root, then call it with the
user-id header:

```bash
# Terminal A — start the bridge
MEMPALACE_BRIDGE_PALACE_ROOT=/data/mempalace \
  uvicorn mempalace_bridge.main:app --host 127.0.0.1 --port 8765

# Terminal B — single tool call
curl -s -X POST http://127.0.0.1:8765/mcp \
  -H 'Content-Type: application/json' \
  -H 'X-User-Id: joseph-lewis' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call",
       "params":{"name":"mempalace_status","arguments":{}}}'
```

A real `mempalace_status` reply comes back as the response body. Calling
again immediately reuses the same subprocess (warm); calling again after
5 min triggers a respawn.

## Restart behaviour — the iter-020 lesson

On startup, the bridge reads `${palace_root}/.sessions.json`. Persisted PIDs
are treated as **orphans** — their stdin/stdout pipes died with the
previous bridge process. The startup hook:

1. For each PID in the file: `is_alive?` + `cmdline contains "mempalace.mcp_server"?`
2. If both yes: send `SIGTERM`.
3. Empty the registry on disk; next call respawns fresh.

The cmdline whitelist defends against a tampered `.sessions.json` being
used to SIGTERM arbitrary PIDs.

## Tests

```bash
.venv-ralph/bin/pytest mempalace_bridge/tests/ -v
```

The test suite uses an in-memory `FakeProcess` / `FakeProber` and a frozen
clock — no real subprocess spawns, no real filesystem prober. Coverage:

- Tracker exit criteria **(a)–(f)**: first-call spawn, warm-call reuse,
  5-min idle reap, restart orphan-PID handling, missing `X-User-Id` → 401,
  adversarial safe-id → 400.
- Iter-020 Sentinel medium findings: persist-only-on-lifecycle, persist
  failure doesn't 500 a successful call, closed-stdout eviction + respawn,
  same-user serialisation, different-users parallelism, injectable timeout,
  corrupt/missing `.sessions.json` handled cleanly, tampered-PID defense
  via cmdline whitelist.

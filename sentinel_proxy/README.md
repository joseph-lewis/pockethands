# sentinel_proxy — per-user Sentinel prefix proxy

A **stateless** FastAPI shim in front of the ONE shared `oh-mcp-sentinel`
container. Sentinel already has first-class multi-project support, so Part 2
only needs to enforce *one project namespace per user*. This proxy does that
by rewriting project-identifying arguments on the way IN and demangling them
on the way OUT.

Reference: `.ralph/prd.md` §4.3 lines 152–156.

Unlike `mempalace_bridge`, this proxy has **NO per-user subprocess, NO reaper,
NO `.sessions.json`** — it is a pure request/response rewriter.

## How the rewrite works

| Direction | Action |
|-----------|--------|
| inbound   | `projectIdOrName` / `name` / `projectId` → `${user_safe_id}/` + value |
| outbound  | the same fields, anywhere in the response (including project fields in JSON encoded inside an mcpo `content[].text` string), get the `${user_safe_id}/` prefix stripped back off |
| idempotent | a value already starting with `${user_safe_id}/` is left untouched — re-proxying is safe (PRD §4.3: `ensure_project` is idempotent) |

So joseph-lewis's review of `OpenHandApp` becomes `joseph-lewis/OpenHandApp`
inside Sentinel core, while the agent always sees the unprefixed `OpenHandApp`.
A different user's `OpenHandApp` becomes `brother/OpenHandApp` — collision is
structurally impossible.

> **Scoping rule:** on the JSON-RPC `/mcp` route the rewrite touches ONLY
> `params.arguments`. `params.name` on a `tools/call` envelope is the *tool*
> name (`sentinel_list_runs`, …) — prefixing it would corrupt the call. The
> per-tool routes receive the arguments object directly, so there the whole
> body is rewritten.

The project-key set lives in `PROJECT_KEY_NAMES` in `main.py` — the single
maintenance point if Sentinel adds another project-identifying argument.

## Endpoints

| Method | Path                | Auth               | Description |
|--------|---------------------|--------------------|-------------|
| GET    | `/health`           | none               | Liveness probe. |
| POST   | `/mcp`              | `X-User-Id` header | Forwards the JSON-RPC body upstream; rewrites `params.arguments`, demangles the response. |
| POST   | `/sentinel_<tool>`  | `X-User-Id` header | mcpo-compatible per-tool route. Body is the tool's `arguments` object; it is rewritten, forwarded to the upstream container's matching per-tool route, and the response is demangled. See `SENTINEL_TOOL_NAMES` in `main.py` for the route set. |

`X-User-Id` is validated against the **T-AP-E5** safe-id rule — must match
`^[A-Za-z0-9][A-Za-z0-9-]{0,31}$`, must not be `.`, `..`, empty, or contain
`/` / `\`. Missing header → **401**. Present-but-invalid value (including the
empty string) → **400**.

## Deployment guard (security boundary)

> This proxy accepts `X-User-Id` as **identity without authenticating the
> header itself**. It MUST listen on `127.0.0.1` only, INSIDE the OpenHands
> MCP network, behind the OpenHands MCP client which strips any
> caller-supplied `X-User-Id` and injects the safe session-derived value.
> Exposing this port is identity spoofing.

Recommended CMD:

```bash
uvicorn sentinel_proxy.main:app --host 127.0.0.1 --port 8767
```

Environment overrides (all optional, used by the Docker image):

| Variable | Default | Notes |
|---|---|---|
| `SENTINEL_PROXY_UPSTREAM_URL`         | `http://127.0.0.1:8766` | Address of the shared `oh-mcp-sentinel` container. **Set this at deploy time** to the real upstream on the Docker network. |
| `SENTINEL_PROXY_UPSTREAM_TIMEOUT_SEC` | `60`                    | Per-request upstream timeout; a timeout maps to a `504`, an unreachable upstream to a `502`. |

## Smoke recipe

```bash
# Terminal A — start the proxy, pointed at the shared Sentinel container
SENTINEL_PROXY_UPSTREAM_URL=http://oh-mcp-sentinel:8766 \
  uvicorn sentinel_proxy.main:app --host 127.0.0.1 --port 8767

# Terminal B — per-tool route (the path OpenHands' MCP client uses)
curl -s -X POST http://127.0.0.1:8767/sentinel_list_runs \
  -H 'Content-Type: application/json' \
  -H 'X-User-Id: joseph-lewis' \
  -d '{"projectIdOrName":"OpenHandApp"}'

# Terminal B — raw JSON-RPC call (internal/debug surface)
curl -s -X POST http://127.0.0.1:8767/mcp \
  -H 'Content-Type: application/json' \
  -H 'X-User-Id: joseph-lewis' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call",
       "params":{"name":"sentinel_list_runs",
                 "arguments":{"projectIdOrName":"OpenHandApp"}}}'
```

`oh-mcp-sentinel` receives the call with `projectIdOrName` rewritten to
`joseph-lewis/OpenHandApp`; the runs it returns are demangled back to
`OpenHandApp` before the response reaches the caller.

### Updating the tool list

The per-tool routes are generated from `SENTINEL_TOOL_NAMES` in `main.py`.
When Sentinel adds or removes a tool, refresh it against the live container:

```bash
curl -s http://oh-mcp-sentinel:8766/openapi.json | jq -r '.paths | keys[]'
```

Update the tuple in `main.py` to match. The `test_openapi_doc_enumerates_*`
and `test_every_tool_route_*` tests then exercise every route, so a drift is
caught the next time the suite runs.

## Tests

```bash
.venv-ralph/bin/pytest sentinel_proxy/tests/ -v
```

The suite uses an in-memory `FakeForwarder` — no real network I/O. Coverage
maps to the T-AP2-RC3a-sentinel-proxy exit criteria **(a)–(f)**:

- **(a)** inbound rewrite — `projectIdOrName` / `name` / `projectId` prefixed
  on both the `/mcp` and per-tool routes;
- **(b)** outbound demangle — top-level response fields *and* project fields
  inside an mcpo `content[].text` JSON string;
- **(c)** idempotency — an already-prefixed value is not double-prefixed;
- **(d)** missing `X-User-Id` → 401 on `/mcp` and on every per-tool route;
- **(e)** adversarial `user_safe_id` (`.`, `..`, `/`, `\`, empty, len>32) →
  400, and never reaches the forwarder;
- **(f)** two-user routing — the same project name from `joseph-lewis` and
  `brother` rewrites to two distinct prefixed names.

Plus: `params.name` (tool name) is never rewritten, non-object bodies → 422,
`/openapi.json` enumerates every route, and the stateless design is asserted
(no `SessionManager` / `.sessions.json` leaked in).

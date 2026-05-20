# PocketHands MCP catalog — schema

Every file `pockethands/mcp-catalog/<name>.yml` follows this schema. The Phase G validator REJECTS files that don't match; rejected files do NOT get reconciled (existing containers stay up; broken file is reported as a build error in the Flutter "MCP catalog" screen).

## Required fields

| Field | Type | Constraint |
|---|---|---|
| `name` | string | `^[a-z][a-z0-9_-]{1,30}$`. Must equal the filename stem. Used as the docker service name AND the container name `oh-mcp-<name>`. |
| `image` | string | Either a registry reference (`<registry>/<image>:<tag>`, tag REQUIRED — `:latest` disallowed in v1 to make rollbacks possible) OR a placeholder `built-locally`. If `built-locally`, `build_from` MUST be set. |
| `port` | integer | Range 1024–65535. The internal port the MCP server listens on. The container's HTTP port is published to the `oh-mcp` network ONLY (not to host) and reachable as `http://oh-mcp-<name>:<port>` from inside the OpenHands sandbox. |
| `description` | string | Human-readable, 5–200 chars. Surfaced in the Flutter "MCP catalog" screen. |

## Optional fields

| Field | Type | Default | Constraint |
|---|---|---|---|
| `build_from` | string | none | Path relative to repo root, MUST start with `pockethands/mcp-catalog/builds/`. Contents: at minimum a `Dockerfile`. Server `docker build`s the directory before `docker compose up`. |
| `env_passthrough` | list of strings | `[]` | Each entry matches `^[A-Z][A-Z0-9_]*$`. These env vars are read from the SERVER's `/home/claude/openhands-mcp/.env` file and passed to the container. The catalog NEVER contains the values themselves — only the names. |
| `volumes` | list of strings | `[]` | Each entry is a **named volume** in `<name>:<container-path>` form. No host paths. The server prefixes with `oh-mcp-` to namespace volumes per MCP (e.g. `data:/data` becomes `oh-mcp-<service>-data:/data`). |
| `command` | list of strings | none | Override the image's CMD. Each element is a single arg (no shell strings). |
| `healthcheck` | object | none | Standard docker-compose `healthcheck:` block with `test`, `interval`, `timeout`, `retries`. Only HTTP-style `["CMD", "curl", ...]` healthchecks allowed. |

## Forbidden fields (validator REJECTS any of these)

Listed explicitly so the agent knows not to try:

- `privileged`, `cap_add`, `cap_drop` (the server adds `cap_drop: [ALL]` itself)
- `pid`, `ipc`, `uts` (no host-namespace sharing)
- `network` / `network_mode` (the server forces `oh-mcp`)
- `network: host`, `network_mode: host` — explicit reject
- Any `volumes:` entry containing `/` or `~` at the start (no host bind mounts)
- Any `volumes:` entry containing `:/` followed by a host path like `/var/run/docker.sock`
- `devices`, `device_cgroup_rules`
- `runtime` (e.g. `nvidia`)
- `userns_mode`
- `sysctls`
- `tmpfs` keys that target host-sensitive paths
- Any field starting with `x-` (custom docker-compose extension — not auditable)

## Server-applied defaults (you can't override these)

The reconciler ALWAYS applies these to every catalog-generated service:

- `restart: unless-stopped`
- `cap_drop: [ALL]`
- `security_opt: [no-new-privileges:true]`
- `read_only: false` for builds that need /tmp; `true` for registry-pulled images that declare they support readonly
- `networks: [oh-mcp]`
- `mem_limit: 1g`
- `cpus: 1.0`
- `user: 65534:65534` (nobody:nogroup) — overrideable to a numeric `uid:gid` IF the Dockerfile declares the image needs root for first-start setup (very rare; logged loudly)

## Example: a Dockerfile-required entry

`pockethands/mcp-catalog/sentinel.yml`:
```yaml
name: sentinel
image: built-locally
build_from: pockethands/mcp-catalog/builds/sentinel
port: 7777
description: Second-opinion code review via Sentinel Core
env_passthrough:
  - SENTINEL_API_TOKEN
volumes:
  - data:/data
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:7777/health"]
  interval: 30s
  timeout: 3s
  retries: 3
```

`pockethands/mcp-catalog/builds/sentinel/Dockerfile`:
```dockerfile
FROM node:20-slim
WORKDIR /app
COPY dist /app/dist
RUN useradd -u 65534 -m -d /app nobody-app || true
USER 65534:65534
ENV SENTINEL_DB_PATH=/data/sentinel.db
EXPOSE 7777
CMD ["node", "/app/dist/main.js"]
```

## Example: a registry-image entry

`pockethands/mcp-catalog/obsidian.yml`:
```yaml
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3030
description: Obsidian Local REST API bridge (read + write)
env_passthrough:
  - OBSIDIAN_API_KEY
  - OBSIDIAN_BASE_URL       # set in server .env to Mac's Tailscale URL
  - OBSIDIAN_WRITE_ALLOWED  # 'true' — user opted in (§15 decision 1)
```

## How updates work

1. You (or the agent) edit the YAML in the repo
2. `git commit && git push` — the change is now reviewable in the GitHub diff
3. Tap "Reload catalog" in Flutter (or call `POST /api/v1/admin/mcp-catalog/reload`)
4. Server pulls the repo, runs the validator, and ONLY restarts containers whose YAML changed
5. If a Dockerfile changed, server rebuilds the image first, then restarts that service
6. Validation errors are reported back; no containers touched on parse-failure

## Adding a brand-new MCP

In chat: "Set up a Redis MCP for me, listening on 6379." The agent writes `pockethands/mcp-catalog/redis.yml`:

```yaml
name: redis
image: redis:7.4-alpine
port: 6379
description: Redis MCP server
```

Commits. You tap "Reload catalog". Done. No Dockerfile needed (Redis is on Docker Hub).

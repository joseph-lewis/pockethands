# PocketHands MCP catalog — schema

Every file `pockethands/mcp-catalog/<name>.yml` follows this schema. The Phase G validator REJECTS files that don't match; rejected files do NOT get reconciled (existing containers stay up; broken file is reported as a build error in the Flutter "MCP catalog" screen).

## Required fields

| Field | Type | Constraint |
|---|---|---|
| `name` | string | `^[a-z][a-z0-9_-]{1,30}$`. Must equal the filename stem. Used as the docker service name AND the container name `oh-mcp-<name>`. |
| `image` | string | Either a registry reference (`<registry>/<image>:<tag>`, tag REQUIRED — `:latest` disallowed in v1 to make rollbacks possible) OR a placeholder `built-locally`. If `built-locally`, `build_from` MUST be set. |
| `port` | integer | Range 1024–65535. The internal port the MCP server listens on. The container's HTTP port is published to the `oh-mcp` network ONLY (not to host) and reachable as `http://oh-mcp-<name>:<port>` from inside the OpenHands sandbox. |
| `description` | string | Human-readable, 5–200 chars. Surfaced in the Flutter "MCP catalog" screen. |
| `isolation` | object | The per-user isolation contract. REQUIRED by the Part-2 validator (`catalog_schema.py`). See **[Isolation block (`isolation:`)](#isolation-block-isolation)** below for the full sub-schema. |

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

## Isolation block (`isolation:`)

Every catalog entry declares an `isolation:` block describing how the MCP is
made private to each opt-in user. The Part-2 validator (`catalog_schema.py`)
requires it. The per-user reconciler (`per_user_desired_state.py` +
`per_user_category_c_actions.py`) reads it on opt-in/opt-out to provision and
tear down each user's resources.

> **Default for new MCPs: `category: C` (one container per opt-in user).
> Categories A and B are LEGACY — do not add new MCPs in them.** Category C
> gives bulletproof per-user isolation (a private container plus a private
> volume / vault / secrets dir) and scales horizontally — just add RAM. All 6
> current MCPs (sentinel, obsidian, mempalace, dbmcp, playwright, marionette)
> are `category: C`, and `tests/mcp_catalog/test_all_mcps_are_category_c.py`
> enforces that.

### The four categories (`category`)

| Category | Meaning | Status | `per_user_resource` |
|---|---|---|---|
| `C` | **One container per opt-in user.** Each user's container has a private volume / vault / secrets dir. The current default for all MCPs. | **DEFAULT** | required |
| `A` | One shared container + a per-user data dir, routed by request headers (`X-User-Id` / `X-Vault-Path`). | **LEGACY** — no new MCPs | required |
| `B` | One container per user *per project* (e.g. a DB connection per project). | **LEGACY** — no new MCPs | required |
| `D` | Stateless / fully shared — no per-user resource at all. | allowed | MUST be absent |

The 2026-05-27 full-isolation directive promoted every MCP to `C`: sentinel/obsidian/mempalace
were `A`, dbmcp was `B`, playwright/marionette were already `C`. The cat-A and cat-B action
modules are now deprecated (no active consumers) — see T-MP-9c.

### `per_user_resource` (required for A/B/C, absent for D)

Describes the one resource that distinguishes one user's instance from another's.

| Field | Type | Notes |
|---|---|---|
| `type` | enum | See the `type` enum below. |
| `template` | string | The resource name/path, with `${...}` substitution. **Required.** Path-traversal-guarded. |
| `seed_from` | string? | Optional source to seed a fresh resource from. |
| `vault_dir_template` | string? | Obsidian's Windows-host vault path (e.g. `C:/Users/${WINDOWS_HOST_USER}/Documents/Obsidian/${user_safe_id}Default`). |
| `vault_seed_from` | string? | Template to seed a brand-new vault from. |
| `volume_template` | string? | MemPalace's per-user Docker named volume (e.g. `oh-mcp-mempalace-${user_safe_id}-data`). |

**`type` enum** (`per_user_resource.type`):

| Value | Used by | Meaning |
|---|---|---|
| `container_per_user` | sentinel, obsidian, mempalace, dbmcp, playwright | One Docker container per user. The cat-C workhorse. |
| `container_per_user_per_project` | — (legacy cat-B) | One container per (user, project) pair. |
| `emulator_avd` | marionette | A per-user Android AVD on the Windows host (one AVD per user avoids AVD-lock conflicts; the container is also per-user). |
| `sqlite_file` | — (legacy cat-A) | A per-user SQLite file inside a shared container. |
| `vault_dir` | — (legacy cat-A) | A per-user vault directory inside a shared container. |
| `sentinel_project_prefix` | — (legacy cat-A) | A per-user project-name prefix inside a shared Sentinel DB. Obsolete now that Sentinel is cat-C. |

**Template substitution:** `template` (and the `*_template` / `seed_from` fields, and
`request_headers_template` values) may reference only these variables — anything else is
rejected at validation time so a typo can't produce an attacker-controlled path:

- `${user_safe_id}` — the opted-in user's sanitised id.
- `${project_safe_id}` — the project's sanitised id (cat-B per-project shape).
- `${WINDOWS_HOST_USER}` — the Windows host account (obsidian's vault path only).

Values are also rejected for `..`/`.` path segments, backslashes, and NUL bytes (the strings
are interpolated into filesystem paths server-side). Absolute paths (leading `/`) ARE allowed
(legitimate container-internal mount paths).

### `port_allocation`

| Field | Type | Notes |
|---|---|---|
| `range` | `[lo, hi]` | Both bounds in 1024–65535, `lo < hi`. On opt-in the reconciler picks a free port from this range for the user's container. |
| `persistence` | string | Where the user→port assignment map is persisted, e.g. `file:/data/openhands/mcp-ports.json`. |

Each MCP family owns a distinct range so per-user ports never collide across MCPs (e.g.
sentinel `7700–7799`, obsidian `3000–3099`, playwright `6000–6099`, marionette `6100–6199`,
dbmcp `5000–5099`, mempalace `8700–8799`).

### `cleanup_on_optout`

| Field | Type | Notes |
|---|---|---|
| `strategy` | enum | See the `strategy` enum below. |
| `archive_days` | int? | REQUIRED (≥ 1) when `strategy` is an archive strategy. The window during which a re-opt-in restores the user's state; ignored for hard-delete strategies. |

**`strategy` enum** (`cleanup_on_optout.strategy`):

| Value | Used by | Behaviour |
|---|---|---|
| `hard_delete_immediate` | sentinel, playwright, marionette | Remove the container (+ any volumes / AVD) immediately. No archive. |
| `container_hard_then_vault_archive` | obsidian | Tear down the container, then archive the Windows-host vault dir for `archive_days`. |
| `container_hard_then_volume_archive` | mempalace | Tear down the container, then archive the per-user named volume for `archive_days`. |
| `container_hard_then_secrets_archive` | dbmcp | Tear down the container, then archive the per-user `.env` secrets dir for `archive_days`. |
| `archive_then_delete` | — (legacy cat-A) | Archive the per-user data dir, then delete. Requires `archive_days`. |
| `sentinel_soft_delete` | — (legacy cat-A) | Sentinel soft-delete of the user's project prefix. |

### Optional isolation fields

| Field | Type | Default | Notes |
|---|---|---|---|
| `resource_limits` | object? | none | `max_per_user_mb` (int?) and `max_concurrent_users` (int?). **Note:** `max_concurrent_users` was removed from marionette on 2026-05-27 — capacity is now bounded by Windows-host RAM (~4 GB per AVD), not a software cap. Prefer leaving it unset. |
| `request_headers_template` | object? (`str → str`) | none | Legacy cat-A header routing (e.g. `X-User-Id`, `X-Vault-Path`). Values are path-traversal-guarded. Unused under cat-C. |
| `default_opted_in_users` | list of strings | `[]` | Users auto-opted-in at provisioning time. |

### Example: a category-C isolation block

From `pockethands/mcp-catalog/mempalace.yml`:

```yaml
isolation:
  category: C
  per_user_resource:
    type: container_per_user
    template: "oh-mcp-mempalace-${user_safe_id}"
    volume_template: "oh-mcp-mempalace-${user_safe_id}-data"
  port_allocation:
    range: [8700, 8799]
    persistence: "file:/data/openhands/mcp-ports.json"
  cleanup_on_optout:
    strategy: container_hard_then_volume_archive
    archive_days: 7
```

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

> **Note:** the two examples above abbreviate the entry to highlight the
> `image` / `build_from` mechanics — they omit the required `isolation:` block
> for brevity. A real entry MUST include it (see
> [Isolation block (`isolation:`)](#isolation-block-isolation)); the live
> `sentinel.yml` / `obsidian.yml` both declare `category: C`.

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
isolation:
  category: C   # default for every new MCP — one private container per opt-in user
  per_user_resource:
    type: container_per_user
    template: "oh-mcp-redis-${user_safe_id}"
  port_allocation:
    range: [6300, 6399]   # a free range no other MCP owns
    persistence: "file:/data/openhands/mcp-ports.json"
  cleanup_on_optout:
    strategy: hard_delete_immediate   # stateless cache — nothing to archive
```

Commits. You tap "Reload catalog". Done. No Dockerfile needed (Redis is on Docker Hub).

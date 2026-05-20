# PocketHands Agent Provisioning v2 — System Overview

> Canonical reference for the catalog-driven self-provisioning system. Read this
> first when a fresh AI session needs to understand the whole surface.
>
> **Cross-references:**
> - Spec: `.ralph/prd.md` (mirrored from `/Users/bigsms/notes/openhandapp/POCKETHANDS_AGENT_PROVISIONING_PLAN.md`)
> - Agent contract: `AGENTS.md` (repo root)
> - Catalog YAML schema (source of truth): `pockethands/mcp-catalog/SCHEMA.md`
> - Microagents: `pockethands/.openhands/microagents/`
> - Image-tag journal: `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`

---

## 1. What this system does

Three concerns, one repo:

1. **Auto-import on clone.** When OpenHands starts a conversation against the
   PocketHands repo, it auto-imports the in-repo agent configuration
   (`.cursor/`, `.claude/`, `pockethands/.openhands/microagents/`) into the
   per-user FileSettingsStore. No manual settings.json edits.
2. **Catalog-driven MCP self-provisioning.** The agent's available MCPs are
   declared in `pockethands/mcp-catalog/*.yml`. A reconciler reads the catalog,
   generates a docker-compose file under `/home/claude/openhands-mcp/generated/`,
   and brings the MCP containers up on the `oh-mcp` user-defined network. Adding
   an MCP = adding one YAML.
3. **Read-only host diagnostics.** A whitelist of fixed shell commands (no
   agent-supplied args) exposed via HTTP so the agent can answer "what's running
   on the host?" without arbitrary shell execution.

The catalog model **replaces** the v1 SSH-and-approval-queue design. The trust
boundary is per-user `FileSettingsStore` isolation; the catalog itself is global
(every user sees the same MCPs).

---

## 2. HTTP API surface (added by this system)

All endpoints live under the openhands-app container at
`http://127.0.0.1:3000` (host-bound, not internet-exposed). All require a
bearer token via `Authorization: Bearer <jwt>`.

### Agent config auto-import — `/api/v1/admin/agent-config`
- `POST /sync` — Trigger an import from the current conversation's repo.
- `GET  /last-sync-status` — Return the most recent import outcome JSON.

Source: `.pockethands-patches/v0/openhands/server/agent_config_import/router.py`.

### MCP catalog — `/api/v1/admin/mcp-catalog`
- `POST /reload` — Validate the catalog, regenerate docker-compose, run
  `docker compose up -d --remove-orphans`. Long-running (up to 30 min for
  first-build of sentinel + mempalace + dbmcp from injection blobs).
- `GET  ''` — List catalog entries with live status.
- `GET  /{name}/logs` — Last 200 lines of the container's docker logs.
- `GET  /{name}/build-status` — Last build outcome JSON for the named MCP.

Source: `.pockethands-patches/v0/openhands/server/mcp_catalog/router.py`.

### Host diagnostics — `/api/v1/admin/host-diagnostics`
- `GET ''` — List the allowed `command_id` values.
- `GET /run?command=<command_id>` — Execute one of the 8 fixed commands. (The
  query parameter is named `command`; the dispatched value is the `command_id`
  string from the allow-list.)

Source: `.pockethands-patches/v0/openhands/server/host_diagnostics/router.py`.

### Knowledge-store health — `/api/v1/admin/knowledge-health`
- `GET ''` — Probe Obsidian REST API + MemPalace endpoint, return reachability
  + counts.

Source: `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`.

---

## 3. Image-tag timeline

The openhands-app container image is built off upstream `e3d9abf` plus a
thin patch overlay tree at `.pockethands-patches/v0/openhands/`. SCP'd to WSL
`/home/claude/openhands-build/current/patches/v0/`, baked at `docker build`
time, deployed via the systemd user unit `openhands-app.service`.

| Tag | Adds | Status |
|-----|------|--------|
| `e3d9abf-patches-v3` | First overlay set (sibling-plan baseline) | retired |
| `e3d9abf-patches-v5-fix1/fix2` | Per-user SQL isolation patches | retired |
| `e3d9abf-patches-v6` | Webhook tweaks (sibling plan) | retired |
| `e3d9abf-patches-v7` | Agent-config auto-import (core + router + hook) | retired |
| `e3d9abf-patches-v8` | **Burned** — broken E3 router DI; never live | burned |
| `e3d9abf-patches-v9` | E3 router fix re-rolled | retired |
| `e3d9abf-patches-v10` | MCP catalog G1-G5 overlay (validator + generator + reconciler + router + Flutter screen) | retired |
| `e3d9abf-patches-v11` | `docker-ce-cli` + `docker-compose-plugin` baked in (so reconciler can call `docker compose`) | retired |
| `e3d9abf-patches-v12` | `compose_generator` env-passthrough fix (drop bare `environment:` emission) | retired |
| `e3d9abf-patches-v13` | `compose_generator` `user:` field propagation (mempalace runs as `0:0`) | retired |
| `e3d9abf-patches-v14` | Validator accepts `CMD-SHELL` healthcheck forms | retired |
| `e3d9abf-patches-v15` | `publish_host: bool` catalog field (dbmcp skips host-port bind) | retired |
| `e3d9abf-patches-v16` | Knowledge-health endpoint + host-diagnostics dispatch + router | **LIVE** |

Rules (enforced by guardrails):
- **Never reuse a tag.** Every rebuild bumps the integer.
- **Never skip a tag** — but burned tags (v8) are recorded in the journal.

---

## 4. Running containers on WSL

After T-AP-H3 (live image `:patches-v16`):

```
openhands-app                   pockethands-openhands:e3d9abf-patches-v16
oh-mcp-sentinel                 pockethands-mcp-sentinel:from-catalog
oh-mcp-obsidian                 ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
oh-mcp-mempalace                pockethands-mcp-mempalace:from-catalog
oh-mcp-dbmcp                    pockethands-mcp-dbmcp:from-catalog
oh-mcp-playwright               mcr.microsoft.com/playwright/mcp:v0.0.75
```

Networks:
- `bridge` — openhands-app's primary network. Carries the host port-bind
  `127.0.0.1:3000:3000` and outbound internet.
- `oh-mcp` — user-defined bridge network created by the reconciler. All
  `oh-mcp-*` containers attach here. openhands-app attaches as a secondary
  network via the systemd unit's `ExecStartPost=docker network connect oh-mcp
  openhands-app` (added in T-AP-G6-Sd-A) so Docker DNS resolves
  `oh-mcp-<name>` from openhands-app.

Host-side filesystem mounts into openhands-app (set in the systemd unit):
- `/var/run/docker.sock` → reconciler talks to the host daemon.
- `/home/claude/.openhands` → conversation state.
- `/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog` →
  `/workspace/pockethands/mcp-catalog` (read-only; refreshed by the F4b
  daily-3am Mac→WSL rsync mirror).
- `/home/claude/openhands-mcp` → build-injections + generated compose +
  build-state + build-logs + `.env` (chmod 600).
- `/home/claude/openhands-build-contexts` → compose-build staging.

---

## 5. Catalog YAML schema (pointer)

**Source of truth:** `pockethands/mcp-catalog/SCHEMA.md` (read this when
authoring a new MCP — it has the full field list, two worked examples, and
the explicit forbidden-fields list).

One-page summary of the validator's hard rejections (enforced in
`.pockethands-patches/v0/openhands/server/mcp_catalog/validator.py`):

- `--privileged`, `cap_add`, `cap_drop` (server forces `cap_drop: [ALL]`)
- `pid:`, `ipc:`, `uts:` host-namespace sharing
- `network:`, `network_mode:` (server forces `oh-mcp`)
- Any `volumes:` host-bind (entries starting with `/` or `~`)
- Any `volumes:` entry containing `/var/run/docker.sock`
- `devices`, `device_cgroup_rules`, `runtime`, `userns_mode`, `sysctls`
- Any `x-`-prefixed custom compose extension

DEFAULTS the generator injects (`compose_generator.py`):
- `restart: unless-stopped`
- `cap_drop: [ALL]`
- `security_opt: [no-new-privileges:true]`
- `networks: [oh-mcp]`
- `mem_limit: 1g`, `cpus: 1.0`
- `user: 65534:65534` (nobody) — overridable per-entry via `user:` field

---

## 6. How to add a new MCP

1. Write `pockethands/mcp-catalog/<name>.yml` matching SCHEMA.md.
2. If the MCP needs a build (not a pure registry pull), add
   `pockethands/mcp-catalog/builds/<name>/Dockerfile` and any build-injection
   blobs at `/home/claude/openhands-mcp/build-injections/<name>/` on WSL.
3. Set `env_passthrough: [VAR1, VAR2]` if the MCP needs server-side secrets;
   add the values to `/home/claude/openhands-mcp/.env` (chmod 600).
4. Wait for the daily-3am Mac→WSL rsync to mirror the YAML (or run a manual
   one-off rsync per the F4b-FOLLOWUP-Sa invocation).
5. `curl -X POST -H "Authorization: Bearer $(cat /home/claude/joseph-lewis-jwt.txt)"
   http://127.0.0.1:3000/api/v1/admin/mcp-catalog/reload --max-time 1800`.
6. Verify with `GET /api/v1/admin/mcp-catalog`.

If the YAML breaks any validator rule the reload response carries a
`validation_errors[]` entry naming the file + field; the existing containers
stay up.

---

## 7. How to add a new diagnostics command

Diagnostics is **strictly closed** — the agent cannot supply arbitrary args.

Edit `.pockethands-patches/v0/openhands/server/host_diagnostics/dispatch.py`:

- Add a new entry to the `_STATIC` dict mapping a `command_id` string to an
  argv tuple. Argv is passed to `subprocess.run(..., shell=False)`.
- If the command needs a parameterized form (like `docker_logs_oh_mcp_<name>`),
  follow the existing pattern — match a regex-gated prefix and reject anything
  else with exit code 2.
- Add a unit test alongside the existing ones; the test must verify both the
  static-key path and the rejection path for an unknown command_id.
- Bump the image tag — `dispatch.py` is baked into the openhands-app image.

The current 8 commands (live in v16):

```
df_h                          → df -h
docker_ps                     → docker ps --format <table>
oh_mcp_status                 → docker compose -f .../generated/docker-compose.yml ps
uptime                        → uptime
memory                        → free -h
disk_usage                    → du -sh /home/claude/.openhands /home/claude/openhands-mcp
journalctl_tail               → journalctl --user -u openhands-app -n 200 --no-pager
docker_logs_oh_mcp_<name>     → docker logs --tail 200 oh-mcp-<name>  (name regex-gated)
```

Stdout/stderr are capped at 16 KB each; commands time out at 30 s.

---

## 8. Emergency disable

To take all MCPs down without touching openhands-app:

```
ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- \
  bash -lc "docker compose -f /home/claude/openhands-mcp/generated/docker-compose.yml down"'
```

The reconciler will not bring them back until the next `POST /reload`. If you
need to take openhands-app itself down:

```
ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- \
  bash -lc "systemctl --user stop openhands-app"'
```

If a catalog YAML is causing a crash-loop and you cannot reach the reload
endpoint, you can rename the offending file out of
`/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog/` and call
reload — the validator will warn that the file is missing but the other
containers stay up.

To roll back an openhands-app deploy, the systemd env file
`/home/claude/openhands-app.env` carries `POCKETHANDS_IMAGE=<tag>`; flip the
tag back and `systemctl --user restart openhands-app`. Pre-deploy backups
live at `.env.bak-pre-v<N>` (idempotency-guarded so re-running a deploy iter
doesn't clobber the original pre-mutation state).

---

## 9. Where everything lives (paths cheat-sheet)

| Concern | Path |
|---------|------|
| Mac source-of-truth for catalog | `pockethands/mcp-catalog/*.yml` |
| Mac patch overlay tree | `.pockethands-patches/v0/openhands/` |
| Mac microagents | `pockethands/.openhands/microagents/` |
| WSL patch overlay (rsync target) | `/home/claude/openhands-build/current/patches/v0/openhands/` |
| WSL catalog mirror (RO into container) | `/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog/` |
| WSL build-injection blobs | `/home/claude/openhands-mcp/build-injections/{sentinel,dbmcp,...}/` |
| WSL generated compose + state | `/home/claude/openhands-mcp/{generated,build-state,build-logs}/` |
| WSL MCP env file (chmod 600) | `/home/claude/openhands-mcp/.env` |
| WSL openhands-app systemd unit | `~/.config/systemd/user/openhands-app.service` |
| WSL openhands-app env file | `/home/claude/openhands-app.env` |

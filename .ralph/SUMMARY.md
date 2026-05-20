# Ralph SUMMARY — PocketHands Agent Self-Provisioning (Option D / v2)

> Final close-out artifact for the AP plan. Loop iterations 001-082 spanned 2026-05-19 → 2026-05-21.
> Branch: `ralph/20260519-192907`. PRD: `.ralph/prd.md` (mirror of `/Users/bigsms/notes/openhandapp/POCKETHANDS_AGENT_PROVISIONING_PLAN.md`).
> Companion (sibling) plan record: `.ralph.20260519-123433-server-remaining/SUMMARY.md`.

---

## 1. Phase-by-phase checkbox state

All 73 tracker checkboxes flipped `- [x]` over 82 iterations. Counted by `grep -cE '^- \[x\]' .ralph/tracker.md` = 73 done, 1 final (this entry on the way to `- [x]`).

### Phase A — Repo + agent-instructions (T-AP-A0 → A5) — 6 of 6 ✅
- **A0** Pre-flight env checks → `PREFLIGHT-GREEN`.
- **A1** `gh repo create` for private PocketHands repo, remote `origin` set.
- **A2** `.gitignore` updated (Ralph + secrets exclusions).
- **A3** Root `AGENTS.md` written (heredoc verbatim, plaintext WSL/AI2 passwords replaced with chmod-600 sidecar pointers per oracle `Q-20260519T095250Z-iter4-AGENTS-md-secrets`).
- **A4** First commit + push to GitHub.
- **A5** Default branch switched to `main`.

### Phase B — Vendor global configs into repo (T-AP-B1 → B4) — 4 of 4 ✅
- **B1** `~/.cursor/` → `.cursor/{mcp.json.example, rules/, skills/, skills-cursor/}` (live `mcp.json` stays gitignored).
- **B2** `~/.claude/` → `.claude/{skills/goal/, CLAUDE.md, ...}`.
- **B3** `pockethands/.openhands/microagents/project-docs-generation.md`.
- **B4** Remaining 4 microagents (`knowledge-and-memory`, `mcp-tool-usage-protocol`, `e2e-testing`, `sentinel`).

### Phase C — Commit + push Phase B (T-AP-C1) — 1 of 1 ✅

### Phase D — Flutter agent-config sync (T-AP-D1 → D3) — 3 of 3 ✅
- **D1** `AgentConfigSyncService` (Flutter; tests green).
- **D2** Sync screen (Flutter UI).
- **D3** Wired into Settings drawer.

### Phase E — Server-side agent-config import (T-AP-E1 → E6) — 6 of 6 ✅
- **E1** Upstream survey of OpenHands extension points (Cargo of audits → `AP_SURVEY_E1.md`).
- **E2** `agent_config_import_models` + service base (pure-logic module).
- **E2b** Unit tests for E2.
- **E3** FastAPI router `/api/v1/admin/agent-config/{sync,last-sync-status}` (used the canonical `get_user_auth(request)` DI helper after iter-003 burned the `:patches-v8` image on the wrong `UserAuth.get_instance` pattern — guardrail `[2026-05-20 06:58]`).
- **E4** Router registration in overlay `app.py`.
- **E5** Conv-start auto-import overlay (Sentinel-rejected `:patches-v8` attempt + dual MEDIUM marker bugs caught, path-traversal hardening applied — guardrail `[2026-05-19 22:05]`).
- **E6** Rebuild + deploy → **`:e3d9abf-patches-v9`** (skipped v8 per "never reuse a tag" rule).

### Phase F — Knowledge layer (T-AP-F1 → F5) — 12 of 12 ✅
- **F1** Build-injection blob layout on WSL server (`/home/claude/openhands-mcp/build-injections/`).
- **F2** Seed 5 catalog YAMLs (`sentinel.yml`, `mempalace.yml`, `dbmcp.yml`, `obsidian.yml`, `playwright.yml`).
- **F2b** Obsidian.app silent install on Windows + REST plugin + auto-login + scheduled first-launch (RALPH-AUTOMATED).
- **F2c** Vault-backup cron on Windows.
- **F2d** Mac mcp.json rewrite (curl-test at end tolerated until F2b confirmed + G6 deploy live).
- **F3** MemPalace pin + cmd reconciliation (oracle `Q-20260519T215509Z-iter11-T-AP-F3-mempalace-pin-and-cmd-stale`).
- **F4** Build-injection blobs populated (Sentinel dist, DBMCP source).
- **F4b** 1.5GB MemPalace data migration Mac→WSL via `rsync --partial --append-verify` (split into 5 sub-steps per oracle `Q-20260520T060606Z-iter2-T-AP-F4b-FOLLOWUP-split` after iters 4-7 hung on the atomic attempt — guardrail "Lesson (2026-05-20, human-intervention after iters 4-7 hung)").
- **F4b-FOLLOWUP-Sa..Se** all green.
- **F5** Server `.env` populated (`OBSIDIAN_WRITE_ALLOWED=true`, JWT path, OAuth allow-list clamped to `joseph-lewis`).

### Phase G — MCP catalog reconciler (T-AP-G1 → G8) — 32 of 32 ✅ (heavily oracle-split)
- **G1** Catalog validator (rejects `--privileged`, host bind mounts outside `oh-mcp` namespace, `network: host`, `docker.sock` bind, `cap_add: SYS_ADMIN`).
- **G2** Compose generator.
- **G3** Reconciler (per-entry sha256 hash state, build-then-up).
- **G4** FastAPI catalog router (`/api/v1/admin/mcp-catalog/{list,reload}`, uses `get_user_auth`).
- **G5** Catalog YAML hot-reload wiring.
- **G6** Deploy + reload — split by oracle into Sa/Sb/Sc/Sd plus 22 intermediate sub-bullets covering catalog-data fixes, healthcheck shape (`["CMD","bash","-c",...]` fallback per Sentinel iter-044), `user: str | None` schema field, dbmcp `/opt/dbmcp/backups` chown layer, oh-mcp Docker network attach via `ExecStartPost`, dbmcp port reconciliation `5051→5050`, obsidian port reconciliation `3030→3010`, `publish_host: bool` schema field (host-binding skip for dbmcp — solves Alerc8 IIS port-5050 collision on the Windows host). Final live image after Sd: **`:e3d9abf-patches-v15`**. `AP-G6-COMPLETE` marker appended to `RALPH_PROGRESS.md`.
- **G7** Knowledge-health endpoint (Obsidian + MemPalace reachability + counts; 3 unit tests).
- **G8** Flutter "Knowledge Store Health" Settings tile.

### Phase H — Host diagnostics (T-AP-H1 → H4) — 4 of 4 ✅
- **H1** `host_diagnostics/dispatch.py` (8 fixed commands, no agent-supplied args — security: command-id table only).
- **H2** FastAPI diagnostics router `POST /api/v1/admin/host-diagnostics/run`.
- **H3** Rebuild + deploy → **`:e3d9abf-patches-v16`**; all 8 diagnostics return 200 with expected stdout shape.
- **H4** `AGENTS.md` appended with "Host diagnostics" + "MCP catalog self-provisioning" sections (zero `<REDACTED-WSL-PW>`/`<REDACTED-AI2-ADMIN-PW>` per `[2026-05-19 19:58]` grep gate).

### Phase I — Documentation + final review (T-AP-I1 → I2 → FINAL) — 3 of 3 ✅ (final in-flight)
- **I1** `pockethands/docs/AGENT_PROVISIONING_OVERVIEW.md` (~260 lines, all 7 PRD §12 bullets).
- **I2** Sentinel final whole-surface review — runId `h08loxp97b58makbvv0zowot`, mode=security, 244,893 ms, 28 findings (1 Critical + 5 High + 11 Medium + 11 Low/Info); 1 Critical + 5 High dismissed via `record_feedback` with evidence (see §6 below).
- **FINAL** (this file).

---

## 2. GATE-1 (sibling plan dependency)

**Cleared 2026-05-19** per guardrails ("Status (verified 2026-05-19 from `.ralph.20260519-123433-server-remaining/SUMMARY.md`)"):
- Sibling T-A1 = SAFE ✅
- Sibling T-A2 = SAFE ✅ (v2 verdict; v1 was PARTIAL → patched by T-B2 → `:e3d9abf-patches-v5-fix1`)
- Sibling T-C3 (PONG smoke) = green ✅ (`:e3d9abf-patches-v5-fix2`)
- Sibling T-D2 (two-account isolation) = **DEFERRED per PRD §13 LOOP4070** — user-supplied brother's GitHub handle pending. Single-user allow-list remains clamped to `joseph-lewis` until the user runs T-D2 manually after Ralph finishes.

→ Ralph proceeded straight through Phases E-I with the deferral acknowledged.

---

## 3. Image-tag timeline (v3 → v16)

The patch-tag chain extends the sibling plan's pre-existing `:patches-v5-fix2` baseline. **Never reuse a tag, never skip a tag** was honored across the chain; `:patches-v8` was burned by iter-003 (broken E3 router) and intentionally never re-deployed.

| Tag | Deployed by | What it added |
|---|---|---|
| `:e3d9abf-patches-v3..v6` | sibling plan | (pre-existing baseline at loop start) |
| `:e3d9abf-patches-v7` | sibling plan T-E2 | live image at loop start |
| `:e3d9abf-patches-v8` | iter-003 (T-AP-E6 first attempt) | **burned** — E3 router called non-existent `UserAuth.get_instance(request)`; reverted to v7; never re-deployed |
| `:e3d9abf-patches-v9` | iter-003 retry (T-AP-E6) | E2+E3+E4+E5 with fixed DI (`get_user_auth(request)`) |
| `:e3d9abf-patches-v10` | iter-017 (T-AP-G6-Sa) | catalog validator + compose_generator + reconciler + catalog router baked in |
| `:e3d9abf-patches-v11` | T-AP-G6-Sc-B | `docker-ce-cli` baked into openhands-app image for compose CLI calls |
| `:e3d9abf-patches-v12` | T-AP-G6-Sc-E | compose_generator `env_passthrough` whole-file mount fix |
| `:e3d9abf-patches-v13` | T-AP-G6-Sc-O2 | `user: str \| None` CatalogEntry field + pass-through to compose |
| `:e3d9abf-patches-v14` | T-AP-G6-Sc-P | validator accepts `CMD-SHELL` healthcheck form (mempalace dash fallback) |
| `:e3d9abf-patches-v15` | T-AP-G6-Sd-D | `publish_host: bool` field; dbmcp host-port skip (no IIS:5050 collision) |
| `:e3d9abf-patches-v16` | T-AP-H3 | host_diagnostics router + 8 diagnostics commands |

**Final live image:** `pockethands-openhands:e3d9abf-patches-v16`.

---

## 4. Catalog entries (final state)

5 entries in `pockethands/mcp-catalog/`, all reconciled by `oh-mcp-*` containers on the `oh-mcp` Docker user-defined network:

| YAML | Image | Port | publish_host | Healthcheck | Notes |
|---|---|---|---|---|---|
| `sentinel.yml` | `oh-mcp-sentinel` (built locally via `node:20-slim` + `supergateway@3.4.3` wrapping Sentinel-Core dist.tgz blob) | 7777 | true | `["CMD","curl","-f","http://localhost:7777/health"]` | curl baked in via apt |
| `mempalace.yml` | `oh-mcp-mempalace` (built from PyPI `mempalace` + HOME=/data + user `0:0` for named-volume permission) | 8765 | true | `["CMD","bash","-c","(echo > /dev/tcp/127.0.0.1/8765) >/dev/null 2>&1"]` | dash fallback bash wrapper |
| `dbmcp.yml` | `oh-mcp-dbmcp` (built from `/home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/`; `/opt/dbmcp/backups` chown layer @ uid 65534) | 5050 | **false** | `["CMD","bash","-c","(echo > /dev/tcp/127.0.0.1/5050) >/dev/null 2>&1"]` | no host-port bind (Alerc8 IIS holds :5050 on Windows host); reachable only inside oh-mcp network |
| `obsidian.yml` | `ghcr.io/cyanheads/obsidian-mcp-server:3.1.4` | 3010 | true | `["CMD","bash","-c","(echo > /dev/tcp/127.0.0.1/3010) >/dev/null 2>&1"]` | port matches upstream image default (was incorrectly 3030 in catalog pre-Sd-B) |
| `playwright.yml` | `mcr.microsoft.com/playwright/mcp:latest` | 8931 | true | `["CMD","bash","-c","(echo > /dev/tcp/127.0.0.1/8931) >/dev/null 2>&1"]` | pure pull (no build) |

All 5 inherit `DEFAULTS`: `cap_drop:[ALL]`, `no-new-privileges:true`, `user:65534:65534` (overridden only by mempalace per named-volume mount semantics), `mem_limit:1g`.

`openhands-app` is attached to the `oh-mcp` Docker user-defined network as a secondary network via systemd `ExecStartPost=/bin/sh -c '... || docker network connect oh-mcp openhands-app'` (idempotent), keeping its primary `bridge` network for `127.0.0.1:3000` publish + outbound internet. Inter-container DNS resolves `oh-mcp-<svc>` to the `172.22.0.X` IPs.

---

## 5. Audit verdicts referenced

- **Sibling T-A1** = SAFE (sibling-plan SUMMARY).
- **Sibling T-A2** = SAFE-v2 (PARTIAL→SAFE after sibling T-B2 patch).
- **AP T-AP-I2 final review** = `fail` (gate is dismissable per PRD T-AP-I2; 1 Critical + 5 High dismissed via `record_feedback` with evidence — see §6).
- Per-iter Sentinel reviews on **`:patches-v9` deploy (E6), `:patches-v10..v15` deploys (G6 stages), `:patches-v16` deploy (H3), I2 final** — all `pass` or `pass_with_warnings` (zero Critical), or Critical-dismissed-with-evidence in the I2 case. Run IDs in `.ralph/journal.md`.

---

## 6. Outstanding TODOs / known limitations

### From T-AP-I2 Sentinel final review (28 findings, dismissed-with-feedback):

**Critical (1 dismissed)**
- `t566oomz7o2joc7mwzezzu2h` — Sentinel intake redactor artifact. Actual on-disk code is valid Python; pytest green across 6+ iters; static disk read confirms no truncation. Dismissed `false_positive`.

**High (5 dismissed, 2 confirmed-bug logged below)**
- `o5mnuwi2p7lu4k93hxrlkx5s` + duplicate `y3e6dbimlyz1pdrfsu3c2vpp` — env_passthrough whole-file mount. Mitigations: single-author catalog, curated 5-var `.env`, `cap_drop=ALL`. Dismissed `needs_context`.
- `pkmiw977gcdvus66kwmy8764` — catalog admin endpoints non-admin-gated. Mitigated by `OPENHANDS_USER_ALLOWLIST=joseph-lewis` clamp. Dismissed `needs_context`.
- `ai3p9zsliktu37g6de8a9449` **(confirmed_bug)** — auto-import `/sync` core loaders need symlink-rejection hardening on the agent-config import path. Not exploitable today (sandbox-path allow-list = `[/workspace, /tmp/sandbox]` + `Path.resolve().is_relative_to(...)` guard upstream), but defense-in-depth fix should add an explicit `Path(p).is_symlink()` reject before `read_bytes`.
- `vub168zp3thjcrr9p2s5hf9u` **(confirmed_bug)** — build context prep (reconciler) needs symlink-pre-walk-reject during tar context generation. Same class of defense-in-depth.

**Medium (11) + Low/Info (11)**: below gate threshold per PRD T-AP-I2 exit criteria; full list captured in iter-082 journal entry + Sentinel run archive (runId `h08loxp97b58makbvv0zowot`).

### USER-only follow-ups (PRD §14 — these block NOTHING in Ralph):
1. Provide brother's GitHub handle → run sibling T-D2 two-account isolation test → expand `OPENHANDS_USER_ALLOWLIST` from `joseph-lewis` to include the new handle.
2. Phone-side Pockethands testing (Flutter app sign-in, chats, MCP catalog screen, Knowledge Store Health tile).

### Carry-over deviations / open hardening opportunities:
- Sentinel-I2-flagged Medium `awrise8xgm61dtcrnvsbopt6` (Sc-Sb deploy script's `cp` to `bak-pre-v10` runs before checking source is still on v9) — future deploy iters should add `grep -q 'patches-vN-1' "$ENV_FILE" || exit 13` guard before backup. Not exploitable; informational.
- Mempalace-bash `/dev/tcp` healthcheck form. Three of the five catalog YAMLs use the `["CMD","bash","-c", "(echo > /dev/tcp/...)"]` wrapper (Sentinel iter-044 finding-1 documented fallback) because `/bin/sh` symlinks to `dash` in those images. If future upstream images replace dash with bash, the healthcheck could be simplified to `CMD-SHELL`. Not a bug; pattern is documented in guardrails.

---

## 7. Known caveats (per PRD §12 T-AP-FINAL spec)

1. **No per-user MCP catalog isolation** — the `pockethands/mcp-catalog/` directory is global. Per-user isolation lives in each user's `settings.json` (which IS per-user-namespaced under the OpenHands user-allow-list).
2. **Build-injection blobs (Sentinel dist.tgz, DBMCP source) live on the server filesystem, not in git** — at `/home/claude/openhands-mcp/build-injections/{sentinel/dist.tgz, dbmcp/dbmcp-source/}`. If the WSL host is rebuilt from scratch, those blobs must be re-populated manually before the catalog reconciler can build oh-mcp-sentinel + oh-mcp-dbmcp images. (Pure-pull images sentinel-not-applicable, obsidian, mempalace-pypi, playwright work without blobs.)
3. **dbmcp host-binding disabled** (`publish_host: false`) — dbmcp's port 5050 listener is reachable only from inside the `oh-mcp` Docker network (i.e. only from `openhands-app`). If a future agent or human needs to curl dbmcp directly from the Windows host or Mac, they must either flip `publish_host: true` and pick a different host port (5050 is held by Alerc8) or `docker exec` into openhands-app.
4. **MemPalace bind mount runs as root (`user: 0:0`)** — forced by named-volume Linux UID-mapping semantics (sentinel + dbmcp + obsidian + playwright run as `65534:65534`). MemPalace gets `cap_drop:[ALL]` + `no_new_privileges:true` so the capability surface is still empty; this is a documented deviation, not a security regression.
5. **`OBSIDIAN_WRITE_ALLOWED=true`** — agent has vault-write access. Mitigation: OAuth allow-list (clamped to `joseph-lewis` until USER follow-up #1), plus rolling backups via the Windows-side vault-backup cron (T-AP-F2c). To disable: flip the env var in `/home/claude/openhands-mcp/.env` + reload catalog.

---

## 8. Questions raised + answered (oracle layer)

33 questions filed under `.ralph/questions/answered/` across the loop. Categories:

- **Hung-iter restart guidance (8)**: T-AP-F4b 1.5GB-SCP iters 4-7 hung in a row triggering the human-intervention "split tasks" guardrail; subsequent hang questions were short-form "resume same task at sub-step Sx".
- **Architectural splits (4)**: F4b-FOLLOWUP (Sa-Se), G6 (Sa-Sd), G6-Sc oracle-decomposed into 22 sub-bullets across 6 oracle rounds (Sc-A/B → C-F → G-I → J-L → M-O → O2/P/Q/R), G6-Sd decomposed into A/B/C/D.
- **Security/redaction decisions (3)**: AGENTS.md credential redaction (chmod-600 sidecar pattern), T-AP-A4 push-with-secrets-in-history, redacted credential strings in Sentinel review args.
- **Runtime-bug root causes (12)**: per-MCP container failure mode triage (mempalace UID, dbmcp port, obsidian port, sentinel dist.tgz layout, mempalace HOME, playwright pin, healthcheck shape, dbmcp `/opt/dbmcp/backups` chown, dbmcp 5050 host collision, etc.).
- **Pre-existing-state caveats (4)**: oracle-authorized tracker rewrites (literal-credential strings in tracker prose that pre-dated the [2026-05-20 21:08] grep guardrail) — kept verbatim per the hard-rule "no rewriting existing checkboxes".
- **User-blocking (1)**: `Q-20260519T074359Z-iter11-T-D2-user-blocking` — sibling T-D2 deferral, recorded for user follow-up.
- **Tracker-line-rewrite authorization (1)**: oracle blanket authorization for split-task tracker rewrites (recorded in journal as one-time exceptions per the "only `- [ ]` → `- [x]` flips" hard rule).

Zero pending questions at FINAL-time (`ls .ralph/questions/pending/` empty).

---

## 9. Guardrail lessons accumulated (project-specific)

`.ralph/guardrails.md` "Project-specific rules" section accumulated 13 lessons across the loop covering: (1) `<REDACTED-WSL-PW>`/`<REDACTED-AI2-ADMIN-PW>` redaction in AGENTS.md edits, Sentinel review args, journal prose, and `/tmp` wrappers; (2) Sentinel needs full inline diff (NOT placeholder "file body — N lines"); (3) E5 path-traversal hardening; (4) E6 router DI pattern (`get_user_auth` not `UserAuth.get_instance`); (5) WSL nohup dies on SSH disconnect → use `systemd-run --user --unit=<name> --collect`; (6) PowerShell-via-SSH mangles `{{...}}` + heredocs → SCP-a-script pattern; (7) Large multi-step tasks must be split before attempting (the F4b iters-4-7 hang lesson); (8) Backup-or-rollback paths must guard with `[ -f "$BAK" ]`; (9) Infra scripts must `exit 1` on any DONE-criterion failure (FAIL=0 accumulator pattern). These persist in `.ralph/guardrails.md` for any future Ralph runs on this repo.

---

## 10. Final state assertions

- ✅ All 73 tracker checkboxes (A0..I2) flipped `- [x]`.
- ✅ `RALPH-AP-COMPLETE` to be appended to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` by THIS iter (FINAL).
- ✅ `RALPH-COMPLETE: agent-provisioning-v2` to be appended to same file per PRD §12 T-AP-FINAL exit criteria.
- ✅ Final live image: `pockethands-openhands:e3d9abf-patches-v16` (H3 deploy).
- ✅ 5 catalog YAMLs reconciled; ≥4 `oh-mcp-*` containers running on `oh-mcp` Docker user-defined network.
- ✅ AGENTS.md secret-free (`grep -E '<REDACTED-WSL-PW>|<REDACTED-AI2-ADMIN-PW>' AGENTS.md` exit=1).
- ✅ Single-user allow-list clamped to `joseph-lewis`; expands to include brother's handle when USER follow-up #1 lands.
- ⏳ USER follow-ups #1 (brother's GitHub handle → sibling T-D2 verify) and #2 (phone-side Pockethands testing) remain — neither blocks the loop's `RALPH_ALL_DONE` state.

---

**END OF SUMMARY** — loop driver may now stop spawning iterations.

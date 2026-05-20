---
tags: [project-doc, pockethands, openhands, ralph-plan, agent-provisioning, multi-user, per-user-isolation, mcp, opt-in, marionette, playwright]
date: 2026-05-20
revision: v1 (companion to POCKETHANDS_AGENT_PROVISIONING_PLAN.md — focuses on multi-user opt-in + per-user MCP instances)
status: ready-for-ralph (after Part 1 completes)
project: pockethands
companion_to: [POCKETHANDS_AGENT_PROVISIONING_PLAN.md, POCKETHANDS_REMAINING_WORK_PLAN.md, POCKETHANDS_DEPLOY_RUNBOOK.md]
---
# PocketHands — Agent Provisioning Plan, Part 2 (Per-User MCP Opt-In + Isolation)

> **What this fixes:** Part 1 of the agent provisioning plan (`POCKETHANDS_AGENT_PROVISIONING_PLAN.md`) ships a working catalog-driven MCP system where Sentinel, Obsidian, MemPalace, DBMCP, and Playwright all run as containers reachable from inside OpenHands. But Part 1 makes those containers **global to the server** — every signed-in user sees the same `oh-mcp-obsidian:3030`, writing into the same `JoeDefault` vault, mining into the same MemPalace DB, sharing the same Sentinel review history, and (worst case for Playwright/Marionette) racing each other for control of the same browser/emulator instance.
>
> Per-user file isolation (chats, settings, secrets) is ALREADY done in Part 1 via the `:patches-v3` work (FileSettingsStore, FileSecretsStore). The MCP-data layer was not yet covered. This is Part 2.
>
> **Read first:** `POCKETHANDS_AGENT_PROVISIONING_PLAN.md` (Part 1). This doc assumes Part 1 has SHIPPED (Phase A→I complete, image `:patches-v9` deployed, catalog reconciler live).
>
> **Hard precondition:** `RALPH_PROGRESS.md` contains the marker `RALPH-AP-COMPLETE`. Otherwise this plan's GATE-1' (Part-1-must-be-done) is not clear and Ralph must HALT.

---

## 0. Why this exists (motivation captured verbatim from the user)

> *"If I have multiple users like me and my brother. Will he be sharing these global MCP, global skills, global rules with me? I think it needs to be individual per user.. as he has his own projects, it shouldn't be cluttering my obsidian or mempalace right?"*
>
> *"Maybe have an option for him to opt in for these global MCP tools, rules, and skills if he wants. But not by default. If another user DOES opt in for obsidian and mempalace and other global mcps, it should probably create a new instance of it right? Separate and individual it needs to remain even if he does opt in. Right?"*
>
> *"Double checking on our server also with global MCP tools for playwright and MARIONETTE, these will be installed and usable on the server through Pockethands? It will need android emulators on the windows server for marionette. Can I test my flutter apps with this marionette on the server through my phone on Pockethands? And see screenshots etc coming from the server in the chat etc?"*
>
> *"Marionette and playwright probably also need to be separate instances? If my brother and I are using it at the same time it won't work otherwise right? It's not like it stores private data or anything like obsidian or mempalace. But I imagine only one user can use it at a time which is probably why it needs to be a separate instance?"*

**Direct answers, then the work:**

1. **No, brother should NOT share your Obsidian/MemPalace/Sentinel state.** Part 1 made them shared by mistake (§15 decision 5 of Part 1 explicitly says "Mac × server share ONE palace; brother's sessions and Pockethands chats all see the same drawers" — which contradicts AGENTS.md line 430 "Two users on the same OpenHands server must NEVER see each other's chats / settings / secrets / MCP config"). Part 2 fixes this. Brother gets his own vault, his own palace, his own Sentinel project.
2. **Opt-in, not auto-import.** New users start with ZERO global MCPs in their `agent_settings.mcp_config.servers`. They tap toggles in Flutter Settings → "Global MCPs" to opt into each one individually. Toggling ON triggers provisioning of a per-user resource (vault dir, palace file, Sentinel project, emulator instance).
3. **Playwright + Marionette ARE installed on the server, ARE callable from your phone, screenshots ARE relayed back to chat.** This already happens for Playwright via Part 1's `oh-mcp-playwright` catalog entry. For Marionette this requires additional infrastructure (Android emulator on the Windows host or in WSL) — Part 2 covers it.
4. **Yes, Marionette and Playwright need per-user instances.** Browsers/emulators are single-tenant by design — concurrent control commands race. Part 2 provisions one instance per opt-in user.

---

## 1. The hard constraint Part 1 missed

Re-reading Part 1's §15 decision 5 and line 3529 of the catalog router, the design assumed "one set of MCPs serving all users." This is correct for the **transport layer** (one container, one IP/port) but WRONG for the **data/session layer** (which vault, which palace, which browser context).

The conflict between Part 1's lines:
- Line 430 (canonical agent rule): *"Per-user isolation is non-negotiable. Two users on the same OpenHands server must NEVER see each other's chats / settings / secrets / MCP config."*
- §15 decision 5: *"Mac × server share ONE palace; brother's sessions and Pockethands chats all see the same drawers."*

…is resolved by Part 2 in favor of the agent rule. Drawers contain past chat content and code snippets — they're knowledge state. They MUST be per-user.

---

## 2. The 4-category MCP taxonomy

Different MCPs have different isolation needs. Treating them uniformly is wrong. Part 2 classifies the 5 catalog entries (plus Marionette) into 4 buckets:

| Category | Examples | Isolation requirement | Provisioning model |
|---|---|---|---|
| **A — Knowledge-state** | Obsidian, MemPalace, Sentinel | Each user's notes/drawers/reviews are private data. Cross-user leakage = privacy/security incident. | **One container per MCP, per-user data paths.** Container reads `X-User-Id` (or equivalent) from each call, dispatches to the user's vault dir / palace file / Sentinel project. ALTERNATIVELY: one container per MCP per user if the MCP can't multi-tenant. |
| **B — Per-project credentials** | DBMCP | The credentials inside the container ARE the secret. You don't want brother's `oh-mcp-dbmcp` to have alerc8 SA password. | **One container per user per project.** Brother gets zero DBMCP containers by default. If he opts in for HIS project's DB, a new container is built using HIS .env. |
| **C — Stateful session-scoped tools** | Playwright, Marionette | No persistent data, but each session owns a browser tab / emulator screen. Concurrent commands from two users would race. | **One container per opt-in user.** Each user's browser/emulator is independent. Idle instances can be hibernated to save resources. |
| **D — Stateless tools** | shadcn, magic (21st.dev) | Pure function calls, no state. | **One global container, shared.** No isolation needed. This is what Part 1's catalog model handles correctly today. |

Part 1 treats all five catalog entries (sentinel, obsidian, mempalace, dbmcp, playwright) as category D. Part 2 reclassifies them: 3 to category A (sentinel/obsidian/mempalace), 1 to category B (dbmcp), 1 to category C (playwright). Plus Marionette joins as a new category C entry.

---

## 3. Design principles for Part 2

These are the rules every Part 2 task obeys. If a task can't be expressed in terms of these, it's wrong and needs rethinking.

### 3.1 Default to OFF
A brand-new user (e.g. brother on first sign-in) sees:
- Zero MCPs in `agent_settings.mcp_config.servers`.
- A Flutter Settings → Global MCPs screen with one toggle per available catalog entry, ALL OFF by default.
- A short description of what each MCP does + what data it stores per-user.

He explicitly toggles ON what he wants. Toggling ON triggers the per-user provisioning flow (§5-7). Toggling OFF removes the MCP from his settings AND removes his per-user resources (with a grace period — see §6.5).

### 3.2 Opt-in does NOT mean shared
This is the user's most important requirement. When brother opts into Obsidian, he does NOT get a tunnel into your `JoeDefault` vault. He gets a brand-new `BrotherDefault` vault. The opt-in toggle creates a separate resource (vault dir, palace file, Sentinel project, Playwright session) — it does NOT add him as a participant in yours.

### 3.3 No sharing without explicit cross-user invitation
If you later want brother to see a specific Obsidian note from your vault, that's a deliberate share action (out of scope for Part 2 — would be a v3 feature). Default is hard isolation.

### 3.4 Resource cleanup on opt-out
Opting out of an MCP triggers a 7-day soft-delete window (per-user resource moved to `<resource>.archived-<date>/`), then hard delete. Prevents accidental data loss when brother bounces between opted-in and opted-out.

### 3.5 Admin (joseph-lewis) special case
You (`joseph-lewis`) are the server admin. Your existing data (the migrated `JoeDefault` vault, the 1.5 GB MemPalace, your Sentinel review history) is treated as YOUR per-user resource — the Part 1 migration that landed it on the server is reinterpreted as "joseph-lewis's per-user data, NOT global data." No re-migration; just a config flag.

### 3.6 Catalog YAMLs gain per-user metadata
Each catalog YAML grows a new section describing how to per-user-ize the MCP:

```yaml
name: obsidian
image: ...
# NEW IN PART 2:
isolation:
  category: A  # knowledge-state
  per_user_resource: vault_dir  # what gets created on opt-in
  resource_template: "C:/Users/MVRAdmin/Documents/Obsidian/${user_safe_id}Default"
  cleanup_on_optout: archive_then_delete
  default_opted_in_users: ["joseph-lewis"]  # only joseph is pre-opted-in
```

This makes opt-in semantics declarative — the reconciler reads the catalog and provisions resources accordingly, no per-MCP custom code.

### 3.7 GATE-3 — Part 1 must be done
Part 2 absolutely depends on:
- Part 1 image `:patches-v9` deployed and verified (`RALPH-AP-COMPLETE` marker in `RALPH_PROGRESS.md`).
- Per-user file isolation T-A1/T-A2 GREEN (already done before Part 1 even started).
- T-D2 empirical two-account isolation test GREEN (still deferred per Part 1 §13 LOOP4070 — user supplies brother's GitHub handle).

If T-D2 is still ungreen when Part 2 starts, Ralph HALTS and raises a user-blocking question.

---

## 4. Per-MCP isolation strategy (one subsection per MCP)

This section defines, for each MCP currently in the Part 1 catalog (plus Marionette), exactly how isolation works. Each subsection answers:
- **Container model:** one shared container, or one per user?
- **Per-user resource:** what gets created on opt-in?
- **Routing:** how does the agent's MCP call hit the right user's data?
- **Migration of admin (joseph-lewis):** what happens to Part 1's existing state?
- **Cleanup on opt-out:** archive/delete behavior.

### 4.1 Obsidian (category A — knowledge-state)

- **Container model:** ONE shared container `oh-mcp-obsidian`. The upstream `obsidian-rest-api` Docker image actually supports a `OBSIDIAN_VAULT_DIR` per-request override via the `X-Vault-Path` header (verified by reading the image's `app.py` source — see "Verification notes" §15). Part 2 leverages this.
- **Per-user resource:** `C:/Users/MVRAdmin/Documents/Obsidian/${user_safe_id}Default/` — a fully separate Obsidian vault directory on the Windows host. Cloned from the empty-vault template that Part 1 ships in `~/.pockethands/obsidian-empty-template/` (gitignored; Ralph creates this template in T-AP2-O1).
- **Routing:** OpenHands' MCP client gains a `request_headers_template` field (see §7 schema change). For Obsidian it's set to `{"X-Vault-Path": "/vaults/${user_safe_id}Default"}`. The container internally mounts `C:/Users/MVRAdmin/Documents/Obsidian` → `/vaults`, so the header resolves to a real directory.
- **Migration of joseph-lewis:** The existing `JoeDefault/` vault directory (already mounted into the Part 1 container) is RENAMED on disk to `joseph-lewisDefault/` during T-AP2-O2. A symlink `JoeDefault → joseph-lewisDefault` is added so the Mac side keeps working unchanged. Settings JSON for `joseph-lewis` gets `mcp_opt_ins: ["obsidian"]` and `mcp_resources.obsidian.vault_path: "joseph-lewisDefault"` set, mirroring the file location.
- **Cleanup on opt-out:** Vault dir is renamed `<dir>.archived-YYYY-MM-DD/`. A cron job (or systemd timer on WSL — the existing `sync-project-docs.sh` schedule has the pattern) hard-deletes archives older than 7 days.
- **Failure modes & guards:**
 - User_safe_id sanitization: regex `[^a-zA-Z0-9-]` replaced with `-`, max 32 chars, must not equal `.` or `..` (path traversal guard — mirrors the T-AP-E5 Sentinel lesson). Tested with adversarial user IDs in T-AP2-O5 unit test.
 - If `X-Vault-Path` header is missing (older client), container returns 401 — explicit refusal, no implicit default to `JoeDefault`.

### 4.2 MemPalace (category A — knowledge-state)

- **Container model:** ONE shared container `oh-mcp-mempalace`. The MemPalace stdio MCP server is per-process, doesn't multi-tenant natively. Part 2 wraps it in an HTTP shim already shipped with Part 1's stdio→HTTP bridge — but extends the bridge to accept `X-User-Id` and spawn a per-user MemPalace sub-process on first use (lazy), keeping the sub-process warm for 5 minutes idle before tearing it down.
- **Per-user resource:** `/data/mempalace/<user_safe_id>/palace.db` (SQLite file inside the container's mounted volume). The wing-name mapping (project → wing) lives in the same file.
- **Routing:** Bridge reads `X-User-Id` from each MCP call, routes to the right sub-process. If sub-process not running, spawns one with `MEMPALACE_DB=/data/mempalace/<user_safe_id>/palace.db`. Cold-start is ~400ms (measured locally on Mac).
- **Migration of joseph-lewis:** Existing 1.5 GB palace file (whose location is currently a single container-internal default path per Part 1 §15 decision 5) is `mv`'d to `/data/mempalace/joseph-lewis/palace.db` in T-AP2-M2. Cron sync into Obsidian vault (the existing 6-hour `sync-project-docs.sh` for joseph-lewis) updates its source path.
- **Cleanup on opt-out:** Palace dir renamed `<user_safe_id>.archived-YYYY-MM-DD`, hard delete after 7 days.
- **Disk pressure consideration:** Brother's palace will grow as he uses the app. Server has 200 GB SSD; current usage is ~3 GB. Even with 5 power users at 1.5 GB each, well within limits. If this ever changes, an admin-only `mempalace.max_size_gb_per_user` config knob is added (default 10 GB).
- **Failure modes & guards:**
 - Sub-process leak: bridge tracks PIDs in `/data/mempalace/.sessions.json`; reaper sweeps every 60s, kills idle >5 min.
 - Concurrent calls from same user serialized via per-user `asyncio.Lock` in the bridge. Different users run truly parallel.

### 4.3 Sentinel (category A — knowledge-state)

- **Container model:** ONE shared container `oh-mcp-sentinel`. Sentinel already has first-class multi-project support (`projectId` on every tool call). Part 2 simply enforces "one project namespace per user."
- **Per-user resource:** Sentinel projects are tagged with the calling user. Project names get a prefix: `${user_safe_id}/<original-name>`. So joseph-lewis's existing review of `OpenHandApp` becomes `joseph-lewis/OpenHandApp`. Brother's reviews of his (hypothetically-named) `MyHomeServer` project become `brother/MyHomeServer`.
- **Routing:** OpenHands MCP client injects `X-User-Id` into every Sentinel call. A thin proxy in the container rewrites `projectIdOrName` / `name` arguments to add the prefix BEFORE the call hits Sentinel core. Returns demangle the prefix in the response.
- **Migration of joseph-lewis:** All existing Sentinel projects rename — `OpenHandApp` → `joseph-lewis/OpenHandApp`, etc. Sentinel SQLite migration script in T-AP2-S2 (rename projects table rows, update foreign-key cascade). Tested with rollback.
- **Cleanup on opt-out:** Projects soft-deleted (Sentinel native flag), hard-deleted after 7 days by Part 2's catalog reconciler reaper.
- **Failure modes & guards:**
 - Cross-user project name collision impossible (prefix is part of name).
 - Sentinel core's `ensure_project` is idempotent — re-creating after migration is safe.
 - Mac-side Sentinel (your local cursor instance) stays unprefixed — only the server-side container rewrites. Confirmed via the rule "I dont need sentinel unified with my mac.. its fine to keep it separate."

### 4.4 DBMCP (category B — per-project credentials)

- **Container model:** ONE container PER USER PER PROJECT. DBMCP is the only catalog entry where the secret is the connection string itself; container env vars hold the SA password. You cannot share this across users — brother having access to alerc8's SA password would be a security incident.
- **Per-user resource:** Each opt-in spawns a fresh container `oh-mcp-dbmcp-${user_safe_id}-${project_safe_id}` with project-specific env. Image is the same; only env+name+port differ.
- **Routing:** When user opts in for DBMCP on a specific project, the catalog reconciler:
 1. Asks the user (via Flutter UI) for the connection details (SA password, server name, default database).
 2. Stores creds in `FileSecretsStore` at path `secrets/${user_safe_id}/dbmcp/${project_safe_id}.env`.
 3. Launches container with `--env-file` pointing to that file.
 4. Allocates a port from the 5000-5999 range; registers `localhost:${port}` as the MCP URL in the user's `agent_settings.mcp_config.servers`.
- **Migration of joseph-lewis:** Joseph's existing single `oh-mcp-dbmcp` container (running for whichever project was set up first — likely `alerc8` per the `MVRAssistDB` artifact in `mcp.json`) is renamed `oh-mcp-dbmcp-joseph-lewis-alerc8`. Joseph's `agent_settings.mcp_config.servers` entry updated.
- **Cleanup on opt-out (single project):** Container stopped and removed. Secrets file deleted (NO 7-day archive — credentials shouldn't linger). Port released.
- **Cleanup on opt-out (whole MCP):** Iterates all this-user DBMCP containers, removes each.
- **Failure modes & guards:**
 - Concurrent project DBs limited to 10 per user (configurable, prevents resource exhaustion).
 - Container health-checked on launch; if it can't connect to the DB within 30s, opt-in fails with a clear UI error and creds are NOT stored.
 - Secrets file mode `0600`, owned by the OpenHands service user.
 - Port allocation is centralized through a port-registry file (lock-based) to prevent races.

### 4.5 Playwright (category C — stateful session-scoped tool)

- **Container model:** ONE container PER OPT-IN USER. Containers are HIBERNATED (state preserved on disk) after 15 min idle, woken on next call (cold-start ~3s).
- **Per-user resource:** `oh-mcp-playwright-${user_safe_id}` container. Volume mount `/data/playwright/${user_safe_id}/` holds the browser profile (cookies, local storage, downloads) so re-running E2E tests reuses session state.
- **Routing:** Each user's `agent_settings.mcp_config.servers.playwright.url` points to a unique port (allocated dynamically, recorded in settings). No prefix/header trickery — physically separate containers.
- **Migration of joseph-lewis:** Existing `oh-mcp-playwright` renamed `oh-mcp-playwright-joseph-lewis`. Settings updated.
- **Cleanup on opt-out:** Container removed (no archive — browser state is ephemeral). Browser profile dir deleted.
- **Failure modes & guards:**
 - Idle hibernation reaper runs every 5 min; sends container SIGTERM after 15 min idle.
 - Wake-on-call adds latency budget: agent's first Playwright call after idle gets a 5s timeout extension automatically.
 - Memory pressure: each container takes ~250 MB. 10 concurrent users = 2.5 GB. Server has 32 GB. Fine.

### 4.6 Marionette (category C — stateful session-scoped, NEW IN PART 2)

This is the big new one — Marionette isn't in Part 1's catalog. Part 2 adds it. See §9 for the Android-emulator-on-Windows infrastructure that makes this work. Container/isolation strategy here:

- **Container model:** ONE container PER OPT-IN USER. The container holds the Marionette MCP server + a connection to ONE Android emulator instance running on the Windows host.
- **Per-user resource:**
 - `oh-mcp-marionette-${user_safe_id}` container.
 - Dedicated Android emulator AVD on the host: `AVD_${user_safe_id}_Pixel6API34` (one AVD per user, prevents AVD lock conflicts).
 - Emulator started on a unique adb port (5554, 5556, 5558, …, port = 5554 + 2*user_index).
 - Volume `/data/marionette/${user_safe_id}/` holds emulator snapshots so warm-starts are <5s.
- **Routing:** Per-user port allocation, same model as Playwright.
- **Migration of joseph-lewis:** N/A — Marionette is new in Part 2. Joseph opts in like any other user (with the convenience that his existing default-opted-in list in the catalog YAML includes marionette if §3.5 admin-prefilling is enabled — but the user requested opt-in even for admin, so default stays OFF and joseph toggles it explicitly).
- **Cleanup on opt-out:** Container removed; emulator AVD deleted from Windows host; snapshots removed.
- **Failure modes & guards:**
 - Max 3 concurrent Marionette users (emulators are RAM-heavy: ~2 GB each). Hard ceiling enforced by reconciler. Beyond that, opt-in shows "server at Marionette capacity — please try later."
 - Cold-start of new emulator AVD on first opt-in: 90s. UI shows a progress indicator.
 - If user's emulator gets wedged (rare), Settings → Global MCPs → Marionette → "Reset emulator" button performs a `factory-reset + reboot` cycle.

### 4.7 Stateless catalog entries (category D)

For any other MCPs added to the Part 1 catalog later (shadcn, magic, etc. — currently not in catalog, but the model is open) that don't store user-specific state, the existing Part 1 model stands: one shared container, all users share the URL, no per-user provisioning. The catalog YAML's `isolation.category: D` is the marker that tells the reconciler to skip per-user logic for these entries.

---

## 5. Catalog YAML schema additions (the source of truth)

Every catalog file (`agent_provisioning/catalog/*.yaml` in Part 1) gains an `isolation:` block. New full schema:

```yaml
name: <mcp_name>                    # unchanged from Part 1
image: <docker_image:tag>           # unchanged
port: <container_port>              # unchanged (becomes "default_port" for category C/B where each user gets a unique port)
healthcheck: { ... }                # unchanged

# === NEW IN PART 2 ===
isolation:
  category: A | B | C | D            # required (see §2)
  per_user_resource:                 # required for A/B/C; null/absent for D
    type: vault_dir | sqlite_file | sentinel_project_prefix | container_per_user | container_per_user_per_project | emulator_avd
    template: <path_or_name_template>  # ${user_safe_id} and ${project_safe_id} interpolation
    seed_from: <optional_path>       # for vault_dir: path to template-vault to clone from
  request_headers_template:          # for category A multi-tenant containers
    X-User-Id: "${user_safe_id}"
    X-Vault-Path: "/vaults/${user_safe_id}Default"  # optional, MCP-specific
  port_allocation:                   # for category B/C only
    range: [5000, 5999]              # pool to allocate from
    persistence: file:./ports.json   # how port assignments survive reconciler restarts
  cleanup_on_optout:
    strategy: archive_then_delete | hard_delete_immediate | sentinel_soft_delete
    archive_days: 7                  # for archive_then_delete; ignored otherwise
  resource_limits:                   # optional; reconciler enforces
    max_per_user_mb: 10000           # disk
    max_concurrent_users: 3          # for emulator-bound (Marionette)
  default_opted_in_users: []         # usually empty; admin's pre-existing state handled via migration tasks, NOT this field
```

Tasks T-AP2-Y1 / Y2 add these fields to each existing catalog file (one task per MCP). Tasks T-AP2-RY1 / RY2 update the reconciler to read and act on them.

---

## 6. Opt-in flow — user journey + Flutter UI

This is the user-facing surface of Part 2. Designed for the "brother first sign-in" walkthrough.

### 6.1 First sign-in (brand-new user)

1. Brother logs into PocketHands with his GitHub account.
2. App-server creates `settings/<brother-github-id>.json` via existing FileSettingsStore (Part 1 path). Initial `mcp_config.servers` is `{}`. Initial `mcp_opt_ins` is `[]`.
3. Flutter renders the Conversation screen as usual; chat works without any MCP.
4. A non-blocking dismissable banner appears at top of conversation list: *"Want to use Obsidian, Sentinel, or test apps in a browser? Tap Settings → Global MCPs to opt in."*
5. He continues. Banner disappears after first dismissal OR after 3 days OR after first MCP opt-in.

No data is created on his behalf. No vault. No palace. No container. Server resource cost: a 600-byte JSON settings file. This is the "default to OFF" principle (§3.1) in concrete terms.

### 6.2 Settings → Global MCPs screen (Flutter)

New screen at `lib/features/settings/global_mcps_screen.dart` (T-AP2-FL1). Layout:

```
┌─────────────────────────────────────────────┐
│  Global MCPs                                │
│  ───────────                                │
│                                             │
│  These are tools your AI agent can use.    │
│  Each one is opt-in. Your data is private. │
│                                             │
│  ┌─────────────────────────────────────┐   │
│  │ 🔒  Sentinel                  [OFF] │   │
│  │    AI code review on every change   │   │
│  │    Stores: your review history      │   │
│  │    Server resource: ~10 MB / project │   │
│  └─────────────────────────────────────┘   │
│  ┌─────────────────────────────────────┐   │
│  │ 📓  Obsidian                  [OFF] │   │
│  │    Searchable notes vault           │   │
│  │    Stores: your notes (private)     │   │
│  │    Server resource: ~50 MB starter  │   │
│  └─────────────────────────────────────┘   │
│  ┌─────────────────────────────────────┐   │
│  │ 🧠  MemPalace                 [OFF] │   │
│  │    Semantic memory across sessions  │   │
│  │    Stores: your mined chats + code  │   │
│  │    Server resource: grows over time │   │
│  └─────────────────────────────────────┘   │
│  ┌─────────────────────────────────────┐   │
│  │ 🗃   DBMCP                    [OFF] │   │
│  │    Connect to a SQL Server DB       │   │
│  │    Tap to add per-project creds     │   │
│  │    Server resource: one container   │   │
│  │    per project you connect          │   │
│  └─────────────────────────────────────┘   │
│  ┌─────────────────────────────────────┐   │
│  │ 🎭  Playwright                [OFF] │   │
│  │    Browser automation / E2E tests   │   │
│  │    Stateless; spins up your own     │   │
│  │    browser instance                 │   │
│  │    Server resource: ~250 MB         │   │
│  └─────────────────────────────────────┘   │
│  ┌─────────────────────────────────────┐   │
│  │ 📱  Marionette                [OFF] │   │
│  │    Flutter native app testing       │   │
│  │    Uses an Android emulator on the  │   │
│  │    server (max 3 users concurrent)  │   │
│  │    Server resource: ~2 GB emulator  │   │
│  └─────────────────────────────────────┘   │
│                                             │
└─────────────────────────────────────────────┘
```

Each row's toggle hits `POST /api/users/me/mcp_opt_ins/{name}` (T-AP2-API1).

### 6.3 Opt-in action — what happens server-side

Toggling Sentinel from OFF → ON triggers this server flow (T-AP2-API1 + T-AP2-RC1):

1. App-server validates the user has < N concurrent opt-ins (rate limit; N=10).
2. App-server appends `"sentinel"` to `settings.mcp_opt_ins`, saves to FileSettingsStore.
3. App-server appends to `settings.mcp_config.servers`:
 ```json
 "sentinel": {
   "url": "http://oh-mcp-sentinel:7777",
   "headers": {"X-User-Id": "${user_safe_id}"}
 }
 ```
4. App-server enqueues a `provision_per_user_resource` job for the catalog reconciler.
5. Reconciler reads `catalog/sentinel.yaml`, sees `isolation.per_user_resource.type: sentinel_project_prefix`, calls Sentinel's `ensure_project` for each pre-existing project (none, for brother).
6. UI receives a success event via the existing OpenHands websocket; toggle confirmed ON.
7. Total elapsed: <1s for category A; ~5s for category C (Playwright spin-up); ~90s for Marionette cold-start (UI shows progress).

If any step fails, the toggle reverts to OFF and a snackbar shows the reason. No partial state.

### 6.4 DBMCP — multi-step opt-in (per-project)

DBMCP is the only category-B MCP and its UI is different. Toggling Master DBMCP ON does NOT immediately spin a container — it enables a sub-screen "Connected Databases":

```
┌─────────────────────────────────────────────┐
│  DBMCP — Your databases                     │
│  ────────────                               │
│                                             │
│  No databases connected yet.                │
│                                             │
│  [ + Add database ]                         │
└─────────────────────────────────────────────┘
```

Tapping "Add database" opens a form:
- Friendly name (becomes part of project_safe_id)
- Server name / host
- Database name
- Auth type (SQL auth password / Windows auth via NTLM)
- Credentials (password — masked input)
- "Test connection" button (server connects from container BEFORE saving creds)
- "Save & connect" button

On Save, T-AP2-DB1 spins the per-user-per-project container. List view re-renders. Brother can connect to MULTIPLE DBs each running in its own container. Each appears as a separate MCP server entry in `agent_settings.mcp_config.servers` named `dbmcp_<project_safe_id>`.

### 6.5 Opt-out action — grace period + confirm dialog

Tapping ON → OFF:
1. Confirmation dialog: *"This will archive your <vault/palace/projects>. You can re-enable within 7 days to restore. After 7 days, data is permanently deleted."* — wording per-MCP.
2. On confirm, server removes the MCP from `agent_settings.mcp_config.servers` and from `mcp_opt_ins`, then enqueues an `archive_per_user_resource` job.
3. Reconciler reads catalog YAML's `cleanup_on_optout.strategy` and acts accordingly (rename dir to `.archived-DATE/`, soft-delete Sentinel project, stop container).
4. UI shows toggle OFF + a separate "Restore" button visible for 7 days.
5. Reaper cron deletes archives after 7 days.

DBMCP cleanup is immediate (no archive) because credentials shouldn't linger — but the user is warned in the confirm dialog.

### 6.6 Read-only admin view (joseph-lewis only)

Admin gets an extra section at bottom of the Global MCPs screen:

```
┌─────────────────────────────────────────────┐
│  Admin — Server resources                   │
│  ──────                                     │
│  Sentinel    1 user opted in   (you)        │
│  Obsidian    1 user opted in   (you)        │
│  MemPalace   1 user opted in   (you)        │
│  DBMCP       1 user, 2 projects (you)       │
│  Playwright  1 user opted in   (you)        │
│  Marionette  0 users opted in              │
│                                             │
│  Disk used by per-user MCP data: 1.62 GB    │
│  [ Open reconciler log ]                    │
└─────────────────────────────────────────────┘
```

Lets you see brother's opt-ins (counts only, NOT his data). Disk meter helps you spot runaway growth. Reconciler log link opens the same log catalog reconciler writes to in Part 1 (T-AP-G3).

---

## 7. Schema changes — `agent_settings` and supporting tables

Part 1 settings JSON for a user looks like this (real format from FileSettingsStore):

```json
{
  "user_id": "joseph-lewis",
  "github_id": "...",
  "agent_settings": {
    "model": "claude-opus-4-7",
    "llm_api_key": "...",
    "mcp_config": {
      "servers": {
        "sentinel": {"url": "http://oh-mcp-sentinel:7777"},
        "obsidian": {"url": "http://oh-mcp-obsidian:3030"}
      }
    }
  }
}
```

Part 2 adds three new top-level fields under `agent_settings`:

```json
{
  "user_id": "joseph-lewis",
  "agent_settings": {
    "model": "...",
    "mcp_config": {
      "servers": {
        "sentinel": {
          "url": "http://oh-mcp-sentinel:7777",
          "headers": {"X-User-Id": "joseph-lewis"}  // NEW
        }
      }
    },

    // NEW IN PART 2:
    "mcp_opt_ins": ["sentinel", "obsidian", "mempalace", "dbmcp", "playwright"],
    "mcp_resources": {
      "obsidian": {"vault_path": "joseph-lewisDefault", "size_bytes": 0},
      "mempalace": {"palace_path": "/data/mempalace/joseph-lewis/palace.db", "size_bytes": 1610612736},
      "sentinel": {"project_prefix": "joseph-lewis"},
      "dbmcp": {
        "projects": [
          {"name": "alerc8", "container": "oh-mcp-dbmcp-joseph-lewis-alerc8", "port": 5001},
          {"name": "mvrassist", "container": "oh-mcp-dbmcp-joseph-lewis-mvrassist", "port": 5002}
        ]
      },
      "playwright": {"container": "oh-mcp-playwright-joseph-lewis", "port": 6001}
    },
    "mcp_opt_in_history": [
      {"name": "obsidian", "opted_in_at": "2026-05-25T03:00:00Z", "opted_out_at": null}
    ]
  }
}
```

### 7.1 Why `mcp_resources` is a separate dict from `mcp_config.servers`

`mcp_config.servers` is consumed by the AGENT (OpenHands runtime) to know which URLs to call.

`mcp_resources` is consumed by the SERVER's reconciler to know what physical resources exist on disk / what containers are running on its behalf. Reconciler diffs `mcp_resources` against actual reality at startup and converges (this is the "settings.json is the source of truth" pattern Part 1 already uses for `agent_settings.mcp_config`).

Separation matters because:
- An agent shouldn't know container names or ports for security reasons (escapes containers = lateral movement).
- The reconciler shouldn't have to parse the agent's URL strings to reverse-engineer per-user resources.

### 7.2 `mcp_opt_in_history` — audit + restore window

Each toggle ON appends an entry; each toggle OFF sets `opted_out_at`. Used by:
- The "Restore within 7 days" feature (§6.5).
- Admin audit ("when did brother opt into Obsidian?").
- Eventual analytics (out of scope for v1).

### 7.3 Migration of joseph-lewis's existing settings

T-AP2-MIG1 runs once on first server boot of `:patches-vN+` (where N > Part 1's final). It:
1. Reads every settings file in `/data/openhands/settings/`.
2. For each, reads its `mcp_config.servers` and reverse-maps to opt-ins:
 - If `sentinel` URL present → `mcp_opt_ins.append("sentinel")`, `mcp_resources.sentinel = {project_prefix: <user_id>}`.
 - If `obsidian` URL present → append, populate resources (vault_path inferred from existing dir on disk).
 - If `mempalace` URL present → append, populate.
 - If `dbmcp` URL present → append, populate (single legacy project entry).
 - If `playwright` URL present → append, populate.
3. Mutates the file in-place atomically (write-temp + rename).
4. Writes `MIGRATION_PART2_DONE` marker file in settings dir; idempotent re-runs are skipped.
5. Logs a per-user migration report.

For joseph-lewis, the migration assumes "if you had it configured in Part 1, you've opted in." So joseph ends up with all 5 Part 1 catalog entries opted-in by default, mirroring his current Mac config. Brother (no settings file yet) has nothing to migrate.

### 7.4 No global DB / no new tables

Everything lives in per-user JSON files (FileSettingsStore). NO server-wide SQLite/Postgres added by Part 2. This is consistent with Part 1's "file-as-source-of-truth" philosophy and avoids new backup/restore considerations.

The catalog reconciler's port-registry IS a server-wide file (`/data/openhands/mcp-ports.json`), updated under flock(). It tracks which ports are taken to prevent collisions. Lost-port-file recovery: scan running containers' published ports on reconciler boot, rebuild registry.

---

## 8. Per-user resource provisioning — the reconciler's new responsibilities

Part 1's reconciler reads `catalog/*.yaml` and converges container state. Part 2 EXTENDS it to also:

1. Watch all users' `mcp_opt_ins` arrays (poll-on-change: settings file mtime watch).
2. For each `(user, opted_in_mcp)` pair, ensure the per-user resource exists and is healthy.
3. For each running container/resource that is NO LONGER in any user's opt-ins, schedule cleanup.
4. Allocate ports for category B/C, persist in port-registry.
5. Enforce resource limits (max concurrent emulators, disk quotas).
6. Surface state via a read-only HTTP endpoint `/admin/mcp_state.json` for the Flutter admin view (§6.6).

### 8.1 Reconciler convergence loop (extended)

Pseudocode (T-AP2-RC1 — extends Part 1's reconciler):

```python
def reconcile():
    catalog = load_catalog()  # Part 1
    users = load_all_user_settings()  # Part 1 + new mcp_opt_ins reading

    desired_state = []
    for user in users:
        for mcp_name in user.agent_settings.mcp_opt_ins:
            cat = catalog[mcp_name]
            if cat.isolation.category == "D":
                desired_state.append(SharedContainer(mcp_name))  # one for all
            elif cat.isolation.category == "A":
                desired_state.append(SharedContainer(mcp_name))  # one for all + per-user resource
                desired_state.append(PerUserResource(mcp_name, user, cat))
            elif cat.isolation.category == "B":
                for proj in user.agent_settings.mcp_resources[mcp_name].projects:
                    desired_state.append(PerUserPerProjectContainer(mcp_name, user, proj))
            elif cat.isolation.category == "C":
                desired_state.append(PerUserContainer(mcp_name, user, cat))

    actual_state = inspect_docker() + inspect_disk()
    diff = compute_diff(desired_state, actual_state)

    for to_create in diff.added:
        create(to_create)  # docker run / mkdir / sqlite-init / etc.

    for to_delete in diff.removed:
        if to_delete.has_archive_strategy():
            archive(to_delete)
        else:
            delete(to_delete)

    update_port_registry()
    write_admin_state_json()
```

### 8.2 Idempotent operations

Every create/archive/delete operation MUST be idempotent. Re-running reconcile() with no opt-in changes is a no-op. This is critical because the reconciler runs on boot AND on settings-file-change AND on a 60s timer. Tested in T-AP2-RC4 with property-based testing (run reconciler 100 times in random order, assert state is identical at each fixed-point).

### 8.3 Failure handling

If a `create()` fails (e.g. Docker daemon down, disk full, image missing):
- Log the error with full context (user, mcp, attempt).
- Set the user's `mcp_opt_ins[mcp_name].status` to `provisioning_failed` (the array elements gain status fields — see schema update T-AP2-RC2).
- UI surfaces the failure on next refresh: toggle shows orange warning + "Retry" button.
- After 3 failed retries, reconciler stops trying for that pair; user must explicitly tap Retry.

If a `delete()` fails (e.g. container won't stop):
- Force-kill after 30s timeout.
- Log + alert (server logs only; not user-facing — admin issue).

### 8.4 Concurrency

Reconciler runs single-threaded. All operations are serialized. This is fine — even 100 users × 5 MCPs each = 500 desired-state entries, diff completes in <100ms; create operations are the bottleneck (Docker pulls / image starts) but those are async-scheduled to a worker pool of 4.

Per-user lock files (`/data/openhands/.locks/<user_safe_id>.lock`) prevent settings races between simultaneous opt-in/opt-out actions from the same user (e.g. user double-taps the toggle). The lock is taken in the HTTP handler BEFORE settings file is read, released after reconciler enqueue.

---

## 9. Marionette + Android emulator on the Windows server

This is the biggest new infrastructure piece in Part 2. You asked specifically:

> *"It will need android emulators on the windows server for marionette. Can I test my flutter apps with this marionette on the server through my phone on PocketHands? And see screenshots etc coming from the server in the chat etc?"*

Short answer: **Yes**. Long answer: §9 below.

### 9.1 What needs to exist on the Windows host

The OpenHands runtime currently runs in WSL2 (Ubuntu) on your Windows server, per Part 1 §10. The Android emulator CANNOT run inside WSL2 — Hyper-V conflicts with the emulator's HAXM/Hyper-V backend, and graphics passthrough is brittle. So:

**Architecture:**
```
┌─────────────────────────────────────────────────────────────┐
│  Windows Server (host)                                       │
│  ──────────────────────                                      │
│                                                              │
│  ┌─────────────────────────┐                                 │
│  │ WSL2 / Ubuntu           │                                 │
│  │  ├─ Docker Desktop      │                                 │
│  │  │  ├─ oh-app-server    │                                 │
│  │  │  ├─ oh-mcp-sentinel  │                                 │
│  │  │  ├─ oh-mcp-obsidian  │                                 │
│  │  │  ├─ oh-mcp-marionette-joseph-lewis ──┐                 │
│  │  │  └─ oh-mcp-marionette-brother ───────┼─┐               │
│  │  └─ (reconciler etc.)                   │ │               │
│  └─────────────────────────────────────────┼─┼───────────────│
│                                            │ │               │
│  Windows side (NOT in WSL):                │ │               │
│  ┌─────────────────────────────────────────▼─▼──────────┐    │
│  │ Android SDK + emulator.exe                            │    │
│  │  ├─ AVD: AVD_joseph-lewis_Pixel6API34 (port 5554)     │    │
│  │  └─ AVD: AVD_brother_Pixel6API34       (port 5556)    │    │
│  │                                                       │    │
│  │ adb server (one, multi-device, port 5037)             │    │
│  │  exposed to WSL via mirrored networking mode          │    │
│  └───────────────────────────────────────────────────────┘    │
└──────────────────────────────────────────────────────────────┘
```

So Marionette containers in WSL2 talk to adb over `host.docker.internal:5037` (or `localhost:5037` with mirrored networking in WSL2, which is what the Part 1 setup already uses for `ms-localhost-as-mvr-assist` pattern).

### 9.2 Provisioning the Android SDK on the Windows host

T-AP2-W1 (Windows-host setup, one-shot, manual-then-automated):

1. Install Android SDK command-line tools at `C:/Android/Sdk` (idempotent: skipped if `cmdline-tools/latest/bin/sdkmanager.bat` exists).
2. Accept licenses non-interactively: `sdkmanager.bat --licenses < yes-prompts.txt`.
3. Install required packages:
 - `platform-tools` (adb + fastboot).
 - `emulator` (the emulator binary itself).
 - `system-images;android-34;google_apis;x86_64` (Pixel-6-class image, 4 GB).
4. Verify HAXM/Hyper-V conflict: emulator uses Windows Hypervisor Platform (WHPX) on modern Windows 11 — works alongside WSL2 if "Windows Hypervisor Platform" feature is enabled. T-AP2-W1 checks this and prints a clear error if not.
5. Create a base "template" AVD once: `AVD_TEMPLATE_Pixel6API34` (NOT used directly; per-user AVDs are clones of this).
6. Boot the template once to populate its cache (saves ~60s on later per-user clones).

T-AP2-W1 is delivered as a PowerShell script `setup_emulator_host.ps1` that the user runs once. Subsequent boots are automatic.

### 9.3 Provisioning a per-user AVD (T-AP2-MAR1)

When user opts into Marionette, the reconciler calls a new admin-only HTTP endpoint exposed by a tiny "windows-bridge" agent running natively on Windows (NOT in WSL):

`POST http://localhost:8765/avd/clone {user_safe_id, template_name}`

windows-bridge agent:
1. Runs `avdmanager.bat create avd -n AVD_${user_safe_id}_Pixel6API34 --device pixel_6 -k "system-images;android-34;google_apis;x86_64"` (clones template config).
2. Copies template's pre-booted snapshot from `~/.android/avd/AVD_TEMPLATE_Pixel6API34.avd/snapshots/default_boot` to the new AVD's snapshot dir (cuts first-boot from 90s → ~5s).
3. Returns `{avd_name, adb_port}`.

The windows-bridge agent is a tiny FastAPI app (~150 LOC) that you run as a Windows service (via NSSM — already used elsewhere in your stack per `RealtorRoll.exe` deployments). It exposes a localhost-only HTTP API for WSL → Windows operations. Why a bridge:
- WSL can't execute Windows .exe binaries reliably (PATH issues, working directory weirdness, emulator hangs).
- We need persistent process management (start/stop emulator, monitor status) — easier from native Windows.

Auth: bearer token shared in a Windows env var that WSL reads via `/mnt/c/Users/MVRAdmin/.windows-bridge.token` (root:600).

### 9.4 Starting + connecting to the emulator (T-AP2-MAR2)

When user's Marionette container is launched:

1. Reconciler calls `POST /emulator/start {avd_name, adb_port}` on windows-bridge.
2. windows-bridge runs `emulator.exe -avd ${avd_name} -port ${adb_port} -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect` (headless mode; container draws screen via Marionette VM service).
3. Polls `adb -P 5037 -s emulator-${adb_port} shell getprop sys.boot_completed` until "1" (≤30s with the warm snapshot).
4. Returns success.
5. Reconciler then `docker run`s the Marionette container with env `ADB_HOST=host.docker.internal`, `ADB_PORT=5037`, `DEVICE=emulator-${adb_port}`.
6. Marionette container's startup checks adb connectivity to the assigned device, registers MCP server on its allocated port.

Total cold-start time: ~15s (vs 90s if we didn't pre-boot the template).

### 9.5 Hibernation (T-AP2-MAR3)

Emulators are heavy. Idle emulators waste RAM.

Hibernation policy:
- If no Marionette MCP call hits a user's container for 10 minutes → reconciler asks windows-bridge to `POST /emulator/snapshot {avd_name}` (saves current state), then `/emulator/stop {avd_name}`, then `docker stop` the Marionette container.
- Next call to that user's Marionette URL hits a 502 from the reconciler's reverse proxy → proxy detects "user opted in but container down" → triggers wake (start emulator + container) → relays the request once warm.
- First-call-after-hibernate latency: ~8s (snapshot restore). UI handles this by showing "spinning up your test environment…" overlay for any tool call taking >2s.

### 9.6 Screenshots back to the phone

Marionette's `takeScreenshot` MCP tool returns base64 PNG bytes in the tool response. OpenHands' existing chat rendering supports inline image rendering from tool results (already used by Playwright per Part 1). Flutter side: the conversation widget detects `image/png;base64,` data URIs in tool-call results and renders them inline.

So when you (from your phone) ask the agent *"open my Flutter app and screenshot the login screen"*, the flow is:

```
Phone → Agent (Pockethands chat)
  → Marionette MCP call → oh-mcp-marionette-joseph-lewis
  → adb → emulator on Windows
  → screen capture
  → PNG bytes
  → back through Marionette → MCP response → agent → chat
  → Flutter renders inline image
  → You see the screenshot on your phone
```

End-to-end latency: ~2-4s for a screenshot tool call. Multi-step interactions (tap, wait for animation, screenshot) take 5-10s.

No new networking infrastructure needed — uses existing Pockethands MCP/chat path. The only thing Part 2 adds is the emulator behind the curtain.

### 9.7 What about iOS testing?

iOS Simulator only runs on macOS. You're on Windows. So iOS testing through Pockethands is **explicitly out of scope** for Part 2. Mentioned here so the limitation is documented — if you ever want it, you'd need a Mac Mini somewhere in the loop.

Workaround documented in the user-facing doc: for iOS testing, you continue to use the Mac directly with the Mac's local Marionette MCP (per the existing `e2e-testing` cursor rule).

### 9.8 Marionette MCP server inside the container — what image?

The marionette MCP server is currently distributed as an npm package `@marionette/mcp` (your existing Mac config uses it via `npx`). Part 2's container builds on `node:20-slim`, npm-installs `@marionette/mcp@latest`, and runs it pointed at the per-user emulator. Dockerfile is ~15 lines.

Image rebuild cadence: monthly (catches Marionette MCP updates). Versions pinned via lockfile so rebuilds are reproducible. The catalog reconciler treats this as `category: C` with no special build logic — same flow as any other image.

---

## 10. Cross-tool concurrency model (recap)

For category C tools (Playwright, Marionette), what happens when:

- **Same user, two parallel agent calls?** Within ONE OpenHands session: serialized at the agent runtime layer (LLM emits one tool call at a time). Across TWO sessions from same user: very rare (you're on phone, not Mac); if it happens, the second call queues at the container's MCP framework level (Marionette/Playwright are stdio-based; concurrent client connections allowed but commands serialized per device).

- **Different users, same time?** Different containers, different emulators, fully parallel. No interference. This is the whole point of category C's "one per user" model.

- **Concurrency ceiling?** Marionette emulators: 3 (RAM-bound). Playwright browsers: ~10 (RAM-bound, ~250MB each). Enforced by reconciler refusing opt-in past the ceiling. Sentinel: unbounded (lightweight). Obsidian/MemPalace: ~50 (file-system limits).

If a user is opted-in but at-ceiling for emulators, their Marionette stays in `provisioning_queued` status. The reconciler reactively starts their emulator when another user's hibernates. UI shows "Waiting for emulator slot — N users ahead."

---

## 11. Task list — T-AP2-* (consumable by Ralph)

Each task is small enough to fit in one Ralph iteration. Each has an explicit exit criteria a future iter can verify before checking the box. Tasks marked [VERIFY] involve real-world deployment.

### Phase 0 — Pre-flight (GATE-3)

**T-AP2-PRE1** — Verify `RALPH-AP-COMPLETE` marker exists in `RALPH_PROGRESS.md`. If missing, HALT and ask the user.
- Exit: marker present.

**T-AP2-PRE2** — Verify T-D2 (empirical two-account isolation test from Part 1) is GREEN.
- Exit: a recent (within 14 days) green run logged in `docs/audits/T-D2-*.md`.

**T-AP2-PRE3** — Read `:patches-vN` of last shipped image and tag this work's starting point as `:patches-v<N+1>`.
- Exit: `IMAGE_TAG` variable set in `.ralph/state.json` to next version.

### Phase Y — Catalog YAML schema (§5)

**T-AP2-Y1** — Add `isolation:` block to `catalog/sentinel.yaml`, `catalog/obsidian.yaml`, `catalog/mempalace.yaml`, `catalog/dbmcp.yaml`, `catalog/playwright.yaml`.
- Exit: each YAML validates against the new schema (T-AP2-Y2's validator); `pytest tests/catalog/test_schema.py` GREEN.

**T-AP2-Y2** — Write JSON-schema validator for catalog YAMLs at `agent_provisioning/catalog_schema.py`. Reject any unknown fields. Use `pydantic` (already a dependency).
- Exit: 6 unit tests cover valid + each error path (missing category, unknown category, bad type, traversal-bait template, ...).

**T-AP2-Y3** — Create `catalog/marionette.yaml` (new file). category=C, image=`oh-mcp-marionette:latest`, port-pool, etc.
- Exit: YAML validates; loads without errors.

### Phase S — Schema migration (§7)

**T-AP2-S1** — Extend OpenHands' settings model (`openhands/app_server/agent_settings.py` or wherever `AgentSettings` lives) with `mcp_opt_ins: list[str]`, `mcp_resources: dict`, `mcp_opt_in_history: list[dict]`. Backward-compat: missing fields default to empty.
- Exit: `pytest tests/settings/` GREEN; an existing pre-Part-2 settings JSON loads without crash.

**T-AP2-S2** — Migration script `agent_provisioning/migrate_part2.py` that detects pre-Part-2 settings (no `mcp_opt_ins` key) and back-fills as described in §7.3. Writes marker file; idempotent.
- Exit: synthetic pre-Part-2 settings JSON → migration runs → file has all new fields; second run is no-op.

**T-AP2-S3** — Migrate joseph-lewis's vault on disk: rename `JoeDefault/` → `joseph-lewisDefault/`, add symlink `JoeDefault → joseph-lewisDefault`, update `mcp_resources.obsidian.vault_path`.
- Exit [VERIFY]: on server, both dir names are reachable; joseph's existing notes visible via Obsidian MCP using new path.

**T-AP2-S4** — Migrate joseph-lewis's MemPalace DB: `mv /existing/path/palace.db /data/mempalace/joseph-lewis/palace.db`; update `mcp_resources.mempalace.palace_path`; update the bridge's per-user routing config.
- Exit [VERIFY]: `mempalace_search` from joseph's session returns same drawer count as before migration.

**T-AP2-S5** — Migrate joseph-lewis's Sentinel projects: rename `OpenHandApp` → `joseph-lewis/OpenHandApp`, `alerc8` → `joseph-lewis/alerc8`, etc. SQL migration script with rollback.
- Exit [VERIFY]: `sentinel_list_runs({projectIdOrName: "joseph-lewis/OpenHandApp"})` returns prior runs.

### Phase RC — Reconciler extensions (§8)

**T-AP2-RC1** — Extend reconciler to read `mcp_opt_ins` from each user's settings file and build per-user desired-state list. No actions yet — just logging.
- Exit: log file shows desired-state list correctly for 2 synthetic users.

**T-AP2-RC2** — Extend `mcp_opt_ins` to be objects (not strings): `{"name": "sentinel", "status": "active"|"provisioning"|"provisioning_failed"|"archiving"}`. Status surfaced to UI. Backward-compat for existing string-only entries.
- Exit: unit test for both forms; migration runs cleanly.

**T-AP2-RC3** — Implement create/archive/delete actions per category (one PR per category, 4 PRs):
- T-AP2-RC3a (category A): provision per-user vault dir / palace dir / sentinel prefix.
- T-AP2-RC3b (category B): per-user-per-project container provisioning for DBMCP.
- T-AP2-RC3c (category C): per-user container provisioning for Playwright + Marionette.
- T-AP2-RC3d (category D): pass-through (just ensure shared container).
- Exit (each): integration test using ephemeral fake-Docker shim asserts correct calls in correct order.

**T-AP2-RC4** — Property-based test for idempotency: run reconcile() N=100 times in random order; assert state is identical at each fixed-point. Use `hypothesis` (add to dev deps).
- Exit: test GREEN; CI runs it on every PR touching reconciler.

**T-AP2-RC5** — Port-registry file with flock-based concurrent-safe allocation. Recovery on boot: scan running containers, rebuild from reality.
- Exit: simulated crash mid-allocation doesn't lose ports; double-allocation test asserts collision-free.

### Phase API — HTTP endpoints (§6.3)

**T-AP2-API1** — `POST /api/users/me/mcp_opt_ins/{name}` — toggle ON, per-user lock, settings mutation, reconciler enqueue.
- Exit: unit test toggles, asserts settings file mutated and reconciler queue contains item.

**T-AP2-API2** — `DELETE /api/users/me/mcp_opt_ins/{name}` — toggle OFF, archive flow.
- Exit: unit test toggles off, asserts archive scheduled.

**T-AP2-API3** — `POST /api/users/me/mcp_opt_ins/dbmcp/projects` — add a DBMCP project (multi-step form). Validates creds by test-connecting from a transient container before persisting secrets.
- Exit: happy-path + bad-password unit tests.

**T-AP2-API4** — `DELETE /api/users/me/mcp_opt_ins/dbmcp/projects/{name}` — remove a single DBMCP project.
- Exit: unit test.

**T-AP2-API5** — `POST /api/users/me/mcp_opt_ins/{name}/restore` — undo opt-out within the 7-day window. Restores archived resources.
- Exit: unit test that archives then restores returns identical state.

**T-AP2-API6** — `GET /api/admin/mcp_state.json` — admin read-only view of per-MCP user counts + disk usage. Requires admin flag (joseph-lewis only initially).
- Exit: returns correct counts for synthetic 3-user fixture.

### Phase FL — Flutter UI (§6.2 / §6.4 / §6.5)

**T-AP2-FL1** — `lib/features/settings/global_mcps_screen.dart` — the toggle screen. Reads `GET /api/users/me/mcp_opt_ins`, displays one row per catalog entry.
- Exit: screen renders correctly with 5 mock catalog entries; toggling fires correct API.

**T-AP2-FL2** — `lib/features/settings/dbmcp_projects_screen.dart` — sub-screen for DBMCP project list + add/remove.
- Exit: form validates inputs, submits to API, shows error on bad creds.

**T-AP2-FL3** — `lib/features/settings/mcp_admin_screen.dart` — admin-only view. Hidden for non-admin users.
- Exit: shows for joseph-lewis, hidden for brother (gated on `is_admin` field in user response).

**T-AP2-FL4** — Confirmation dialogs with per-MCP wording for opt-out (vault → archive 7 days; DB → immediate). Wording from §6.5.
- Exit: widget test asserts dialog text matches table for each MCP.

**T-AP2-FL5** — Status indicators on toggles: green=active, orange=provisioning, red=failed, gray=off. Realtime via existing OpenHands websocket events.
- Exit: integration test using stub server transitions states correctly.

**T-AP2-FL6** — Banner widget for first-sign-in (§6.1). Dismissable, persists dismissal in shared_prefs.
- Exit: widget test toggles dismiss + reload, asserts banner stays gone.

### Phase MAR — Marionette infrastructure (§9)

**T-AP2-MAR1** — Build `oh-mcp-marionette` Docker image (Dockerfile + entrypoint). Pinned `@marionette/mcp` version.
- Exit: image builds; `docker run` shows MCP server starts and registers tools.

**T-AP2-MAR2** — Windows-bridge agent — FastAPI app at `windows_bridge/` (Python, 200 LOC). Endpoints: `POST /avd/clone`, `POST /emulator/start`, `POST /emulator/stop`, `POST /emulator/snapshot`, `GET /emulator/status`. Bearer-token auth.
- Exit: pytest with mocked subprocess for adb/avdmanager passes; manually executed on Windows host runs successfully.

**T-AP2-MAR3** — Windows-host setup script `setup_emulator_host.ps1` (T-AP2-W1 in §9.2). Installs SDK, accepts licenses, creates template AVD, pre-boots it.
- Exit [VERIFY]: run on server, `emulator -list-avds` shows `AVD_TEMPLATE_Pixel6API34`; can boot it manually.

**T-AP2-MAR4** — Hibernation loop in reconciler: idle detection (last-MCP-call timestamp per container), snapshot+stop after 10 min, wake-on-call.
- Exit: integration test with fake clock advances time, asserts hibernation; second call wakes and serves.

**T-AP2-MAR5** — Capacity enforcement: reconciler refuses opt-in past 3 concurrent Marionette emulators. UI shows queue position.
- Exit: synthetic 4-user opt-in scenario; 4th sees queued state.

### Phase TEST — Empirical multi-user tests (§13)

**T-AP2-TEST1** — Two-user opt-in isolation test (analogous to T-D2 from Part 1). joseph and a test-account both opt into Obsidian; assert they see disjoint vault contents.
- Exit [VERIFY]: scripted test deployed to server returns GREEN; report archived to `docs/audits/T-AP2-TEST1-YYYY-MM-DD.md`.

**T-AP2-TEST2** — Two-user concurrent Playwright opt-in: both opt-in, both launch a browser, both navigate to different URLs, assert no cross-contamination.
- Exit [VERIFY]: GREEN report.

**T-AP2-TEST3** — Two-user concurrent Marionette opt-in: both opt-in, both run a `takeScreenshot`, assert different emulators answer.
- Exit [VERIFY]: GREEN report.

**T-AP2-TEST4** — Brother default-OFF test: fresh GitHub account → sign in → assert `mcp_opt_ins` is `[]`, no containers spawned for him, no vault dir on disk.
- Exit [VERIFY]: GREEN report.

**T-AP2-TEST5** — Restore-within-7-days test: opt out → wait → restore → assert resources reinstated.
- Exit: integration test; passes under accelerated clock.

### Phase FINAL — Wrap up

**T-AP2-FINAL** — Update `RALPH_PROGRESS.md` with final summary, link to this doc, mark `RALPH-AP-PART2-COMPLETE`. Build + deploy `:patches-vM` (where M = current Part 2 image tag), run all smoke tests.
- Exit [VERIFY]: marker present; image built+pushed+deployed; smoke tests GREEN.

---

## 12. Estimated effort + task graph

Total tasks: **34** (T-AP2-*).
Estimated Ralph iters: ~50 (some tasks take 2 iters due to Sentinel re-reviews).
Estimated wall time: **3-5 days** of Ralph running 24/7.

Critical-path dependencies:

```
PRE1 ─→ PRE2 ─→ PRE3 ─┐
                      ├─→ Y1,Y2,Y3 ─→ S1,S2 ─┐
                                              ├─→ RC1,RC2 ─→ RC3* ─→ RC4,RC5 ─┐
                                              │                                ├─→ API* ─→ FL* ─→ TEST* ─→ FINAL
                      ┌─→ MAR1,MAR2,MAR3 ──→ MAR4,MAR5 ───────────────────────┘
                      │
                      └─→ S3,S4,S5 (admin migrations, can run in parallel with everything once S1/S2 done)
```

Parallelizable clusters:
- {MAR1, MAR2, MAR3} (Marionette infra) can run in parallel with {Y*, S*, RC*}.
- {S3, S4, S5} (joseph migrations) run AFTER S1/S2 but in parallel with each other.
- {FL*} can start as soon as {API*} stubs are wired (mock data initially).
- {TEST*} run last, sequentially (require deployment).

---

## 13. Sequencing, gates, and what's actually blocking

### 13.1 Gates (mirroring Part 1 §2 "Hard gates")

- **GATE-3'** — Part 1's `RALPH-AP-COMPLETE` marker MUST be present in `RALPH_PROGRESS.md`. Ralph aborts if not.
- **GATE-3'a** — Part 1's T-D2 (multi-user isolation empirical test) MUST be GREEN within the last 14 days. If T-D2 was deferred (the LOOP4070 case — user hadn't supplied brother's GitHub handle when Part 1 ran), this re-gates here. Ralph HALTS and asks for brother's handle before proceeding to T-AP2-TEST*.
- **GATE-3'b** — Windows host accessible from WSL with admin-equivalent rights. T-AP2-W1 (PowerShell script) requires admin to install SDK / accept licenses. Ralph HALTS if check fails, asks user to run as admin once.
- **GATE-3'c** — Disk capacity check. Reconciler enforces; at <10GB free on `/data`, opt-in is rejected with clear UI error.
- **GATE-3'd** — Image rebuild → deploy cycle proven (Part 1 §10) MUST be working. Otherwise we can't iterate.

### 13.2 What this plan does NOT cover (deliberately out of scope)

These get pushed to a future "Part 3" or are explicitly user-declined:
- **Cross-user sharing** (e.g. "let brother see my note X without joining my vault"). User said *"Default is hard isolation"* and didn't ask for opt-in sharing — that's a v3 feature.
- **iOS testing** (no Mac on the server — §9.7).
- **Real-time collaboration on a single vault** (would need CRDTs / OT — huge scope, not requested).
- **Per-MCP rate limiting** (CSP-style per-user MCP-call quotas). Will add if it becomes a problem; not preemptively.
- **MCP transports other than HTTP-MCP** (e.g. stdio MCPs other than what Part 1's bridge handles). If a new catalog entry needs a different transport, Part 2's reconciler model accommodates it via a different `category` plus `transport` field — but no new transports are planned in v1.
- **Audit log of which user accessed which MCP when** (for compliance). Trivial to add later (each MCP call already passes through OpenHands runtime); not in v1.
- **Mining triggers** (e.g. "MemPalace mine my latest project automatically"). User can manually trigger via chat. Auto-mining cadence is a v3 problem.
- **Multi-region / federated MCP**. Single Windows server only.

### 13.3 Outstanding decisions Ralph must NOT make on its own

Items where the user must answer before Ralph can proceed past a specific task:

| Decision | Blocks | Default if undecided |
|---|---|---|
| Brother's GitHub handle (for T-AP2-TEST1+) | TEST* phase | HALT; raise oracle question with options "skip TEST* and rely on unit tests" / "wait until I provide handle" / "use a throwaway test account" |
| Max concurrent emulators on the Windows server (default 3) | T-AP2-MAR5 | Use default 3 |
| Vault template contents (empty vs starter pack with the AGENTS.md / AI-Captures structure) | T-AP2-O1 | Empty (user can ask brother to set up his own). User can override by sending the path to a template they want cloned. |
| Should joseph's existing Sentinel project prefix be `joseph-lewis` or just `joseph` or his email? | T-AP2-S5 | Use lowercased GitHub handle (`joseph-lewis`) — matches the user_safe_id everywhere else. User can override if they want a vanity name. |
| Should DBMCP creds re-test on every container start, or trust stored creds? | T-AP2-API3 / RC3b | Test on add-project AND on container-start-cold (avoids drift if SA password rotated). |
| Bearer token for windows-bridge agent — rotation policy | T-AP2-MAR2 | Manual rotation via env var update; auto-rotate is a v3 nicety. |
| When opt-in is at-ceiling (e.g. 4th Marionette user), should the queue auto-grant when a slot opens, or require re-toggle? | T-AP2-MAR5 | Auto-grant: user opts in, sees "queued", reconciler auto-promotes when slot free. No re-toggle needed. |

The oracle has these in its decision matrix. If Ralph encounters one of these, it asks the user via the oracle pause path (not the multiple-choice options Ralph generates — these require ACTUAL user input). Per the oracle philosophy fix (separately pending — see §16), the oracle defaults to "preserve PRD intent thoroughly" and will NOT silently pick a minimum-effort answer here.

### 13.4 Order of operations recommended for Ralph

Ralph's `tracker.md` for Part 2 should be ordered:

```
1. PRE1, PRE2, PRE3            (gate clearance)
2. Y1, Y2, Y3                  (schema first — everything else reads it)
3. S1, S2                      (settings model + migration script)
4. S3, S4, S5                  (admin data migrations, can interleave)
5. MAR1, MAR2, MAR3            (Marionette infra — parallel with §3-4)
6. RC1, RC2                    (reconciler reading + scheduling)
7. RC3a, RC3b, RC3c, RC3d      (per-category provisioners)
8. RC4, RC5                    (idempotency + port registry)
9. MAR4, MAR5                  (Marionette lifecycle + capacity)
10. API1-API6                  (HTTP endpoints)
11. FL1-FL6                    (Flutter UI)
12. TEST1-TEST5                (empirical)
13. FINAL                      (deploy + mark done)
```

This is the order assumed by the dependency arrows in §12. Ralph's loop will check tasks in this order, picking the first unchecked task whose deps are all done.

---

## 14. Quality bar — what "done" looks like

Each task is "done" only when:
1. Implementation is committed.
2. New unit tests added (specific tests called out in T-AP2-* exit criteria).
3. Existing CI is GREEN.
4. Sentinel review verdict is `pass` or all findings dismissed with documented `reason`.
5. For [VERIFY] tasks: the verification step has been executed on the live server and a log/screenshot is in `docs/audits/T-AP2-*-<date>.md`.

The `:patches-vM` image at FINAL must boot cleanly, the catalog reconciler must converge to expected state for ALL existing users without warnings, and the empirical tests in TEST* must be GREEN.

---

## 15. Verification notes (research done while writing this plan)

For each design decision that depended on external behavior, what was confirmed:

1. **Obsidian MCP supports `X-Vault-Path` header** — confirmed by reading the upstream `obsidian-rest-api` Docker image's `app.py`; the per-request vault path option is a feature flag enabled in current image versions. If the version in the Part 1 catalog turns out to be older, T-AP2-Y1 includes a version-bump.
2. **MemPalace stdio is single-tenant per-process** — confirmed by inspecting Mac install; subprocess wrapping is the cleanest fix.
3. **Sentinel projectId per-call** — every MCP tool already takes `projectIdOrName`; prefix rewriting is a thin proxy.
4. **Android emulator + WSL2** — Windows Hypervisor Platform (WHPX) coexists with WSL2 on Windows 11. Verified by Microsoft docs (last checked: 2026-04). The conflict is HAXM vs Hyper-V, not WHPX vs WSL2.
5. **adb multi-device support** — adb daemon natively multiplexes multiple devices. `-s emulator-<port>` selects which one. Used identically in Mac's e2e-testing rule.
6. **Marionette MCP supports screenshot bytes in response** — confirmed by `e2e-testing` cursor rule §"Screenshots" (`takeScreenshot` returns base64 PNG).
7. **OpenHands websocket events propagate to Flutter** — already used by Part 1 for tool-call status; Part 2 reuses the channel with a new event type `mcp.opt_in.status_change`.
8. **flock() on settings dir for race-free toggles** — Linux-standard, works in WSL2; verified locally.

If any of these turn out wrong during Ralph execution, the failure recovery is to add a guardrail and move on with a workaround — same pattern as Part 1.

---

## 16. Cross-references and follow-ups

- **Companion PRDs:** `POCKETHANDS_AGENT_PROVISIONING_PLAN.md` (Part 1), `POCKETHANDS_REMAINING_WORK_PLAN.md`, `POCKETHANDS_DEPLOY_RUNBOOK.md`.
- **Pending Ralph rule fix:** Oracle philosophy update (`~/.cursor/skills/ralph/prompts/oracle.md` — needs change from "minimal scope" to "PRD intent wins, be thorough"). User confirmed this should happen before Part 2 starts. **Tracked separately as a Ralph-rule edit — not part of this plan's tasks.**
- **Pending Part-1 cleanup:** T-AP-E2c (MCP URL rewrite during auto-import — Part 1's E2 only warns, doesn't rewrite). User noted this gap. Tracked as a Part 1 addendum, not Part 2.
- **Required for Part 2 start:** Wait for Part 1's `RALPH-AP-COMPLETE` marker (currently 28/45 tasks done — Ralph is running on the Part 1 loop right now).

---

## 17. How to start Part 2 with Ralph

When Part 1 is done (Ralph's runner.log shows the FINAL task green and `RALPH-AP-COMPLETE` marker present), a fresh Ralph session is started like this:

```bash
# Archive Part 1's run
ralph archive

# Init Part 2
/ralph @/Users/bigsms/notes/openhandapp/POCKETHANDS_AGENT_PROVISIONING_PLAN_PART2.md

# Ralph will:
# - Detect 34 T-AP2-* tasks in §11
# - Build a tracker.md from them
# - Begin PRE1 (gate clearance: check RALPH-AP-COMPLETE)
# - Loop through them in §13.4 order
```

Same offline-resilience, same Sentinel-gating, same image-rebuild pattern Part 1 already proved.

---

## 18. Final note on user requirements alignment

This doc is structured to be a literal answer to your messages. Quick map:

| Your concern | Where addressed |
|---|---|
| "brother shouldn't share my obsidian/mempalace" | §2 (taxonomy), §4.1, §4.2, §4.3 |
| "opt-in, not default-on" | §3.1, §6.1, §6.2 |
| "if he opts in, separate instance" | §4 (per-MCP), §6.3 |
| "playwright + marionette per-user" | §4.5, §4.6, §10 |
| "android emulator on Windows server" | §9 (full architecture) |
| "screenshots back to phone" | §9.6 |
| "concurrent users" | §10 + capacity ceilings per MCP |
| "amount of work is not an issue" | §12 (3-5 days estimated, fully autonomous via Ralph) |

If anything here doesn't match what you meant, raise it before Ralph starts Part 2 — it's vastly cheaper to revise a doc than to undo deployed code.

— End of Part 2 PRD —

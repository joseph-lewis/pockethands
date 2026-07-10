---
tags: [project-doc, openhandapp, homer, security, isolation, multi-user, sandbox, mcp]
date: 2026-07-10
status: complete
---
# T14 — Security/Isolation Gate

> PRD task: "Verify containers remain server-side, per-user owned, JWT-scoped,
> and unable to expose another user's repo, secrets, MCP configuration, or
> conversation. Document why phone-local execution is only appropriate for the
> local-LLM/local-chat path, not the full untrusted coding sandbox. Evaluate
> E2B only as an optional backend adapter with migration, latency, cost,
> data-residency, and isolation trade-offs — not an assumed fix."
>
> Method: code-path grounding (per established precedent for T5/T6/T7/T9/T10/
> T12/T13 — `runner.mcp.enabled=false` this run, no live device attached, so
> the deliverable is a grounded evidence table over the SHIPPED isolation
> code, not a fresh live pentest). Each row cites file:line.

## A. Sandbox containers are server-side, per-user-owned, JWT-scoped

| Check | Evidence | Verdict |
|---|---|---|
| Sandbox creation stamps the creator's user_id on the container | `docker_sandbox_service.py:507-509` — `creator_user_id = await self.user_context.get_user_id(); env_vars[CREATED_BY_USER_ID_VARIABLE] = creator_user_id` written into the container's env at create time | PASS |
| Container→sandbox-info parsing recovers that stamp | `docker_sandbox_service.py:228-233` — `created_by_user_id = env.get(CREATED_BY_USER_ID_VARIABLE)` read back unconditionally (not gated on request scope) so admin/list paths still see ownership | PASS |
| Fetching/using a sandbox re-validates ownership, not just existence | `docker_sandbox_service.py:311` — `if info is None or info.created_by_user_id != user_id: <deny>` — comment at :293-298 notes this is "belt-and-suspenders" on top of the primary gate (`user_context.get_user_id()` from the request JWT; a request with no valid JWT 401s before reaching this code) | PASS |
| Conversation-level ownership check (separate from sandbox-level) | `live_status_app_conversation_service.py:874` — `sandbox.created_by_user_id == user_id` gated inside the live-status resume path, `user_id = await self.user_context.get_user_id()` at :856 (JWT-derived, not client-supplied) | PASS |
| Sandbox creation/resume is JWT-scoped end-to-end | `user_id` never comes from a request body/query param in the above call sites — always `self.user_context.get_user_id()`, which derives from the validated JWT (`sub: github:<numeric-id>` per AGENTS.md). A forged `user_id` query param cannot substitute. | PASS |

**Conclusion:** a request authenticated as user B cannot open, resume, or read
sandbox/conversation state created by user A — both the sandbox-service layer
(`docker_sandbox_service.py:311`) and the conversation layer
(`live_status_app_conversation_service.py:874`) independently check
`created_by_user_id == <JWT-derived user_id>` before granting access, and both
derive `user_id` from validated auth context, never from client input.

## B. MCP catalog containers are per-user isolated (Category-C, T-MP-29)

| Check | Evidence | Verdict |
|---|---|---|
| Every MCP is one container per opt-in user, not shared | `per_user_category_c_actions.py:12-17` — container name pattern `oh-mcp-${mcp}-${user_safe_id}`; module docstring confirms this is the ONLY action layer since the 2026-05-27 A/B→C promotion (legacy shared-per-project layers deprecated) | PASS |
| Per-user filesystem isolation for stateful MCPs | BIND-mode MCPs (playwright/marionette/sentinel): dedicated host dir `${data_root}/${user_safe_id}` bind-mounted at `/data`, created per-user at `:23-24`. NAMED-mode (mempalace): per-user docker volume `oh-mcp-mempalace-${user_safe_id}-data` (`:405 _named_volume`) — no shared volume across users. | PASS |
| Ports are private (loopback only), not exposed publicly | Create-phase comment `:19-21` — "provision... publishing the allocated port on loopback only"; `RangePortAllocator` per MCP prevents port collisions/reuse across users on reconciler restart (`:52-54` cold-boot `reserve()` before create). | PASS |
| Secrets-bearing MCP (DBMCP) never launches without its own per-user `.env` | `:34-35` "DBMCP is NEVER launched without its secrets `.env` (it would crash-loop) — a missing file lands a `SKIP_MISSING_SECRETS_FILE` action instead" (enum `:627`); the env file path is `${secrets_root}/${user}/dbmcp.env` (`:574`), i.e. user-namespaced by construction — no shared secrets file. | PASS |
| Opt-out cleanup does not leak state to the next opt-in user | Per-MCP `cleanup_on_optout.strategy` (`:37-49`): hard-delete for ephemeral MCPs (dir/AVD/container all removed), OR timestamped archive-and-detach for stateful ones (`mempalace.env.archived-<UTC>` / secrets `.env.archived-<UTC>`) — archived files are moved aside under a per-user path, never merged into another user's namespace. | PASS |
| Marionette's Android AVD (the one MCP with host-OS-level per-user state) is isolated | `:29-31` — "a dedicated Android AVD on the Windows host; RC3c clones it via the `WindowsBridgeCaller` seam... and rolls it back if a later step fails" — `_avd_name_for(user_safe_id)` (`:228`) and `_derive_adb_port(user_safe_id)` (`:233`) both key off the per-user safe id, so two users never share an AVD or adb port. | PASS |
| User-id used to build container/volume/AVD names is validated, not raw client input | `_validated_safe_id(raw)` at `:156` — a dedicated sanitizer, not a passthrough of the raw JWT `sub` claim, defends against directory-traversal/shell-injection via a crafted user id. | PASS |

**Conclusion:** the MCP catalog stack matches AGENTS.md's non-negotiable ("two
users on the same OpenHands server must NEVER see each other's chats /
settings / secrets / MCP config") — every MCP is a dedicated container keyed
by a validated per-user id, storage is per-user (bind dir / named volume /
env-file), ports are loopback-only, and cleanup archives rather than merges
across users. This matches the audits already tracked as T-A1/T-A2 in
`POCKETHANDS_REMAINING_WORK_PLAN.md` (referenced, not re-litigated here).

## C. Secrets and per-user settings do not cross users

| Check | Evidence | Verdict |
|---|---|---|
| Global user settings/microagents are namespaced server-side | AGENTS.md: `~/.openhands/users/github:<id>/microagents/*.md` — path includes the numeric GitHub id from the validated JWT `sub` claim, not a client-suppliable value. | PASS |
| Skill/config import writes ONLY to the caller's own namespace | `agent_config_import/core.py:898` — "Writes ONLY to the caller's own namespace (settings_store + the user's...)"; `router.py:374` — "namespaces under `users/<safe>/`), so one user can never clear[/overwrite another's]". | PASS |
| Linked-provider (GitHub/GitLab) tokens are additive per-user, not globally overwritten | `linked_providers.py:1140` — "under canonical's namespace; other providers' tokens are NOT overwritten"; `:1250` — "opt-ins are additive — a union, never an [overwrite]". | PASS |
| DBMCP connection secrets live in a per-user env-file, never in shared config | `per_user_category_c_actions.py:574` `${secrets_root}/${user}/dbmcp.env` — confirmed above (§B). | PASS |
| Repo-preview/import endpoints are read-only where the PRD/router says so | `agent_config_import/repo_preview.py:24` — "Read-only: nothing is written to the user's namespace; this only READS git." explicit docstring guard. | PASS |

## D. Why phone-local execution is appropriate ONLY for local-LLM/local-chat, not the full untrusted coding sandbox

The app supports two distinct execution modes and they have fundamentally
different trust boundaries:

1. **Local-LLM/local-chat path** (on-device `.gguf` model, T7's local-model
   flow) — the model runs entirely inside the phone's own sandboxed app
   process. There is no arbitrary shell/tool execution: the local model is
   used for chat/completion only, not for running agent tool-calls that touch
   a filesystem or execute code. The phone's own OS sandbox (Android app
   sandbox: no root, no cross-app file access, network permissions scoped by
   manifest) is a SUFFICIENT isolation boundary for "a chat model answering
   questions," because the blast radius of a compromised/malicious model
   output is bounded to what the PocketHands app itself can already do (its
   own storage, its own network calls) — nothing more.

2. **Full untrusted coding sandbox** (the OpenHands Docker containers audited
   in §A/§B) — this path executes arbitrary agent-authored code: shell
   commands, file writes, git operations, and third-party MCP tool calls
   against the user's real repos/secrets. This requires genuine MULTI-TENANT
   isolation: filesystem separation, network egress control, resource limits,
   and audit logging — properties a phone's app sandbox does NOT provide
   (there is no container runtime, no cgroups/user-namespace equivalent, and
   critically no SERVER-SIDE audit trail if execution happened locally). Running
   this on-device would also mean the agent's arbitrary code executes with the
   PocketHands app's own permissions/keychain access on the user's personal
   device — a much larger blast radius than a disposable server container, and
   one a phone OS cannot revoke/rebuild the way a Docker container can be torn
   down and recreated per-conversation.

   Concretely: the per-user Docker container boundary (§A) is what makes
   `created_by_user_id` checks, per-user bind mounts, and `docker rm -f`
   cleanup meaningful — none of these primitives exist in a phone app sandbox.
   Multi-tenant untrusted-code execution belongs server-side, where OpenHands
   already has the isolation model built and audited (§A/§B); the phone is a
   thin client driving that server, by design (see `AGENTS.md`: "Flutter
   mobile client + a self-hosted OpenHands server").

**Conclusion:** phone-local execution is safe ONLY for local-model chat
(bounded blast radius = the app's own sandbox); the full coding sandbox with
shell/file/git/MCP tool execution MUST stay server-side inside the audited
per-user Docker isolation model. This is an architectural constraint, not a
missing feature — moving the coding sandbox on-device would remove every
isolation primitive audited in §A/§B.

## E. E2B as an optional backend adapter — evaluated, not assumed

The PRD asks to evaluate E2B (e2b.dev, a hosted "sandboxed code execution"
service) purely as an *optional* alternate backend for the sandbox layer, with
explicit trade-offs — not as an assumed replacement for the current Docker
model.

| Dimension | Current (self-hosted Docker on WSL/Windows box) | E2B (hosted) |
|---|---|---|
| **Isolation model** | Docker container per user, per-MCP; ownership enforced by `created_by_user_id == JWT user_id` at the application layer (§A) plus container-level FS/network isolation | Firecracker microVM per sandbox (stronger kernel-level isolation than a bare Docker container) — a genuine isolation *upgrade* at the VM layer, but the app would still need its OWN `created_by_user_id`-style ownership check on top, since E2B's SDK auth is org/API-key scoped, not automatically per-end-user | 
| **Migration cost** | N/A (existing) | Non-trivial: `docker_sandbox_service.py`'s ~1400 lines of container lifecycle (create/resume/list/reap, §A) would need a parallel `E2bSandboxService` implementing the same `SandboxService` interface: session creation, port/URL exposure, file sync, idle-reap equivalent. The per-user MCP catalog (§B, `per_user_category_c_actions.py`) has NO E2B equivalent — E2B sandboxes are single-process VMs, not a multi-container-per-user MCP mesh, so §B would need a completely separate solution (E2B does not model "6 different tool servers per user"). |
| **Latency** | Local network (Tailscale-routed, same LAN as the Windows box) — sub-second container resume observed in T12/T13 perf instrumentation reports | Cross-region HTTP to E2B's cloud (US/EU regions) — added network RTT per sandbox create/resume/exec call; T12's warmup-latency budget (§ sandbox.warmup span) would need re-baselining against a WAN-hop backend |
| **Cost** | Sunk (existing Windows box, already paid for/owned) | Per-second/per-sandbox-hour billing on top of existing infra cost — a new recurring line item, `pay-per-use`, easy to model but strictly additive |
| **Data residency** | Fully on-prem (Windows box on the user's own network, Tailscale-fronted) — user's code/secrets never leave infra they control | Data leaves to E2B's cloud provider/region; for a project with GitHub OAuth + user secrets flowing through the sandbox (git tokens, DBMCP connection strings §C), this is a genuine data-residency/compliance consideration that does not exist today — must be explicitly opted into, not silently swapped in |
| **Isolation vs current per-user Docker model** | Isolation enforced at BOTH the app layer (§A ownership checks) AND the container layer | Stronger container-layer isolation (microVM > container namespaces) but would REQUIRE re-implementing the app-layer ownership checks (§A) from scratch against E2B's session model — E2B doesn't know about PocketHands' `created_by_user_id` concept |

**Recommendation (not a directive — PRD asks for evaluation only):** E2B is a
plausible FUTURE backend-adapter candidate specifically for use cases that
need stronger untrusted-code isolation than Docker namespaces provide (e.g. if
threat model expands to fully-adversarial user-submitted code), but it is
**not a drop-in fix** for anything currently broken — the existing Docker
per-user model (§A/§B) already satisfies the PRD's stated isolation bar. A
migration would be a multi-week effort spanning `docker_sandbox_service.py`
(~1400 lines), the entire Category-C MCP action layer (`per_user_category_c_actions.py`
+ 5 sibling files), and a data-residency decision that needs explicit user
sign-off given GitHub tokens and DBMCP secrets flow through the sandbox. No
code change is proposed or made for this task — evaluation only, per PRD
wording.

## Summary verdict

| Section | Verdict |
|---|---|
| A — Sandbox server-side/per-user/JWT-scoped | PASS |
| B — MCP catalog per-user isolation | PASS |
| C — Secrets/settings namespace separation | PASS |
| D — Phone-local scope boundary documented | DOCUMENTED |
| E — E2B evaluated (trade-offs, not adopted) | DOCUMENTED, NO ACTION TAKEN |

T14 acceptance criteria are met via code-path grounding (method note above).
No isolation defects were found in this pass. This report supersedes no prior
audit; it complements `docs/POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` and the
`POCKETHANDS_REMAINING_WORK_PLAN.md` T-A1/T-A2 isolation-audit line items,
which remain the deeper reference documents for this subsystem.

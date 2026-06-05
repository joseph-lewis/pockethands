---
tags: [project-doc, openhandapp, gocode, polish, mcp-community, warm-pool, notify-sync, prd]
date: 2026-06-05
status: planned
issue: "GoCode — finish the last buildable feature slices (the real remaining 🟡s)"
origin: "Closes the genuine gaps found in the GOCODE_FEATURE_CATALOG audit (2026-06-05). Scoped to the three items that are (a) buildable now and (b) finish an already-half-built feature. Future/idea items (hybrid local-edit, Obsidian→Mac push, commercial scaffolding) are EXPLICITLY out."
---

# PocketHands — "Finish the Polish" PRD

> **What this is.** After two codebase audit passes of `GOCODE_FEATURE_CATALOG.md`,
> only a handful of things are genuinely unbuilt — and most of those are *future by
> design* (full hybrid local-edit mode, Obsidian→Mac push-sync, commercial billing)
> or *server-config, not code* (Sentinel multi-tenant enable, GitLab OAuth env vars,
> reaper flag). This PRD closes the **three** items that are (a) buildable now and
> (b) **complete a feature whose other half already ships**:
>
> 1. **Community MCP Catalog — submit-your-own-YAML client UI** (server is built).
> 2. **Cross-device notify-threshold propagation** (the setting + CLI exist).
> 3. **Server-side warm sandbox POOL + image pre-pull** (optional perf; the
>    user-facing "chat-while-warming" already ships).
>
> After these land, the **core app is feature-complete for v1** — what remains is
> future-by-design or ops config (see §8).
>
> **Author convention.** Ordered, independently-shippable tasks (T-P1…T-Pn), each
> with a verify step + commit. Human-or-Ralph executable. **User does manual/ADB
> testing after ship; Ralph writes + runs unit/widget tests per task.**

---

## 0. Why ONE PRD (not split), and what's deliberately OUT

These three are small/medium, independent, and all "finish the last mile," so one
PRD keeps the Ralph queue clean. They share the same guardrails (no isolation
regressions, build-safety each task). They do NOT depend on each other and can ship
in any order; the ordering below is by blast-radius (smallest first).

**Explicitly OUT of this PRD (separate efforts, do NOT pull in):**
- **Full hybrid local-project EDIT mode** — the big edit-capable on-device feature;
  its own future PRD with a dedicated safety design (N-rules of the Offline Ask PRD).
- **Obsidian/MemPalace push-to-Mac** — a brand-new server→local-vault sync direction
  needing a Mac-side agent; idea-stage, needs its own design PRD.
- **Commercial launch scaffolding** — Stripe billing, landing page, entitlements/
  webhooks, tiers. Tracked in `GOCODE_BUSINESS_AND_GTM_NOTES.md`; part code, part
  business ops — not a "polish" item.
- **Deploy-asterisk enables (NOT code):** Sentinel multi-tenant (sibling repo PRD +
  enable), GitLab linking (set GitLab OAuth env vars on WSL), idle reaper (set
  `OH_SANDBOX_REAPER_ENABLED`). These are **operator config steps**, listed in §8.

---

## 1. Current state — ground truth (audited 2026-06-05)

### 1A. Community MCP submit — SERVER DONE, CLIENT MISSING
- **Server overlay fully exists:** `.pockethands-patches/v0/openhands/server/mcp_community/`
  — `community_validator.py`, `catalog_writer.py`, `models.py`, `schemas.py`
  (`SubmissionStatus = pending|approved|rejected|withdrawn`, `SubmitRequest`,
  `SubmissionSummary/Detail/List`, `SubmitResponse`, `ApproveResponse`,
  `RejectRequest`), `routes_user.py` (`POST /api/users/me/mcp-community/submissions`,
  list/get/withdraw) + `routes_admin.py` (approve/reject), `storage.py`, `config.py`.
- **Client missing:** there is NO Flutter "Submit New / My Submissions" screen. The
  existing `features/settings/mcp_catalog/` is the **browse** catalog only. (Note:
  **"Request an MCP"** — `mcp/mcp_request_form_screen.dart` — is a DIFFERENT, shipped
  feature; do not confuse the two.)

### 1B. Notify-threshold cross-device propagation — MOSTLY THERE
- **Setting exists + has app UI:** `NotifySettings.minDurationSeconds` +
  `_pickMinDuration` picker (`features/settings/notify/`), serialized as
  `min_duration_seconds`.
- **Server route exists:** `push/project_settings_routes.py` (+ `notify_settings_schema`
  validator) persists notify settings per user.
- **CLI already has a `settings` command:** `tools/gocode-notify/src/settings.ts`.
- **Gap:** confirming the CLI `settings` path can READ/WRITE `min_duration_seconds`
  against the same server endpoint, and that a change from EITHER surface (app or
  CLI) reflects on the other + on all linked devices (push/refresh). This is wiring
  + verification, not a new subsystem.

### 1C. Server-side warm POOL — NOT BUILT (and optional)
- **User-facing warmup SHIPS:** `features/conversations/new_chat/sandbox_warmup_controller.dart`
  opens the real chat instantly, warms in the background, lets you type/voice/attach
  while booting, holds first send until ready. This is DONE.
- **Not built:** a pool of **pre-booted spare sandboxes** waiting before a chat is
  even opened, + image pre-pull/warm caches. Pure server-side cold-start optimization;
  the UX above does not depend on it. **Lowest priority of the three** — include only
  if it can be done safely without isolation risk.

### Hard constraints (every task)
- **Per-user isolation (AGENTS.md rule 3)** — submissions, settings, and any pooled
  sandbox MUST stay per-user-scoped; a pooled container must be bound to its owner
  before any user data touches it (no cross-user reuse — see T-P5 risk).
- **No secrets in client logs**; reuse existing auth/JWT plumbing.
- **Build safety each task** (iOS+Android, debug+release; `flutter analyze` clean).
- **One task = one commit**; commit before any branch switch (rule 5).
- **Don't regress** the shipped browse-catalog, Request-an-MCP, notify settings, or
  the optimistic warmup UX.

---

## 2. Goals & non-goals

### Goals
- **G1.** A Flutter **"Submit New / My Submissions"** screen for the Community MCP
  Catalog: paste/edit a YAML, **live preview + validation** (mirroring the server's
  `community_validator`), submit, and see your submissions' statuses
  (pending/approved/rejected/withdrawn) with withdraw.
- **G2.** An **admin review** surface (admin user only) to approve/reject pending
  submissions (consumes the existing admin routes).
- **G3.** **Notify-threshold parity**: the `min_duration_seconds` setting is
  readable/writable from BOTH the app AND the `@trygocode/notify` CLI, and a change
  on one surface propagates to the server and reflects on the other surface + linked
  devices.
- **G4.** *(Optional / lowest priority)* a **server-side warm sandbox pool** +
  image pre-pull that shaves cold-start further, **without** weakening per-user
  isolation.

### Non-goals
- **N1.** Re-implementing the community **server** (it exists) — client + wiring only.
- **N2.** Auto-approval of community submissions (admin review stays manual).
- **N3.** Changing the notify settings **schema** (reuse `min_duration_seconds`).
- **N4.** The warm-pool is OPTIONAL — if it can't be done without isolation risk in
  its task budget, ship a design note + defer rather than compromise isolation.
- **N5.** Anything in §0's OUT list (hybrid edit mode, Obsidian push, billing, the
  deploy-asterisk enables).

---

## 3. Task breakdown (ordered, each independently shippable)

> Order = smallest blast radius first. Build + tests green after each. Commit per task.

### T-P1 — Community submit: service client + models (no UI yet)
- Add a `CommunityMcpService` (Dio) hitting the existing endpoints: `POST/GET
  /api/users/me/mcp-community/submissions`, get-by-id, withdraw. Add Dart models
  mirroring `SubmissionStatus/Summary/Detail/List/SubmitResponse`.
- **Verify:** unit tests (mock Dio) for submit/list/get/withdraw decoding, incl.
  each `SubmissionStatus`. `flutter analyze` clean; builds green.

### T-P2 — Community submit: "Submit New" screen with live YAML preview + validation
- A screen with a YAML editor, a **live preview + client-side validation** that
  mirrors the server `community_validator` rules (reject privileged, cap_add,
  network:host, host bind mounts, `:latest`, missing required fields, bad names) so
  the user gets instant feedback before submitting. On submit → call T-P1 service →
  show the resulting `pending` status.
- **Verify:** widget tests for editor states (valid → preview; invalid → inline
  errors per rule; submit success → pending). Unit test: the client validator
  rejects the same bad cases the server does (parity fixtures).

### T-P3 — Community submit: "My Submissions" list + withdraw
- A tab/section listing the user's submissions with status chips
  (pending/approved/rejected/withdrawn) + reject reason (if any) + a **withdraw**
  action on pending ones. Entry point from the MCP catalog screen.
- **Verify:** widget tests for list rendering per status + withdraw flow; account
  isolation (only the signed-in user's submissions load).

### T-P4 — Community submit: admin review screen (admin-only)
- An admin-gated screen listing **pending** submissions with approve/reject (reason)
  consuming `routes_admin.py`. Gate on the existing admin check (same gate as the
  admin "Server resources" view). Approval lets the server's `catalog_writer` publish.
- **Verify:** widget tests for admin gating (non-admin can't see it), approve/reject
  flows (mock service). Unit test: reject requires a reason.

### T-P5 — *(Optional)* Server-side warm sandbox pool + image pre-pull
- Behind a dark-by-default flag, maintain a small pool of **pre-booted** sandbox
  containers + pre-pulled image/warm caches. **Isolation rule:** a pooled container
  is generic/empty until claimed; on claim it is **bound to the owner's JWT identity
  and never reused across users** — if binding can't be made airtight, DO NOT ship;
  write a design note and defer.
- **Verify:** unit/integration tests proving (a) a claimed pool container is bound to
  exactly one `github:<id>` and never serves another; (b) flag-off = current behavior
  byte-for-byte; (c) pool exhaustion falls back to cold create. If the isolation
  guarantee can't be tested green, mark deferred (N4) — do not force it.

### T-P6 — Notify-threshold cross-device parity
- Ensure the `@trygocode/notify` CLI `settings` command can READ + WRITE
  `min_duration_seconds` against the same server notify-settings endpoint the app
  uses; and that a change on either surface propagates (server is source of truth;
  app refreshes via its existing settings sync; CLI reads current on run).
- **Verify:** CLI unit tests (settings get/set hits the right endpoint, round-trips
  `min_duration_seconds`). App side: a settings-sync test proving an externally-changed
  threshold reflects on next load. Document the one manual cross-device check for the
  user (change on CLI → see it in app).

---

## 4. Hard guardrails (for Ralph)
1. **SERVER ALREADY EXISTS for community + notify.** Build CLIENT + WIRING only; do
   NOT re-implement or alter the `mcp_community/` or notify server overlays. If a
   genuine server bug blocks the client, **do NOT stop and wait for a human** — pick
   the smallest safe client-side workaround, write a `NOTE:`/`TODO(server):` in the
   code + a one-line entry in `.ralph/tracker.md` describing the suspected server bug,
   and continue. (Unattended-safe: never block the loop on a question.)
2. **ISOLATION IS NON-NEGOTIABLE** — submissions, settings, and especially any pooled
   sandbox stay per-user. A pooled container MUST be owner-bound before any user data;
   if you can't prove it, DON'T ship the pool (T-P5 is optional by design).
3. **CLIENT VALIDATOR MUST MATCH SERVER** — the YAML preview validator mirrors
   `community_validator` so users don't submit things the server will reject. Keep
   them in sync (shared fixtures).
4. **DON'T CONFUSE "Request an MCP" (shipped) WITH community submit (this PRD).**
5. **BUILD SAFETY EVERY TASK** + ONE task = ONE commit. Commit before branch switch.
6. **WARM POOL IS OPTIONAL** — never trade isolation for speed. Defer with a note if
   needed.
7. **USER DOES MANUAL/ADB TESTING** — Ralph writes/runs unit+widget tests only.

---

## 5. Risks & mitigations
| Risk | Mitigation |
|---|---|
| Warm-pool container leaks across users | Owner-bind on claim + never-reuse + red-on-leak test; defer if not airtight (N4) |
| Client/server YAML validators drift | Shared parity fixtures; T-P2 test asserts same rejects |
| Admin screen exposed to non-admins | Reuse existing admin gate; widget test proves non-admin can't see it |
| Notify threshold change races across devices | Server is single source of truth; app refreshes on load; CLI reads current on run |
| Scope creep into the OUT list | §0 + guardrail 1/4 keep it to the three slices |

---

## 6. Testing strategy
- Unit + widget only (Ralph). Manual/ADB E2E (submit→admin approve→appears in catalog;
  CLI threshold change→app reflects) is the **user's** job after ship.
- Isolation tests are first-class (submissions per-user; pool owner-binding).
- Server-unchanged invariant for the warm-pool flag-off path.

---

## 7. Definition of done
- [ ] Users can **submit a community MCP YAML** with live preview + validation, see
      their submissions' statuses, and withdraw pending ones.
- [ ] Admin can **approve/reject** pending submissions (reason required on reject);
      approval publishes via the existing server `catalog_writer`.
- [ ] The **notify threshold** can be changed from the app OR the CLI and propagates
      (server source of truth; reflects on the other surface + linked devices).
- [ ] *(If shipped)* a **warm sandbox pool** shaves cold start with **proven per-user
      isolation**; flag-off = current behavior. Otherwise: a deferral design note.
- [ ] Per-user isolation verified for every new account-scoped surface.
- [ ] `flutter analyze` clean; unit/widget/CLI tests green; Sentinel pass; iOS+Android
      builds (debug+release) succeed.

---

## 8. After this PRD — what's ACTUALLY left (the honest tail)

Once T-P1…T-P6 land, the **core GoCode app is feature-complete for v1.** What remains
is **not "unfinished features"** — it's future-by-design or ops:

**Future-by-design (their own PRDs, when you want them):**
- 🔵 Offline cache (building now), Offline Ask (queued #1), Free Cloud Models (queued #2).
- 🟡 Full **hybrid local-project EDIT mode** (the big one).
- 🟡 **Obsidian/MemPalace push-to-Mac** (new sync direction; idea-stage).

**Business workstream (not app code):**
- 🟡 **Commercial launch scaffolding** — Stripe billing, landing page, entitlements,
  tiers, trademark/entity/EULA. See `GOCODE_BUSINESS_AND_GTM_NOTES.md`.

**Operator config (NO PRD — just enable):**
- ⚙️ Enable the **idle reaper** (`OH_SANDBOX_REAPER_ENABLED`).
- ⚙️ Set **GitLab OAuth** env vars on WSL to light up GitLab linking.
- ⚙️ Complete **Sentinel multi-tenant** enable (sibling Sentinel-repo PRD).
- ⚙️ Wire **FCM / APNs** prod keys + the WSL overlay rebuild + npm publish (the
  notify "manual steps" checklist).

> **Bottom line:** building this PRD doesn't leave the app "half done" — it leaves
> only deliberate future features, a separate business/launch track, and a short list
> of server flags to flip. The app itself is done.
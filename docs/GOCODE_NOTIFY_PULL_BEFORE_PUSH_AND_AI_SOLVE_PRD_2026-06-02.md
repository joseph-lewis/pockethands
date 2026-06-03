<!--
  GoCode — Notify Pull-Before-Push + AI-Solve conflict resolution PRD
  Author: human + Cursor (context-gathering session 2026-06-02)
  Runner: intended for a claude-tmux Ralph loop on the Mac.
  Builds ON TOP OF the GoCode Notify Enhancement PRD (currently running) — it
  EXTENDS the same stop-hook git script (push.ts / server sandbox push) that
  the Notify PRD creates. Queue AFTER the Notify PRD finishes (it modifies
  files the Notify PRD must create first).
-->

# GoCode — Notify Pull-Before-Push + AI-Solve Conflict Resolution PRD

**Date:** 2026-06-02
**Status:** planned
**Scope:** the GoCode Notify stop-hook git flow (CLI `push.ts` + server sandbox push, both from the
Notify PRD) + a Flutter conflict-resolution affordance + a small server endpoint for AI-Solve.
**Also (Phase 0, independent):** a real OpenCode runtime config writer so the one-liner installer
configures Claude Code + Cursor + **OpenCode** simultaneously (today OpenCode is detected but a no-op).
**Hard dependency:** the **GoCode Notify Enhancement PRD** must ship FIRST — this PRD modifies the
`push.ts` / sandbox-push code that the Notify PRD creates. Do NOT start this until Notify is green.
**Sibling:** PRD B's git bar `Pull` action delegates conflict handling to this PRD's AI-Solve flow.

---

## 0. TL;DR

The running Notify PRD adds **auto-push after every prompt** (commit + `git push`, opt-in, branch
guard, never force-push). On a non-fast-forward rejection it currently just sends an error
notification and stops — it does **NOT** pull-before-push, and it does **NOT** resolve conflicts.

This PRD closes that gap so "every prompt = safe pull + push" works in the 90% no-conflict case,
and the 10% conflict case is handled gracefully WITHOUT ever losing code:

1. **Pull-before-push.** Before the auto-push, run `git pull --rebase --autostash`. Clean → push.
2. **Safe conflict abort.** On a REAL conflict, ABORT the rebase (tree restored, nothing lost),
   then send a **phone notification** that, when tapped, **routes the user to the exact chat** with
   the conflict surfaced.
3. **Two recovery actions in the app: Acknowledge** (dismiss; I'll handle it manually later) and
   **AI-Solve** (the current conversation's AI diagnoses the remote vs local branch, fixes the
   conflicts with **no code loss**, and — only if it's not confident or needs a decision — **asks
   the user clarifying questions** before proceeding). ~90% of the time AI-Solve just works; the
   ~10% it isn't sure, it asks.

We **never** auto-resolve conflicting hunks silently (theirs/ours) — that's how people lose work.
AI-Solve is an *explicit, user-initiated, AI-reasoned* merge, not a blind strategy flag.

---

## 1. Background (verified 2026-06-02)

### 1.1 What the Notify PRD already builds (and its gap)
- **CLI `push.ts` `push-on-stop`** (Notify PRD T-C3): gate-off no-op, clean-tree no-op, branch
  guard, **FF push**, **non-FF → error notification**, never-force, always-exit-0.
- **Server sandbox push** (Notify PRD T-P1/T-P2): same git flow inside the sandbox after a turn.
- **Notify settings** (`auto_push.enabled`, `auto_push.branch`, branch guard) global + per-repo.
- **THE GAP:** there is **no `git pull` before the push**, and a non-FF rejection just errors out.
  No rebase, no conflict handling, no recovery path beyond "manual pull" in a notification.

### 1.2 What this PRD adds
- A pull-before-push step in BOTH the CLI and sandbox push flows.
- A safe conflict abort + a **deep-link** phone notification.
- An **Acknowledge / AI-Solve** affordance in the chat, backed by a small server endpoint that
  drives the conversation's AI to resolve conflicts (with a question-asking escape hatch).

### 1.3 Relevant existing pieces
- Phone push + deep-link routing: `pockethands/lib/services/push_notification_service.dart`,
  `firebase_push_notification_service.dart` (FCM). Notifications can carry a payload that routes
  to a conversation.
- The conversation AI turn mechanism: `POST /api/v1/app-conversations/{id}/send-message` (used by
  the Autopilot synthesize/loop path) — the same machine can be told to resolve a conflict.
- Branch guard + no-force posture: documented in the Notify PRD §0.5 — reuse verbatim.

---

## 2. Goals & non-goals

### Goals
- **G1.** Pull-before-push (`git pull --rebase --autostash`) in both CLI + sandbox auto-push flows,
  gated by the same `auto_push.enabled` setting (no new opt-in — it's part of safe auto-push).
- **G2.** On real conflict: ABORT cleanly (no partial state, no lost commits), notify the device.
- **G3.** The notification deep-links into the exact chat; the conflict is surfaced there.
- **G4.** Two actions: **Acknowledge** and **AI-Solve**.
- **G5.** AI-Solve uses the conversation's active AI to resolve conflicts with NO code loss; asks
  clarifying questions when not confident; proceeds + pushes when resolved.
- **G6.** Never silently auto-resolve conflicting hunks; never force-push.

### Non-goals
- **NG1.** No change to the Notify settings schema beyond what's needed (pull-before-push is part of
  auto-push, not a new toggle — though a `auto_push.pull_before_push` escape hatch MAY be added,
  default ON).
- **NG2.** No new merge/PR UI (that's PRD B). This PRD is specifically the auto-push conflict path.
- **NG3.** No loop-engine changes.

---

## 3. The safe pull-before-push git flow

Applied in BOTH the CLI `push.ts` `push-on-stop` and the server sandbox push, right BEFORE the
existing `git push`. Pure git; injectable git-runner so it's unit-testable (matches Notify T-C3).

```
# Preconditions (unchanged from Notify): auto_push.enabled, clean-tree gate already passed
# (the commit was just made), branch resolved, branch guard passed.

1. git fetch <remote> <branch>                 # know the remote state
2. if local is already up-to-date or ahead (FF push possible):
       → git push <remote> <branch>            # the 90%+ happy path, unchanged
       → done (success notification per Notify)
3. else (remote moved — push would be non-FF):
       git pull --rebase --autostash <remote> <branch>
       3a. if rebase completes cleanly:
              → git push <remote> <branch>      # now FF
              → done (success notification: "pulled remote changes + pushed")
       3b. if rebase hits a CONFLICT:
              → git rebase --abort              # RESTORE the tree EXACTLY (no lost commits)
              → (autostash is automatically restored by --autostash on abort)
              → DO NOT push. DO NOT auto-resolve.
              → emit a CONFLICT signal: send a phone notification (§4) with a deep-link payload
                {kind:"git_conflict", conversation_id, repo_key, branch, remote, conflicting_files[]}
              → exit 0 (never crash the hook)
```

**Why `--rebase --autostash` + `--abort` is the safe core:** `--autostash` stashes any stray
working-tree changes before the rebase and restores them after (or on abort), and `git rebase
--abort` returns the branch to its pre-rebase state byte-for-byte. So a conflict leaves the repo
**exactly as it was before** — zero risk of lost or half-merged code. We only ever push a tree that
rebased cleanly.

**Never:** `git push --force`, `-X theirs`, `-X ours`, or any auto-resolution strategy in the hook.
Auto-strategy resolution is what silently discards work — explicitly out of scope. AI-Solve (§5) is
the ONLY path that resolves conflicts, and it's user-initiated + reasoned + reversible.

### 3.1 Settings
- Pull-before-push is part of safe auto-push — when `auto_push.enabled` is ON it is ON. Add an
  optional `auto_push.pull_before_push` escape hatch (default **true**) so a user could disable it
  if they truly want FF-only. (Most users keep it on.)
- Reuse the branch guard + no-force posture from the Notify PRD unchanged.

---

## 4. The conflict notification (deep-link to the chat)

When §3 step 3b fires, send a phone push (via the existing FCM service) of `kind = git_conflict`:
- **Title:** "Push needs a merge" / **Body:** "`<repo>` · `<branch>` — remote changed. Tap to resolve."
- **Payload:** `{conversation_id, repo_key, branch, remote, conflicting_files[]}`.
- **Tap action:** routes the app to the **exact conversation** (`conversation_id`) and shows the
  conflict surfaced inline (a conflict banner/card at the bottom of the chat — see §6).
- Respects the user's quiet-hours + per-kind toggles (reuse Notify/push settings; `git_conflict`
  is an `error`-class event so it should generally bypass min-duration but honour quiet hours per
  the existing schema).

The conflict state is persisted server-side for the conversation (so the banner survives an app
restart and the deep-link works cold): a small `conversation_conflict` record
`{conversation_id, branch, remote, conflicting_files[], created_at, status: open|resolving|resolved|acknowledged}`.

---

## 5. AI-Solve — the reasoned, no-loss conflict resolver

This is the headline. The user's mental model (verbatim): *"usually when I type into AI if there
are stuff conflicting on remote before I push I just tell it to solve any conflicts with no code
loss and it just does it gracefully so 90% of the time this should just work; on that 10% it asks
questions."* AI-Solve productises exactly that.

### 5.1 Trigger
User taps **AI-Solve** on the conflict banner (§6) → `POST /api/v1/git/ai-resolve-conflict`
`{conversation_id, branch, remote}`.

### 5.2 Server flow (`/api/v1/git/ai-resolve-conflict`)
Runs inside the conversation's existing JWT-isolated sandbox (same place the loop/agent runs):

1. **Set status `resolving`** on the conflict record; push a "AI is resolving the conflict…" event
   into the chat so the user sees activity.
2. **Re-create the conflict deterministically** so the AI has real conflict markers to reason over:
   `git fetch <remote> <branch>` then `git merge <remote>/<branch>` (NOT rebase here — a merge
   leaves `<<<<<<< / ======= / >>>>>>>` markers in the working tree, which is exactly what the AI
   resolves). If the merge is clean (race: remote settled) → commit + push + status `resolved` +
   success event. Done.
3. **Build the AI turn.** Inject a SYSTEM-style instruction into the conversation (a user-turn via
   `send-message` with `run:true`) that says, precisely:
   - "The repo is mid-merge with conflicts in: `<files>`. Resolve EVERY conflict marker so the
     result preserves BOTH sides' intent with **NO CODE LOSS**. Do not delete anyone's work to
     make the conflict go away. Prefer a union that keeps both behaviours when they don't truly
     contradict. **If a conflict is a genuine either/or decision, or you are NOT confident you can
     resolve it without losing intended behaviour, STOP and ask the user a specific question via
     the `ask_user_question` tool — do not guess.** When (and only when) all markers are resolved
     and you're confident, run the verification (build/test if cheap), `git add -A`, commit with a
     clear merge message, and end with the marker `GIT_AI_RESOLVE_OK`. If you need the user, end
     with `GIT_AI_RESOLVE_QUESTION`."
4. **Watch the event stream** for the terminal marker (reuse the Autopilot runner's marker-watching
   pattern from `ralph_runner_openhands.sh`):
   - `GIT_AI_RESOLVE_OK` → the AI resolved + committed. Server then does the SAFE push: `git push
     <remote> <branch>` (FF now, since we merged remote in). On success → status `resolved` +
     success notification ("AI resolved the conflict and pushed to `<branch>`"). On any push
     failure → status `open` again + error notification (never force).
   - `GIT_AI_RESOLVE_QUESTION` → the AI asked a question (surfaced through the normal chat
     question flow). Leave status `resolving`; the user answers in chat; the same turn continues
     and eventually ends `OK`. (Cap question rounds like the loop does.)
   - Idle/total timeout or the AI gives up → `git merge --abort` (restore tree), status `open`,
     error notification "AI couldn't resolve safely — needs manual merge." NOTHING pushed, nothing lost.
5. **Abort safety:** at every failure/timeout, `git merge --abort` returns the tree to its
   pre-merge state. We only push after a confident `OK` + committed resolution.

### 5.3 Why this is safe (the analysis the user asked for)
- **No silent strategy resolution.** We never pass `-X ours/theirs`. The AI reasons per-hunk.
- **No-code-loss is an explicit instruction + a verification gate.** The AI is told not to delete
  work and (where cheap) to build/test before declaring success.
- **Confidence escape hatch.** The AI MUST ask rather than guess on genuine either/or conflicts —
  this is the 10% case, handled by a real question to the user, not a coin-flip.
- **Always reversible until push.** `git merge --abort` on any non-OK outcome. The remote is only
  ever updated by a plain FF push of a confidently-resolved, committed tree. No force-push.
- **Human-in-the-loop on demand.** Acknowledge lets the user opt out entirely and resolve by hand.

> **Recommendation (agreeing with the user, with a guardrail):** yes, AI-Solve is the right
> solution and matches how the user already works manually. The one guardrail I'm adding is the
> explicit **verification gate + mandatory question-on-uncertainty** so the 90%-just-works path
> can't quietly become a 10%-lost-work path. This is fully fleshed out above.

---

## 6. Flutter: the conflict banner + actions

- A **conflict banner/card** at the bottom of the chat (above the composer) when the conversation
  has an `open` conflict record (fetched via `GET /api/v1/git/conflict?conversation_id=…`, or
  pushed via the events stream / FCM deep-link).
  - Copy: "⚠️ Push blocked — remote `<branch>` changed. Conflicts in `<N>` files."
  - Expand to list `conflicting_files`.
  - **Two buttons:** **Acknowledge** (→ `POST /api/v1/git/conflict/acknowledge` → status
    `acknowledged`, banner dismisses; user resolves manually) and **AI-Solve** (→
    `POST /api/v1/git/ai-resolve-conflict`, banner shows a "resolving…" state; resolves into the
    normal chat flow; if the AI asks a question it appears as a normal chat question).
- **Deep-link:** an FCM `git_conflict` tap routes to `ChatScreen(conversationId)` with the banner
  already shown (reuse `push_notification_service.dart` routing; add the `git_conflict` payload case).
- States: `open` (both buttons), `resolving` (spinner + "AI is resolving…", AI-Solve disabled),
  `resolved` (success toast, banner clears), `acknowledged` (cleared).
- NEW `pockethands/lib/features/conversations/git_conflict_banner.dart` (key `git-conflict-banner`).
- NEW typed methods on `git_ops_api.dart` (from PRD B) OR a small `conflict_api.dart`:
  `getConflict`, `acknowledgeConflict`, `aiResolveConflict`.

---

## 7. Server endpoints (NEW, additive overlay — WSL rebuild)
| Endpoint | Body | Action |
|---|---|---|
| `GET /api/v1/git/conflict` | `?conversation_id` | Return the open conflict record (or none). |
| `POST /api/v1/git/conflict/acknowledge` | `{conversation_id}` | Mark `acknowledged`; clear banner. |
| `POST /api/v1/git/ai-resolve-conflict` | `{conversation_id, branch, remote}` | Run the §5.2 AI-Solve flow; push on confident resolution; never force; abort-on-failure. |

Plus the conflict-record persistence (§4) and the `git_conflict` push kind (§4).

---

## 8. Tasks

> **HARD ORDER:** do NOT begin until the GoCode Notify Enhancement PRD has shipped — Phase 1 edits
> the `push.ts` / sandbox-push files that PRD creates. Python = overlay; human triggers WSL rebuild.

### Phase 0 — OpenCode runtime config writer (one-liner installs on Claude + Cursor + OpenCode)

> **Why:** the one-liner installer (`tools/gocode-notify/src/setup.ts`) already DETECTS OpenCode
> (`~/.config/opencode` or `~/.opencode`) but its writer is a no-op stub (`pendingConfigWriter` →
> "config writer not yet implemented"). So today only Claude Code + Cursor get configured. This phase
> adds a real OpenCode writer so `npx @trygocode/notify setup` configures ALL THREE installed runtimes
> simultaneously, at parity. Independent of the pull-before-push work — can ship first.
>
> **OpenCode integration model (verified 2026-06-03 against opencode.ai/docs):**
> - **MCP server** → the `mcp` key in `~/.config/opencode/opencode.json`. OpenCode's shape is
>   DIFFERENT from Claude/Cursor: `"gocode-notify": { "type": "local", "command": ["npx","-y","@trygocode/notify","mcp"], "enabled": true }`.
>   Note `command` is a single ARRAY (binary + args), and there is a `type` + `enabled` field.
> - **Auto-ping on turn-finished** → OpenCode has NO stop-hook command array. Instead it uses a
>   plugin that subscribes to the **`session.idle`** event (the OpenCode equivalent of Cursor `stop` /
>   Claude `Stop`; fired when a session goes idle). Plugins live in `~/.config/opencode/plugin/`
>   (singular `plugin/` is canonical; `plugins/` also accepted). A plugin exports an async factory
>   returning `{ event: async ({ event }) => { if (event.type === "session.idle") { … } } }`.
> - **Detector** already probes both config dirs — no detector change needed.

- [ ] **T-OC1 — `src/opencode.ts` writer (parity with `cursor.ts`).** Add `writeOpenCodeConfig(runtime?, opts?): Promise<ConfigWriteResult>` and `uninstallOpenCodeConfig(opts?): Promise<UninstallResult>`. It must, idempotently and MERGE-not-clobber: (1) merge our MCP entry into `opencode.json`'s `mcp` map using OpenCode's `{ type:"local", command:["npx","-y","@trygocode/notify","mcp"], enabled:true }` shape (preserve the user's other `mcp` servers + top-level keys; replace ours in place on re-run); (2) write the `session.idle` plugin to `~/.config/opencode/plugin/gocode-notify.js` that shells out to `gocode-notify on-stop --source opencode --dedupe-key opencode-idle || true` (fire-and-forget, `|| true`, never blocks; identify it with the same stable markers so uninstall is surgical); (3) write the on-demand rule/skill if OpenCode supports one (else skip gracefully). Resolve the config dir from whichever of `~/.config/opencode` / `~/.opencode` the detector found. NEVER throw — return a `ConfigWriteResult`. Reuse `buildRuleContent` + the shared `on-stop` dispatcher so behaviour stays in lockstep with Claude/Cursor. Zero runtime deps (Node built-ins only).
- [ ] **T-OC2 — wire it into `setup.ts`.** Add `OPENCODE_RUNTIME_NAME` and route it in `defaultConfigWriter` (alongside Claude → `writeClaudeConfig`, Cursor → `writeCursorConfig`). Remove OpenCode from the `pendingConfigWriter` fall-through. Add it to the uninstall dispatcher too.
- [ ] **T-OC3 — tests (mirror `cursor.test.ts` / `claude.test.ts`).** Against a fixture HOME: fresh install writes `opencode.json` `mcp.gocode-notify` with the correct OpenCode shape + the `plugin/gocode-notify.js` file containing the `session.idle` + `on-stop --source opencode` command; MERGE preserves a pre-existing user `mcp` server + unrelated top-level keys; re-run is idempotent (no dupes); uninstall removes EXACTLY our `mcp` entry + our plugin file and nothing else; malformed `opencode.json` surfaces as a write failure (not a clobber). Add a `setup.ts` test asserting all three runtimes (Claude+Cursor+OpenCode) configured in one `setup()` run when all three fixture dirs exist.
- [ ] **T-OC4 — docs.** Update `tools/gocode-notify/README.md` to list OpenCode as a fully-supported runtime (remove any "Claude + Cursor only" wording), and document the `session.idle` plugin mechanism in one line. Update the package description if it enumerates runtimes.

### Phase 1 — Pull-before-push in the auto-push flows
- [ ] Extend CLI `push.ts` `push-on-stop` with the §3 flow (`fetch` → FF push OR `pull --rebase --autostash` → push, on conflict `rebase --abort` + emit `git_conflict` signal). Inject the fake git runner; unit tests: FF-still-works, remote-moved-clean-rebase-then-push, remote-moved-conflict→abort+signal+no-push+exit0, never-force. Add `auto_push.pull_before_push` (default true) gate.
- [ ] Extend the server sandbox push (Notify T-P1) with the same §3 flow. Pytest with fake git + temp repo: same matrix + isolation. On conflict, persist the §4 `conversation_conflict` record + enqueue the `git_conflict` push.

### Phase 2 — Conflict record + notification
- [ ] Add the `conversation_conflict` persistence model + `GET /api/v1/git/conflict` + `POST /api/v1/git/conflict/acknowledge` (overlay). Add the `git_conflict` push kind to the push/notify schema (error-class, honours quiet hours). Pytest: record lifecycle, isolation, acknowledge.
- [ ] Wire the FCM `git_conflict` notification with the deep-link payload (`conversation_id`, files). Verify (test) the payload shape the app expects.

### Phase 3 — AI-Solve endpoint
- [ ] Add `POST /api/v1/git/ai-resolve-conflict` implementing §5.2: re-create the merge, inject the resolution instruction as a conversation turn, watch for `GIT_AI_RESOLVE_OK` / `GIT_AI_RESOLVE_QUESTION`, push on OK (FF, never force), `merge --abort` on any failure/timeout, status transitions + notifications. Pytest with a stubbed conversation runner: clean-merge-race→resolved; OK-marker→push; QUESTION-marker→stays resolving; timeout→abort+open+no-push. Verify NO force-push and tree restored on abort.

### Phase 4 — Flutter conflict UI
- [ ] Add `git_conflict_banner.dart` (states open/resolving/resolved/acknowledged) + the conflict API methods. Mount in `chat_screen.dart` when an open conflict exists. Widget tests: both buttons, resolving state disables AI-Solve, resolved clears.
- [ ] Add the `git_conflict` deep-link case to `push_notification_service.dart` routing → opens the chat with the banner. Widget/integration test the deep-link routing.

### Phase 5 — Docs + gate
- [ ] `/docs` summary `GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE.md` (the safe git flow, the abort-safety analysis, AI-Solve's no-loss + question-on-uncertainty design, endpoints). Update the deploy runbook + the Notify docs (cross-reference). 
- [ ] Final gate: CLI unit tests + Python pytest green; `flutter analyze` clean + `flutter test` green; manual-smoke runbook step: enable auto-push, make a conflicting remote change, finish a turn → verify clean abort (no lost commits) + phone notification → tap → chat banner → AI-Solve resolves (or asks) → pushes; verify `git reflog`/tree integrity after a forced-timeout abort.

---

## 9. Acceptance criteria
- **A1.** Auto-push does `pull --rebase --autostash` before push; the FF happy path is unchanged.
- **A2.** A real conflict ABORTS cleanly — `git status` clean, no lost commits (verified via reflog) — and pushes NOTHING.
- **A3.** A conflict sends a phone notification that deep-links into the exact chat with a conflict banner.
- **A4.** The banner offers **Acknowledge** (manual) and **AI-Solve**.
- **A5.** AI-Solve resolves with no code loss in the common case; asks the user a question when not confident; pushes only after a confident, committed resolution.
- **A6.** No force-push anywhere; no silent theirs/ours strategy; tree restored on any AI-Solve failure/timeout.
- **A7.** CLI tests + pytest green; `flutter analyze` clean + `flutter test` green.
- **A8.** (Phase 0) `npx @trygocode/notify setup` configures OpenCode when installed — writes the
  `opencode.json` `mcp.gocode-notify` entry (OpenCode `{type:"local",command:[...],enabled:true}` shape)
  + a `session.idle` plugin that fires `on-stop --source opencode`. With all three runtimes present, one
  `setup()` run configures Claude Code + Cursor + OpenCode. Uninstall removes exactly our entries. Idempotent.

## 10. Risks & mitigations
- **R1 — AI-Solve loses code.** Mitigated by: explicit no-loss instruction, verification gate, mandatory question-on-uncertainty, `merge --abort` on any non-OK outcome, push only after confident commit, never force.
- **R2 — Hook crashes / hangs.** Always `exit 0`; idle/total watchdog timeouts; abort on timeout.
- **R3 — Depends on Notify PRD files.** HARD-ordered after Notify; Phase 1 explicitly edits Notify-created files.
- **R4 — Editing live WSL Python.** Overlay-only; human triggers rebuild.
- **R5 — Notification spam.** `git_conflict` honours quiet hours + is one-per-conflict (deduped on the record).

## 11. Rollback
- Additive. Disabling `auto_push.pull_before_push` reverts to FF-only (Notify's original behaviour).
- Removing the AI-Solve endpoint + banner reverts to "abort + notify, resolve manually". No data loss.

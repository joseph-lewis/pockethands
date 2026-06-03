# GoCode Notify — Pull-Before-Push & AI-Solve Conflict Resolution

> Architecture summary for the **safe pull-before-push** auto-push flow and the
> **AI-Solve** reasoned conflict resolver, shipped on top of the GoCode Notify
> auto-push feature. This is the durable reference doc; the build spec lives in
> [`GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE_PRD_2026-06-02.md`](./GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE_PRD_2026-06-02.md)
> and the auto-push base it extends is documented in
> [`GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md`](./GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md).

---

## 1. The gap this closes

The base auto-push feature (every prompt → commit + `git push`, opt-in, branch
guard, FF-only, never force) had one hole: on a **non-fast-forward rejection** it
just sent an `error` notification and stopped. No pull, no rebase, no conflict
recovery beyond "go pull it yourself."

This feature closes the gap so "every prompt = safe pull + push" works in the
~90% no-conflict case, and the ~10% conflict case is handled **without ever
losing code**:

1. **Pull-before-push.** Before the auto-push, learn the remote state and — only
   if the remote moved — `git pull --rebase --autostash`. Clean → push.
2. **Safe conflict abort.** On a real conflict, `git rebase --abort` (tree
   restored byte-for-byte, nothing lost), then send a **deep-link phone
   notification** that routes the user to the exact chat with the conflict
   surfaced.
3. **Two in-app recovery actions: Acknowledge** (dismiss; resolve manually) and
   **AI-Solve** (the conversation's AI resolves the conflict with no code loss,
   asking the user only when it isn't confident).

We **never** silently auto-resolve hunks (`-X theirs`/`-X ours`) and we **never**
force-push. AI-Solve is the only path that resolves conflicts, and it is
user-initiated, AI-reasoned, and reversible until the final FF push.

---

## 2. The safe pull-before-push git flow (PRD §3)

Applied in **both** the CLI `push-on-stop` (dev machine, P1) and the server
sandbox push (P2), right before the existing `git push`. Pure git via an
injectable runner, so it's fully unit-testable.

```
# Preconditions (unchanged): auto_push.enabled, clean-tree gate passed
# (the commit was just made), branch resolved, branch guard passed.

1. git fetch <remote> <branch>                  # learn the remote state
2. if FF push is possible (local up-to-date or ahead):
       → git push <remote> <branch>             # the 90%+ happy path, unchanged
       → success notification
3. else (remote moved — push would be non-FF):
       git pull --rebase --autostash <remote> <branch>
       3a. rebase clean:
              → git push <remote> <branch>       # now FF
              → success notification ("pulled remote changes + pushed")
       3b. rebase CONFLICT:
              → git rebase --abort               # restore the tree EXACTLY
              → (--autostash restores stray changes on abort)
              → DO NOT push. DO NOT auto-resolve.
              → emit a git_conflict signal: deep-link push (§4) with
                {kind:"git_conflict", conversation_id, repo_key, branch,
                 remote, conflicting_files[]}
              → exit 0 (never crash the hook)
```

**Why this is the safe core:** `--autostash` stashes any stray working-tree
changes before the rebase and restores them after (or on abort); `git rebase
--abort` returns the branch to its pre-rebase state byte-for-byte. A conflict
therefore leaves the repo **exactly as it was** — zero risk of lost or
half-merged code. We only ever push a tree that rebased cleanly.

**Never:** `git push --force`, `-X theirs`, `-X ours`, or any auto-resolution
strategy in the hook.

### 2.1 Settings (PRD §3.1)

Pull-before-push is part of safe auto-push: when `auto_push.enabled` is ON it is
ON. An escape hatch `auto_push.pull_before_push` (default **true**) lets a user
fall back to FF-only behaviour (no `fetch` / `pull --rebase` step — a non-FF push
just errors as before). The branch guard + no-force posture are reused from the
base auto-push feature unchanged.

The CLI emits a `"conflict-aborted"` `PushOutcome` for the §3 step 3b case
(remote moved, rebase conflict → aborted, tree restored, NOT pushed, signal
sent). The implementation lives in `tools/gocode-notify/src/push.ts`
(`pushOnStop`, gated on `autoPush.pull_before_push !== false`).

---

## 3. The conflict notification (deep-link to the chat) (PRD §4)

When §3 step 3b fires, a phone push of `kind = git_conflict` is sent via the
existing FCM dispatcher:

- **Title/Body:** "Push needs a merge" / "`<repo>` · `<branch>` — remote changed.
  Tap to resolve."
- **Payload (`data`):** `{conversation_id, repo_key, branch, remote,
  conflicting_files[]}`.
- **Tap action:** routes the app to the **exact conversation**
  (`conversation_id`); the conflict banner surfaces inline (§5).
- **Class:** `git_conflict` is an **error-class** event (dispatcher
  `CONFLICT_KINDS = {"git_conflict"}`), so it generally bypasses the
  min-duration gate but **honours quiet hours** per the existing push schema.

The conflict is **persisted server-side** so the banner survives an app restart
and the cold deep-link works: a `conversation_conflicts` record
`{conversation_id, branch, remote, conflicting_files[], created_at, status}`
where `status ∈ {open, resolving, resolved, acknowledged}`
(`CONFLICT_STATUSES`).

---

## 4. AI-Solve — the reasoned, no-loss conflict resolver (PRD §5)

The headline. It productises how the user already works manually: *"I tell the
AI to solve the conflicts with no code loss and it does it gracefully ~90% of the
time; the other ~10% it asks."*

### 4.1 Trigger
User taps **AI-Solve** on the conflict banner →
`POST /api/v1/git/ai-resolve-conflict {conversation_id, branch, remote}`. Runs
inside the conversation's existing JWT-isolated sandbox.

### 4.2 Server flow (`ai_resolve.py`)
1. **Status → `resolving`** on the conflict record; push an "AI is resolving the
   conflict…" event into the chat.
2. **Re-create the conflict deterministically** so the AI has real markers to
   reason over: `git fetch <remote> <branch>` then `git merge <remote>/<branch>`
   (a **merge**, not rebase — a merge leaves `<<<<<<< / ======= / >>>>>>>`
   markers in the tree). If the merge is clean (race: remote settled) → commit +
   FF push + status `resolved`. Done, no AI turn.
3. **Inject the resolution instruction** as a conversation turn
   (`build_resolution_instruction`): resolve EVERY marker preserving BOTH sides'
   intent with **no code loss**; prefer a union when sides don't truly
   contradict; **on a genuine either/or or any uncertainty, STOP and ask the user
   a specific question — do not guess.** When (and only when) all markers are
   resolved and the AI is confident, it verifies (build/test if cheap),
   `git add -A`, commits, and ends with `GIT_AI_RESOLVE_OK`. If it needs the
   user, it ends with `GIT_AI_RESOLVE_QUESTION`.
4. **Watch the event stream** for the terminal marker:
   - `GIT_AI_RESOLVE_OK` → SAFE push (`git push`, FF, **never** `--force`).
     Success → status `resolved` + success notification. Push failure → status
     `open` + error notification (never force, do not abort the committed work).
   - `GIT_AI_RESOLVE_QUESTION` → the AI asked a question (surfaced in the normal
     chat flow). Status stays `resolving`; the user answers in chat and the turn
     continues to `OK`.
   - No marker (idle/total timeout or the AI gives up) → `git merge --abort`
     (restore the tree byte-for-byte), status `open`, error notification.
     Nothing pushed, nothing lost.

### 4.3 Why this is safe (the abort-safety analysis)
- **No silent strategy resolution.** Never `-X ours/theirs`; the AI reasons
  per-hunk.
- **No-code-loss is an explicit instruction + a verification gate.** The AI is
  told not to delete work and (where cheap) to build/test before declaring
  success.
- **Confidence escape hatch.** The AI MUST ask rather than guess on genuine
  either/or conflicts — the 10% case, handled by a real question, not a
  coin-flip.
- **Always reversible until push.** `git merge --abort` on any non-OK outcome
  restores the pre-merge tree; the remote is only ever updated by a plain FF push
  of a confidently-resolved, committed tree. **No force-push** — the only push
  the module issues is `git push <remote> <branch>`.
- **Human-in-the-loop on demand.** Acknowledge lets the user opt out and resolve
  by hand.

---

## 5. Flutter: the conflict banner + deep-link (PRD §6)

- **`git_conflict_banner.dart`** — a banner at the bottom of the chat (above the
  composer) shown when the conversation has an `open`/`resolving` conflict.
  - Stable keys: `git-conflict-banner`, `git-conflict-acknowledge`,
    `git-conflict-ai-solve`, `git-conflict-files`.
  - States: `open` (both buttons), `resolving` (spinner + "AI is resolving…",
    AI-Solve disabled), `resolved` (clears), `acknowledged` (clears).
  - Mounted in `chat_screen.dart` via a host that fetches the persisted conflict.
- **Conflict API methods** on `git_ops_api.dart`: `getConflict`,
  `acknowledgeConflict`, `aiResolveConflict`.
- **Deep-link:** an FCM `git_conflict` tap routes to `ChatScreen(conversationId)`
  (handled in `push_notification_service.dart`); the already-mounted banner host
  fetches the persisted `conversation_conflict` and surfaces it. No special
  payload threading needed beyond `conversation_id`.

---

## 6. Server endpoints + persistence (PRD §7)

| Endpoint | Body | Action |
|---|---|---|
| `GET /api/v1/git/conflict` | `?conversation_id` | Return the open conflict record (or none). |
| `POST /api/v1/git/conflict/acknowledge` | `{conversation_id}` | Mark `acknowledged`; clear the banner. 404 if no conflict. |
| `POST /api/v1/git/ai-resolve-conflict` | `{conversation_id, branch, remote}` | Run the §4 AI-Solve flow; push on confident resolution; never force; abort-on-failure. 503 if no AI-Solve runtime configured. |

- Router: `conflict_routes.py` (`conflict_router`, prefix `/api/v1/git`), mounted
  on the app factory alongside `notify_routes`. Identity = the auth-resolved
  `user_id` (same dual `gck_`/JWT dependency); all reads/writes are owner-scoped.
- Persistence: `ConversationConflict` (`conversation_conflicts` table) in
  `models.py`, auto-created by the existing per-user metadata create-all.
- Push kind: `git_conflict` added to the dispatcher's `CONFLICT_KINDS`
  (error-class, honours quiet hours); shaped by `conflict_push.py`.

---

## 7. Deploy runbook addendum — WSL rebuild + new endpoints

> The authoritative living deploy runbook is
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 ("Drop
> patches into `.pockethands-patches/v0/`, rebuild image, restart") — outside
> this repo. This section is the in-repo addendum the next WSL rebuild folds in.
> Same overlay-only / human-triggers-rebuild rule as every other Notify feature.

**WSL-only rule (AGENTS.md rule 1):** the Python overlay is committed under
`.pockethands-patches/v0/...`. The loop NEVER ssh-edits live server files. A
human triggers the WSL rebuild; the Dockerfile already `COPY`s the overlay over
the upstream tree at build time.

### 7.1 New / changed overlay files to ship (server)
```
.pockethands-patches/v0/openhands/server/push/sandbox_push.py    # P2 §3 pull-before-push flow
.pockethands-patches/v0/openhands/server/push/conflict_push.py   # git_conflict FCM push shaping
.pockethands-patches/v0/openhands/server/push/conflict_routes.py # the 3 §7 endpoints
.pockethands-patches/v0/openhands/server/push/ai_resolve.py      # the §5 AI-Solve flow
.pockethands-patches/v0/openhands/server/push/models.py          # + ConversationConflict table
.pockethands-patches/v0/openhands/server/push/dispatcher.py      # + git_conflict in CONFLICT_KINDS
.pockethands-patches/v0/openhands/app_server/app.py              # include_router(conflict_router)
```
Tests (run WSL-side or in any env with SQLAlchemy/FastAPI) live under
`.pockethands-patches/v0/tests/push/`.

### 7.2 New table (additive)
- `conversation_conflicts` — the §4 conflict record. Additive; no migration of
  existing data. Rollback = stop mounting `conflict_router` + stop reading the
  new keys (reverts to "abort + error notification, resolve manually").

### 7.3 New endpoints (smoke after rebuild, single-user)
```
GET  /api/v1/git/conflict?conversation_id=<id>
POST /api/v1/git/conflict/acknowledge      {conversation_id}
POST /api/v1/git/ai-resolve-conflict       {conversation_id, branch, remote}
```

### 7.4 CLI (dev machine)
`tools/gocode-notify/src/push.ts` ships with the package; no server rebuild
needed. Released via the normal `@trygocode/notify` publish path.

---

## 8. File map

| Area | Path |
|---|---|
| CLI pull-before-push | `tools/gocode-notify/src/push.ts` |
| Server P2 push flow | `.pockethands-patches/v0/openhands/server/push/sandbox_push.py` |
| Conflict record / table | `.pockethands-patches/v0/openhands/server/push/models.py` |
| Conflict endpoints | `.pockethands-patches/v0/openhands/server/push/conflict_routes.py` |
| AI-Solve flow | `.pockethands-patches/v0/openhands/server/push/ai_resolve.py` |
| git_conflict FCM push | `.pockethands-patches/v0/openhands/server/push/conflict_push.py` |
| Push kind registration | `.pockethands-patches/v0/openhands/server/push/dispatcher.py` |
| Router mount | `.pockethands-patches/v0/openhands/app_server/app.py` |
| App banner | `pockethands/lib/features/conversations/git_conflict_banner.dart` |
| App banner host / mount | `pockethands/lib/features/conversations/chat_screen.dart` |
| App conflict API | `pockethands/lib/services/git_ops_api.dart` |
| App deep-link routing | `pockethands/lib/services/push_notification_service.dart` |

---

## 9. Acceptance mapping (PRD §9)
- **A1** Auto-push does `pull --rebase --autostash` before push; FF happy path
  unchanged. ✔ (§2)
- **A2** A real conflict ABORTS cleanly (tree restored, no lost commits) and
  pushes nothing. ✔ (§2 step 3b)
- **A3** A conflict sends a phone notification that deep-links into the exact
  chat with a conflict banner. ✔ (§3, §5)
- **A4** The banner offers **Acknowledge** + **AI-Solve**. ✔ (§5)
- **A5** AI-Solve resolves with no code loss in the common case; asks when not
  confident; pushes only after a confident, committed resolution. ✔ (§4)
- **A6** No force-push anywhere; no silent theirs/ours; tree restored on any
  AI-Solve failure/timeout. ✔ (§2, §4.3)
- **A7** CLI tests + pytest green; `flutter analyze` clean + `flutter test`
  green. ✔ (final gate)

---

*Build spec: `docs/GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE_PRD_2026-06-02.md`.
Auto-push base: `docs/GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md`.*

# Pull-Before-Push + AI-Solve — Final Gate Acceptance

> **Final gate** for `GOCODE_NOTIFY_PULL_BEFORE_PUSH_AND_AI_SOLVE_PRD_2026-06-02.md`
> (`.ralph/prd.md` §8 Phase 5). Run unattended by Ralph **iter-013** on
> 2026-06-03. PRD acceptance criteria: §9 **A1–A8**.
>
> This report records the **automated gates** (Ralph ran them — all green) and
> the **deferred manual-smoke runbook** (human-only: needs the live WSL server,
> a real OAuth-signed-in phone app, and a conflicting remote change). Per the
> standing guardrail, the manual smoke is DEFERRED to a human with WSL access;
> everything Ralph *can* verify automatically is verified below.

---

## 1. Automated gates — all green ✅

| Gate | Command (from repo root) | Result |
|---|---|---|
| **CLI unit tests** | `cd tools/gocode-notify && npm test` | **304 passed, 0 failed, 3 skipped** |
| **Python pytest** (this PRD) | `.venv-ralph/bin/python -m pytest .pockethands-patches/v0/tests/push/test_sandbox_push.py .../test_conversation_conflict.py .../test_git_conflict_push.py .../test_ai_resolve.py -q` | **96 passed** |
| **flutter analyze** | `cd pockethands && flutter analyze lib/features/conversations/git_conflict_banner.dart lib/services/push_notification_service.dart <tests>` | **No issues found** (ran in 3.6s) |
| **flutter test** (this PRD) | `cd pockethands && flutter test test/features/conversations/git_conflict_banner_test.dart test/push_notification_git_conflict_decoder_test.dart --timeout=30s` | **17 passed** (All tests passed!) |

These cover the implemented surface of the PRD:

- **§3 safe pull-before-push** (`fetch` → FF push, or `pull --rebase --autostash`
  → push, on conflict `rebase --abort` + emit `git_conflict` signal, never force):
  CLI `push.test.ts` + server `test_sandbox_push.py`. **A1, A2, A6.**
- **§4 conflict record + notification** (`conversation_conflict` model,
  `GET /git/conflict`, `POST /git/conflict/acknowledge`, `git_conflict` push kind,
  error-class + quiet-hours): `test_conversation_conflict.py`,
  `test_git_conflict_push.py`. **A3.**
- **§5 AI-Solve** (`POST /git/ai-resolve-conflict`: clean-merge-race→resolved,
  `GIT_AI_RESOLVE_OK`→push, `GIT_AI_RESOLVE_QUESTION`→stays resolving,
  timeout→`merge --abort`+open+no-push; **no force-push, tree restored on abort**):
  `test_ai_resolve.py`. **A5, A6.**
- **§6 Flutter conflict banner + deep-link** (states open/resolving/resolved/
  acknowledged, both buttons, AI-Solve disabled while resolving, `git_conflict`
  FCM deep-link routes to the exact chat): `git_conflict_banner_test.dart`,
  `push_notification_git_conflict_decoder_test.dart`. **A4.**
- **§Phase-0 OpenCode runtime writer** (one-liner installer configures
  Claude + Cursor + OpenCode at parity; uninstall surgical; idempotent):
  `opencode.test.ts`, `setup.test.ts`, `uninstall.test.ts`. **A8.**

### Note on 3 pre-existing Python failures (NOT regressions)

A full `pytest .pockethands-patches/v0/tests/push/` run reports **413 passed,
3 failed, 3 skipped**. The 3 failures are:

- `test_payload_contract.py::test_decoder_port_accepts_each_documented_alias`
- `test_routes_isolation.py::test_user_a_cannot_unregister_user_b_token`
- `test_token_cleanup.py::test_unregister_then_register_creates_a_fresh_row`

All three are device-token / payload-decoder tests belonging to the **predecessor
Notify Enhancement PRD**, not this PRD. They were **confirmed failing at the
pre-PRD base commit `8139fd9`** (verified in a detached worktree at that commit —
identical 3 failures), so this PRD introduced **zero Python regressions**. They
should be triaged under the Notify Enhancement PRD's own gate, not here.
**A7** is satisfied for this PRD's scope (CLI + this PRD's pytest + flutter green).

---

## 2. Manual-smoke runbook — DEFERRED (human-only) ⏸

> **DEFERRED — needs a human with WSL access + a real OAuth-signed-in phone app
> + the ability to make a conflicting remote change.** Ralph cannot run this
> unattended: it requires the live server, a real device receiving FCM, and a
> second clone pushing a conflicting commit. Do this on the dev machine + phone.
> Proves PRD §9 **A2, A3, A4, A5, A6** end-to-end on real infra.

### Prerequisites
- [ ] Server deployed with the `v0` overlay rebuilt **after this PRD landed**.
      Probe (expect `401`, not `404`):
      ```sh
      curl -s -o /dev/null -w '%{http_code}\n' https://oh.jeltechsolutions.com/api/v1/git/conflict
      ```
- [ ] A test repo with `origin`, on a **non-protected feature branch** (branch
      guard blocks `main`/`master`). E.g. `smoke/conflict-test`.
- [ ] `gocode-notify` installed + paired on the dev machine; the phone app
      signed in (real OAuth — human-only) with notifications enabled.
- [ ] `auto_push.enabled = true` for that repo; `auto_push.pull_before_push`
      left at its default (**true**).
- [ ] A **second clone** of the same repo (or another contributor) you can use to
      push a conflicting commit to the same branch.

### S1 — Clean abort on a real conflict (no lost commits)  → A2, A6
1. [ ] In the test repo, edit `foo.txt` line 1 locally and finish a Cursor/Claude
       turn so auto-push commits + tries to push.
2. [ ] BEFORE that, from the second clone, commit a **conflicting** change to the
       same `foo.txt` line 1 and push it to `origin/<branch>` so the remote moved.
3. [ ] Capture `git rev-parse HEAD` and `git reflog -n 5` **before** the turn.
4. [ ] Finish the turn. The stop hook does `fetch` → non-FF → `pull --rebase
       --autostash` → **conflict** → `rebase --abort`. Verify:
       - [ ] `git status` is **clean** (no rebase in progress, no conflict markers).
       - [ ] `git rev-parse HEAD` **unchanged** from step 3; `git reflog` shows the
             aborted rebase returned to the exact pre-rebase commit (**no lost commits**).
       - [ ] **Nothing was pushed** (`git rev-parse origin/<branch>` still the
             conflicting remote commit, not your local one).
       - [ ] The hook exited `0` (did not crash the turn).

### S2 — Conflict notification deep-links into the exact chat  → A3, A4
5. [ ] The phone receives a **"Push needs a merge"** notification
       (`<repo> · <branch> — remote changed. Tap to resolve.`), honouring quiet
       hours, one-per-conflict (deduped on the record).
6. [ ] **Tap it** → the app opens `ChatScreen(conversationId)` for the exact
       conversation, with the **conflict banner** shown above the composer:
       "⚠️ Push blocked — remote `<branch>` changed. Conflicts in `<N>` files."
7. [ ] Expand the banner → it lists the conflicting files. Both **Acknowledge**
       and **AI-Solve** buttons are present.
8. [ ] Kill + reopen the app, deep-link again → the banner is still there
       (record persisted server-side; `GET /git/conflict` returns the open record).

### S3 — AI-Solve resolves with no code loss (or asks)  → A5, A6
9. [ ] Tap **AI-Solve**. Banner enters **resolving** (spinner, AI-Solve disabled);
       a "AI is resolving the conflict…" event appears in chat.
10. [ ] The AI re-creates the merge (`fetch` + `merge <remote>/<branch>`), resolves
        every marker preserving **both** sides, verifies, commits, ends
        `GIT_AI_RESOLVE_OK` → server does a plain **FF `git push`** (never force).
        - [ ] Banner → **resolved**, success toast; "AI resolved the conflict and
              pushed to `<branch>`" notification.
        - [ ] Inspect the merge commit — **no one's work was deleted** (union/both-sides).
        - [ ] `git rev-parse origin/<branch>` now includes both changes; **no
              `--force` and no `-X theirs|ours`** anywhere (`git reflog` shows a
              normal push).
11. [ ] **Question path:** force a genuine either/or conflict. The AI ends
        `GIT_AI_RESOLVE_QUESTION` → status stays **resolving**, the question appears
        as a normal chat question, nothing is pushed. Answer it → the turn continues
        and finishes `OK` → pushes.
12. [ ] **Acknowledge path:** on a fresh conflict, tap **Acknowledge** →
        `POST /git/conflict/acknowledge` → status `acknowledged`, banner dismisses;
        nothing pushed; you resolve manually.

### S4 — Forced-timeout abort restores the tree  → A6
13. [ ] Trigger AI-Solve and force it to time out (idle/total watchdog) or make it
        give up. Verify:
        - [ ] Server ran `git merge --abort` → `git status` clean, no conflict markers.
        - [ ] `git reflog` / `git rev-parse HEAD` show the tree restored to the exact
              pre-merge state — **no lost commits, nothing half-merged**.
        - [ ] Status returned to **open**; an "AI couldn't resolve safely — needs
              manual merge" notification was sent; **nothing pushed**.

> When you run this, save the evidence (terminal `git log`/`git reflog`,
> screenshots of the notification + banner + resolved state) as a companion
> report under `docs/test-reports/` and tick the boxes above.

---

## 3. Verdict

- **Automated gates: PASS** (CLI 304, this-PRD pytest 96, flutter analyze clean,
  flutter test 17). No regressions introduced by this PRD (3 unrelated Notify-PRD
  failures pre-date base `8139fd9`).
- **Manual smoke: DEFERRED** to a human with WSL + phone + conflicting-remote
  access (checklist above). This is the only part the unattended loop cannot run.
</content>

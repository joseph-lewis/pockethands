# GoCode Notify Auto-Push & Settings-Sync — Joseph manual-smoke runbook

> **T-D3** of `GOCODE_NOTIFY_ENHANCEMENT_PRD_2026-06-02.md`. This is the human
> manual-smoke checklist for the auto-push + two-way settings-sync feature. The
> unattended Ralph loop **cannot** run this end-to-end — it needs the **live
> server on WSL**, a **real OAuth-signed-in phone app**, and a **paired dev
> machine** running Cursor. Per PRD §9 ("Real-server verification is a Joseph
> manual-smoke step (T-D3), DEFERRED to a human with WSL access") this is
> **DEFERRED — needs human with WSL access + signed-in app + paired dev machine.**
>
> Architecture reference: [`GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md`](../GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md).
> Deploy/rebuild flow: [`pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md`](../../pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md).
> CLI reference: [`tools/gocode-notify/README.md`](../../tools/gocode-notify/README.md).
>
> What each scenario proves maps to the acceptance criteria:
> **S1 → AC-1, AC-5** · **S2 → AC-4** (CLI→app) · **S3 → AC-4** (app→dev-machine).

---

## 0. Prerequisites (do these once, before the scenarios)

- [ ] **Server is deployed with this feature.** The new `notify_settings` /
      `notify_project_settings` tables + `/api/v1/notify/settings*` routes are part
      of the `v0` overlay. Confirm the WSL container was rebuilt from the overlay
      after this PRD landed (see the deploy runbook's "rebuild flow for the
      overlay" section). Quick probe from WSL or the Mac:

      ```sh
      # Expect 401 (auth required) — NOT 404. 404 = routes not mounted (overlay not rebuilt).
      curl -s -o /dev/null -w '%{http_code}\n' https://oh.jeltechsolutions.com/api/v1/notify/settings
      ```

- [ ] **A test repo exists** on the dev machine with a clean working tree, an
      `origin` remote, and a **non-protected feature branch checked out** (e.g.
      `smoke/autopush-test`). Branch guard blocks `main`/`master` by default, so do
      NOT smoke-test on those.
- [ ] **`gocode-notify` is installed + paired** on that dev machine (the `gck_`
      push key lives in `~/.gocode/credentials`). The Cursor/Claude stop hook calls
      `gocode-notify on-stop --source cursor || true`.
- [ ] **The GoCode phone app is signed in** (real GitHub/GitLab OAuth — human-only
      step) and shows the **GoCode Notify** section promoted at the top of Settings.
- [ ] Note the test repo's `repo_key` (you'll match it in the app's per-project
      list). On the dev machine: `gocode-notify config get --repo` prints the merged
      settings for the current repo; the server keys it by
      `sha256(normalize(origin url))[:16]`.

---

## S1 — Enable auto-push from the app → finish a Cursor turn → verify commit + push + AI-message notification  (AC-1, AC-5)

**Goal:** prove the headline flow — enabling auto-push in the app makes a Cursor
turn produce a commit (AI message or deterministic fallback) + a FF push + exactly
ONE phone notification carrying the commit summary.

### S1.a — Enable from the app
1. [ ] In the app, open **Settings → GoCode Notify → Notify settings**.
2. [ ] Open the **Auto-push** group. Confirm it is **OFF by default** (AC-1).
3. [ ] Toggle **Auto-push ON**. A **first-time confirmation dialog** must appear
       explaining it pushes after every turn and naming the target branch. Confirm.
4. [ ] In the test conversation / chat, confirm the **branch chip** in the app bar
       shows the intended branch. If needed, tap it → pick `smoke/autopush-test`
       (this writes the per-repo `auto_push.branch` override for this `repo_key`).
5. [ ] Leave the branch guard ON (do not set `allow_protected`) — target must be the
       feature branch, never `main`/`master`.

### S1.b — Make a change + finish a Cursor turn on the dev machine
6. [ ] In the test repo on the dev machine, start a Cursor (or Claude Code) turn that
       makes a small staged change (e.g. edit a README line). Let the turn **finish**
       so the stop hook fires.
7. [ ] Within ~60s the dev machine's settings cache refreshes (60s TTL); to force it
       immediately run `gocode-notify config pull` before finishing the turn.

### S1.c — Verify the three outcomes
8. [ ] **Commit landed.** `git log -1 --stat` on the test repo shows a new
       auto-commit. The message is either an **AI-generated** subject/body or the
       **deterministic fallback** (`<type>: N file(s) changed on <branch>` + stat
       block + "Auto-committed by GoCode Notify (source: cursor)."). Either is a PASS
       for AC-5 — the fallback existing is correct behaviour, not a defect.
9. [ ] **Push is FF.** `git log origin/smoke/autopush-test -1` matches local HEAD. The
       reflog shows a fast-forward, **no force-push**.
10. [ ] **Exactly ONE phone notification** arrived, of kind `finished`, whose body
        carries the **commit summary + branch + short SHA**. There must NOT be a
        second plain "finished" ping (the push flow owns the notification; the plain
        `send` is suppressed — AC-1's "ONE phone notification").
11. [ ] **Clean tree after.** `git status --porcelain` is empty (everything was
        committed). The agent's turn was never blocked (exit 0 contract).

> **Negative check (AC-2/AC-3, optional but recommended):**
> - Toggle auto-push **OFF**, finish another turn → you get the normal single
>   `finished` ping and **no git writes** (byte-identical to pre-feature behaviour).
> - To exercise the non-FF path: push a divergent commit to `origin` first, then
>   finish a turn → you should get an `error`-kind notification ("auto-push failed:
>   needs manual pull"), the agent still exits 0, and **no force-push** happens.

---

## S2 — Flip a setting from the CLI → verify it shows in the app  (AC-4, CLI → app)

**Goal:** prove CLI edits propagate to the server and surface in the app on refresh,
with `updated_by` attribution.

1. [ ] On the dev machine, change a **global** setting via the CLI, e.g.:

       ```sh
       gocode-notify config set min_duration_seconds 30
       # or: gocode-notify config set kinds.error false
       ```

2. [ ] Confirm the CLI reports success and `gocode-notify config get` shows the new
       value (it `PUT`s to the server and refreshes the local cache).
3. [ ] In the app, open **Notify settings** and **pull-to-refresh** (or leave and
       re-enter the screen — it re-reads on focus).
4. [ ] The changed value is reflected (min-duration shows 30s / the error kind toggle
       is now off).
5. [ ] The **"last changed from"** footer shows the CLI source — e.g.
       *"changed from cli:&lt;machine-label&gt;"* (the `updated_by` field). This is the
       AC-4 attribution check.

---

## S3 — Flip a setting from the app → verify the next dev-machine turn honours it  (AC-4, app → dev machine)

**Goal:** prove app edits propagate to the server and are honoured by the dev machine
on its next turn (within the 60s TTL, or immediately after `config pull`).

1. [ ] In the app's **Notify settings**, change a setting that visibly gates the next
       turn — the clearest is **auto-push branch** (re-point the test repo to a
       different existing feature branch via the chat branch chip), or flip
       **auto-push OFF**.
2. [ ] On the dev machine, force the refresh so you don't wait out the TTL:

       ```sh
       gocode-notify config pull
       gocode-notify config get --repo   # confirm the app's change is now visible locally
       ```

3. [ ] Finish a Cursor turn in the test repo.
4. [ ] Verify the dev machine **honoured the app-side change**:
       - If you re-pointed the branch → the new commit/push went to the **new branch**.
       - If you flipped auto-push OFF → **no commit/push**, just the normal `finished`
         ping (and `git status` shows the change still un-committed).
5. [ ] (Without `config pull`) repeat once relying only on the **60s cache TTL** to
       confirm the hot-path refresh works on its own — finish a turn ~>60s after the
       app change and confirm it's honoured.

---

## Pass / fail recording

When you run this, save the filled-in checklist + evidence (screenshots of the app,
`git log`/`git reflog` output, the phone notification) as a companion report at
`docs/test-reports/<run-date>-gocode-notify-autopush-smoke-report.md` and link it from
this runbook. Map each scenario to its AC:

| Scenario | Proves | Status |
|---|---|---|
| S1 (app-enable → Cursor turn → commit+push+1 notification) | AC-1, AC-5 | ☐ |
| S1 negative (OFF = no git writes; non-FF → error, no force) | AC-2, AC-3 | ☐ |
| S2 (CLI flip → app reflects + `updated_by`) | AC-4 (CLI→app) | ☐ |
| S3 (app flip → dev-machine next turn honours, TTL + `config pull`) | AC-4 (app→dev) | ☐ |

> **DEFERRED status:** This runbook is the deliverable for T-D3. The actual run is a
> human step (needs WSL live server + real OAuth-signed-in app + paired dev machine)
> and is intentionally left to Joseph. Per the repo's DEFERRED convention, T-D3 is
> done when this runbook exists and is accurate; the live execution is tracked here
> for Joseph to perform.

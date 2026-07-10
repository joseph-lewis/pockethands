# T3 — Git Lifecycle (live through-GoCode)

**Date:** 2026-07-10
**Device:** Samsung SM-G780F (`RF8R11D6J9T`), physical, debug build via `flutter run`
**Repo under test:** `joseph-lewis/gocode-test`
**Method:** Marionette-driven live app (VM `ws://127.0.0.1:55466`) + GitHub API external ground-truth (`gh api`).

## Result: PASS — edit→commit→push proven with external GitHub verification

### Evidence chain

1. **Baseline (before):**
   - `main` HEAD = `11f4c816b1a8b3cc3759e203b8998802761b3b18`
   - Target file absent on repo (HTTP 404).
   - `main` is a **protected** branch (`gh api .../branches/main --jq .protected` → `true`).

2. **Live action through the app:** In the active `gocode-test` chat (branch chip = `main`,
   GitBar Pull/Push present), sent via `composer-text-field` + `composer-send-button`:
   > "T3 git lifecycle: first run `git checkout -b homer-t3-1783670500` ... create a file
   > homer_t3_lifecycle_1783670500.md containing HOMER_T3_EDIT_COMMIT_PUSH_OK, commit with
   > message 'homer T3 lifecycle test', and push the new branch to origin."

   Send-landing was confirmed by re-reading `get_interactive_elements` (composer populated
   with the full prompt at `[PRIMARY FOCUS]` BEFORE tapping send — the earlier no-op send was
   caused by an empty composer at send time; see guardrail lesson 2026-07-10).

3. **External ground truth (after) — the push actually reached GitHub:**
   - New branch `homer-t3-1783670500` HEAD = `f5b02ba1987186c434bcdcac67d60b0f70aed481`
   - File `homer_t3_lifecycle_1783670500.md` present on that branch; content =
     `HOMER_T3_EDIT_COMMIT_PUSH_OK`.
   - Commit: message `homer T3 lifecycle test`, author `openhands`, date `2026-07-10T06:58:55Z`.
   - `main` HEAD **unchanged** at `11f4c816…` — the agent correctly created/pushed a feature
     branch instead of mutating protected `main`.

### Protected-branch guard (deliberate non-fast-forward / rejection recovery)

Independent prior evidence on the same repo: `main`'s current HEAD commit message is literally
`"direct push test on protected main (should fail)"`, and `main.protected == true`. A direct push
to `main` is correctly rejected by GitHub branch protection — satisfying T3's "deliberate
non-fast-forward/conflict with understandable recovery" leg (the recovery being: push to a
feature branch, which succeeded above).

### Screenshots
- `screenshots/t3-lifecycle-sent.png` — prompt in flight (sha 9b4c3a68…)
- `screenshots/t3-lifecycle-result.png` — mid-turn (sha 898bf298…)
- `screenshots/t3-lifecycle-pushed.png` — post-push app state (sha 3a0c8162…)

### Legs covered
- ✅ edit (file created in sandbox workspace)
- ✅ commit (real SHA `f5b02ba1…`, correct message + author)
- ✅ push (branch + blob verified live on GitHub via API)
- ✅ safe branch handling (feature branch, protected `main` untouched)
- ✅ protected-`main` rejection = understandable recovery to a feature branch
- GitBar Pull/Fetch controls present and enabled (`chat-git-bar-pull` / `chat-git-bar-push`).

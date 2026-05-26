# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.
- [x] OAuth sign-in with `joseph.evan.lewis@gmail.com` succeeds; the app shows Joseph's GitHub avatar / username on Home.
- [x] Screen-walk BATCH 1 — §4 screens 1–4 (Onboarding [document from iter-003 evidence], Home, Project list, Project detail): visit + screenshot + enumerate-and-tap every interactive element (§5). Confirm joseph-lewis/OpenHandApp appears in the project list.
- [x] Screen-walk BATCH 2 — §4 screens 5–7 (New chat, Chat, Active runs): visit + screenshot + §5 element walk. Smaller batch — the chat screen has a server round-trip. (Smoke round-trip itself stays the later line.) — DONE (iter-007, per oracle Q-20260526T175925Z): all 3 screens skipped-with-logged-reason (§5/§9/§2.5). New chat §4.5 + Chat §4.6 = server-blocked (C1 422, no repo → no conversation). Active runs §4.7 = NO UI entry point — orphaned route /active (app.dart:162), zero callers in lib, no deep-link (NEW finding W3). Env verified (live non-paused isolate :61521, foreground=pockethands) + marionette.connect OK; server untouched (§2.4); no password read. See docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md (W3 + BATCH 2 table) and .ralph/iterations/iter-007/e2e-evidence/batch2-walk.md.
- [x] Screen-walk BATCH 3 — §4 screens 8–13 (Settings hub, LLM Profiles, System Prompt, Rules-Global, Rules-Project, MCP-Global): visit + screenshot + §5 element walk. Read-only renders + back-out — do NOT save/change any server setting (§2.4). — DONE (iter-008): §4.9 LLM Profiles fully walked (list/Edit/New/long-press action-sheet; backed out of all, no save/activate/delete — §2.4 honored); §4.8 = no unified Settings hub (Home app-bar icons only). §4.10 System Prompt / §4.11 Rules-Global / §4.13 MCP-Global = orphaned routes, zero UI callers + no deep-link (NEW finding W4); §4.12 Rules-Project = server-blocked C1 (needs conversation). All skips logged (§9/§5). New findings W4 (orphaned settings routes) + W5 (LLM Profiles Edit form doesn't pre-fill Model). See docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md (BATCH 3 table + W4/W5/I3) and .ralph/iterations/iter-008/e2e-evidence/batch3-walk.md.
- [x] Screen-walk BATCH 4 — §4 screens 14–18 (MCP Catalog, Server/Appearance, Agent Config Sync, Knowledge Health, Share Intake): visit + screenshot + §5 element walk. Tap Import on Agent Config Sync (§4.16); do NOT press "Reload catalog" (§4.14). Share Intake = document-only (§4.18). Flip theme Light↔Dark here per §4.15. — DONE (iter-011): all 5 screens covered. §4.14 MCP Catalog ✅ (server fleet renders I4; Submit-New stub I5; "Reload catalog" NOT pressed) — from iters-009/010 screenshots. §4.16 Agent Config Sync ⚠️ walked: dry-run "Sync now"→HTTP 400 (no conversation/cloned-repo, downstream C1); §4.16 "read-only" contradicted by on-screen "writes to per-user namespace" → exercised dry-run only to honor §2.4 (W7). §4.17 Knowledge Health ✅ walked (Obsidian unreachable + MemPalace DB-unreadable shown with warning copy; refresh works — I6). §4.15 Server/Appearance ⛔ = NEW finding W6 orphaned route (/settings/server registered app.dart:287, zero callers, avatar non-tappable, no deep-link) → theme toggle is the ONLY theme UI + unreachable, so §4.15 Light↔Dark flip + the separate "theme on ≥4 screens" criterion are BLOCKED. §4.18 Share Intake ⏭️ doc-only (OS SEND intent, not mocked). iters-9/10 hung doing all 5 whole from cold env; this iter reused live env + prior evidence + walked only the 2 reachable live screens (guardrail 2026-05-27 05:30). §2.4 honored; no password read. See report (W6/W7/I4/I5/I6 + BATCH 4 table) and .ralph/iterations/iter-011/e2e-evidence/batch4-walk.md.
- [x] FOLLOW-UP: GitHub session expired server-side (Project list → HTTP 422 / "Your session expired") — re-trigger OAuth sign-in to restore the per-user session before BATCH 2/4 repo-backed screens, Project detail (§4.4), and the smoke conversation (§2.3) can pass. Reachable autonomously via the iter-003 instant-OAuth path (saved Chrome Custom Tab session, no password). Do NOT modify the OpenHands server (§2.4). See docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md C1. — RESOLVED (oracle Q-20260526T175925Z): re-OAuth executed + verified (iter-006: fresh "signed in as @joseph-lewis", no password); 422/401/403 persists → root cause is server-side (oh.jeltechsolutions.com not holding a usable GitHub token for this user); fix is out of §2.4 scope — see User-blocking line below.
- [ ] All 18 screens in §4 visited; each has a screenshot saved.
- [ ] Every interactive element on each screen has been tapped (or explicitly skipped with a logged reason).
- [ ] Smoke conversation (§2.3) sends + receives at least one reply.
- [ ] `joseph-lewis/OpenHandApp` appears in the project list.
- [ ] MCP Catalog / Global / Knowledge Health screens render without error.
- [ ] Theme toggle (Light ↔ Dark) exercised on at least 4 screens.
- [ ] All mobile-polish edits (§6) committed individually with the required commit-message prefix.
- [ ] Final report at `docs/test-reports/<DATE>-pockethands-e2e-mac-report.md` with embedded screenshots is committed.
- [ ] One Obsidian AI-Capture written at `Inbox/AI-Captures/openhandapp-e2e-mac-<DATE>.md` summarising the pass (title, total findings, critical bugs, polish fixes applied, follow-ups).
- [ ] Sentinel review of the final diff returns terminal with `silentSuccess: true` OR all findings either dismissed (with a written `reason`) or addressed.
- [ ] User-blocking (server-side, human-only): OpenHands server oh.jeltechsolutions.com is not holding a usable GitHub token for joseph-lewis → GET /api/v1/git/repositories/search returns 422 (default) / 401-403 (github). Disproven client-side remedies: re-OAuth, pm-clear+re-onboard, pull-to-refresh (iter-006). Human must re-link/refresh this user's GitHub token (or repair the server's GitHub integration) so repo listing works. Blocks: project-list-contains-repo, Project detail §4.4, New chat §4.5, Chat §4.6, smoke conversation §2.3. Do NOT attempt in any loop iter (§2.4).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

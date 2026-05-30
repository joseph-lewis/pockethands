# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] SETUP: Read the e2e-testing rule + PRD §0; run the §C deploy-state probe (`curl -s https://oh.jeltechsolutions.com/api/v1/web-client/config`); bring up the app per §0.2a.1 (boot emulator, `flutter run`, marionette connect, sanity screenshot); create the report file `docs/test-reports/2026-05-30-pockethands-full-qa-report.md` with the header + empty Summary. Gate = report file created + setup section written (deploy state + emulator/Marionette connected, or BLOCKED reason recorded).
- [x] TV-1: Verify no "self-hosted"/"OpenHands" in user-facing copy (PRD TV-1). Append result + screenshot to report.
- [x] TV-2: Test/sandbox chats in Active Runs + Delete action (TV-2). Append result + screenshot.
- [ ] TV-3: Linked Providers real logos + GitHub username (TV-3). Append result + screenshot.
- [ ] TV-4: Agent Config Sync copy + non-error empty state (TV-4). Append result + screenshot.
- [ ] TV-5: Onboarding GitHub+GitLab buttons + logos (pre-HALT-1 checks); then HALT-1 for Joseph to sign in with GitHub; verify post-login lands on Home. Append result + screenshots.
- [ ] TV-6: Projects repos show; 403 ≠ "session expired" (TV-6, runs after HALT-1). Append result + screenshot.
- [ ] TV-7: Knowledge Store Health — no "Mac" copy; isolated-vault framing (TV-7). Append result + screenshot.
- [ ] TV-7v: New-user knowledge isolation (TV-7v; BLOCKED if no 2nd account). Append result.
- [ ] TV-8: Forced memory rule + Memory toggle survives reinstall (TV-8). Append result + screenshot.
- [ ] TV-9: Auto-mine on session end/idle (TV-9, mostly deploy-gated observational). Append result.
- [ ] TV-10: Sentinel model selection visible + persists (TV-10). Append result + screenshot.
- [ ] TV-11: GitLab OAuth redirect returns to app (HALT-2: verify link UI + authorize page, Joseph presses Authorize, verify result/timeout) (TV-11). Append result + screenshots.
- [ ] TV-12: Chat friendly "Resume" instead of raw PAUSED string (TV-12). Append result + screenshot.
- [ ] TV-13: NEW-DEPLOY — new user gets all global/catalog MCPs ON by default, DBMCP OFF; per-user persistence across logout/login (PRD TV-13). Best with a fresh login. Append result + screenshots.
- [ ] TV-14: NEW-DEPLOY — Ralph openhands-conversation runner inherits user MCPs/rules/skills + model (TV-14). ONE authorized real iteration on cheapest profile (cost-guarded); else observational + BLOCKED-cost-deferred. Append result + screenshots.
- [ ] TV-15: NEW-DEPLOY — two-user isolation (TV-15). HALT for Joseph to allow-list the 2nd GitHub login + 2nd sign-in; dual-emulator side-by-side per §0.2a.2 (emul A=User A/URI-A, emul B=User B/URI-B, Marionette switches). Verify zero cross-user MCP/rule/skill/chat/knowledge/Ralph bleed (any bleed = 🔴). Append result + labeled screenshots.
- [ ] SB-0: App boot, auth gating, deep links sweep (SB-0). Append findings + Screens-Tested rows.
- [ ] SB-1: Onboarding wizard sweep (SB-1). Append findings.
- [ ] SB-2: Home sweep (SB-2). Append findings.
- [ ] SB-3: Projects + Project Detail sweep (SB-3). Append findings.
- [ ] SB-4: New Chat sweep (SB-4). Append findings.
- [ ] SB-5: Chat screen sweep (SB-5). Append findings.
- [ ] SB-6: Settings hub + every settings sub-screen sweep incl. Global MCPs default-set (SB-6). Append findings + Screens-Tested rows.
- [ ] SB-7: Ralph screens sweep + runner-behavior cross-ref (SB-7). Append findings.
- [ ] SB-8: Active Runs sweep (SB-8). Append findings.
- [ ] SB-9: Cross-cutting UI checks across every screen (SB-9). Append findings.
- [ ] PART-C: Verify deferred/deploy-gated items state (run the probe table); classify deferred-expected vs escalated (PRD Part C). Append the Part C table to report.
- [ ] FINAL: Complete the Screens-Tested table, update Summary counts, write the overall verdict line (PRD §R). Gate = report complete with verdict line + all screenshots saved.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

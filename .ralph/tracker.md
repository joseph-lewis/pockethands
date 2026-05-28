# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] Open PocketHands on phone. Server URL: `https://oh.jeltechsolutions.com`.
- [ ] Sign in via GitHub → JWT minted → land on Home (or onboarding if cleared).
- [ ] Settings → Linked Providers → confirm GitHub row shows "Primary".
- [ ] Settings → Linked Providers → tap "Link GitLab" → complete OAuth → GitLab row appears.
- [ ] Sign out → choose **Sign in with GitLab** at onboarding → land back in the SAME account (proves identity alias works).
- [ ] Settings → LLM Profiles → see provider tiles for Anthropic/OpenAI/Google/OpenRouter/Other.
- [ ] Add an OpenAI profile with a valid key → models auto-discover.
- [ ] Set as active profile.
- [ ] Tap "Default Ralph Wiggums Loop Model" tile → select active profile.
- [ ] Tap "Default Sentinel Review Model" tile → select active profile.
- [ ] Watch the Sentinel Sync Chip go 🟢 within ~5s.
- [ ] In a chat, ask Ralph to make any small code change.
- [ ] After the change, ask Ralph to "have Sentinel review this".
- [ ] Sentinel run completes; review uses YOUR selected model (verify in Sentinel's web UI if accessible).
- [ ] Settings → My MCP servers → opt in to (e.g.) Marionette.
- [ ] Wait ≤60s → on WSL: `docker ps | grep oh-mcp-marionette-` → see a container named `oh-mcp-marionette-<your-safe-id>`.
- [ ] Opt out → container is removed (hard-delete, per category-C policy).
- [ ] Add 2nd allowlisted GitHub login: `OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,<2nd>` + restart.
- [ ] Sign in 2nd account on a different device.
- [ ] Verify both users see ONLY their own chats / settings / MCPs (T-D2 pattern).
- [ ] When green, narrow back to single login OR keep open per your call.
- [ ] **Rotate `GITHUB_OAUTH_CLIENT_SECRET`** — leaked during a Cursor session inventory probe (Claude's mistake — should have filtered `cut -d= -f1`). Regenerate at https://github.com/settings/applications → paste into `/home/claude/openhands-app.env` → `systemctl --user restart openhands-app`.
- [ ] **Rotate `OPENHANDS_JWT_SECRET`** — leaked same incident. `openssl rand -hex 64` → paste → restart. All users re-sign-in.
- [ ] **Run T-DV-P8B checklist** at `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md`.
- [ ] **Build + install Flutter release-APK** — `cd pockethands && flutter build apk --release --split-per-abi`. Bump `version: 0.x.y+(N+1)` in `pubspec.yaml` first.
- [ ] **Multi-user gate T-D2** (per `POCKETHANDS_REMAINING_WORK_PLAN.md`) — requires 2 accounts; pair with the §5 multi-user step in T-DV-P8B.
- [ ] **Anthropic Console OAuth client registration** — when ready, register at https://console.anthropic.com, set `kAnthropicConsoleOauthEnabled=true` in the Flutter source, rebuild APK.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

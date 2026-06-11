# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.
> FULL SPEC: docs/GOCODE_SYNC_REPO_AND_AUTOPILOT_MONITORING_PRD_2026-06-11.md
> Read the PRD §1 GROUND TRUTH before each task — it lists exact files/lines and
> what already exists (DO NOT rebuild). Honor the HARD GATES in PRD §8.

## Tasks

<!-- TASKS_START -->
- [x] D1.1 (sync-ts): Port/share gocode-notify's repo_key.ts deriveRepoIdentity()+normalizeRemoteUrl() into gocode-sync; add deriveBranch(cwd,git)=git rev-parse --abbrev-ref HEAD (null on fail/detached). NEVER throw. Vitest: repo_key/label/provider/branch derived; local: fallback; null branch detached. (PRD §2.1, §2.6)
- [x] D1.2 (sync-ts): cursor.ts/claude.ts/opencode.ts capture adapters attach repo_key, repo_label, git_provider (github|gitlab|null from host), branch, synced. Best-effort, additive, no-git workspace still uploads. KEEP external_chat_id hash = (source,workspace_path,ide_session_id). Vitest per adapter. (PRD §2.1)
- [x] D1.3 (sync-ts): upload.ts UploadBody + POST body gain repo_key?,repo_label?,git_provider?,branch?,synced? (all optional). Vitest: body shape; legacy body still valid. (PRD §2.2)
- [x] D1.4 (server): ide_chats_routes.py UploadRequest add the 5 fields (extra=forbid requires declaration); expose on IdeChatDetail + (repo_key,repo_label,branch) on IdeChatSummary. pytest: upload-with + upload-without (back-compat) round-trip. (PRD §2.3)
- [x] D1.5 (server): models.py ExternalTranscript add nullable cols repo_key,repo_label,git_provider,branch,synced via additive migration matching existing pattern (no drop/recreate). pytest: persists + round-trips; old rows null. (PRD §2.3)
- [x] D1.6 (server): GET /api/v1/ide-chats gains optional repo_key/repo_label filter, user_id scoping intact. pytest: filter works + ISOLATION (user B can't see user A repo chats). (PRD §2.3, §8.5)
- [x] D1.7 (dart): IdeChatDetail + IdeChatSummary gain repoKey,repoLabel,gitProvider,branch,synced (nullable) + bool canAutoResolveRepo. Unit: fromJson incl all-null + legacy payload. (PRD §2.4, §2.6)
- [x] D2.1 (dart): external_ide_chat_screen.dart _continueInGoCode skips _RepoPickerSheet when canAutoResolveRepo AND repoLabel matches a user repo; stages PendingIdeSeed + pushes NewChatScreen {repo,gitProvider,branch}. Honor branch when remote has it else default. Keep picker + "from <repo>" hint otherwise. Widget tests both paths. (PRD §3.1, §3.4)
- [x] D2.2 (dart): After Continue (auto OR picked) the new chat opens ready-to-type at the bottom (confirm prior UX overhaul scroll-to-bottom holds). Widget test. (PRD §3.2)
- [x] D2.3 (dart): project_detail_screen.dart adds "Synced IDE chats" section querying GET /ide-chats?repo_key=<this repo>; reuse ide_chats_list tile (read-only), empty=no section, existing conversations list untouched. Widget tests incl. isolation-by-repo + empty. (PRD §3.3, §3.4)
- [x] D3.1 (dart): push_notification_service.dart _onPush routing — ralph_completed/advanced -> monitoring page; ralph_question -> chat w/ question card + banner present; ralph_halted -> monitoring w/ blocker reason; loop_completed/halted -> local summary/project (NOT bare Home). Keep _deepLinkPush reset-to-Home. Unit/widget tests per kind. (PRD §4.1, §4.4)
- [x] D3.2 (dart+router): wire RalphProgressScreen.routeName + kRalphDashboardRouteName into the router reachable by deeplink w/ loop/project id args; respect foregroundedConversationIdProvider. Test routes resolve. (PRD §4.1)
- [x] D3.3 (dart): ralph_dashboard_screen.dart _StatusCard surfaces loopStatus.blockedReason when set (so halt deeplink shows WHY). Widget test. (PRD §4.3, §4.4)
- [x] D6.1 (server): accumulate per-loop usage by (model,role worker/oracle/oracle_prime): calls, tokens(nullable), walltime — prefer OpenHands per-conversation LLM metrics, else parse iter logs (tokens=/finish=/[PRIME:]). Dedup/idempotent. Expose GET /api/v1/ralph/tokens (or extend /progress), user-scoped. pytest: aggregation, null-token counted-not-summed, idempotent, isolation. (PRD §7.1, §7.3)
- [x] D6.2 (dart): RalphTokenUsage model in ralph_api.dart (overall + per-model/role rows) + fetch (poll ~60s). Unit: fromJson incl null tokens + TOK? count. (PRD §7.2, §7.3)
- [x] D6.3 (dart): tokens section widget — headline (total tokens or "n/a — subscription", calls, top model) + expandable per-model/role table; "n/a" not "0" for null; absent data hides section. Widget tests. (PRD §7.2, §7.3)
- [ ] D4.1 (dart): sticky roof banner (collapsed) in loop ChatScreen pinned under AppBar — status label + mini LinearProgressIndicator (% tracker) + "iter N · branch" + chevron; key autopilot-roof-banner-collapsed; composer usable; one status source (reuse RalphComposerStatusStrip data). Non-loop chat shows NO banner. Widget tests + regression. (PRD §5.1, §5.5)
- [ ] D4.2 (dart): tapping collapsed banner expands DOWN to capped(~55-70%)+scrollable analytics panel — progress+%+iter, tracker checklist, branch+runtime+ETA, tokens summary (D6), models, pending QuestionCard, blocker reason, Stop (guarded POST /ralph/stop), "Open full report" -> RalphProgressScreen; key autopilot-roof-banner-expanded; collapse reveals chat. Widget tests. (PRD §5.2, §5.5)
- [ ] D4.3 (dart): keyboard-safety — roof banner stays visible + no layout jump/overlap when keyboard toggles (reuse queued-banner approach); composer still works. Widget test mirroring queued-banner keyboard test. (PRD §5.1, §5.5, §8.9)
- [ ] D4.4 (dart): loop chat tied to PRD+project+branch — user can type to adjust PRD/ask opinion (normal message, "considered next iteration"), Cancel=guarded /ralph/stop, Resume only if real endpoint else via answering blocker. Be HONEST in UI about what takes effect when; never fake a control. Widget tests (send message, Stop). (PRD §5.3, §5.5)
- [ ] D4.5 (dart): home RalphStatusTile + Autopilot tab (active_runs_screen.dart) open this loop-chat-with-roof-banner. Widget test: tapping active loop -> chat w/ banner. (PRD §5.4)
- [ ] D5.1 (notify-ts): on_stop.ts also POSTs a best-effort local-loop progress snapshot (failed POST NEVER blocks hook/loop). New loop_progress.ts sender mirroring launch.ts; reuse repo_key.ts. Parse tracker.md done/total, status, branch(+branch_pushed), prd_title. Vitest: compose+post, tracker parse, branch incl pushed=false, failed POST no-throw. (PRD §6.1, §6.3, §6.5)
- [ ] D5.2 (server): POST /api/v1/notify/loop-progress (gck_ key auth, NOT JWT) upserts last-write-wins per (user,repo_key,loop) in a small table; GET ?repo_key= returns latest; user-scoped; rate-limited like notify/launch. pytest: upsert, GET latest, ISOLATION, auth. (PRD §6.2, §6.5)
- [ ] D5.3 (dart): LocalLoopSummaryScreen (reuse RalphProgressScreen widgets/trimmed) fed by GET /notify/loop-progress?repo_key= — PRD title, progress+%, checklist, status+blocker/question, branch ("local — not pushed yet" when !branch_pushed), tokens if present; observe-only "running on your computer" banner; NO Stop/answer. Reachable from notif tap + Autopilot tab; worst case -> project. Widget tests incl local-branch note + empty/stale. (PRD §6.4, §6.5)
- [ ] FINAL: full flutter analyze (No issues found!) + flutter test (no NEW failures vs baseline; ~28 pre-existing flaky allowed) + gocode-sync/notify vitest + server pytest all green. Confirm prior UX overhaul (chat-bottom, queued banner, new-chat picker, local-first git, home redesign) intact. Overlay .py committed; live Docker rebuild = operator-verified (NOT in loop). Update SUMMARY.md. (PRD §8, §13)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

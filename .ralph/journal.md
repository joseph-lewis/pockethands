# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-002 @ 2026-05-22 03:56 UTC
- Task picked: T-RP-J5 — Build the Python supervisor at `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human pastes a Claude Max auth code) → not runnable autonomously. Scanned forward: J2/J3/J4 all require SSH-to-WSL verification; J4.6's exit needs a real >30min soft-ceiling iter that cannot be manufactured; J4.6/J4.7 patch out-of-repo `~/.cursor/skills/` files with no in-repo commit home (vendoring task not yet done). J5 is the first independent, currently-runnable task with a clean in-repo deliverable — picked it.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `pytest tests/ralph/` → 50 passed)
- Lint: pass (configured cmd is a no-op)
- Sentinel: pass (run esgcp5ieihi24gjg9amsnpca — verdict pass, 0 findings, 0 Critical)
- Files changed: .pockethands-patches/v0/openhands/server/services/{__init__.py,ralph_supervisor.py}, .pockethands-patches/v0/tests/ralph/{conftest.py,test_ralph_supervisor.py}, pockethands/ralph/halt_statuses.txt
- Commit: ralph(iter-002): T-RP-J5 server-side Ralph supervisor + halt-statuses source-of-truth
- Notes: working tree had pre-existing unrelated WIP not touched by this iter — regenerated tracker.md/prd.md (iter-001's user_blocking question answer) and Flutter/firebase FCM files; commit scoped to J5 files + the T-RP-J5 checkbox flip (tracker.md also carries the prior regeneration). NOT stashed: stashing would revert the loop's own spec.

### iter-004 @ 2026-05-22 16:35 UTC
- Task picked: T-RP-J6 — Build the REST endpoints at `.pockethands-patches/v0/openhands/server/routes/ralph.py`
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; J2/J3/J4 need SSH-to-WSL; J4.6/J4.7 patch out-of-repo `~/.cursor/skills/` files (no in-repo deliverable). J6 is the first independent currently-runnable task — same skip-forward reasoning iter-002 used. NOT stashed (same rationale as iter-002).
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `pytest tests/ralph/` in a venv with fastapi/httpx → 73 passed = 50 supervisor + 23 new route tests)
- Lint: pass (configured cmd is a no-op)
- Sentinel: pass (run q9kftmz3ksynacdrsj9nsrbu — verdict pass, 0 findings, 0 Critical)
- Files changed: .pockethands-patches/v0/openhands/server/routes/{__init__.py,ralph.py}, .pockethands-patches/v0/tests/ralph/{conftest.py,test_ralph_routes.py}
- Commit: ralph(iter-004): T-RP-J6 REST endpoints for the server-side Ralph API
- Notes: routes/ralph.py + test_ralph_routes.py + the conftest user-auth stub were authored by iter-003, which hung on the runner idle-timeout (exit_marker RALPH_UNKNOWN) before committing. iter-004 verified the WIP complete + correct against PRD §5.2 (11 endpoints, SSE, queue round-trip) — 73 tests GREEN — and committed it scoped to the J6 deliverable + the checkbox flip. fastapi not in host python (PEP 668 externally-managed); used a throwaway venv under .ralph/iterations/iter-004/venv.

### iter-007 @ 2026-05-22 17:05 UTC
- Task picked: T-RP-J8 — Write four microagents in `pockethands/.openhands/microagents/`
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; J2/J3/J4 need SSH-to-WSL; J4.6/J4.7 patch out-of-repo `~/.cursor/skills/` files (no in-repo deliverable); J6.5 needs a real WSL install. J8 is the first independent currently-runnable task with a clean in-repo deliverable — same skip-forward reasoning iters 002/004/005 used.
- Result: success
- Tests: pass (configured cmd is a no-op)
- Lint: pass (configured cmd is a no-op)
- Sentinel: pass (run nawcxfd7pvgssxmhdze4dx4n — verdict pass, 0 findings, 0 Critical)
- Files changed: pockethands/.openhands/microagents/{ralph-commands,ralph-progress,ralph-stream,ralph-queue}.md
- Commit: ralph(iter-007): T-RP-J8 four Ralph microagents for the OpenHands runtime
- Notes: bodies copied verbatim from PRD §8.1/8.1.2/8.1.3/8.1.4; frontmatter extended (name/type:knowledge/agent:CodeActAgent) to match the 5 pre-existing microagents in the same dir — PRD's illustrative blocks showed only `triggers`. Default guess, reversible, noted not raised. Working tree had pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the J8 files + checkbox flip + journal.

### iter-008 @ 2026-05-22 17:20 UTC
- Task picked: T-RP-J10 — Permissions: add `ralph:*` to the GitHub OAuth allow-list at `.pockethands-patches/v0/openhands/server/auth/permissions.py`
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; J2/J3/J4 need SSH-to-WSL; J4.6/J4.7 patch out-of-repo `~/.cursor/skills/` files (no in-repo deliverable); J6.5/J9 need a real WSL install. J10 is the first independent currently-runnable task with a clean in-repo deliverable — same skip-forward reasoning iters 002/004/005/007 used.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `pytest tests/ralph/` in the iter venv → 143 passed = prior 124 + 18 new permission tests + 1 new route 403 test)
- Lint: pass (configured cmd is a no-op)
- Sentinel: pass (run x6sbmxbj5j6r13lt72fta9w6 — verdict pass, 0 findings, 0 Critical)
- Files changed: .pockethands-patches/v0/openhands/server/auth/{__init__.py,permissions.py}, .pockethands-patches/v0/openhands/server/routes/ralph.py, .pockethands-patches/v0/tests/ralph/{test_ralph_permissions.py,test_ralph_routes.py}
- Commit: ralph(iter-008): T-RP-J10 ralph:* GitHub-OAuth permission allow-list
- Notes: permissions.py owns the 5 `ralph:*` perms + allow-list (env RALPH_ALLOWED_GITHUB_LOGINS → OPENHANDS_ALLOWED_GITHUB_LOGINS → default joseph-lewis); identity sanitisation mirrors mcp_opt_ins admin gate. Wired routes/ralph.py `_require_permission` (was a J6 TODO seam) to gate via require_ralph_permission → 403 naming the perm. PRD §5.3 ralph:stop own-loop safety valve implemented via `is_owner` param but route does not pass it yet — supervisor has no `created_by` ownership field; seam in place for when it lands. Default guess, reversible, no question raised. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to J10 files + checkbox flip + journal.

### iter-009 @ 2026-05-22 17:30 UTC
- Task picked: T-RP-J4.6 — Upstream patch to `~/.cursor/skills/ralph-stream/scripts/stream.sh --json-events`: add `extension` event emitter per PRD §7.5
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; J2/J3/J4/J6.5/J9 all need a live WSL host install that depends on J1. ALL prior in-repo `.pockethands-patches/` build tasks (J5/J6/J7/J8/J10) are now done, so iters 002/004/007/008's "skip J4.6, pick an in-repo task instead" path is exhausted. J4.6 IS independently runnable now: stream.sh exists on the Mac, the patch is verifiable via a unit test. Picked it. The earlier "no in-repo commit home" objection is resolved by vendoring the unit test in-repo at `pockethands/ralph/tests/` (next to the existing `pockethands/ralph/halt_statuses.txt`); the upstream stream.sh edit is a Mac-side file (same as T-RP-J4.5, "user commits when ready").
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `bash pockethands/ralph/tests/test_stream_extension_events.sh` → 3/3 sub-checks GREEN)
- Lint: pass (configured cmd is a no-op; `bash -n` clean on stream.sh + test script)
- Sentinel: pass (run fywdvlx7qp7krubt6be2xtn7 — verdict pass, 0 findings, 0 Critical)
- Files changed: ~/.cursor/skills/ralph-stream/scripts/stream.sh (out-of-repo upstream patch), pockethands/ralph/tests/test_stream_extension_events.sh (in-repo, new)
- Commit: ralph(iter-009): T-RP-J4.6 stream.sh extension-event emitter + unit test
- Notes: stream.sh gains `--once` mode + `emit_extensions()` (parses `[hang-watchdog]` granted/denied records → NDJSON `extension` events or inline 📈/💀 in human mode) + streaming-mode runner.log offset-tail + defensive filter_pane drop. Bug found+fixed: the pre-existing `python3 - <<HEREDOC` form makes the heredoc python's program leaving no stdin for piped data — emit_extensions uses `python3 -c "$VAR"` instead, and the test validator receives JSON via an argv path not stdin. Followed the in-file header-comment shape for the `extension` event (no `max_total_sec`/`window_sec` — those need config the `--once` surface can't see; §7.5 pseudocode lists them but the header comment is the authoritative in-file contract). Exit criterion's "manual smoke run against a real iter at a soft-ceiling" can't be manufactured in an autonomous iter — the deterministic `--once` unit test is the substitute (and the task's primary gate). First Sentinel run (vcuk5p63...) failed ANALYZER_NO_REPO_ACCESS because the out-of-repo path isn't readable from the repo; re-ran with the in-repo test as the diff + stream.sh as an externalStateSnapshot. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the J4.6 files + checkbox flip + journal.

### iter-010 @ 2026-05-22 17:45 UTC
- Task picked: T-RP-J4.7 — Upstream patch to `~/.cursor/skills/ralph-progress/scripts/report.sh --json`: add `extensions_granted_summary` + enrich `hangs_detected[]` per PRD §7.5
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; J2/J3/J4/J6.5/J9 all need a live WSL host install that depends on J1. J4.7 IS independently runnable now (same situation iter-009 found for the sibling J4.6): report.sh exists on the Mac, the patch is verifiable via an in-repo unit test. Picked it.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `bash pockethands/ralph/tests/test_report_extensions.sh` → 4/4 sub-checks GREEN; smoke `report.sh --json` on the live `.ralph/` → valid JSON, summary correctly omitted)
- Lint: pass (configured cmd is a no-op; `bash -n` clean on report.sh + test script)
- Sentinel: pass (run n6an1xl0zu9o5281vgtbm3oa — verdict pass, 0 findings, 0 Critical)
- Files changed: ~/.cursor/skills/ralph-progress/scripts/report.sh (out-of-repo upstream patch), pockethands/ralph/tests/test_report_extensions.sh (in-repo, new)
- Commit: ralph(iter-010): T-RP-J4.7 report.sh extensions_granted_summary + enriched hangs_detected
- Notes: report.sh `--json` mode — rewrote the `hangs_detected` scan: an iter is a hang if its per-iter logs (runner.log ∪ agent.log) show legacy hang text OR a RALPH_HANG marker OR a denied `[hang-watchdog]` record; each hang entry adds `elapsed_sec_at_kill`/`extensions_granted`/`kill_reason` while keeping the legacy `iter`/`killed_at`/`last_pane_excerpt` keys (superset = backwards-compatible). New top-level `extensions_granted_summary` OMITTED entirely when no extension was granted (§7.5 backwards-compat). Human-readable mode replaces the agent.log-only grep loop with a Python block carrying the same parse logic + a gated "Extensions granted" section. Design decisions (reversible, no question raised): PRD §7.5 pseudocode's `parse_elapsed`/`parse_final_runtime` are undefined — derived deterministically (kill_reason from the denied record's reason field; elapsed from HANG_MAX_TOTAL_SEC / final-budget+window / final-budget; final_runtime_sec from prompt.md→log mtime delta, falling back to the final extended budget). Scanned both runner.log (PRD-pseudo source) and agent.log (existing code's source) for robustness. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the J4.7 files + checkbox flip + journal.

### iter-011 @ 2026-05-22 17:48 UTC
- Task picked: T-RP-K1 — Add `pockethands/lib/services/ralph_api.dart` typed client (Phase K, Flutter Pockethands client)
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; J2/J3/J4/J6.5/J9 all require a live WSL host install that depends on J1 (SSH-to-WSL verification in their exit criteria). All in-repo `.pockethands-patches/` build tasks (J5/J6/J7/J8/J10) and the J4.6/J4.7 upstream-script patches are now done. T-RP-K1 is the first Phase-K task and is fully independent of the blocked WSL chain — it is pure Flutter/Dart (a typed REST client + models + unit tests) verifiable locally with `flutter test`/`flutter analyze`. Picked it.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `flutter test test/ralph_api_test.dart` → 38/38 passed)
- Lint: pass (configured cmd is a no-op; real verification: `flutter analyze lib/services/ralph_api.dart test/ralph_api_test.dart` → No issues found)
- Sentinel: pass (run s5h1x7xtsi74kswo056ov2pj — verdict pass, 0 findings, 0 Critical)
- Files changed: pockethands/lib/services/ralph_api.dart (new), pockethands/test/ralph_api_test.dart (new)
- Commit: ralph(iter-011): T-RP-K1 ralph_api.dart typed client + 11 endpoints + models
- Notes: RalphApi class with 11 methods (one per `/api/v1/ralph` REST endpoint) + immutable model family — RalphStatus, RalphProgress (+12 nested types), sealed RalphStreamEvent (header/lines/footer/rollover/heartbeat/extension/end + unknown catch-all), RalphQueueEntry, RalphQueue, RalphArchive, sealed RalphReviewResult. Conventions mirror GitRepositoriesService/ApiClient: per-call baseUrl, injected auth-interceptor Dio, tolerant fromJson, non-2xx → typed RalphApiException carrying server `reason`. Design decisions (reversible, no question raised): (1) models co-located in ralph_api.dart rather than separate lib/models/ files — the tracker T-RP-K1 line names only ralph_api.dart; PRD §6.1's split files are aspirational and can be refactored later. (2) start/queueAdd take RAW prd markdown and base64-encode it into the body per the PRD `prd_markdown:<base64>` contract. (3) /review is one method returning a sealed RalphReviewResult (archive-list vs progress-report) so it stays "one method per endpoint". (4) parseSseStream uses `.cast<List<int>>()` — Dio hands a Stream<Uint8List> which utf8.decoder won't bind to directly. 38 unit tests cover every model's JSON round-trip + every method's request/response shape + SSE parsing + error mapping. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the K1 files + checkbox flip + journal.

### iter-012 @ 2026-05-22 18:05 UTC
- Task picked: T-RP-K2 — Add `pockethands/lib/services/slash_command_handler.dart` with regex parsing (Phase K, Flutter Pockethands client)
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; next-unchecked J6.5 and J9 both need a live WSL host install that depends on J1 (J6.5 "reproduce the §7.4 happy-path on a real WSL install end-to-end", J9 systemd-on-WSL). Scanned past them → T-RP-K2 is the first runnable independent task: pure Flutter/Dart, verifiable locally with `flutter test`/`flutter analyze`, depends only on K1 (done). Picked it.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `flutter test test/slash_command_handler_test.dart` → 28/28 passed; `flutter test test/composer_test.dart test/chat_screen_test.dart` → 46/46 passed, no regression from the chat_screen.dart edit)
- Lint: pass (configured cmd is a no-op; real verification: `flutter analyze` on all 3 changed files → No issues found)
- Sentinel: pass (run a45jejhuio2w19qnozms26kb — verdict pass, 0 findings, 0 Critical)
- Files changed: pockethands/lib/services/slash_command_handler.dart (new), pockethands/test/slash_command_handler_test.dart (new), pockethands/lib/features/conversations/chat_screen.dart (+59 lines)
- Commit: ralph(iter-012): T-RP-K2 slash_command_handler.dart regex parser + dispatcher
- Notes: SlashCommandParser.parse — case-insensitive regex over the PRD §6.2 set (12 commands + 3 stream aliases -tail/-watch/-live → stream); tokens ordered longest-first so /ralph-queue-add is never shadowed by /ralph-queue nor /ralph-status by /ralph; trims input. SlashCommandHandler.dispatch routes each parsed command to the matching RalphApi method; /ralph and /ralph-queue-add gate on a SlashCommandAttachment (else SlashCommandNeedsPrd, no HTTP); RalphApiException → SlashCommandFailure (uses `await` inside the try so async errors are caught). Design decisions (reversible, no question raised): (1) the tracker/PRD §6.1 name a non-existent `lib/widgets/chat_input.dart` — the real chat input is the `Composer` widget in `lib/features/conversations/chat_screen.dart`, so the wiring (slash interception in `_ComposerState._send()` + a new `_handleSlashCommand` showing a SnackBar) went there; non-command text falls through completely unchanged. (2) projectId resolved from `Composer.conversationId` — the Ralph supervisor keys loops by an opaque project id and conversationId is the stable per-project key on the Pockethands side; a one-line change if a later task adds an explicit conversation→Ralph-project map. (3) full result-surfacing UX (code-block message cards, navigation to the K3.x screens) deferred — K2's SnackBar acknowledgement keeps the command from being silently dropped; SlashCommandStreamOpened carries the SSE stream for T-RP-K3.2. 28 unit tests cover every command + alias parse, case-insensitivity, longest-token-wins, whitespace tolerance, and each command's dispatch-to-correct-endpoint via the scripted fake adapter. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the K2 files + checkbox flip + journal.

### iter-013 @ 2026-05-22 18:30 UTC
- Task picked: T-RP-K3 — Build `pockethands/lib/screens/ralph_dashboard_screen.dart` (Phase K, Flutter Pockethands client)
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; next-unchecked J2/J3/J4/J6.5/J9 all require a live WSL host install (their exit criteria need SSH-to-WSL verification, systemd-on-WSL, or "reproduce on a real WSL install end-to-end") that depends on the blocked J1. Scanned past them → T-RP-K3 is the first runnable independent task: pure Flutter/Dart, verifiable locally with `flutter test`/`flutter analyze`, depends only on K1+K2 (both done). Picked it.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `flutter test test/ralph_dashboard_screen_test.dart` → 10/10 passed)
- Lint: pass (configured cmd is a no-op; real verification: `flutter analyze lib/screens/ralph_dashboard_screen.dart test/ralph_dashboard_screen_test.dart` → No issues found)
- Sentinel: pass (run iphvjttkowe9pk7dq7c8uy7k — verdict pass, 0 findings, 0 Critical)
- Files changed: pockethands/lib/screens/ralph_dashboard_screen.dart (new), pockethands/test/ralph_dashboard_screen_test.dart (new)
- Commit: ralph(iter-013): T-RP-K3 ralph_dashboard_screen.dart loop dashboard + widget tests
- Notes: RalphDashboardScreen — a ConsumerStatefulWidget polling GET /ralph/status (via RalphApi K1 + serverConfigProvider) every `ralphDashboardPollIntervalProvider` (default 10s, test-overridable). Renders the PRD §6.4 mock: status badge, iter counts, tracker progress bar+%, branch, runtime, ETA; a waiting_for_network soft-state line; a "📈 Productive — extended" hint when currentIterExtensionsUsed>0 (per PRD §5.4/§7.5 — never renders "stuck" UI from elapsed time alone); read-only pending-question cards; current iter log tail in a monospace block; Stop action (AppBar, only when loop active) with an AlertDialog confirm → POST /ralph/stop; queue-halted banner + "N queued" tap strip. Design decisions (reversible, no question raised): (1) navigation to the not-yet-built K3.1/K3.2/K3.3 screens is callback-driven (onStreamLive/onViewReport/onOpenQueue) so this screen never imports siblings that don't exist; a null callback shows a "not wired up yet" snackbar — the status tile (K4) wires the real navigation later. (2) PRD §6.4's mock shows a per-line tracker checkbox list, but GET /ralph/status only returns tracker_done/tracker_total counts (no task-name list — neither /status nor /progress exposes the full tracker), so the dashboard renders a progress bar + percentage instead of individual checkboxes — fidelity-to-available-data, reversible later. (3) body is a SingleChildScrollView+Column (eager layout) not a lazy ListView so all sections are testable. 10 widget tests against a scripted fake Dio HttpClientAdapter (pattern mirrored from ralph_api_test.dart) cover render, the productive hint, pending questions, queue strip hidden/shown+tap, button callbacks, Stop confirm→POST, Stop hidden when completed, queue-halted banner, error state on 404. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the K3 files + checkbox flip + journal.

### iter-014 @ 2026-05-22 18:45 UTC
- Task picked: T-RP-K3.1 — Build `pockethands/lib/screens/ralph_progress_screen.dart` (Phase K, Flutter Pockethands client)
- Task-skip note: first-unchecked T-RP-J1 is `User-blocking` (WSL install + human Claude Max auth) → not runnable autonomously; next-unchecked J2/J3/J4/J6.5/J9 all require a live WSL host install (SSH-to-WSL verification, systemd-on-WSL, or "reproduce on a real WSL install end-to-end") that depends on the blocked J1. Scanned past them → T-RP-K3.1 is the first runnable independent task: pure Flutter/Dart, verifiable locally with `flutter test`/`flutter analyze`, depends only on K1 (RalphProgress models, done). Picked it.
- Result: success
- Tests: pass (configured cmd is a no-op; real verification: `flutter test test/ralph_progress_screen_test.dart` → 7/7 passed)
- Lint: pass (configured cmd is a no-op; real verification: `flutter analyze lib/screens/ralph_progress_screen.dart test/ralph_progress_screen_test.dart` → No issues found)
- Sentinel: pass (run xjrp38zfhkmibxv319kizqd0 — verdict pass, 0 findings, 0 Critical)
- Files changed: pockethands/lib/screens/ralph_progress_screen.dart (new), pockethands/test/ralph_progress_screen_test.dart (new)
- Commit: ralph(iter-014): T-RP-K3.1 ralph_progress_screen.dart rich morning-after report
- Notes: RalphProgressScreen — a ConsumerStatefulWidget fetching GET /ralph/progress once on mount (morning-after report, not a live poll; RefreshIndicator re-fetches) via the K1 RalphApi client + serverConfigProvider. Renders all PRD §5.2 sections in order: 🔴 attention-items card PINNED at top; header card (project/branch/runner/state chrome/timestamps); progress card (tasks done/total + bar, iters run, last outcome, loop_status pid/STOP/blocked flags); recent-activity list; expandable ExpansionTile cards (collapsed by default) for questions+oracle answers, failed iters, hangs, sentinel reviews; the extensions_granted_summary card rendered BETWEEN failed iters and hangs per §7.5 and only when the server sent it (null-omit honoured); commit log pinned at bottom. Design decisions (reversible, no question raised): (1) added an optional `archiveSlug` constructor param — when set the screen reads GET /ralph/review?archive=<slug> (same RalphProgress shape) instead of /progress; the tracker's own T-RP-K3.4 line says "Tap row → opens variant of ralph_progress_screen.dart pointed at GET /ralph/review" so the variant hook is anticipated by the spec, costs one param + one branch, and is forward-compatible. (2) PRD §5.2 hangs/extensions show the §7.5-enriched fields (elapsed_sec_at_kill, extensions_granted, kill_reason) — surfaced in the hang subtitle + expanded pane excerpt. (3) helper functions (_kv, _stateChrome, _fmtDuration) intentionally mirror ralph_dashboard_screen.dart rather than being extracted to a shared file — staying narrowly scoped to K3.1, no edits to the sibling screen. 7 widget tests against a scripted fake Dio HttpClientAdapter (pattern from ralph_dashboard_screen_test.dart) cover: all 10 section cards render from a fully-populated fixture; attention pinned above header (Y-position assert); extensions between failed iters and hangs (Y-position assert); question + failed-iter ExpansionTiles expand to reveal oracle answer / lesson; 404 error state; archiveSlug variant hits /ralph/review not /ralph/progress. Pre-existing unrelated WIP (firebase/FCM files, queue.json, loop.lock) NOT touched — commit scoped to the K3.1 files + checkbox flip + journal.

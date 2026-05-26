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

### oracle @ 2026-05-26 14:55
- Answered: Q-20260526T145302Z-iter1-hung.md → launch flutter debug DETACHED + poll VM URI; never foreground run_flutter_debug.sh (it blocks forever by design → total_timeout). Override default-guess (chunk); root cause is wrong-but-busy path, not too-big task.
- Confidence: high  • Sentinel: not_consulted

## Auto-skip 2026-05-26T15:27:27Z — iter 1
After 2 consecutive hangs on the same task, the loop runner
auto-skipped it and added a FOLLOW-UP item. Task was:

> - [ ] Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.

Investigation: see iter logs in .ralph/iterations/iter-000/
through iter-001/, plus the synthesized question in
.ralph/questions/answered/.

### oracle @ 2026-05-26 16:03
- Answered: Q-20260526T155834Z-iter2-hung.md → CLEAN flutter restart (kill orphaned dart/run_flutter_debug procs, clear URI, foreground the app off the OAuth Custom Tab, bounded curl-verify fresh VM URI) BEFORE a single marionette.connect; CHUNK Preconditions into STEP A (env+URI) / STEP B (bounded attach). Root cause: marionette.connect hung 30+min on a backgrounded app + orphaned DDS (:50794 vs URI :50800), NOT foreground flutter.
- Confidence: high  • Sentinel: not_consulted

### iter-002 @ 2026-05-27 04:15
- Task picked: - [ ] Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (runId khsvlmirmcjmoolyp4ivns7g, verdict pass, 0 findings)
- Files changed: .ralph/guardrails.md, .ralph/tracker.md, .ralph/iterations/iter-002/{preconditions-evidence.md,flutter-debug.log,iter-diff.patch}
- Notes: Followed oracle (Q-20260526T155834Z) operationally WITHOUT chunking the tracker (re-scaffold reset it to monolithic; respected the no-restructure hard rule). Found the exact stale state oracle diagnosed: orphaned DDS :50794, URI file :50800, 2 stale run_flutter_debug.sh procs, app behind OAuth Custom Tab. Clean restart → detached flutter → normalized malformed URI (ws:\/\/ → ws://127.0.0.1:50773/-lVnaDDwwo0=/ws) → curl getVM confirmed live non-paused Flutter isolate → foreground confirmed pockethands (not Chrome) → single marionette.connect SUCCEEDED first try → get_interactive_elements returned live WelcomeStep tree. Restored the 2 wiped guardrail lessons. Left flutter + emulator running for downstream tasks.

### iter-003 @ 2026-05-27 04:18
- Task picked: - [ ] OAuth sign-in with `joseph.evan.lewis@gmail.com` succeeds; the app shows Joseph's GitHub avatar / username on Home.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (runId xrl000hvn1ge56u8bnzyofu7, verdict pass, 0 findings)
- Files changed: .ralph/tracker.md (box flip); evidence in .ralph/iterations/iter-003/{oauth-signin-evidence.md, e2e-evidence/*.png} (gitignored)
- Notes: Env from iter-002 intact (curl getVM on :50773 = live Flutter isolate; flutter run + DDS up; app foreground). marionette.connect once = OK. Drove onboarding: Welcome→Get Started; ServerUrl pre-filled https://oh.jeltechsolutions.com, Test connection="Server is reachable"→Next; GithubSignInStep→tap "Sign in with GitHub" launched Chrome Custom Tab which had Joseph's saved GitHub session → authorized INSTANTLY, NO login form, so password file (present, 600) was NEVER read/echoed. Step 4 read "You're signed in as @joseph-lewis." → Finish setup → Home. OAuth verified 3 ways: onboarding @joseph-lewis copy + Home avatar (CircleAvatar initial "J") + first-sign-in-banner MaterialBanner. Incidental: RenderFlex "OVERFLOWED BY 1" on Home app-bar title — logged in evidence for the §6 polish task + final report; NOT fixed here (one task/iter).

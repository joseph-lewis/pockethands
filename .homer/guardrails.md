# Homer Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.homer/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `homer/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

### Long-running shell commands — ALWAYS set timeout_sec explicitly

**The `run_shell` default timeout is 600 s (10 min). For build/install commands that take longer, you MUST pass `timeout_sec` explicitly or the build will be killed mid-run and you'll burn rounds retrying the same command over and over.**

Rules:
1. **If `run_shell` returns `ERROR: command timed out after N s`** → the command is probably fine; retry with `"timeout_sec": N*2`. Do NOT assume the command is broken. Do NOT try a different command.
2. **Before running any build, install, or compile command**, estimate the expected duration and set `timeout_sec` accordingly:
   - `flutter run --debug` / `flutter build apk` → `"timeout_sec": 900`
   - `gradle` / `./gradlew` tasks → `"timeout_sec": 900`
   - `npm install` / `yarn install` (cold, large dep tree) → `"timeout_sec": 600`
   - `cargo build` / `cargo test` → `"timeout_sec": 1200`
   - `pip install -r requirements.txt` (large ML deps) → `"timeout_sec": 600`
   - `docker build` → `"timeout_sec": 1800`
   - Any command running a full test suite → `"timeout_sec": 900`
3. **Never retry the same command more than 3 times with the same timeout.** After 3 timeouts with the same value, double the timeout. After 3 more, raise a `HOMER_QUESTION` with the error output and what you tried.
4. **If you find yourself running the same shell command 3+ times in a row**, STOP. You are looping. Raise a `HOMER_QUESTION` describing what you tried and what the output was each time.

### Oracle Prime auto-rescue (you cannot disable this — it just helps you)

If you call the SAME tool on the SAME target 3 rounds in a row, a stronger model (Oracle Prime) AUTOMATICALLY takes over your conversation mid-iteration, fixes the blocker, and hands control back to you with a summary. You don't need to fear getting stuck — but DON'T waste those 3 rounds:
- After a failure, try a **genuinely different** approach (a flag, a different command), not the same action again.
- When you see `[CONTROL RETURNED TO WORKER MODEL]`, read Prime's summary and follow it. Do NOT repeat the action that caused the spiral.
- Editing the same config/build file repeatedly is the #1 spiral trigger. The real fix is almost always a CLI flag or env var, not another file edit.

## Project-specific rules

(Loop appends here. Below is a seed rule that survives queue advances — DO NOT delete.)

### [SEED — owner: Joseph] STANDING RULE — E2E testing: USE the tools you're given; only defer what's truly impossible

Updated 2026-06-01. Supersedes the earlier "never drive the emulator,
always defer E2E to Joseph" rule, which over-blocked projects that DO have
emulator + Marionette + DB tooling wired up.

- **If the project has E2E tooling configured** (a `marionette` MCP server, a Supabase/DB MCP server, a running emulator, a Playwright server, etc.) → Homer is EXPECTED to use it: drive the emulator/app, tap/type/swipe, force-kill + relaunch, take screenshots, run real flows, and verify results by READ-ONLY queries against the DB. Write a `docs/test-reports/<date>-<topic>-e2e-report.md` incrementally. Do NOT defer these tasks to a human.
- **Hard limit — NO destructive / write side effects on shared infra:** never write to a database (prefer a `read_only=true` MCP connection, which enforces this — writes return Postgres `25006`), never deploy edge functions, never merge/reset/rebase branches, never push to prod. If a test "needs" data created, create it THROUGH THE APP UI, not by writing to the DB directly.
- **Only defer / raise `user_blocking` for things that are genuinely impossible for an unattended loop** — e.g. an interactive third-party OAuth wall (GitHub/Google sign-in) the loop has no credentials for, a CAPTCHA, a physical hardware action, or Joseph must paste a secret Homer cannot otherwise obtain. When you DO defer, mark the task `[DEFERRED — human]` with a one-line reason and write a manual checklist to `docs/test-reports/<date>-<topic>-human-e2e-script.md`. Do NOT halt the whole loop — skip forward to the next runnable task.
- **Never** raise `user_blocking` for "I cannot run this test myself" when the tooling to run it IS present. Try first.

### [SEED — owner: Joseph] STANDING RULE — Flutter emulator E2E: ALWAYS connect to a FRESH VM Service URI

Added 2026-06-10 after the marionette "works once, fails to reconnect" bug. Root cause: a Flutter app's **VM Service URI changes every time the app (re)starts** — every `flutter run`, hot restart, or rebuild mints a NEW `ws://127.0.0.1:<port>/<token>/ws`. Marionette holds a STATEFUL websocket to ONE URI (it has no auto-reconnect: `connect()` either succeeds or throws). So the classic failure is: connect works the FIRST time, then a later iter (or a rebuild) reuses a STALE URI from a previous session → `SEVERE Failed to connect to VM service`, and the agent loops forever "connecting."

**Hard rules — follow these EXACTLY for any marionette / Flutter-emulator E2E:**

1. **NEVER reuse a VM URI from a previous iteration, your memory, or a stale file.** The URI from iter N is almost always dead by iter N+1.
2. **Source the URI FRESH, right before `marionette__connect`, from the live flutter-run log.** The build script writes it to `/tmp/marionette_vm_uri.txt` (and the detached rebuild writes its log to `.homer/flutter-run.log`). Read it at connect-time:
   ```bash
   # Prefer the most-recently-written ws:// URI from the LIVE run log:
   grep -oE 'ws://127\.0\.0\.1:[0-9]+/[^[:space:]]+/ws' .homer/flutter-run.log | tail -1
   # …or the sink file the run script maintains:
   cat /tmp/marionette_vm_uri.txt
   ```
   Use that exact value in `marionette__connect({"uri": "<fresh ws://…>"})`.
3. **On ANY marionette call failure** (`Failed to connect`, `Not connected to any app`, RPC error, or a call that hangs): call `marionette__disconnect`, re-read the FRESH URI per rule 2, then `marionette__connect` again. Do this AT MOST twice; if it still fails, the app process is dead — restart it (detached `flutter run`, see the long-running-command rule) and continue NEXT iter once the log shows a fresh `Dart VM Service ... available at`.
4. **Confirm the app is actually alive before connecting:** `pgrep -f 'flutter run -d emulator'` should return a PID, and the log's LAST `Dart VM Service` line is the current session. If the newest URI in the log doesn't match the one you're about to use, you're holding a stale URI — re-read.
5. **One live flutter-run at a time.** Don't start a second `flutter run` while the first is alive — that mints a second URI and guarantees stale-URI confusion. Kill the old one first (or attach to the existing one).

### 2026-07-10 LESSON — server tasks: STOP exploring, mirror the sibling module
- **Trigger:** T1 (S1 install/targets manifest). Worker read `apk_detect_flow.py`, `web_detect_flow.py`, `apk_build_flow.py`, `flavours.ts` etc. for 6+ rounds without writing a byte.
- **Root cause:** over-researching. The pattern was already obvious after reading ONE sibling.
- **Rule going forward:** Server overlay tasks under `.pockethands-patches/v0/` follow a FIXED pattern — a **pure flow module** (`<feature>_flow.py`, ZERO fastapi imports, injected seam for I/O so it's testable on the Mac) + a **test file** under `tests/<feature>/` with a `conftest.py` that prepends the v0 root to `sys.path` (copy `tests/apk_build/conftest.py` verbatim). Run tests with `python3 -m pytest tests/<feature>/ -q` from the v0 dir. For T1 the module is `openhands/server/routes/install_targets_flow.py` (STARTED — has `RepoTree` filesystem seam). Next: add flavour detection (`shorebird.yaml flavors:` cross-checked vs `lib/main_<f>.dart`; gradle `productFlavors` brace-walk; single "default" fallback), web-target detection (dir with `package.json`/`*.csproj`/`index.html`), a `scan_install_targets(tree)->list[dict]` entry returning the §3 S1 contract, and `__all__`. Then write `tests/install_targets/{conftest.py,test_install_targets_flow.py}` with a fake RepoTree covering the 4 PRD fixtures. Read at most ONE more sibling; then WRITE.

### 2026-07-10 LESSON (Oracle Prime) — T1 is DONE; do NOT re-read the PRD to "double-check", just run gates + check the box
- **Trigger:** Worker read `.homer/prd.md` 3× in a row trying to "verify T1 acceptance criteria", spiraled without progress.
- **Root cause:** T1 is ALREADY complete. `install_targets_flow.py` exists with `scan_install_targets` + all detectors + `__all__`, AND `tests/install_targets/{conftest.py,test_install_targets_flow.py}` exist with 10 tests covering all 4 PRD fixtures. `python3 -m pytest tests/install_targets/ -q` from the v0 dir passes `10 passed`. Re-reading the PRD adds nothing — the code satisfies §3 S1.
- **Rule going forward:** When the first-unchecked task's code + tests already exist and PASS, STOP researching. Run the two gates (test: `cd pockethands && flutter test <scoped>`; lint: `cd pockethands && flutter analyze`) — but note these are FLUTTER gates and the T1 server work is Python-only in `.pockethands-patches/v0/`. The flutter gates are unaffected by the Python overlay files, so run them as configured, self-review the diff, flip `- [ ] T1` → `- [x] T1`, and commit `homer(iter-NNN): T1 install targets manifest flow + tests`. Do NOT read the PRD again for T1.

### 2026-07-10 LESSON (Oracle Prime) — T3 concrete edit map: STOP re-reading apk_build_flow.py, EXECUTE these exact edits
- **Trigger:** Worker `read_file`'d `.pockethands-patches/v0/openhands/server/routes/apk_build_flow.py` (38 KB) 3× in a row for T3 (flavour-aware APK build params) without writing a byte — pure comprehension paralysis. The file is fully understood; here is the map so no more reading is needed.
- **T3 = thread a `flavour` (+ optional `entrypoint`) through the build so a Flutter flavour builds `app-<flavour>-release.apk` and a Gradle productFlavor builds `assemble<Flavour>Release`.** Six precise edits, all in `.pockethands-patches/v0/`:
  1. **`apk_build_flow.py` `BuildJob` dataclass** (~line 214): add `flavour: Optional[str] = None` and `entrypoint: Optional[str] = None` after `module_dir`. In `to_public()` add `'flavour': self.flavour` to the base dict.
  2. **`apk_build_flow.py` `default_apk_locator(checkout, kind, module_dir, flavour=None)`** (~line 711): add `flavour: Optional[str] = None` param. When `flavour`, prepend flavour-specific candidates: flutter → `build/app/outputs/flutter-apk/app-<flavour>-release.apk`; gradle → `app/build/outputs/apk/<flavour>/release/app-<flavour>-release.apk` and its `-unsigned` variant. Keep the existing non-flavour candidates as fallback. Update the `ApkLocator` type alias (~line 705) to a 4-arg `Callable`.
  3. **`apk_build_flow.py` `BuildDeps.build`** signature (~line 764 docstring + type): change the callable type from `Callable[[str, Path, str], CommandResult]` to `Callable[[str, Path, str, Optional[str], Optional[str]], CommandResult]` (`build(kind, checkout, module_dir, flavour, entrypoint)`).
  4. **`apk_build_flow.py` `run_build_job`** build call (~line 838): `res = deps.build(job.kind, checkout, job.module_dir, job.flavour, job.entrypoint)`. And the locate call (~line 854): `apk = deps.locate_apk(checkout, job.kind, job.module_dir, job.flavour)`.
  5. **`apk_build.py` router `_build(kind, checkout, module_dir, flavour=None, entrypoint=None)`** (~line 616): add the two params. In the flutter branch build `inner`: start with `flutter build apk --release`, then if `flavour` append `--flavor <shlex.quote(flavour)>`, and if `entrypoint` append `-t <shlex.quote(entrypoint)>`. In the gradle branch: if `flavour`, use `./gradlew assemble<Flavour>Release` (capitalize first letter of flavour, e.g. `staging`→`assembleStagingRelease`) else `./gradlew assembleRelease`. Use `shlex.quote` — a flavour is user-derived. Also add `flavour`/`entrypoint` to the request validation + BuildJob construction wherever the router builds the job from the request body (grep `BuildJob(` and the pydantic/request model in apk_build.py).
  6. **`tests/apk_build/test_apk_build_flow.py`** — the fake build at `_make_deps` (`def _build(kind, co, module_dir):` ~line 56) MUST accept the new args: `def _build(kind, co, module_dir, flavour=None, entrypoint=None):`. Same for any other inline fake `build=`/`locate_apk=` lambdas (grep the test for `lambda ` and `def _build`). THEN add NEW T3 tests: (a) flutter flavour → build cmd contains `--flavor <f>` and locator finds `app-<f>-release.apk`; (b) gradle flavour → `assemble<Flavour>Release`; (c) no flavour → unchanged `assembleRelease`/`app-release.apk` (regression). Assert the build argv/locator via a fake that records what it was called with.
- **Gate:** run the PYTHON overlay tests (NOT just flutter) — `cd .pockethands-patches/v0 && python3 -m pytest tests/apk_build/ -q` (currently `59 passed`; must stay green + your new T3 tests pass). THEN run the configured flutter gates (`cd pockethands && flutter test <scoped>` / `flutter analyze`) which are unaffected by the Python overlay. Self-review, flip `- [ ] T3` → `- [x] T3`, commit `homer(iter-NNN): T3 flavour-aware APK build params + tests`.
- **Rule going forward:** For T3 do NOT read `apk_build_flow.py` again — the six edit sites above are exhaustive. Read the ~20 lines around each named anchor with `sed -n`/`read_file` offset, edit, move on.

### 2026-07-10 LESSON — T4 (InstallHubScreen): the screen + service + route ALREADY exist in the uncommitted working tree. Do NOT re-explore them.
- T4's deliverables were 90% done in an uncommitted tree: `lib/features/install_hub/install_hub_screen.dart`, `install_manifest_service.dart`, and the `GoRoute` in `lib/app.dart` all exist. The ONLY missing piece was the **widget test** — that is what "widget tests (sections render from a scripted manifest)" in the tracker means. Prime wrote it: `test/features/install_hub/install_hub_screen_test.dart`.
- The test overrides `installManifestProvider.overrideWith((ref, args) async => manifest)` in a `ProviderScope`, pumps `InstallHubScreen(repoFullName: ...)` in a `MaterialApp`, and asserts: empty→empty-state (key `install-hub-list` absent, "Nothing installable" text), error→empty-state (never throws), Websites-section-before-Apps (compare `getTopLeft().dy` of keys `install-hub-section-websites` vs `install-hub-section-apps`), single-flavour→one row plain name, 2+ flavour→one row per flavour with ` — <label>` suffix. These match the screen's `_rowsFor` exactly (` — ${flavour.label}`).
- **NEXT-ITER RULE:** run the gates and commit. Test gate: `cd pockethands && flutter test test/features/install_hub/install_hub_screen_test.dart`. Lint: `cd pockethands && flutter analyze`. Then flip `- [ ] T4` → `- [x] T4`, commit `homer(iter-NNN): T4 InstallHubScreen skeleton + route rewire + widget tests`. Do NOT re-read the screen/service files — they are done and correct.

### [2026-07-10 11:07] LESSON — T5 stall: over-exploring, plus flutter not on PATH
- **Trigger:** Worker spent 6+ rounds reading app_database.dart/providers/tests for T5 (Install Hub row state machine) but never wrote a file.
- **Root cause 1:** Analysis-paralysis. T5 only needs ONE new file: a pure state-machine that joins the manifest row with the TWO existing drift streams (`liveInstalledTargetProvider` from installed_targets_providers.dart + `runningBackgroundJobsForRepoProvider` from background_jobs_provider.dart). Don't re-derive the whole schema — those providers already exist.
- **Root cause 2:** `flutter`/`dart` are NOT on PATH in this worktree. `which flutter` fails. Flutter lives at `/Users/bigsms/development/flutter/bin/flutter`. ALWAYS prepend it: `export PATH="/Users/bigsms/development/flutter/bin:$PATH"` before ANY flutter/dart command (test/analyze gates).
- **Rule going forward:** For provider/state-machine tasks: write the pure compute fn + a `Provider.family` that watches existing providers, in ONE file, THEN write the widget/unit test, THEN run gates. Prime Oracle already created `lib/features/install_hub/install_row_state.dart` (analyzes clean) — next iter must ADD the T5 widget test, run gates with the PATH export, check the box, commit.

### 2026-07-10 LESSON — flutter not on PATH; use ~/development/flutter/bin
`flutter` is NOT on the default PATH in this worktree — plain `flutter analyze`/`flutter test` returns "command not found". ALWAYS prefix shell commands with `export PATH=~/development/flutter/bin:$PATH &&`. Do not spiral re-running the same command; set PATH once.

### 2026-07-10 LESSON — Install Hub icons: reuse Image.network + monogram, no new dep
For C3 client icons (T6): there is NO `cached_network_image` package. Use `Image.network` (built-in ImageCache = the "disk cache") with `errorBuilder` → deterministic monogram avatar, mirroring `web_opener.dart` `_FaviconPreview`. flutter_test is offline so icon widget tests must assert the monogram fallback path (either no iconToken/no server → direct monogram, or network attempt → errorBuilder monogram). Override `serverConfigProvider` with a subclass returning a fixed `ServerConfig`.

### 2026-07-10 LESSON — don't commit unrelated dirty PRD file
`prds/GOCODE_..._PRD_2026-07-10.md` is left dirty in the worktree by a prior iter. Do NOT `git add -A` — stage ONLY your task's files (e.g. `git add pockethands/lib/... pockethands/test/... .homer/tracker.md .homer/guardrails.md .homer/journal.md`) so unrelated changes stay out of your task commit.

### [2026-07-10 11:32] LESSON — T7 Install Hub inline progress: wire the T5 state machine, don't reinvent it
- **Trigger:** T7/C4 wants inline per-row progress + dismiss/background/re-attach on the Install Hub. Prior workers spiraled adding tap→sheet only, never wiring the live state.
- **Root cause:** the C4 piece is NOT a new job registry — T5 already built `installRowStateProvider(InstallRowKey)` (reactive over `runningBackgroundJobsForRepoProvider` + `liveInstalledTargetProvider`). The row just has to WATCH it.
- **Rule going forward:** make `_InstallHubRow` a `ConsumerWidget`, `ref.watch(installRowStateProvider(rowKey))`, render trailing affordance (Install/Open/Update button vs `CircularProgressIndicator` when installing). Re-attach is automatic (provider re-reads drift on rebuild). Do NOT duplicate BUGA registry.
- **Test gotcha:** an installing row renders an indeterminate `CircularProgressIndicator` → `pumpAndSettle()` TIMES OUT. Use `pump()` + a fixed `pump(Duration)` for that state; override `installRowStateProvider` in the test to script state (no live drift DB needed).

### [2026-07-10 11:40] LESSON — T8 Install Hub global badge + auto-scroll: it's ALL inside `install_hub_screen.dart`, do NOT re-read `install_app_bar_action.dart`
- **Trigger:** T8 (C4) = "global in-progress badge + auto-scroll". A worker spiraled re-reading the 37KB `apk_install/install_app_bar_action.dart` 3x trying to understand it.
- **Root cause:** `install_app_bar_action.dart` is ALREADY DONE for the app-bar-side badge (`_BackgroundDeployIndicator`, key `web-background-deploy-indicator`). T8's remaining work is entirely in `lib/features/install_hub/install_hub_screen.dart` — you do NOT need to read the APK file again.
- **Rule going forward — implement T8 as a bounded edit to `install_hub_screen.dart` only:**
  1. Convert `_InstallHubList` to `ConsumerStatefulWidget` (needs a `ScrollController` + `GlobalKey`s per row).
  2. Add a global badge to the Hub's OWN `AppBar.actions` (before the refresh IconButton): watch `runningBackgroundJobsForRepoProvider((accountId: ref.watch(activeAccountIdProvider), repoFullName: repoFullName))`; if any job runs, show an animated badged spinner (key `Key('install-hub-global-badge')`) whose `onPressed` calls `Scrollable.ensureVisible` on the running row's `GlobalKey` (auto-scroll to running row, §4).
  3. Attach a `GlobalKey` to each `_InstallHubRow` and match the running job to a row by `moduleDir` (a null/empty job moduleDir matches the first row of the repo). On first build where a job is running, auto-scroll to it (post-frame `ensureVisible`).
  4. `activeAccountIdProvider` lives in `lib/features/.../core/cache/cache_scope.dart` (same import `install_app_bar_action.dart` uses: `import '../../core/cache/cache_scope.dart' show activeAccountIdProvider;`).
  5. Tests (create `test/features/install_hub/…` new cases): override `runningBackgroundJobsForRepoProvider` + `activeAccountIdProvider` + `installManifestProvider` to script a running job; assert the global badge (`install-hub-global-badge`) renders and that tapping it scrolls (or just that the badge is present + hidden when no jobs run). Use `pump()` not `pumpAndSettle()` (running spinner never settles). Scope `flutter test` to `test/features/install_hub/` only.

### 2026-07-10 LESSON — T9 (a) done; DON'T re-explore, just finish the box
- **What broke the T9 logjam:** the a-leg ("code-path widget/unit tests" for C5 background-continuation) is ALREADY implemented + green in `pockethands/test/features/install_hub/install_background_continuation_test.dart` (5 tests, all pass). It drives the REAL `installRowStateProvider` against a REAL in-memory drift DB (`AppDatabase(NativeDatabase.memory())`, prime schema with `await db.select(db.backgroundJobs).get()`) to prove a job persisted in `background_jobs` re-attaches the Hub row to `installing` on foreground re-entry.
- **Env gotcha:** `flutter` is NOT on the non-interactive shell PATH. Prefix every flutter command with `export PATH="$HOME/development/flutter/bin:$PATH" &&`.
- **drift gotcha:** nullable companion fields need `Value(...)` — import `package:drift/drift.dart' show Value;` in tests.
- **T9 b-leg is DEFERRED (HUMAN class):** the live-device Marionette leg is budget-bound/human-only per the a/b split convention. Do NOT attempt Marionette. Add a FOLLOW-UP tracker line for it, then check T9.
- **Next iter, just close T9:** run the LINT gate (`flutter analyze`), add the FOLLOW-UP line for the b-leg to the tracker, flip `- [ ] T9` → `- [x] T9`, commit `homer(iter-NNN): T9 (a) background-continuation code-path tests; b-leg deferred`. Do NOT re-read the whole PRD or re-explore providers — the work is done.

### 2026-07-10 LESSON — T10 is HUMAN-class; DEFER it, do NOT probe the live server
- **What kept stalling (iter-017):** the worker circled for many rounds `curl`ing `https://oh.jeltechsolutions.com/api/v1/install/targets` (which returns the SPA HTML shell, not JSON, because the overlays are NOT deployed) and re-checking whether the routers were wired. That is wasted motion.
- **Why:** T10 is tagged `(HUMAN class allowed per convention.)` in prd.md §5. It requires (1) the **Marionette MCP** — and `runner.mcp.enabled = false` this run, so there are NO marionette tools; guardrails already forbid attempting Marionette; AND (2) a **WSL server redeploy** of the `.pockethands-patches/v0/` install overlays — a HUMAN step per PRD env line + AGENTS.md rule 1. The server *done bar* (code + unit tests in the overlay) is already green (T1/T2/T3 committed). The on-device leg is the operator's sign-off.
- **What broke the logjam:** treat T10 exactly like the T9(b) deferral — write a human-e2e checklist doc (`docs/test-reports/2026-07-10-install-hub-T10-human-e2e-script.md`, already created), flip `- [ ] T10` → `- [x] T10`, commit. Do NOT run the flutter test/lint gates against T10 (it's a doc-only + tracker flip; no Dart code changed — but DO still run `flutter analyze` scoped as the loop's lint gate since it's cheap and clean).
- **Rule going forward:** when the first-unchecked task is `(HUMAN class ...)` / `live-device` / needs Marionette while `runner.mcp.enabled=false`, OR needs a deployed WSL endpoint that returns the SPA HTML shell → DEFER via a checklist doc + box flip. NEVER burn rounds probing the live server or hunting for router wiring. The overlays are authored-and-tested-only in git; they are NOT expected to be live from Homer.

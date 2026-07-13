---
tags: [project-doc, openhandapp, homer, e2e, physical-device, recovery]
date: 2026-07-11
status: in-progress
---
# GoCode Live E2E Completion Recovery PRD

## Purpose

Complete the live-device scenarios that the prior loop falsely closed through
`PRIME-EXHAUSTED` or “human” relabelling. Run from merged `main`, using physical
device `RF8R11D6J9T` and disposable GitHub repository
`joseph-lewis/gocode-test`. Test through the real GoCode UI, fix every discovered
product or harness defect, redeploy/reinstall as needed, and repeat until live
evidence passes.

## Non-negotiable completion contract

- A checked box means the named scenario passed on the physical phone. Code
  audit, widget tests, scripts for a future human, `PRIME-EXHAUSTED`, or task
  relabelling do not satisfy a live task.
- Never split a required live scenario into an `[x]` audit half plus a deferred
  live half. Supporting tests are welcome, but the parent remains unchecked.
- Never check a task merely to move the loop forward.
- Genuine human blockers are only unavailable secrets/private provider keys,
  inaccessible 2FA/CAPTCHA, a second identity not already provided, payment,
  legal approval, or physically disconnected hardware after automated recovery.
- A locked screen, dead VM URI, stopped `flutter run`, stale Marionette process,
  WSL quoting error, missing Docker overlay, or operation longer than one
  iteration is an engineering/harness problem to recover from—not a human task.
- Every task needs distinct screenshots, timestamped logs, external effect
  verification, and a report section. Screenshots alone cannot prove streaming;
  use timestamped event/frame evidence where needed.

## Persistent live-device harness

Before feature work, create a run-owned harness under
`.homer/e2e-runtime/` (ignored runtime state):

- `device.json`: serial, app package, current PID, wake/stay-awake state.
- `flutter.json`: managed `flutter run` PID, current VM-service URI, log path,
  startup timestamp, restart count, and health probe result.
- `scenario.json`: current task, phase, conversation/project/repo/job/loop IDs,
  started/updated timestamps, next action, and artifact paths.
- `events.jsonl`: append-only phase transitions and recovery actions.
- `errors.jsonl`: append-only, deduplicated transient-error records containing
  timestamp, scenario/phase, source (`flutter_run`, logcat, Marionette, server,
  or visible UI), normalized stack/error signature, first/last occurrence,
  occurrence count, nearby correlation IDs, and artifact paths.

At the start of every iteration:

1. Verify `RF8R11D6J9T` through ADB; wake/unlock with permitted ADB input and set
   `svc power stayon usb`.
2. Verify GoCode PID and the managed `flutter run` process.
3. Probe the recorded VM URI. If stale/dead, terminate only the run-owned stale
   process, launch `flutter run -d RF8R11D6J9T --debug` in the background,
   discover the new URI from logs, update state atomically, and reconnect
   Marionette.
4. Restore the scenario checkpoint and continue its next phase. Never restart a
   long server job merely because the iteration changed.
5. Use ADB/UIAutomator only as a fallback or for Android system surfaces;
   Marionette is primary for Flutter UI.
6. Keep continuous run-owned watchers on the managed Flutter log and filtered
   package logcat for the entire scenario—not only when the worker happens to
   inspect the screen. Match unhandled exceptions, Flutter framework assertions,
   fatal signals, ANRs, crashes, red error surfaces, HTTP failures, warmup/job
   failures, and repeated warnings tied to GoCode. On first occurrence, capture
   the current screen/widget tree, ±100 log lines, process/route/scenario state,
   and append a deduplicated `errors.jsonl` record. Watchers must survive fresh
   Homer iterations and record errors that appear for only a few seconds.
7. At each phase boundary and before checking any task, drain `errors.jsonl`.
   Every new app-related signature becomes a concrete blocking defect:
   reproduce → diagnose → focused fix → rebuild/redeploy → repeat the live phase.
   A scenario cannot pass while it has an unresolved error signature, even if
   the UI recovered or the error disappeared before the next screenshot.
8. Logs are necessary but not sufficient: SnackBars, toasts, banners, dialogs,
   and short-lived inline errors are not guaranteed to be emitted to Flutter or
   Android logs. Capture a widget-tree/UIAutomator snapshot and screenshot
   immediately before and after every consequential tap, then sample again
   after transient UI animation settles. OCR/search those artifacts for
   `error`, `failed`, `unavailable`, `coming soon`, `retry`, and equivalent
   placeholder/failure language. Persist unexpected visible states in
   `errors.jsonl` and apply the same blocking fix-and-retest contract.
9. **No advertised placeholders or silent no-ops.** Inventory every
   production-reachable control, route, platform intent, feature flag, and
   capability fallback. No enabled or apparently enabled surface may say
   `coming soon`, `not available yet`, `next update`, `placeholder`, or
   equivalent; report fabricated success; silently discard input; or invoke a
   null/stub backend. Implement and live-test the promised behavior. If a
   capability is genuinely unsupported on a platform/build, hide or clearly
   disable it before interaction with accurate, actionable copy. Prove test-only
   defensive fallbacks unreachable in every production route/build.

Long operations must be represented as resumable phases such as
`triggered → server_running → app_backgrounded → resumed → completed →
effect_verified`. One iteration may start a job and exit successfully after
persisting the checkpoint; later iterations continue observation.

## Tasks

- [ ] **R1 — Build and prove the persistent live-device harness.** Implement the
  runtime/checkpoint helper, recover from a deliberately stale VM URI and a
  stopped `flutter run`, reconnect Marionette automatically, foreground GoCode,
  and demonstrate that a scenario resumes in the next iteration without losing
  IDs or artifacts. Also prove continuous error capture by injecting a harmless
  short-lived test error/banner and showing that the watcher preserves its
  screenshot, logs, signature, count, and scenario context after it disappears.

- [ ] **R1b — Fix disposed chat-event updates observed live.** Reproduce the
  repeating physical-device exception
  `ChatEventsController._pollOnce → _apply → state= → Element.markNeedsBuild`
  with Flutter assertion `_lifecycleState != _ElementLifecycle.defunct`
  (`chat_screen.dart` around line 880 in the 2026-07-11 build). Audit controller
  disposal, polling cancellation, provider auto-dispose/keepalive behavior, and
  all asynchronous state writes—not just one assignment. Stop timers/requests
  on disposal and guard every completion path so no provider/listener updates a
  defunct element. Add a regression test that disposes/navigates/model-switches
  while a poll and stream update are in flight, then live-retest the original
  warmup/local-model flow. Require zero occurrences in both managed Flutter logs
  and package logcat over a sustained scenario; UI recovery alone is not a pass.

- [ ] **R2 — Autopilot complete journey.** Fix remaining server packaging
  as bounded checkpoints below; this umbrella remains unchecked until R2.1–R2.6
  all pass with one correlation chain.

- [ ] **R2.1 — Repair and deploy Autopilot packaging.** Fix
  `templates/config.json.tmpl`, `wt_ensure`, and successors in Mac-authored
  overlays, deploy through the runbook, and prove a clean fresh container has
  every required file/helper before touching the phone.
- [ ] **R2.2 — Synthesize and start through GoCode.** On the phone, submit a
  natural-language objective, prove classifier/synthesis/PRD persistence and
  loop start, and capture correlated client/server/watcher evidence with no
  warmup, attachment, 4xx, or 5xx failure.
- [ ] **R2.2q — Cursor-style queued prompts and truthful chat working state.**
  Treat the 2026-07-11 physical-device screenshot with two faded user prompts,
  no queue banner/actions, and no `Working on it…` placeholder as a failing
  baseline—not as successful queue testing. First correlate the UI, client
  journal, `/send-message`, `/pending-messages`, event stream, and server agent
  state to determine for each prompt whether it was actively accepted, queued,
  cancelled, failed, or stranded as an optimistic-only row. Fix the complete
  lifecycle rather than only restyling it. Preserve and compare against
  `docs/test-reports/e2e-2026-07-11-chat-queue-failing-baseline.png`:

  - Model exactly one active turn plus an ordered, server-authoritative queue.
    A rapid second/subsequent send must enqueue atomically even while the first
    POST or state poll is in flight; never route from a stale `AgentStatus`, lose
    a prompt, send two prompts concurrently, or leave duplicate/faded bubbles.
    Persist queue identity, order, text, state, idempotency key, timestamps, and
    conversation/account scope across navigation, keyboard close, background,
    force-stop/reopen, reconnect, server restart, and task-id→conversation-id
    handoff.
  - Match Cursor's useful controls: a compact `N queued` banner immediately
    above the composer; expand to view full prompts and queue positions; edit,
    remove, and drag-reorder any not-yet-dispatched prompt at any time; confirm
    server success or visibly roll back/retry. Provide a distinct explicit
    `Stop current response` action for the active turn—deleting a queued prompt
    must never cancel the active turn, and stopping the active turn must not
    silently discard the remaining queue. Do not use a racy clear-all/re-add
    sequence or a local-only delete that the server may later deliver.
  - Render every send state truthfully. The user prompt appears immediately at
    normal readable opacity with an accessible `Sending`, `Queued #N`,
    `Running`, `Failed`, or `Cancelled` state. Put the assistant
    `Working on it…` typing placeholder in the transcript directly beneath the
    active user prompt—where the answer will appear—not permanently above the
    composer. On first assistant delta, replace that exact placeholder in place
    with the same incrementally growing assistant bubble. Show a compact
    thinking/tool-paused state only while genuinely awaiting output, and never
    overlap it with an already-streaming/completed reply or show it for queued
    prompts that have not started.
  - Define question precedence. If the active model asks one or multiple
    questions, keep later ordinary prompts safely queued, surface the question
    card and pending-question affordance, accept/retry the answer exactly once,
    and resume the same turn before draining later prompts unless the user
    explicitly reorders/removes them. Editing/removing queued prompts while a
    question is open must remain safe.
  - Add structured lifecycle logging for
    `intent_created → post_started → accepted|queued(position,id) →
    dispatched → first_delta → streaming → awaiting_question|tool_wait →
    completed|cancelled|failed → reconciled`, carrying redacted
    conversation/message/queue/request/correlation IDs and queue revision.
    Reconcile by stable IDs, not message text, including identical prompts.
  - Add unit/widget/server tests plus a real `RF8R11D6J9T` E2E burst matrix:
    2, 5, and 10 rapid prompts; identical texts; edit/delete/reorder before
    dispatch; stop active while queued items remain; model question mid-queue;
    offline/reconnect; app background/kill/reopen; server restart; send and
    queue 401/409/429/500/timeouts; streaming/tool turns; and active completion
    racing a queue mutation. Verify remote file/commit effects occur once and
    in displayed order. Capture screenshots/UI trees and correlated client and
    server logs for active, queued-expanded, edited, removed, question,
    streaming, cancelled, failed/retry, and recovered states.
- [ ] **R2.2b — Background launch and chat-owned Autopilot progress UX.**
  This is a final evidence gate, not one atomic iteration. It remains unchecked
  until R2.2b.1–R2.2b.6 all pass for one correlated run and the checkpoint
  artifacts contain no unresolved watcher signature. A child may be checked
  once its named live checkpoint passes; a later product fix must retest only
  affected children plus this parent audit, not erase unrelated banked proof.
- [ ] **R2.2b.1 — Launch transition and chat-local thinking.** Reproduce the
  baseline, launch from one entry point, and prove synthesis/startup shows the
  existing inline pending/thinking/working animation only in the originating
  chat. Replace it promptly with a concise Autopilot-started transcript event
  when the loop starts. Capture UI trees, screenshots, IDs, and timestamped
  client/server logs through `requested → synthesized → starting → running`.
- [ ] **R2.2b.2 — No global launch UI leakage.** Prove the persistent Home
  SnackBar `Plan ready — building it autonomously now.` with `View PRD` is gone.
  Home, Projects, Settings, unrelated chats, and every bottom tab must contain
  no global banner/SnackBar while the loop continues. Use
  `docs/test-reports/e2e-2026-07-11-autopilot-background-progress/home-global-plan-ready-regression.png`
  as the failing baseline.
- [ ] **R2.2b.3 — Collapsed and expanded chat progress.** In the originating
  chat, prove `AutopilotRoofBanner` is the single live progress surface under
  the app bar: collapsed by default with status, mini progress, current
  task/iteration, and expand affordance; expanded with checklist,
  Stream/Progress, Worker/Oracle/Prime, runtime/ETA/tokens, pending questions,
  Stop, View PRD, and Open full report. Do not duplicate it in a composer strip.
- [ ] **R2.2b.4 — Background, reopen, and deep-link continuity.** While the
  correlated loop stays server-side, complete R2.2b.4a–R2.2b.4d against one
  persisted correlation chain. This is a parent evidence gate; do not repeat a
  passed child merely because a later child needs a product fix.
- [ ] **R2.2b.4a — Establish one observable continuity baseline.** Start or
  recover exactly one real running Autopilot loop, record its conversation,
  project, loop, task, iteration, and progress IDs, and persist the correlation
  plus initial screenshot/UI tree/client+server logs before any lifecycle action.
  A sandbox warmup or chat whose loop is not observable is not a baseline.
- [ ] **R2.2b.4b — Tab, background, and lock continuity.** Against the R2.2b.4a
  baseline, navigate every bottom tab, background/foreground, and lock/unlock.
  Prove the same IDs remain, progress resumes, no launch UI leaks globally, and
  the server-side loop was neither duplicated nor restarted.
- [ ] **R2.2b.4c — Force-stop and reopen continuity.** Force-stop and reopen
  GoCode while the same baseline loop remains server-side. Prove the same
  conversation/project/loop IDs and current progress recover without replaying
  launch UI or starting a replacement loop.
- [ ] **R2.2b.4d — Conversation deep-link continuity.** On a build containing
  the host-scoped Android intent filters and app-level deep-link listener,
  invoke `oh://conversations/<baseline-conversation-id>`. Prove Android resolves
  it to GoCode MainActivity (not the OAuth CallbackActivity), the matching chat
  opens, OAuth callback hosts still resolve to flutter_web_auth_2, and the same
  loop/progress IDs remain visible. Preserve `adb am start -W` output,
  screenshot/UI tree, and correlated logs.
- [ ] **R2.2b.5 — Needs-you and terminal summary.** Exercise a pending question,
  then terminal completion. Remove working animation; retain a compact chat
  summary with result, tasks, branch/commits, failures/caveats; and expose Review
  & Merge/Open report from the completed banner or summary.
- [ ] **R2.2b.6 — Entry-point and evidence audit.** Live-test long-press,
  overflow, `/autopilot`, auto-route, and suggestion-chip entry points on
  `RF8R11D6J9T`. At least one full path must carry one correlation chain through
  R2.2b.1–R2.2b.5; the remaining entry points may stop after proving equivalent
  launch routing. Audit distinct screenshots/UI trees, watcher errors, and
  timestamped logs before checking the R2.2b parent.
- [ ] **R2.3 — Observe active execution.** Verify Active Runs, live Stream,
  Progress, and Worker/Oracle/Prime labels across at least two iterations while
  preserving loop/conversation/project IDs.
- [ ] **R2.4 — Pause, question, answer, and resume.** Exercise user pause,
  needs-you clarification, phone answer submission, automatic continuation, app
  background/reopen, and server restart without losing the run.
- [ ] **R2.5 — Complete and verify Git artifact.** Wait to terminal completion
  and verify the produced `gocode-test` branch, commits, model-consumption logs,
  remote refs, and no unresolved watcher signature.
- [ ] **R2.6 — Review and merge through GoCode.** Open Review & Merge on the
  phone, inspect diff/checks, merge safely, and verify the remote default branch
  and final mobile state.

- [ ] **R2b — Remove phone-side PRD attachment requirement from legacy
  Autopilot commands.** Reproduce the transient `Attach a PRD markdown file to
  start an Autopilot loop.` SnackBar emitted by the legacy `/ralph` start path.
  A phone user must never need to create, locate, or attach `prd.md`. Unify
  `/ralph`, `/autopilot`, the composer overflow action, send-button long press,
  auto-routing, and suggestion-chip acceptance behind the same synthesis flow:
  accept the user's natural-language objective, ask bounded clarifying questions
  when materially ambiguous, internally generate and persist the checkbox PRD,
  preview it only on demand, then start the loop. Preserve explicit markdown
  attachment only as an optional advanced import/queue action—not a prerequisite.
  Remove or rewrite `SlashCommandNeedsPrd` for start, update help/copy/tests, and
  live-prove terse, detailed, ambiguous, and explicit `/ralph` requests on
  `RF8R11D6J9T` without opening a file picker or showing attachment guidance.

- [ ] **R2c — Live question/answer mobile UX and continuation.** Through a real
  GoCode Autopilot synthesis and a separate in-loop escalation, force the model
  to ask questions before proceeding. On `RF8R11D6J9T`, test one question,
  multiple questions, single-select, multi-select, always-available Other/free
  text, keyboard open/close, validation, submit loading, duplicate-tap
  prevention, retry after network loss/5xx, stale 403/404 rounds, app
  background/reopen, and rotation/font scaling. Verify questions are readable,
  scrollable, reachable above the composer/keyboard, visually associated with
  the requesting model/Autopilot run, and accessible by semantics/focus order.
  Submit answers through the UI, prove the exact round ID/payload server-side,
  show an unambiguous sent state and transcript echo, and verify synthesis or the
  paused loop automatically continues using those answers. Capture every
  transient state with screenshots/UI trees and client/server correlation logs.
  Existing widget and mocked HTTP tests are useful regression coverage but are
  not completion evidence for this task.

- [ ] **R3 — Complete Git lifecycle and publishing settings.** Through GoCode,
  verify fetch/pull, edit/commit/push, remote change then pull, safe merge,
  deliberate non-fast-forward/conflict and recovery, protected-branch UX without
  changing production policy, local-first publish, auto-push OFF/ON,
  AI/Auto/Plain commit messages, default branch, per-project override, and
  push-on-every-prompt. Verify exact remote refs, SHAs, authors, and messages.

- [ ] **R4 — Repair and prove local GGUF/offline operation.** Reproduce and
  symbolicate the `fcllama` SIGSEGV. Test GGUF compatibility and available ABI
  variants; patch/replace the binding or choose a verified compatible free model
  without weakening the feature. Complete online and fully offline local turns,
  persistence/reopen, offline Ask/Continue decision UX, no-model UX, and network
  recovery on the phone.

- [ ] **R4b — Ship real on-device project download; remove the placeholder.**
  Reproduce the physical-device Project Offline toggle that currently displays
  `Offline download is coming soon.`. This is not acceptable degradation:
  `offlineFileSourceProvider` is still a null T-L7c2 shim and
  `OfflineProjectController.canDownload` therefore deliberately returns false.
  Implement the production, authenticated, account- and repository-scoped file
  source using the supported server/sandbox Git or repository-content path
  (add the required Mac-authored backend overlay/API only if no safe existing
  path exists). Materialize a complete bounded repository snapshot under
  app-controlled device storage, preserving paths and executable/text bytes
  safely while rejecting traversal/symlink escapes. Provide real progress,
  byte/file totals, cancellation, resumable/retry behavior, refresh/update,
  storage-capacity checks, atomic completion, integrity verification, and
  cleanup/LRU eviction without cross-account leakage. Wire the Project toggle
  to start this download and expose useful progress/error/retry state; remove
  the `coming soon` branch and replace its test with production-source,
  download, failure, cancellation, persistence, isolation, and eviction tests.
  On `RF8R11D6J9T`, download `gocode-test` through GoCode, force-stop/reopen,
  enable airplane mode, browse/read the downloaded project and complete an
  Offline Ask with the downloaded local model, then reconnect and refresh.
  Verify files physically exist in the app sandbox and no network request is
  required during the offline read/Ask. Capture transient UI states and
  timestamped client/server logs. Do not check this task based on mocks alone.

- [ ] **R5 — Live notification gating.** Set quiet hours around current device
  time through GoCode, trigger real test/agent events, prove suppression in
  notification logs/tray, move outside the window and prove delivery, and verify
  event-kind plus minimum-duration toggles. Desktop receipt alone may remain an
  explicit external-device caveat.

- [ ] **R6 — Website background deploy/open/redeploy.** Generate or use an
  installable `gocode-test` web target, deploy from Install Hub, background and
  force-stop/reopen GoCode during safe phases, prove persistent progress,
  cancellation/retry, completion, HTTPS Open, update/redeploy, distinct variant
  state, and no indefinite timer. Fix and live-retest defects.

- [ ] **R7 — Physical APK build/install/flavors.** Deploy required APK-build
  overlays, create/use a safe Android fixture in `gocode-test`, build through
  Install Hub across iterations, background/reopen, install on
  `RF8R11D6J9T`, launch it, verify package/name/icon/flavor, and exercise
  failure/retry plus crash reporting.

- [ ] **R8 — BYOK live matrix.** Test every already-configured free/BYOK profile
  without exposing keys: refresh models, send a real turn, verify persistence
  and useful 401/403/404/429 UX. If a provider has no configured key, record only
  that specific provider as requiring a key; do not defer the configured matrix.

- [ ] **R9 — Sandbox startup measurements and optimization.** Capture five cold
  and five same-repo resume runs with all required phase timings, calculate
  p50/p95, fix the largest avoidable delays, then repeat five plus five and
  compare against ≤15s cold and ≤8s resume targets.

- [ ] **R10 — Uninterrupted New Project golden journey.** New Project → natural
  language website prompt → real files → new uniquely named GitHub repo → Home
  and search → Install Hub deploy → open HTTPS site → request visible revision →
  push/redeploy → verify update. Persist checkpoints but preserve one logical
  journey and correlation chain across iterations.

- [ ] **R11 — Full Android and app interaction sweep.** Live-test Home/Projects,
  navigation/back stack, keyboard/focus, rotation, large text, semantics/tap
  targets, contrast, auth/session recovery, permissions grant/deny/permanent
  deny, share intent, notification/chat/project deep links, background,
  force-stop, restart, empty/error/offline states, and visual UX. Fix and repeat.

- [ ] **R12 — Failure matrix and single-user security/privacy.** Inject bounded
  offline/DNS/401/403/404/409/422/429/500, restart, SSE interruption, Git
  conflict, timeout, clone/build failure, and process-death cases. Verify stable
  correlation IDs, useful phase logs, idempotent retries, and no secrets or
  cross-user identifiers in UI/logs/artifacts.

- [ ] **R13 — Dual-account isolation.** Use a second already-accessible test
  identity if one is available without requesting payment or inaccessible 2FA;
  prove users cannot see each other’s conversations, repos, secrets, settings,
  MCP configuration, jobs, or notifications. If no second identity is available,
  leave this task unchecked with the exact account prerequisite; do not mark the
  whole PRD complete.

- [ ] **R14 — True streaming, pending indicator, and follow-mode scrolling.**
  Complete T22 end to end: correlation logging across provider→server→SSE→Flutter
  →render, repeated ≥1,000-word and tool turns, locate/fix buffering, inline
  pending/thinking state with no overlap, same-bubble incremental growth,
  auto-follow while near bottom, no yank while the user reads history,
  jump-to-latest/unread state, pagination stability, reconnect, cancel, error,
  and consecutive sends.

- [ ] **R14b — Local-model warmup race and model-badge state.** Reproduce the
  2026-07-11 live-device state where a chat visibly selected the downloaded
  `Gemma 3 270M` local model (green availability dot) but continued showing
  “Warming up your sandbox…” for more than one hour. Trace startup ordering
  across persisted-model hydration, `_maybeWarmExistingChat`,
  `applyProfileSelection`, and `SandboxWarmupController`; ensure a local lane
  never starts or retains a cloud sandbox warmup, and that an asynchronous local
  rebind atomically cancels/hides any already-started warmup. Add a bounded
  watchdog so any real cloud warmup transitions to ready or an actionable
  retry/error state within the configured timeout—never an indefinite spinner.
  Audit the model chip colours and semantics: green means downloaded/available;
  pink/red must only communicate a clearly labelled warning/error, not normal
  local selection. Live-test cold open, persisted-local reopen, rapid model
  switching, failed local load, offline open, stale warmup restoration, and
  cloud→local→cloud switching on `RF8R11D6J9T`. Capture before/after screenshots
  and timestamped warmup/profile/lane transitions.

- [ ] **R16 — Complete MCP authoring, import, testing, and observability.**
  Remove unfinished MCP UX in `mcp_global_screen.dart`, `mcp_service.dart`,
  `mcp_admin_screen.dart`, and server overlays. Implement authenticated per-user
  persistence for Remote URL/SHTTP/SSE entries; secret-safe headers;
  Cursor/Claude/OpenHands JSON parsing, normalization, security classification,
  preview, conflict handling, and import; and a real isolated connection probe
  that performs initialization plus `tools/list` with bounded resources,
  cancellation, cleanup, redaction, SSRF defenses, and cross-user isolation.
  Never display `OK` before a real handshake. Implement and route the
  reconciler-log viewer. Replace tests expecting no POST or “next update” copy.
  Live-test good, missing-executable, malformed, bad-key, refused, timeout,
  protocol-mismatch, duplicate-import, restart, and two-user cases.

- [ ] **R17 — Complete native share intake without silent data loss.** GoCode
  is an Android share target while `SystemShareIntakeService` returns no initial
  images and emits no warm shares. Implement cold/warm single/multiple image
  intake, content-URI copying, MIME/byte/size validation, deduplication,
  cancellation cleanup, account switching, process death, and
  conversation/new-project routing. Add the iOS Share Extension or do not
  advertise unsupported iOS share targets. Give explicit unsupported-media
  feedback. Physically share from Photos/Files into GoCode on `RF8R11D6J9T`,
  preview/send it, and prove no duplicate, stale, or cross-account payload.

- [ ] **R18 — Close local/offline edit and synchronization shims.** Replace
  null production checkout/commit/push/PR/handoff providers in
  `edit_repo_providers.dart`, `local_sync_providers.dart`, and every reachable
  entry point with account-scoped on-device Git plus owner-scoped server GitOps.
  Support private checkout, offline edit/stage/commit/history, reconnect push,
  PR creation, protected branches, non-fast-forward/conflict recovery,
  idempotent persisted outbox, cancellation, restart, and account fencing.
  Credentials remain server-side; reject path/symlink escapes and stale-account
  jobs. Live-test offline edit→commit→reconnect→push/PR against `gocode-test`;
  mocked provider overrides cannot complete this task.

- [ ] **R19 — Production platform capability closure.** Verify every shipped
  Android/iOS/web flavor selects real implementations for local inference,
  voice recording/transcription, Firebase push, permissions, and lifecycle.
  Supported Android local models must execute natively; unsupported builds hide
  choices before selection. Native voice must record non-empty audio, upload,
  and insert a transcript; web implements MediaRecorder or hides the mic.
  Mobile release builds register/refresh/unregister push tokens, manage
  subscriptions, deliver and route taps, and deep-link permanent denial to OS
  settings. Retire legacy Ralph APNs if Firebase is canonical, otherwise fully
  implement and real-iPhone-test it. No capability may degrade to an apparently
  functional stub.

- [ ] **R20 — Complete diagnostic and legacy navigation gaps.** Make every
  production Autopilot dashboard caller provide working Stream, Progress, and
  Queue navigation; replace nullable “not wired up yet” fallbacks and test
  chat/dashboard/deep-link/push entry paths. Reject reserved Knowledge Health
  modes at deployment or implement a fixed-destination authenticated,
  privacy-preserving probe—never a user-triggered placeholder 503. Retain
  build-identity-scoped R8/Flutter/native symbols and implement owner-isolated
  crash symbolication with redaction and retention. Reconcile stale structured
  question/local-inference deferred comments only after live proof.

- [ ] **R21 — Exhaustive placeholder/no-op release audit.** Mechanically scan
  production Dart, native manifests/extensions, server overlays, route builders,
  providers, and tests for user-reachable `coming soon`, `not implemented`,
  `not available yet`, `next update`, `placeholder`, `stub`, null providers,
  unconditional success, disabled default modes, empty production streams, and
  TODO-backed actions. Record trigger, production reachability, implementation,
  evidence, and disposition in `PLACEHOLDER_AND_NOOP_AUDIT.md`. Drive every
  reachable surface on physical devices/web, capturing transient SnackBars with
  before/after UI trees and screenshots. Completion requires zero unexplained
  production hits, fabricated successes, silent input loss, and enabled dead
  controls.

- [ ] **R15 — Independent final verification.** Run full Flutter analysis/tests,
  overlay tests, review every artifact against R1–R21, and issue
  `VERDICT: SATISFIED` only when all boxes except a genuinely unavailable
  credential/second-account task have passed with live evidence. Any unmet
  requirement stays unchecked and reopens concrete work.

## Output

Append results incrementally to
`docs/test-reports/e2e-2026-07-11-completion-recovery/REPORT.md`, with artifacts
under its `screenshots/` and `logs/` directories. Include a final matrix:
live-pass, fixed-and-live-retested, unavailable credential/account prerequisite,
and failed/unresolved. Never call a deferred or unresolved row complete.

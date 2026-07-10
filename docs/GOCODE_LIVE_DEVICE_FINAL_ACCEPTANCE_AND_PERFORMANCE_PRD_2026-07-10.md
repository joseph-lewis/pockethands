---
tags: [project-doc, openhandapp, homer, e2e, physical-device, git, offline, performance, sandbox, models]
date: 2026-07-10
status: planned
---
# GoCode Live-Device Final Acceptance, Git, Offline, and Performance PRD

> Homer test-and-fix PRD. Do not merely inspect code: exercise the real Android
> app, real server, and disposable GitHub test repository; fix defects, rebuild,
> reinstall/redeploy, and repeat until each acceptance criterion passes.

## 1. Authorized environment

- Physical Android device only: `RF8R11D6J9T`. Do not substitute an emulator.
- Test repository: GitHub `gocode-test`. It is disposable for this run.
- Authorization: create/delete test branches and files; commit, push, pull,
  merge, deliberately create safe conflicts, enable/disable GoCode settings,
  run chats/Autopilot, toggle device network state with ADB, install test APKs,
  and deploy/install test websites.
- Never modify unrelated repositories or protected production branches.
- Never enter payment details. Do not rotate/delete account credentials.
- BYOK keys and final desktop-notification receipt are human follow-ups; code,
  endpoint discovery, validation, persistence, and error UX remain in scope.
- Use Sonnet 5 as worker; Oracle Prime handles repeated failures.

## 2. Required test tooling

- Launch `flutter run -d RF8R11D6J9T --debug` as a managed background process.
- Attach Marionette to the current VM service URI. Ports rotate: discover the
  latest URI every launch; never reuse a stale URI.
- Use ADB for screenshots, logcat, app lifecycle, network state, and permitted
  airplane-mode/Wi-Fi/data toggling. Restore normal connectivity after tests.
- Verify external effects with GitHub CLI/API and server logs, not UI claims.
- **Screenshots are a hard completion gate.** Save real PNG files under
  `docs/test-reports/e2e-2026-07-10-final-acceptance/screenshots/` using
  `T<task>-<step>-<short-description>.png`. Capture every major screen/state,
  every error, and before/after every fixed visual or behavioral defect. Maintain
  `SCREENSHOT_INDEX.md` beside the report with task id, timestamp, device, action,
  expected result, actual result, and relative image link. A live-device task may
  not be checked `[x]` without at least one relevant screenshot; multi-step tasks
  require enough screenshots to prove their key transitions. Never embed base64.
- If Marionette is unavailable, repair/probe its configuration before deferring.
  A physical-device task is not “human-only” merely because MCP disconnected.

## 3. Test-and-fix contract

- Every failure becomes a concrete bug task: diagnose → fix → focused test →
  rebuild/redeploy → repeat the same live scenario.
- Unit/widget tests are supporting evidence, not substitutes for the live tests
  below unless the row explicitly says code-review-only.
- Log actual timings and outcomes. Never check a task based on code reading alone.
- Before checking any live task, verify its screenshot files exist, open cleanly,
  contain the intended GoCode/device state, and are linked from the evidence index.
- Genuine human blockers are limited to: entering unavailable private BYOK keys,
  observing receipt on a separate desktop, payment, CAPTCHA/2FA with no accessible
  session, or changing GitHub branch-protection policy.

## 4. Ordered tasks

- [ ] **T1 — Establish live harness and baseline.** Confirm device, signed-in app,
  current server health, Marionette widget tree, ADB/logcat, GitHub access to
  `gocode-test`, and current app build. Capture baseline Home/New Chat/Settings.
- [ ] **T2 — Normal server chat and OAI endpoint.** Start a fresh `gocode-test`
  sandbox chat using the configured OAI-compatible profile, send prompts that
  require a text response and a safe file edit, observe streaming/tool UI, close
  and reopen, continue the chat, and verify history, pagination, scroll, model
  badge, file change, and remote conversation persistence.
- [ ] **T3 — Git lifecycle.** In `gocode-test`, test pull/fetch, edit→commit→push,
  a second remote change→pull, safe merge, deliberate non-fast-forward/conflict
  with understandable recovery, protected-branch guard behavior where testable,
  Review & Merge from a real Autopilot branch, and local-first publish. Verify all
  remote refs/commits externally. Fix 405/409/503 or silent-disabled UI defects.
- [ ] **T4 — Auto-push settings.** On-device, test auto-push OFF and ON across real
  completed agent turns; protected-branch toggle; AI/Auto/Plain commit-message
  modes; default branch; per-project override; and push-on-every-prompt. Verify
  resulting GitHub commits and exact messages, not just saved settings.
- [ ] **T5 — Autopilot end-to-end.** Launch Autopilot from the phone against
  `gocode-test`; verify Active Runs, Stream, Progress, pause/needs-you handling,
  Worker/Oracle/Prime role labels, queue, completion, produced branch, and Review
  & Merge. Confirm the selected configured role models are consumed in logs.
- [ ] **T6 — Resume and synced chats.** Resume a recent server chat; enable IDE
  chat sync; open a synced external IDE chat; Continue in GoCode; verify repo
  auto-resolution, seed/summarized context, sandbox warmup, useful continuation,
  pagination, no duplicate messages, stable scroll, and no “conversation not
  found.” Test online and offline decision paths.
- [ ] **T7 — Local LLM and offline.** Confirm a downloaded local model exists (or
  download a free supported model), switch a chat to it, complete real text turns,
  then use ADB to disable Wi-Fi/mobile data and repeat. Test offline Ask, local
  chat persistence/reopen, server-chat “Continue in GoCode” with a local model,
  and the no-model prompt. Restore network and verify clean recovery/sync.
- [ ] **T8 — Quiet-hours and phone notification gating.** Set quiet hours to span
  the current device time, trigger test/agent events, and verify phone-side
  suppression via notification tray/logs; move outside the window and verify
  delivery. Test event-kind and minimum-duration toggles. Desktop receipt itself
  may be left as a clearly documented human follow-up.
- [ ] **T9 — Real website deploy/install/open.** Using an installable web target
  in `gocode-test`, deploy it through GoCode; background the app/use another app;
  return via progress indicator; verify stage progression, cancellation/retry,
  persistence after app restart, completion notification/state, Open action,
  reachable HTTPS content, redeploy/update, and no indefinite clone/build timer.
- [ ] **T10 — Real APK build/install/open.** Use an Android/Flutter fixture in
  `gocode-test`; build through GoCode, background/reopen, install on the physical
  phone, launch it, and verify package/flavor/icon/name. Exercise failure/retry
  and crash-watcher reporting safely. Verify the active Install Hub page presents
  all web/APK flavors with correct independent Install/Open state.
- [ ] **T11 — BYOK and model-refresh audit/fix.** Without requiring private keys,
  compare provider templates/base URLs and `/v1/models` parsing against current
  official API conventions for Groq, OpenRouter, Gemini OpenAI compatibility,
  Cerebras, NVIDIA NIM, OpenCode Zen, and generic OpenAI-compatible endpoints.
  Verify credentials validation, key secrecy, model selection/persistence, stale
  model handling, and useful 401/403/404/429 errors. Add/verify an explicit
  “Refresh models” action that re-fetches the endpoint’s live model list, preserves
  still-valid selections, flags removed models, and never logs the key.
- [ ] **T12 — Sandbox startup performance instrumentation.** Measure at least five
  fresh-chat cold starts and five same-repo resume starts on the phone. Emit
  structured timings for tap→screen, warmup POST, container create/resume,
  health-ready, clone/checkout, conversation-ready, first send accepted, and
  first token. Report p50/p95 and bottleneck attribution.
- [ ] **T13 — Sandbox startup optimization.** Fix the largest measured avoidable
  delays while preserving per-user Docker isolation: optimistic chat opening,
  background warmup while the user types, resume-owned sandbox before create,
  image/cache readiness, bounded retries, and honest progress UI. Target ≤15s p50
  cold readiness and ≤8s p50 same-repo resume where host hardware permits. Do not
  introduce shared user credentials/repos. Re-run T12 after each material change.
- [ ] **T14 — Security/isolation gate.** Verify containers remain server-side,
  per-user owned, JWT-scoped, and unable to expose another user’s repo, secrets,
  MCP configuration, or conversation. Document why phone-local execution is only
  appropriate for the local-LLM/local-chat path, not the full untrusted coding
  sandbox. Evaluate E2B only as an optional backend adapter with migration,
  latency, cost, data-residency, and isolation trade-offs—not an assumed fix.
- [ ] **T15 — Visual/UX sweep and final report.** Inspect all screens touched at
  phone dimensions for overflow, clipping, stale spinners/timers, inaccessible
  controls, misleading enabled states, progress visibility, and error recovery.
  Run full Flutter tests/analyze plus relevant overlay tests. Produce a report
  separating live-device PASS, fixed-and-retested PASS, code-review-only, and the
  two allowed human follow-ups (private BYOK keys and desktop receipt).
- [ ] **T16 — New Project golden journey.** From Home tap New chat → New Project,
  enter one natural-language prompt asking the configured AI to build a polished
  basic responsive website, and let the agent create all files. From that same
  chat publish to a NEW uniquely named GitHub repository derived from
  `gocode-test`, verify the repo/branch/files externally, return Home, confirm the
  project appears and search opens it, then use Install Hub to deploy/install the
  generated website and open its live HTTPS URL. Confirm the rendered site matches
  the prompt, then ask the AI for one visible revision, push/redeploy, and verify
  the live site updates. This must be one uninterrupted live journey—not separate
  widget tests or pre-created fixtures. Record timings for project creation,
  sandbox readiness, first token, first committed file, remote creation, deploy,
  and first successful Open.
- [ ] **T17 — Home/Projects lifecycle and search.** Live-test Home recents, global
  search, Projects sorting/provider badges, project detail, recent-chat resume,
  refresh, empty/error/offline states, and deterministic appearance/removal after
  creating/renaming/archiving the T16 test project. Verify tab switching preserves
  scroll and loaded state and does not grow the back stack.
- [ ] **T18 — Android lifecycle, permissions, intents, and deep links.** Exercise
  notification, microphone, storage/media, package-install, and model-download
  permission grant/deny/deny-permanently flows; share an image into GoCode from
  another app; open supported notification/chat/project deep links from cold and
  warm state; background, force-stop, and relaunch during safe chat/download/
  build/deploy stages. Verify recovery has no duplicate send/job, lost draft,
  orphaned spinner, stale route, or crash.
- [ ] **T19 — Auth/session/account recovery.** Without deleting the real account,
  verify cold-start signed-in bootstrap, transient-offline startup, expired-token
  refresh/re-auth UX using a safe test seam, GitHub/GitLab linked-provider display,
  logout cancellation, and cache wipe on confirmed logout. Do not perform final
  logout until all other live tasks are complete; re-login may be the only
  attended OAuth step if the browser session requests human confirmation.
- [ ] **T20 — Navigation, accessibility, keyboard, and responsive gate.** Traverse
  every reachable production route from Home/Projects/Autopilot/Settings on the
  physical phone; verify system Back, app-bar Back, tab-state preservation,
  keyboard/focus behavior, screen rotation, large text/font scaling, semantic
  labels/tap targets, contrast, loading/empty/error states, and no dead or
  misleading controls. Capture every major screen; fix visual and accessibility
  defects and repeat.
- [ ] **T21 — Failure matrix and observability/privacy.** Inject bounded failures
  for offline/DNS/401/403/404/409/422/429/500, server restart, SSE interruption,
  Git conflict, model timeout, clone/build failure, and app process death. Ensure
  each operation has a stable correlation/job/conversation id and structured
  phase timings sufficient to locate the delay or failure. Verify logs, crash
  reports, screenshots, analytics, and UI never expose JWTs, Git tokens, provider
  API keys, prompt secrets, or another user's identifiers. Every retry must be
  idempotent and must not duplicate chats, commits, jobs, notifications, or repos.
- [ ] **T22 — Inline pending-reply placement, streaming, and thinking-state UX.**
  Fix the cloud “Working on it…” indicator so it occupies the pending assistant
  message position directly beneath the user message that triggered the turn,
  rather than floating above the composer or below unrelated completed content.
  It must appear only while the turn is active and no visible assistant text or
  tool output is advancing. On the first visible response chunk, replace the
  placeholder in place with that assistant message—never render both at once.
  If a genuinely active stream pauses between visible chunks, show a compact
  inline thinking/progress state at the bottom of that same in-progress assistant
  message, then remove it immediately when output resumes. Never show the
  indicator after the turn has completed, after an error/cancel, or beneath a
  response that is already visible.

  Reproduce and fix the overlap shown in the 2026-07-10 live-device screenshots,
  where “Working on it…” remained visible after the assistant had replied. Audit
  turn/event state ownership so stale status events, delayed provider events,
  rebuilds, reconnects, pagination, and close/reopen cannot resurrect or duplicate
  the placeholder. Preserve stable scroll anchoring: inserting, replacing, or
  removing the placeholder must not jump the transcript or cover the composer,
  git bar, latest user message, or assistant output.

  Verify real incremental streaming rather than assuming it from the API name.
  Capture timestamped server/SSE arrival, state-controller application, and
  rendered-frame evidence for at least one long answer and one tool-using turn.
  Add privacy-safe, correlation-id-based timing logs at every relevant boundary:
  client send accepted; OpenHands turn/event creation; upstream provider request
  started; provider response headers received; every provider delta received;
  each delta normalized; each event emitted/flushed by the server; each SSE frame
  received and parsed by Flutter; repository/controller state applied; widget
  rebuilt; and first/last visible character rendered. Log monotonic timestamps,
  sequence number, event type, delta character/byte count, cumulative length, and
  terminal reason—never prompt text, response text, tokens, JWTs, or API keys.
  Use one correlation id across the pipeline and report first-token latency,
  inter-delta gaps, render lag, chunk count, and the exact boundary where multiple
  chunks become one.

  Use a deterministic prompt requiring a response long enough to expose streaming
  (at least 1,000 words with numbered sections), plus a separate tool-using turn;
  repeat both at least three times to avoid mistaking a fast short answer for
  buffering. First verify the selected model/profile requests streaming and that
  the upstream provider supports it. If provider deltas arrive incrementally,
  fix whichever bridge, normalization, SSE flushing, Flutter parsing, state
  coalescing, or rendering boundary buffers them. Disable accidental proxy/server
  response buffering where applicable and ensure flush/backpressure behavior is
  bounded. If the selected provider demonstrably emits only one final chunk,
  document that provider limitation with captured timings and verify another
  known-streaming configured model so GoCode's end-to-end streaming path still
  passes.
  Determine whether each tested provider/model emits token/delta chunks, larger
  buffered chunks, or a single final message. If the backend sends multiple
  deltas, GoCode must visibly update the same assistant bubble incrementally
  without waiting for completion. If a provider genuinely returns one final
  chunk, keep honest pending/thinking feedback but do not fake token streaming.
  Test fast replies, long replies, reasoning pauses where exposed, tool-call
  gaps, reconnect/resume, cancellation, errors, and consecutive sends.

  Audit conversation auto-scroll as part of the same streaming state machine.
  When a chat opens, a user sends a message, a new assistant/tool bubble appears,
  or the active assistant bubble grows through streamed deltas, keep the newest
  visible content pinned above the composer while the user is in follow mode
  (at/near the bottom). Do not key this only to `messages.length`: streamed
  updates often mutate/replace the last event without adding a list item. Track
  content/layout growth and re-anchor after layout until the latest visible chunk
  is on screen. The moment the user deliberately scrolls upward beyond a small
  hysteresis threshold, suspend all automatic scrolling—even as text, tool
  output, images, markdown, or status rows continue changing—and show a clear
  “jump to latest” affordance with an unread/new-update indication. Resume follow
  mode only when the user taps that affordance, manually returns near the bottom,
  or sends a new message. Programmatic layout shifts must not be misclassified
  as user scrolling. Loading/prepending older history must preserve the exact
  reading anchor and must never force the viewport to the bottom.

  Add focused tests for: new-message arrival at bottom; multiple same-bubble
  streaming deltas; delayed markdown/code/image re-layout; tool/status insertion;
  keyboard/composer height changes; user scroll-up during an active stream; no
  yank-back while reading; jump-to-latest recovery; send-while-scrolled-up;
  pagination prepend stability; reconnect/resume; and consecutive turns. Live
  evidence on the physical phone must show both uninterrupted auto-follow during
  a long stream and preserved reading position while new chunks arrive after the
  user scrolls up.

  Add focused widget/state tests for placeholder placement and its state
  transitions, then live-test on `RF8R11D6J9T` via Marionette. Capture distinct
  screenshots (and, where screenshots cannot prove incremental updates, a short
  timestamped frame/event sequence) for: pending placeholder below the triggering
  user bubble; first visible chunk replacing it; incremental growth; a legitimate
  pause state; completed response with no leftover indicator; and the original
  overlap regression. Record all artifacts in `SCREENSHOT_INDEX.md`.

## 5. Done bar

- T1–T22 checked with evidence; no blanket “human/Marionette” deferrals.
- All discovered defects fixed and live scenarios repeated successfully.
- `flutter test` and `flutter analyze` green; overlay tests green.
- Timings, screenshots, GitHub commit/branch evidence, server logs, and remaining
  caveats recorded in `docs/test-reports/e2e-2026-07-10-final-acceptance/REPORT.md`.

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
- Record screenshots for every major screen and before/after every fixed defect.
- If Marionette is unavailable, repair/probe its configuration before deferring.
  A physical-device task is not “human-only” merely because MCP disconnected.

## 3. Test-and-fix contract

- Every failure becomes a concrete bug task: diagnose → fix → focused test →
  rebuild/redeploy → repeat the same live scenario.
- Unit/widget tests are supporting evidence, not substitutes for the live tests
  below unless the row explicitly says code-review-only.
- Log actual timings and outcomes. Never check a task based on code reading alone.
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

## 5. Done bar

- T1–T21 checked with evidence; no blanket “human/Marionette” deferrals.
- All discovered defects fixed and live scenarios repeated successfully.
- `flutter test` and `flutter analyze` green; overlay tests green.
- Timings, screenshots, GitHub commit/branch evidence, server logs, and remaining
  caveats recorded in `docs/test-reports/e2e-2026-07-10-final-acceptance/REPORT.md`.

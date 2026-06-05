# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] A recommended local model is downloadable in-app, with progress + checksum + delete, gated by a device-capability check. ≥1 model downloaded ⇒ offline ask available.
- [ ] Selecting a local model for a chat routes inference on-device (~1s warm spin-up) and disposes any server session boot for that chat; non-local chats are byte-for-byte unchanged.
- [ ] The local engine is provably READ-ONLY (no mutating tool exists; path escapes rejected) — asserted by tests.
- [ ] A per-project "Make available offline" toggle downloads that repo's text files into an account-namespaced root the model greps/reads.
- [ ] In airplane mode: pick project → start local chat → ask → grounded answer, end to end.
- [ ] Local chats persist on-device, appear seamlessly in the chat list (with an "On-device" chip), hydrate on reopen, and NEVER sync to the server.
- [ ] Two accounts on one device never see each other's local chats / offline files.
- [ ] Lazy load + unload-under-pressure; no background autonomous runs; foreground- only inference.
- [ ] `flutter analyze` clean; all unit/widget/integration tests green; Sentinel pass; builds succeed on iOS + Android (debug + release).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.

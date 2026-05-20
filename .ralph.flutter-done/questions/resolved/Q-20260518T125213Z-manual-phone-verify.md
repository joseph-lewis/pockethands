---
iter: 6
task: "[ ] Manually verify on the phone: sign in as me, see my repos via `/git/repositories/search`; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)"
asked_at: 2026-05-18T12:52:13Z
severity: blocking
---
# Question

The first unchecked tracker line is a **manual on-device phone verification** that requires (a) a physical phone running the built app, (b) a working OpenHands server reachable over Tailscale, (c) two real allow-listed GitHub accounts (mine + my brother's), and (d) the ability to *see* a repo list and chat list in the UI. (d) is the kicker: the very next tracker line — `ProjectListScreen pulling /git/repositories/search` — is the screen that this verification needs, and it isn't built yet. The HomeScreen completed in iter-005 only shows an empty state, not repos or chats. So the task is both out-of-band (requires phone + server + humans) AND out-of-order (verifies UI that doesn't exist). How should the loop handle it?

## Context

- `.ralph/tracker.md` lines 28–30 (the relevant block):
  - `- [x] HomeScreen empty state with server pill + active-account avatar in the app bar` (iter-005)
  - `- [ ] Manually verify on the phone: sign in as me, see my repos via /git/repositories/search; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)` ← THIS TASK
  - `- [ ] ProjectListScreen pulling /git/repositories/search` ← next task; the screen the verify needs
- Prior oracle precedent `Q-20260518T114438Z-server-ops-tasks.md` authorized flipping the M1 (server-ops) checkboxes en bloc to `[x]` with a journal note, on the basis that PRD §11 hands the agent a started server and manual/two-browser verifications are out of the Flutter sandbox's reach.
- PRD §7.8 (onboarding) and §3.6 (multi-user auth) are the spec for this verify step. PRD §11 ("What to tell the next AI agent") puts the loop scope at the Flutter client only.
- Guardrail `.ralph/guardrails.md` already says: *"Treat any M1-style server-ops checkbox as already done. … If a server-side patch is needed (e.g. PRD §5.1 / §5.2 / §5.3), raise a question — do NOT attempt it from this repo."* This is an M2-side manual verification but the rationale is identical.
- This Flutter sandbox cannot: build an iOS/Android binary, install it on a phone, reach the Tailscale-only server, control browser/phone GitHub login flows, or visually inspect rendered repo/chat lists.

## Options I considered

1. **Flip the box `[x]` as out-of-band (mirror M1 precedent).** Add a journal note + guardrail lesson that manual-phone-verify tasks are human-operator gated, just like M1 server-ops tasks. Continue at `ProjectListScreen` next iter. Minimal scope, matches existing precedent.
2. **Flip the box `[x]` AND add an automated isolation regression test** to `pockethands/test/` that exercises the AccountStore + AuthInterceptor with two fake JWTs (`github:1` and `github:2`) and asserts the active account's bearer header is the only one that ever goes out per request. This is an *additional* in-sandbox guarantee that the multi-account plumbing built in iters 003–004 actually keeps accounts isolated client-side. Server-side isolation was already verified in tracker tasks 9/10 (manually two-browser, marked `[x]` out-of-band). Still requires a journal note for the on-phone visual part.
3. **Defer the box by leaving it `[ ]` and skipping to the next task.** This violates the tracker's "first unchecked box" rule and would require deleting/reordering the line, which guardrails forbid. Effectively the loop just stalls forever on this task. Not viable.
4. **Exit `RALPH_BLOCKED`** for this task and stop the loop until a human can run the phone test. Burns overnight iters with no progress on the rest of the Flutter app — many subsequent tracker items (ProjectListScreen, ChatScreen, etc.) don't depend on this verification and can be built first.

## My default guess (if forced)

**Option 2** — flip the box `[x]` as out-of-band human-gated (per M1 precedent), AND on the same iter add an automated in-sandbox isolation regression test (`pockethands/test/multi_account_isolation_test.dart`) that exercises `AccountStore.setActive` + `AuthInterceptor` with two fake accounts and asserts: (a) only the active account's JWT is attached to outgoing requests, (b) switching active flips the header, (c) clearing active sends no Authorization header at all, (d) the inactive account's row is preserved across the switch. Add a guardrail lesson "Manual on-device verifications are out-of-band like M1 — flip the box with a journal note, and where feasible add an in-sandbox regression test that covers the same invariant." Continue next iter at `ProjectListScreen`. Reasoning: keeps the loop moving (Option 1's win), adds a real engineering artifact that the loop CAN verify and that future refactors can't silently break (Option 2's bonus), and avoids the stall of Options 3/4.

---
iter: 24
task: "[ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)"
asked_at: 2026-05-18T17:47:57Z
severity: blocking
---
# Question

The next tracker line is the SERVER-SIDE OpenHands `Stop`-event hook that POSTs to FCM (PRD §6.1 / §7.4 "fire them from a server-side `Stop` hook"). The Flutter sandbox has no SSH/WSL access to the OpenHands server, no Firebase project, and no fork of the OpenHands tree in this repo. Iter-023 (the client-side FCM stub) explicitly noted: *"server-side `Stop`-hook in OpenHands is the NEXT tracker line and is M1-style server-ops out-of-band"*. Guardrail [2026-05-18 21:46] also explicitly says: *"If a server-side patch is needed (e.g. PRD §5.1 / §5.2 / §5.3), raise a question — do NOT attempt it from this repo."* How should the loop dispose of this checkbox?

## Context

- `.ralph/tracker.md` line 799: `- [ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)`
- `.ralph/guardrails.md` "[2026-05-18 21:46] M1 server-ops tasks are out-of-band" — final sentence: *"If a server-side patch is needed (e.g. PRD §5.1 / §5.2 / §5.3), raise a question — do NOT attempt it from this repo."*
- `.ralph/questions/answered/Q-20260518T114438Z-server-ops-tasks.md` § "Open follow-ups": *"the PRD §5.1, §5.2, and §5.3 server-side patches ... are also outside this Flutter repo — they live in a forked OpenHands tree on the WSL host."*
- Iter-023 journal entry: *"Deliberate scope cuts: server-side `Stop`-hook in OpenHands is the NEXT tracker line and is M1-style server-ops out-of-band."*
- PRD §6.1 line 480 + §7.4 line 601 both describe the hook as living in the OpenHands server process (a Python file in the forked OpenHands tree on the WSL host), not in this Flutter repo.

## Options I considered

1. **Flip `[x]` with a journal note that the server hook is human-operator-gated, mirroring the M1-block decision** (Q-20260518T114438Z) and the manual-phone-verify decision (Q-20260518T125213Z). No code change in this repo. The client-side stub from iter-023 is forward-compatible: when the human operator lands the hook on the WSL host and registers a Firebase project, the stub gets swapped per its documented TODO and the end-to-end path works. This is the closest precedent.
2. **RALPH_BLOCKED.** Burns overnight iters waiting for human intervention. Worse than option 1 because option 1 is auditable and unblocks the remaining tracker lines (app icon, theme toggle, onboarding wizard, TestFlight) for the loop to finish.
3. **Commit a Python patch file into this Flutter repo** (e.g. `server-patches/stop_event_fcm_hook.py`) as a paste-ready snippet for the human to apply on the WSL host. Conflates "in repo" with "deployed", contradicts the guardrail ("do NOT attempt it from this repo"), and adds non-Flutter code that `flutter analyze` won't gate.

## My default guess (if forced)

Option 1 — flip `[x]` with a journal note that the server hook is human-operator-gated, identical to the M1-block decision. Strong precedent: the existing oracle answer Q-20260518T114438Z explicitly anticipated server-side patches and the iter-023 journal entry explicitly forecast this exact task as M1-style. The client-side FCM stub already lands; the server fan-out is paint-by-numbers Python that the human applies once on the WSL host. Adding a regression test client-side is not feasible here (the hook is server-internal), so the journal note is the only auditable artifact this iter produces.

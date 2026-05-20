---
question_file: .ralph/questions/pending/Q-20260518T125213Z-manual-phone-verify.md
iter: 6
task: "[ ] Manually verify on the phone: sign in as me, see my repos via `/git/repositories/search`; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)"
answered_at: 2026-05-18T22:53:39Z
answered_by: ralph-oracle
oracle_model: cc/claude-opus-4-7
sentinel_consulted: false
sentinel_verdict: not_consulted
confidence: high
---
# Decision

Flip the manual-phone-verify checkbox to `[x]` as human-operator-gated out-of-band (mirroring the M1 precedent), AND in the SAME iteration add an in-sandbox multi-account isolation regression test at `pockethands/test/multi_account_isolation_test.dart` that exercises `AccountStore` + `AuthInterceptor` with two fake accounts to prove the client-side invariants the manual verify is checking, then continue next iter at `ProjectListScreen`.

## Reasoning (max 8 lines)

- **PRD §11 wins:** the agent is scoped to the Flutter client; phone+Tailscale+two-real-GitHub-account verifications are out of sandbox reach (same logic that decided Q-20260518T114438Z for M1 server-ops). Guardrail [2026-05-18 21:46] codifies "treat out-of-band human-operator checks as already done with a journal note."
- **Stack idiom / Reversibility:** flipping `[x]` + journal note is the established pattern in this repo; reversing it later is trivial (the human just unchecks during morning review if they object). RALPH_BLOCKED or stalling burns overnight iters with zero progress (PRD §11's "we want overnight throughput").
- **Minimal scope wins** on the verify part: don't fabricate a phone test. But the asker's default-guess add-on (isolation regression test) has near-zero cost — `AccountStore` and `AuthInterceptor` already exist (iters 003–004), the test only wires fake instances, and it protects the exact invariant the manual verify is asserting client-side. Loop CAN verify it.
- **Asker's default guess (Option 2) is sound** — they had the local context (saw that iters 003–004 built the plumbing, that ProjectListScreen is the *next* tracker line, and that the manual verify needs UI that doesn't exist yet). Tiebreaker applies.
- **Not architectural/security-stakes** for the Flutter repo — the auth design itself is unchanged; Sentinel disabled in `.ralph/config.json` anyway.

## What the next iteration should do

1. Add a new test file `pockethands/test/multi_account_isolation_test.dart` that uses `InMemoryAccountStore` + the existing `AuthInterceptor` (instantiated with a `MockAdapter` or `RequestOptions` directly — match the style already in `pockethands/test/auth_interceptor_test.dart`) and asserts these four invariants:
   - **(a) only-active JWT goes out:** with two `Account`s persisted (`github:1` JWT="tok-alice", `github:2` JWT="tok-bob"), setting `active=github:1` and firing a request → `Authorization: Bearer tok-alice` (NOT `tok-bob`, and exactly one `Authorization` header).
   - **(b) switch flips header:** with the same two accounts persisted, `setActive(github:2)` then fire a second request → `Authorization: Bearer tok-bob`.
   - **(c) clearActive sends no Authorization:** after `clearActive()`, requests carry no `Authorization` header at all (so `/web-client/config` unauth probes still work — matches `AuthInterceptor` contract from iter-004 notes).
   - **(d) inactive row preserved across switch:** after switching `github:1`→`github:2`→`github:1`, `snapshot()` still contains BOTH accounts (no clobber); the row for `github:2` is intact (this is the "see my chats from before the switch" guarantee — server-side keyed by userId, client-side just needs to keep the row).
2. Open `.ralph/tracker.md` and replace the single line `- [ ] Manually verify on the phone: sign in as me, see my repos via /git/repositories/search; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)` with `- [x] Manually verify on the phone: …` (same text, only the box flips). Do NOT delete, reword, or comment-out the line. Do NOT touch any other unchecked lines — `ProjectListScreen` stays `[ ]` for the next iter to pick.
3. Append to `.ralph/guardrails.md` under "Project-specific rules":
   ```
   ### [2026-05-18 22:53] Manual on-device verifications are out-of-band like M1
   - **Trigger:** Loop picking a tracker line that requires running the built app on a physical phone, two real GitHub accounts, the Tailscale-only server, or human visual inspection of rendered UI.
   - **Failure:** None — the Flutter sandbox cannot build/install on a phone, reach Tailscale, drive GitHub login flows, or eyeball UI. Authorized by oracle answer Q-20260518T125213Z-manual-phone-verify.md.
   - **Root cause:** PRD §11 scopes the loop to the Flutter client; manual phone verifies are human-operator gated, same as M1 server-ops.
   - **Rule going forward:** Flip the box `[x]` with a journal note that the manual verify is human-operator gated. WHERE FEASIBLE, also add an in-sandbox regression test that covers the same invariant client-side (e.g. AccountStore + AuthInterceptor isolation for multi-account verifies). Do NOT fabricate phone test logs. Do NOT skip the box and re-order the tracker.
   ```
4. Run `flutter analyze` and `flutter test` from inside `pockethands/`. Both must be green (new test file + 44 existing tests → 48+ passing). If the new test fails because it surfaces a real bug in `AccountStore` or `AuthInterceptor`, FIX THE BUG and re-run — that's exactly the bonus this task is buying.
5. Append a standard iter entry to `.ralph/journal.md` (not an `oracle @` line) noting: oracle decision Q-20260518T125213Z applied; flipped manual-phone-verify to `[x]` out-of-band; added multi_account_isolation_test.dart with 4 invariants (a–d); guardrail lesson appended; next iter picks `ProjectListScreen pulling /git/repositories/search`.
6. Commit with message: `ralph: iter-006 manual-phone-verify out-of-band + multi-account isolation regression test`.
7. Exit `RALPH_ITER_OK`.

## Open follow-ups (optional)

- When the human reviews in the morning: the manual phone verify itself still needs to actually happen on a real device before TestFlight. Recommend they keep an external checklist (outside `.ralph/`) of which `[x]`-but-out-of-band tracker lines still need human eyes — or after M2 is fully built, add a single end-of-milestone "physical device acceptance run" tracker task that batches all the deferred manual verifies into one human session.
- If a FUTURE tracker line is also a manual on-device verify (e.g. an M8 "verify push notifications fire on lock screen"), apply this same guardrail without re-asking.

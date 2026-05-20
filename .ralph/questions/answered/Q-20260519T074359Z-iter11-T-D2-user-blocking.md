---
iter: 11
task: "T-D2 — User-blocking. Two-account isolation test per PRD §5 T-D2. Wait for the user to provide JWT_A and JWT_B (or a file `/Users/bigsms/notes/openhandapp/JWT_B.txt` with the second account's JWT). If JWT_B is missing, RAISE A QUESTION. Then run the marker test from §5 T-D2; both users must see only their own settings. DONE when isolation is empirically proven and recorded in RALPH_PROGRESS.md."
asked_at: 2026-05-19T07:43:59Z
severity: user_blocking
---
# Question

T-D2 requires JWT_B captured from a SECOND GitHub account (different login than `joseph-lewis`) to empirically prove cross-user isolation. The conventional drop-point `/Users/bigsms/notes/openhandapp/JWT_B.txt` does not exist on this Mac, and the second-account OAuth flow cannot be completed without a human signing into a second GitHub identity in a browser. The oracle cannot synthesize a JWT for an account it does not control — this is a hard human-only blocker.

## Context

- **Tracker line (verbatim):** `.ralph/tracker.md:28` — "T-D2 — User-blocking. … Wait for the user to provide JWT_A and JWT_B (or a file `/Users/bigsms/notes/openhandapp/JWT_B.txt` with the second account's JWT). If JWT_B is missing, RAISE A QUESTION."
- **PRD §5 T-D2** (`.ralph/prd.md:363–409`) — exit criterion: "Both users' settings are read back as the value they each posted, no cross-visibility. Both `github:<id>` dirs exist."
- **Guardrail** `[2026-05-19 15:55] User-blocking questions must be tagged \`severity: user_blocking\`` — explicitly names T-D2 (second GitHub login) as a `severity: user_blocking` case.
- **Guardrail** `[2026-05-19 12:35] User-blocking tasks are not failures` — RAISE A QUESTION describing exactly what the user must do; do NOT make up a JWT.
- **Filesystem check (Mac):** `ls /Users/bigsms/notes/openhandapp/JWT_B.txt` → "No such file or directory" (verified 2026-05-19T07:43Z this iter).
- **Pre-flight state (already green from prior iters):** T-D1 box `[x]` (iter-009 — `ALLOWED == set()` confirmed in container); T-D-GATE box `[x]` (iter-008 D-GATE-CLEAR); server live on `:e3d9abf-patches-v5-fix2`; `joseph-lewis` JWT_A persists at `/home/claude/joseph-lewis-jwt.txt` on WSL.

## Options I considered

1. **Halt the loop with `severity: user_blocking` and ask the user to produce JWT_B (RECOMMENDED).** Driver halts immediately (does not invoke the oracle, because the oracle has no second GitHub identity to log in with). User completes the OAuth flow in an incognito browser with a different GitHub account, drops the captured JWT at `/Users/bigsms/notes/openhandapp/JWT_B.txt` (chmod 600), then restarts with `ralph_run.sh --unlimited`. The next iter sees the file and runs the §5 T-D2 marker test end-to-end.
2. **Skip T-D2 outright (mark SKIP in guardrails).** This violates PRD §12 "Done definition" which requires empirically-proven multi-user isolation. Also breaks the spirit of the audit chain — T-B2's SQL isolation patch is only "proven" if T-D2 confirms it under two real users. Acceptable only if the user explicitly opts out.
3. **Reuse joseph-lewis with two different JWTs and call that "isolation."** Rejected: same `user_id` would just confirm the user can read their own settings; provides ZERO information about cross-user isolation, which is the entire point of T-D2.

## My default guess (if forced)

Option 1 — raise `severity: user_blocking`, halt the loop, and wait for `/Users/bigsms/notes/openhandapp/JWT_B.txt` to appear. This matches the explicit guardrail naming T-D2 as user_blocking and matches the tracker line's own conditional ("If JWT_B is missing, RAISE A QUESTION").

## What the user needs to do to unblock

```bash
# 1. In an INCOGNITO/different browser profile signed into a DIFFERENT GitHub account
#    (a throwaway, brother's account, etc. — NOT joseph-lewis), open:
#    https://oh.jeltechsolutions.com/auth/github/login?redirect=https://example.com/B
#    Complete the OAuth flow. The redirect URL will contain ?jwt=eyJ... — copy that JWT.

# 2. Save the JWT to the canonical drop-point on this Mac:
echo '<paste-JWT-here>' > /Users/bigsms/notes/openhandapp/JWT_B.txt
chmod 600 /Users/bigsms/notes/openhandapp/JWT_B.txt

# 3. Restart the loop:
cd /Users/bigsms/src/Projects/OpenHandApp && ./scripts/ralph_run.sh --unlimited
```

The next Ralph iteration will detect the file, run the PRD §5 T-D2 marker test (POST `language=en-A-marker` as JWT_A, POST `language=fr-B-marker` as JWT_B, cross-check that A reads `en-A-marker` and B reads `fr-B-marker` with no leakage, verify two `github:<id>` directories under `/home/claude/.openhands/users/` on WSL), and flip the T-D2 box on success.

---

# RESOLVED — human-intervention 2026-05-19 18:22

**JWT_B has been provided by the human.** Verified independently:

```
ls -la /Users/bigsms/notes/openhandapp/JWT_B.txt
→ -rw------- 1 bigsms staff 185 May 19 18:22

# JWT payload decoded (login field only — never the JWT itself):
JWT_B login: iworkr        ← DIFFERENT user than joseph-lewis ✅
JWT_A login: joseph-lewis  ← per /home/claude/joseph-lewis-jwt.txt on WSL
Expires:     2026-06-18T18:20:57  (30 days from now)
```

## Action for the next iter

1. **Read JWT_B from `/Users/bigsms/notes/openhandapp/JWT_B.txt`** — captured from `iworkr` GitHub account in incognito browser via the OAuth flow at `https://oh.jeltechsolutions.com/auth/github/login?redirect=https://example.com/B`. The JWT is **DIFFERENT** from JWT_A (`joseph-lewis`). Cross-user isolation can now be empirically tested.

2. **Run the §5 T-D2 marker test verbatim:** POST `language=en-A-marker` as JWT_A, POST `language=fr-B-marker` as JWT_B, GET `/settings` as each, verify exact-match isolation (A reads `en-A-marker`, B reads `fr-B-marker`, no cross-visibility), verify two `github:<id>` directories exist under `/home/claude/.openhands/users/` on WSL (one for `joseph-lewis`, one for `iworkr`).

3. **Per "Secrets discipline" guardrail: NEVER print, echo, log, or commit the JWT value.** Use `JWT_B=$(cat ...)` → pass via `Authorization: Bearer $JWT_B` header → `unset JWT_B` after use. Same discipline as JWT_A and AI2_KEY.

4. **If the marker test passes** (both users see only their own value, both user dirs exist), flip the T-D2 box `[ ]` → `[x]`, append `D2-PASS: cross-user isolation empirically proven (joseph-lewis ⊥ iworkr)` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`, run Sentinel security review on the (probably-zero-diff) iter, commit.

5. **If the marker test FAILS** (cross-visibility, or only one user dir created), DO NOT flip the box. Raise a follow-up question describing exactly what failed — this would indicate the T-B2 SQL isolation patches did NOT fully work, which is a HIGH-severity finding. Tag follow-up as `severity: blocking` (oracle can help triage — it's a code-level bug, not a human-only blocker).

## Confidence

High — JWT_B file confirmed present, different user from JWT_A confirmed by independent base64 decode of the payload's `login` claim. The original T-D2 user-blocking condition ("wait for the user to provide JWT_B") is now satisfied.

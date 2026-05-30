# PocketHands Full QA — Joseph manual checklist (human-only OAuth steps)

> Companion to `2026-05-30-pockethands-full-qa-report.md`. This file collects the
> steps the **unattended** Ralph QA loop cannot perform itself — real GitHub /
> GitLab OAuth sign-in (HALT-1 / HALT-2) and 2nd-account provisioning (TV-15).
> The agent verifies everything around these steps live; Joseph performs only the
> credential entry / Authorize presses, then the next attended run verifies results.
>
> Setup the agent already has running: emulator `emulator-5554`, `flutter run`
> (debug), Marionette attached on the URI in `.ralph/notes/emulator.txt`. Re-attach
> to the SAME app rather than re-launching.

---

## HALT-1 — GitHub sign-in (unblocks the whole signed-in app)

The signed-out app sits on `/onboarding` · Welcome → Sign in. Agent has verified
both provider buttons + logos + copy (TV-1 / TV-5 pre-checks). To clear the wall:

1. On `emulator-5554`, tap **Get Started** → on the Sign-in step tap **Sign in with GitHub**.
2. Complete the GitHub OAuth in the in-app browser (allow-listed `joseph-lewis`).
3. Confirm the app redirects back and lands on **Home** (`/`), not stuck on Sign-in.
4. Tell the agent "signed in" so it resumes the signed-in sweep.

---

## TV-2 — Active Runs Delete-chat + test convos (DEFERRED — needs HALT-1)

After HALT-1, these are the signed-in steps the agent deferred:

- [ ] Settings → **Active Runs** lists chats. The old smoke-test convos
      ("Ping Test Request", "PONG Reply Test", "Conversation eddfe") are Joseph's
      own deploy tests — confirmed **not a leak** in the fix run.
- [ ] Each row has a **Delete chat** affordance (overflow menu — see
      `active_runs_screen.dart:302-341`, "Delete chat" → "Delete chat?" confirm).
- [ ] Delete one test convo through the UI → it disappears and **stays gone after refresh**.
- [ ] Open a test convo → send a message → **no raw API string** in the response
      (cross-ref TV-12 friendly "Resume" handling for paused sandboxes).
- [ ] (Cross-user) Only with a 2nd allow-listed GitHub login (TV-15): confirm
      User B does NOT see User A's convos. Otherwise BLOCKED — needs 2nd account.

**Already verified LIVE by the agent (no human needed):** `/active-runs` is behind
the auth wall — unreachable signed-out (the signed-out app exposes only
Welcome → Get Started → Sign-in). Evidence:
`screenshots/2026-05-30-TV2-01-authwall-welcome.png`.

---

## HALT-2 — GitLab account link (TV-11, from Settings → Linked Providers)

Performed later, after sign-in. Agent verifies the Linked Providers screen + drives
up to the GitLab authorize page, then halts. Joseph presses **Authorize**; agent
verifies the `oh://` deeplink redirect returns to the app and GitLab shows as linked.

## TV-15 — 2nd allow-listed GitHub login (two-user isolation)

Admin step: add the 2nd GitHub login to `OPENHANDS_ALLOWED_GITHUB_LOGINS` on WSL,
then perform the 2nd sign-in on emulator B. Until then TV-15 is BLOCKED — needs
2nd allow-listed GitHub login.

# Manual E2E checklist — fresh OAuth sign-in (GitHub + GitLab)

The Homer loop verified the signed-in path end-to-end (physical device `RF8R11D6J9T`,
`@joseph-lewis`, working JWT + authenticated Home fetch). The **fresh** sign-in leg
on `emulator-5554` hits GitHub's/GitLab's interactive username/password login wall
inside the Chrome Custom Tab — a credential prompt an unattended loop must not
brute-force. Run this 5-minute checklist by hand when convenient:

## GitHub (B1 fresh leg)

1. On `emulator-5554`, open GoCode → onboarding **Sign in** screen.
2. Tap **Sign in with GitHub** (FilledButton). Expect a Chrome Custom Tab →
   `oh.jeltechsolutions.com` → GitHub authorize page.
3. Enter GitHub credentials (+ 2FA if prompted) and authorize **PocketHands**.
4. **Expected:** Custom Tab closes, app returns to onboarding and advances to the
   default-model step; a 30-day JWT is stored (Settings → account shows the GitHub
   login).
5. If the callback hangs or the tab shows an error page, screenshot it and file an
   issue in `REPORT.md`.

## GitLab (B2 fresh leg)

1. Sign out (Settings → Sign out), return to onboarding **Sign in**.
2. Tap the GitLab provider button; complete the GitLab web login in the Custom Tab.
3. **Expected:** GitLab JWT captured, provider linked, onboarding advances.

## Notes

- Already-verified by the loop (no need to re-test): callback URL routing,
  JWT storage/refresh, authenticated `GET` against the server (Home stats load).
- Server must be reachable (`curl -sI https://oh.jeltechsolutions.com/` → 200).

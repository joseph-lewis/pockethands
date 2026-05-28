# Changelog

User-facing release notes for PocketHands. Newest entries on top.

## 2026-05-28 — Login with either GitHub or GitLab

- **Sign in with GitHub _or_ GitLab.** The welcome screen now offers both
  providers. Pick whichever you used the first time and you land right back in
  your account — same chats, sandbox, agents, and settings. (If a provider isn't
  configured on your server, its button is simply hidden.)
- **Link both, sign in with either.** Once you've signed in with one provider,
  head to **Settings → Linked Providers** to link the other. After that, next
  time you reinstall or your session expires, signing in with _either_ GitHub or
  GitLab brings you back to the same account.
- **Clear "primary" vs "linked" labelling.** The Linked Providers screen now
  shows both providers side by side — your original sign-in is marked **Primary**,
  the other is **Linked** with an Unlink button. You can't unlink your only
  provider (we won't let you orphan your own account), and the button explains why.
- **"Signed in via…" at a glance.** Your account screen shows which provider you
  used for the current session (e.g. "Signed in via GitLab") so it's always clear
  how you got in — without changing which account you're actually in.
- **Two accounts by accident? We help you merge.** If you previously signed up
  separately with both GitHub and GitLab, linking them now surfaces a clear choice:
  keep your current account, migrate the other account's chats and settings in, or
  cancel. Nothing is merged silently and your old data is always preserved, never
  deleted.

## 2026-05-27 — MCP privacy + isolation + Marionette

- **Cleaner, more private MCP catalog.** The MCP catalog list no longer shows
  internal project names or raw `docker` status strings. Each MCP now displays a
  one-line, user-friendly description and a clear **Active / Inactive / Restarting /
  Disabled** status chip. Admin-only details (port, image, raw status, errors,
  last-health timestamp) are hidden from regular users.
- **"Submit New MCP" actually works now.** The Submit New tab is a real,
  validated form — name, description, image, port, and category — with a live YAML
  preview and a working Submit button. You can request a new MCP from a "+ Request a
  new MCP" button on the My Submissions screen, and you'll get clear feedback on
  success or on errors (duplicate name, validation, rate limits, sign-in).
- **Marionette deploy runbook published.** Added
  `docs/MARIONETTE_DEPLOY_RUNBOOK.md` covering how to stand up the Marionette
  Android-emulator MCP: Windows host prereqs, the AVD template, the Windows bridge
  service, the WSL wiring, and a smoke test.
- **Per-user MCP isolation wired (off by default).** Each opted-in user now gets
  their own isolated MCP container, volume, and (for Marionette) emulator — no more
  shared state or cross-user collisions. The background reconciler that provisions
  these is feature-flagged behind `OH_PER_USER_RECONCILER_ENABLED` (default off) and
  enabled during deploy.

## 2026-05-27 — Navigation & UX overhaul

- **New Settings hub.** All settings now live in one place. Tap the gear icon in the
  top bar to open a tidy, grouped Settings screen — **Profile & Account**, **AI &
  Agents**, **Knowledge**, **Diagnostics**, and **About**. No more hunting for the
  right icon.
- **Decluttered Home top bar.** The Home app bar is trimmed to four clear actions
  (server-status pill, Projects, Settings, and your avatar). The settings shortcuts
  that used to crowd the bar moved into the new Settings hub.
- **No more squished title.** Fixed the Home top bar overflow — the "PocketHands"
  title now shows in full with no clipped text or red overflow stripe, on phones
  and tablets alike (360dp / 412dp / 768dp).
- **Back buttons that work everywhere.** Screens opened from the Settings hub and
  elsewhere now show a proper back arrow and return you to where you came from
  (Settings → Knowledge Store Health → back goes to Settings, not Home). Knowledge
  Store Health, Linked Providers, the Community MCP screens, and the other settings
  destinations all navigate correctly now.
- **Reachable diagnostics.** Previously hidden screens (such as Active Runs) are now
  reachable from the Settings hub → Diagnostics, so nothing is stranded without a
  way in.
- **Responsive Settings layout.** The Settings hub adapts to screen width — a single
  column on phones and a two-column layout on wide tablets.

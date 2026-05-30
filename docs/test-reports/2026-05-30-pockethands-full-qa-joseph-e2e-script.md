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

## TV-5 — Onboarding GitHub sign-in + lands on Home (DEFERRED — IS HALT-1)

The pre-HALT-1 half is **already verified LIVE by the agent (iter-041, no human needed):**
the onboarding Sign-in step renders **both provider buttons with their real logos**
(GitHub Octocat + GitLab tanuki). Evidence: `screenshots/iter041-tv5-onboarding-signin.png`.
Note the buttons currently read "Retry sign-in" with a red "GitLab sign-in timed out"
banner — residual error state from a prior GitLab OAuth attempt (the **TV-11** redirect
bug), not a TV-5 defect. The GitHub button is still the HALT-1 entry point.

After you perform HALT-1 above (tap **Sign in with GitHub** → complete OAuth):

- [ ] App redirects back and **lands on Home (`/`)**, not stuck on the Sign-in step.
- [ ] The red "GitLab sign-in timed out — please try again." banner is gone after a
      clean GitHub sign-in (if it persists, flag it under TV-11).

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

## TV-3 — Linked Providers: logos + GitHub username (DEFERRED — needs HALT-1)

After HALT-1, open Settings → **Linked Providers** (`/settings/linked-providers`):

- [ ] **GitHub row title** shows a login handle (e.g. `joseph-lewis`), NOT the bare
      number `42229769`. *(Backend-gated: GitHub username resolution = Issue #3a
      overlay. If still numeric post-deploy → FAIL; if not deployed → FAIL-deploy-gated.
      The Flutter all-digits fallback should show "GitHub", never a bare number —
      `linked_providers_screen.dart:280-281,437-440`.)*
- [ ] Both rows show **real brand logos** (GitHub mark, GitLab tanuki) via the
      `ProviderLogo` widget — NOT a generic `Icons.code` / tree glyph
      (`provider_logo.dart:42-66`, `linked_providers_screen.dart:537-561`,
      assets in `pubspec.yaml:163`).

**Already verified LIVE by the agent (no human needed):** `/settings/linked-providers`
is behind the auth wall — unreachable signed-out (the signed-out app exposes only
Welcome → Get Started → Sign-in with the two OAuth buttons; no Settings affordance).
The live Sign-in hint copy even names the gated destination ("link a second provider
later from Settings → Linked Providers"). Evidence:
`screenshots/2026-05-30-TV3-01-authwall-signin.png`.

---

## TV-4 — Agent Config Sync: copy + non-error empty state (DEFERRED — needs HALT-1)

After HALT-1, open Settings → **Agent Config Sync** (`/settings/agent-config-sync`):

- [ ] **Header blurb** says "PocketHands workspace" — NOT "OpenHands per-user
      namespace". *(Source: the rendered blurb is `'… PocketHands workspace. Dedup by
      filename …'` at `agent_config_sync_screen.dart:550`; the "OpenHands per-user
      namespace" phrase exists only in the file doc-comment `:5-6`, not on screen.)*
- [ ] Tap **"Sync now"** with no repo path (the freeform-sandbox common case). The
      "nothing to sync" state renders as **neutral/info copy** (the secondary-container
      `_InfoBanner`, `:453`/`:864-895`) — NOT a red error banner. A red `_ErrorBanner`
      (`:455-457`) appears ONLY on a genuine 4xx/5xx sync failure (`lastError` set at
      `:144-149`/`:197-200`).
- [ ] No raw `repo_path /workspace/project does not exist` string appears in the
      normal flow (that text now survives only inside a code comment, `:339`).

**Already verified LIVE by the agent (no human needed):** `/settings/agent-config-sync`
is behind the auth wall — unreachable signed-out (the signed-out app exposes only the
Sign-in step: two OAuth provider buttons + Back; no Settings affordance). Evidence:
`screenshots/2026-05-30-TV4-01-authwall-signin.png`.

---

## TV-6 — Projects: repos show; 403 ≠ "session expired" (post-HALT-1)

Performed right after HALT-1 sign-in (the whole flow is signed-in only). The agent
already verified LIVE the auth-wall half: signed-out, `/projects` is unreachable and
the gate is the **Sign-in** screen — NOT a misleading "session expired"
(`screenshots/iter042-tv6-authwall-signin.png`). Source confirms the T-6 403≠401 split
(`pockethands/lib/features/projects/git_repositories_service.dart:93-100`) and the
distinct Reconnect / "No repositories found" / "session expired" states
(`project_list_screen.dart`). Joseph verifies the signed-in render:

- [ ] Open **Projects**. Owned repos list (or, if the provider token isn't deployed yet,
      the correct empty state — see §C / TV-13). The screen must **NOT** say "session
      expired" when freshly logged in (the T-6 regression check).
- [ ] If repos can't load because the provider isn't connected (403), the screen shows
      **"Reconnect &lt;provider&gt;"** with a Reconnect action — non-alarming copy, NOT
      "session expired". A genuine expired JWT (401) is the only thing that shows
      "session expired". The two are no longer conflated.
- [ ] If both providers are linked, tap the **All / GitHub / GitLab** filter chips →
      confirm **"All"** merges both providers' repos.
- [ ] Tap a repo → confirm it opens **project-detail** with a "Chats" list.

**Already verified LIVE by the agent (no human needed):** `/projects` is behind the
auth wall — unreachable signed-out; the gate is the Sign-in screen, not "session
expired". Source confirms the 403≠401 split + the three empty states exist. Evidence:
`screenshots/iter042-tv6-authwall-signin.png`.

---

## TV-7 — Knowledge Store Health: no "Mac" copy; isolated-vault framing (post-HALT-1)

Performed right after HALT-1 sign-in (Settings is signed-in only). The agent already
verified LIVE the auth-wall half: signed-out, `/settings/knowledge-health`
(`KnowledgeHealthScreen.routePath`) is unreachable and the gate is the **Sign-in**
screen (`screenshots/iter043-tv7-authwall-signin.png`). Source confirms the auth-gate
(`app.dart:90-98` redirect funnels every non-`/onboarding` route to sign-in when signed
out). Joseph verifies the signed-in render:

- [ ] Open **Settings → Knowledge Store Health**. Read every line of copy in the
      **Obsidian** and **MemPalace** cards.
- [ ] Tap each ⓘ info icon → read the info dialog fully. Read the staleness tip.
- [ ] Confirm **NO** "Mac", "launchd", "Tailscale", "Docker", or "OpenHands server"
      appears anywhere user-facing. ⚠️ **Targeted check:** the code still has a
      `KnowledgeHealthObsidianMode.macTailscaleProbe` mode + doc-comments mentioning
      "Mac"/"launchd" (`knowledge_health_screen.dart:4-5`,
      `knowledge_health_service.dart:36,:43`). These are internal identifiers/comments —
      confirm NONE of them leak into a rendered label, tooltip, or tip.
- [ ] Confirm the framing reads as the user's **private, isolated, auto-refreshing
      knowledge vault** the agent can read + add to.
- [ ] Confirm the old "very stale — check Mac launchd job" tip is **GONE**; staleness now
      reads "refreshes automatically" (or similar passive copy).
- [ ] Confirm the green/yellow/red **freshness dot** still renders. (Joseph's vault may
      show "2.2k drawers / 22.3 MB" — that's a migration artifact for HIS account;
      new-user-empty is the separate TV-7v check.)

**Already verified LIVE by the agent (no human needed):** `/settings/knowledge-health`
is behind the auth wall — unreachable signed-out; the gate is the Sign-in screen.
Evidence: `screenshots/iter043-tv7-authwall-signin.png`.

---

## HALT-2 — GitLab account link (TV-11, from Settings → Linked Providers)

Performed later, after sign-in. Agent verifies the Linked Providers screen + drives
up to the GitLab authorize page, then halts. Joseph presses **Authorize**; agent
verifies the `oh://` deeplink redirect returns to the app and GitLab shows as linked.

## TV-15 — 2nd allow-listed GitHub login (two-user isolation)

Admin step: add the 2nd GitHub login to `OPENHANDS_ALLOWED_GITHUB_LOGINS` on WSL,
then perform the 2nd sign-in on emulator B. Until then TV-15 is BLOCKED — needs
2nd allow-listed GitHub login.

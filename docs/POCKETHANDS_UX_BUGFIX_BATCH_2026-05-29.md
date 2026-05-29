# PocketHands — UX Bug-Fix Batch (2026-05-29 testing pass)

> **Status**: Drafted 2026-05-29 by Claude/Cursor for an overnight Ralph loop.
> **Author intent**: Joseph ran a manual testing pass on a fresh install ~8 h before this PRD was written (i.e. *before* the v22 overnight deploy fully landed). Some of these may already be fixed by the in-flight deploy — Ralph MUST re-verify current state before "fixing" anything that already works. **Joseph will test everything himself in the morning** — Ralph does NOT need to do device/E2E testing; Ralph's job is to ship correct code + green `flutter analyze` + green `flutter test`.
>
> **Companion / predecessor PRDs (context only, do NOT re-do their work)**:
> - `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md` (the v22 deploy of the 7-PRD batch).
> - `POCKETHANDS_AUTH_LOGIN_WITH_EITHER.md` (symmetric GitHub/GitLab login + identity-alias).
> - `POCKETHANDS_SENTINEL_MULTI_TENANT.md` (per-user Sentinel + the `DefaultSentinelReviewProfileTile` already built behind a flag).
> - `POCKETHANDS_LLM_PROFILES_OVERHAUL.md` (LLM Profiles screen, Ralph default-model tile).
>
> **Master deploy runbook (authoritative for the build/deploy mechanism)**: `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.
> **Remaining-work plan (isolation audits T-A1/T-A2/T-D2)**: `/Users/bigsms/notes/openhandapp/POCKETHANDS_REMAINING_WORK_PLAN.md`.

---

## §0 — Hard rules (re-stated from AGENTS.md because they bite)

1. **Never edit backend Python on the Mac live tree.** Backend changes go ONLY into `.pockethands-patches/v0/...` overlay files. The overlay IS the source of truth; the WSL deploy rsyncs it. Several tasks below touch the backend — those edits land in the overlay, never in any live OpenHands path.
2. **Per-user isolation is non-negotiable** (rule 3). Issues 2 + 4 in this PRD are *symptoms of a possible isolation defect* (one user seeing another user's / test sandbox conversations). Treat any cross-user leak as a security bug, not cosmetics. Do NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` past `joseph-lewis`.
3. **Never commit secrets.** No `.env`, `*.pem`, `gitlab_oauth.env`, JWTs.
4. **Commit per task.** Small commits (≤150 LOC each). Commit before any branch op so Ralph's stash/pop cycle can't eat work.
5. **Do NOT hand-edit `.ralph/queue.json` status fields.** Retry = new id, never reset status.
6. **This PRD is code-only.** Ralph SHOULD run `flutter analyze` + `flutter test` (and backend `pytest` where overlay tests exist) and keep them green. Ralph does NOT need to run the app on a device, drive Marionette, or do E2E — Joseph tests in the morning.

---

## §0.1 — Working directories & key paths

- Mac repo root: `/Users/bigsms/src/Projects/OpenHandApp`
- Flutter app: `pockethands/lib/...`
- Flutter tests: `pockethands/test/...`
- Backend overlay (NEVER touch live paths): `.pockethands-patches/v0/openhands/...`
- Overlay tests: `.pockethands-patches/v0/tests/...`
- Microagents (project-level agent rules): `pockethands/.openhands/microagents/*.md`
- Public URL: `https://oh.jeltechsolutions.com` · AI2 bridge: `https://ai2.jeltechsolutions.com`

---

## §0.2 — Branding rule (applies to ALL tasks)

The product is **PocketHands**, **hosted by us** (Jeltech). It is **NOT** "self-hosted by the user" and we no longer offer a self-host option. Anywhere user-facing copy says "self-hosted", "your OpenHands server", "your OpenHands deployment", reword to PocketHands-as-a-service framing. **Do NOT mention subscriptions, free trials, or billing** in any reworded copy — keep it neutral ("your PocketHands workspace", "the PocketHands agent", etc.).

**Exception — legal attribution stays:** `pockethands/lib/main.dart:125-140` (the `LicensePage` notice "OpenHands (server runtime, MIT)" / "PocketHands is built on top of OpenHands…") is MIT-license attribution and MUST keep the "OpenHands" name. Same for the upstream-docs link if it still points at all-hands.dev. Only reword *marketing/UX* copy, never the attribution block.

---

## §0.3 — Recon Ralph MUST do FIRST (before any edit)

The fresh-install test was 8 h stale. For EACH task below, Ralph first checks whether the current code already does the right thing, and if so marks the task "already-correct (verified <date>)" in the journal and skips the edit. Concretely, before starting:

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
git log --oneline -15            # see what v22 batch already shipped
cd pockethands && flutter analyze # baseline must be green BEFORE changes
flutter test                      # baseline; note any pre-existing reds
```

If `flutter analyze`/`flutter test` are red at baseline (pre-existing), note it in the journal but do NOT let this PRD's commits make them *worse*.

---

## Task index (each maps 1:1 to a screenshot Joseph annotated)

| Task | Screenshot issue | Area | Layer |
|---|---|---|---|
| T-1 | #1 Remove "self-hosted OpenHands server" everywhere | Branding | Flutter |
| T-2 | #2 + #4 Test sandbox chats / Active runs leaking + public | Isolation | **Backend** + Flutter |
| T-3 | #3 Linked Providers: real logos + GitHub username not number | Linked Providers | **Backend** + Flutter |
| T-4 | #5 + #7 Agent Config Sync: error + OpenHands wording | Sync | Flutter (+ msg) |
| T-5 | #6 Onboarding shows GitHub only, no GitLab + real logos | Onboarding | Flutter (+ verify backend) |
| T-6 | #8 + #12 Projects: "Sign-in required" / "No repositories found" | Projects | **Backend** + Flutter |
| T-7 | #9a Knowledge Health: remove all "Mac" copy, reframe as isolated vault | Knowledge | Flutter |
| T-8 | #9b Forced non-editable global memory rule + per-user opt-out that survives reinstall | Memory policy | **Backend** + Flutter |
| T-9 | #9c Auto-mine Obsidian + MemPalace when idle / on session end | Memory infra | **Backend** |
| T-10 | #10 Sentinel model selection visibility | LLM Profiles | Flutter |
| T-11 | #11 GitLab link deeplink/redirect hangs after Authorize | GitLab OAuth | **Backend** + Flutter |
| T-12 | Chat: raw "Sandbox is PAUSED. Use POST …/resume" string → friendly resume | Chat UX | Flutter |

> Note: issues #3, #11, #12 all touch GitLab/projects; #5/#7 are the same screen; #9 splits into 3 tasks (T-7/T-8/T-9). Ralph: do the **Flutter-only** tasks first (T-1, T-4, T-5, T-7, T-10, T-12) since they're lowest-risk and unblock the morning test, then the backend+Flutter ones.

---

## T-1 — Remove "self-hosted OpenHands server" everywhere (Issue #1)

**Symptom**: Onboarding welcome screen reads *"A native mobile client for your self-hosted OpenHands server."* This is wrong on two counts (we host it; it's PocketHands). Reword this and **every other user-facing occurrence**.

**Files + exact edits** (these are the rendered ones found in recon — comments/docstrings DON'T need changing, but you may tidy them for hygiene):

1. `pockethands/lib/features/onboarding/steps/welcome_step.dart:35-38` — body text. Reword to e.g.:
   > "A native mobile client for PocketHands. Pick a project, pick a model, talk to an agent that's actually editing real cloned repos in isolated sandboxes — and walk away with your screen locked while it works."
   (Drop "self-hosted" + "OpenHands server"; "Docker sandboxes" → "isolated sandboxes" since users shouldn't need to know about Docker — see T-7/T-8 philosophy.)
2. `pockethands/lib/features/onboarding/steps/server_url_step.dart:80` `"Where's your OpenHands server?"` and `:85` `'Enter the base URL of your OpenHands deployment.'` and `:218` `'OpenHands is open source. The PocketHands build plan walks…'`. **IMPORTANT**: confirm whether the server-URL step is even still shown — if PocketHands is now a fixed hosted URL (`https://oh.jeltechsolutions.com`), this whole step may be vestigial. If the URL is hard-coded/baked, propose hiding this step entirely (guarded, low-risk) and note it in the journal for Joseph. If the step IS still user-editable, just reword the strings (drop "OpenHands", keep it neutral: "Where's your PocketHands server?" / "Enter your PocketHands server URL.").
3. `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart:522-523` — `_HeaderBlurb` "…into your OpenHands per-user namespace…" → "…into your PocketHands workspace…" (also covered by T-4).
4. `pockethands/lib/features/settings/knowledge_health/knowledge_health_strings.dart` — covered fully by T-7 (all the "Mac"/"OpenHands server" copy).
5. `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart:505` `'OpenHands Docs'`, `:543` `'Attribution for OpenHands and bundled Dart packages'`, `:553-554` licenses blurb. **The licenses/attribution lines stay (legal).** The "OpenHands Docs" *row title* can become "Docs" or "PocketHands Docs"; if `_kOpenHandsDocsUrl` still points at `docs.all-hands.dev`, leave the URL but rename the visible row.
6. `pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart:695` `'…running on this OpenHands server.'` → "…running on your PocketHands server."
7. `pockethands/lib/features/conversations/file_upload_service.dart:157` `'Ask the server owner to update OpenHands.'` → "Ask support to update PocketHands." (or similar neutral phrasing).
8. `pockethands/lib/features/onboarding/onboarding_controller.dart:290` allow-list error `'Ask them to add it to OPENHANDS_ALLOWED_GITHUB_LOGINS…'` — this is user-facing on a denied login. Reword to NOT leak the env-var name: e.g. "This PocketHands workspace hasn't been opened to your account yet. Ask the workspace owner to grant you access."
9. `pockethands/lib/features/settings/rules/*` + `mcp/mcp_global_screen.dart:589` — these reference `.openhands/microagents/` / `.openhands/mcp.json` paths. These are **technical path strings**, not branding; leave them (they describe real on-disk paths the power-user edits). Only reword if a string reads like marketing.

**Out of scope for T-1**: `main.dart:125-140` license attribution (keep "OpenHands"). Code comments / file-header docstrings (optional hygiene only — don't burn commits on them).

**Acceptance (T-1)**: `rg -n "self-hosted|self hosted" pockethands/lib` returns ZERO hits in rendered strings. `rg -n "OpenHands" pockethands/lib` returns ONLY: (a) the `main.dart` license block, (b) technical `.openhands/` path strings, (c) code comments. No rendered marketing/UX string says "OpenHands" or "self-hosted". `flutter analyze` green.

---

## T-2 — Test/sandbox chats leaking into Active Runs + publicly visible (Issues #2 & #4)

**Symptom**: Active Runs lists "Ping Test Request", "PONG Reply Test", "Conversation eddfe" — these are Ralph smoke-test conversations created during deploy. Joseph asks: (a) should they be removed, (b) why does sending a message error, (c) should this be publicly accessible at all.

**Root-cause analysis (from recon)**:
- Active Runs polls `GET /api/v1/app-conversations/search?status__in=running,awaiting_user_input` (`active_runs_screen.dart`). The Flutter client does **zero** client-side filtering — it trusts the server to scope by JWT (`app_conversations_service.dart:2-7`).
- If Joseph (who is `joseph-lewis` / `github:42229769`) sees the Ralph smoke-test conversations, **either** (i) those test convos were created under Joseph's own user (likely — Ralph ran as Joseph during the deploy), **or** (ii) the search endpoint is not JWT-scoped and is leaking across users (a **rule-3 isolation defect**).

**Ralph MUST determine which** before fixing:
- Use the host-diagnostics read-only endpoint (`GET /api/v1/admin/host-diagnostics/run?command=docker_ps` etc. per AGENTS.md) and/or inspect the overlay `app_conversations` search router to confirm whether the search filters by the JWT `sub`.
- Backend overlay to inspect: search `.pockethands-patches/v0/openhands/...` for the `app-conversations/search` route handler. Confirm it filters conversations by the authenticated user id.

**Required outcomes**:
1. **If the endpoint is NOT JWT-scoped** → this is a CRITICAL isolation bug. Patch the overlay route to filter by the authenticated user's canonical id (`github:<id>` / `gitlab:<id>`), add an overlay `pytest` proving user A cannot see user B's conversations, and flag it loudly in the journal as a security fix. This is the priority outcome.
2. **If the endpoint IS scoped** and the test convos simply belong to Joseph (created by Ralph-as-Joseph during deploy) → they are legitimately his. In that case:
   - These are *data*, not code — Ralph should NOT delete server-side data from a Flutter PRD. Instead, add a Flutter affordance: a **swipe-to-delete / "Delete chat" overflow action** on Active Runs rows (and the project-detail chat list) so Joseph can clean them up himself in the morning. Wire it to the existing delete endpoint if one exists (`DELETE /api/v1/app-conversations/{id}` — verify); if no delete endpoint exists, add one to the overlay (user-scoped) + Flutter call.
   - Note in the journal: "the 3 test convos are Joseph's own deploy smoke-tests; delete via the new UI action."
3. **"Why does sending a message error"** — this is the PAUSED-sandbox issue; see T-12. (The test convos' sandboxes are paused, so sending errors with the raw resume string.) Cross-reference T-12; don't duplicate the fix.
4. **"Should this be publicly accessible"** — Active Runs is behind the JWT auth wall (it's in Settings, post-login). It is not anonymously public. Confirm in the journal that no unauthenticated route serves conversation lists. If recon finds any unauthenticated conversation route, treat as part of outcome #1.

**Acceptance (T-2)**: A definitive journal entry stating which case applies, with evidence. If case 1: overlay route filters by user + passing isolation `pytest`. If case 2: a working "Delete chat" UI action (Flutter) + green `flutter analyze`/`flutter test`. Either way, sending-while-paused is handled by T-12.

---

## T-3 — Linked Providers: real brand logos + show GitHub username, not the numeric id (Issue #3)

**Symptom**: The Linked Providers screen shows the GitHub row's title as `42229769` (the numeric GitHub user id) instead of the login handle. GitLab correctly shows `jlewi142`. Icons are generic Material glyphs (`Icons.code` for GitHub, `Icons.account_tree_outlined` for GitLab) — Joseph wants the **real GitHub + GitLab brand logos**, and the **username** for GitHub.

**Two parts:**

### T-3a — GitHub username (backend, likely)
- The Flutter row renders `LinkedProvider.username` verbatim (`linked_provider.dart:42`, `linked_providers_screen.dart:273-274`). It shows a number because the **server's `GET /api/v1/auth/linked-providers` is returning the JWT-`sub` digits in `username`** for the GitHub row instead of the GitHub `login`.
- **Fix in the overlay**: find the linked-providers route in `.pockethands-patches/v0/openhands/server/...` (search for `linked-providers` / `linked_providers`). For the GitHub entry, resolve the actual login handle — either from the stored GitHub OAuth token (call `GET https://api.github.com/user` once and cache the `login`), or from whatever identity record the OAuth callback persisted. Return `username: "<login>"` (e.g. `joseph-lewis`), not the numeric id.
- Add an overlay `pytest` asserting the GitHub linked-provider row's `username` is non-numeric / equals the resolved login (mock the GitHub user call).
- **Flutter defensive fallback**: in `_ProviderRow` (`linked_providers_screen.dart`), if `username` is all-digits, fall back to the provider display name ("GitHub") rather than rendering a bare number. This makes the UI resilient even if the backend fix lags. (Small, safe.)

### T-3b — Real brand logos (Flutter)
- No brand assets are bundled today and there's no `flutter_svg` dep.
- Add brand logo assets: `pockethands/assets/brand/github.svg` + `gitlab.svg` (monochrome-capable GitHub mark; GitLab tanuki). Add `flutter_svg` to `pubspec.yaml` (use latest stable via `flutter pub add flutter_svg`) and declare `assets/brand/` in `pubspec.yaml`.
  - GitHub mark must tint to the current scheme (use the official Octocat/`github-mark` monochrome SVG so it works on dark theme). GitLab logo is the multi-color tanuki (keep its brand colors).
- Replace `_iconFor` / `_ProviderAvatar` (`linked_providers_screen.dart:437-446`, `:535-557`) so the avatar shows the SVG brand logo instead of the Material icon. Keep the circular avatar background but render the logo inside.
- **Reuse**: factor the provider-logo into a small shared widget (e.g. `ProviderLogo(kind, size)`) under `lib/core/` or `lib/features/settings/linked_providers/widgets/` so the same logos are reused by T-5 (onboarding buttons) and the Projects filter chips (T-6).

**Note**: "accounts are linked but projects don't show for them" — that's T-6 (projects fetch), not this screen. Don't fix it here.

**Acceptance (T-3)**: GitHub row shows a login handle (not a number) once backend returns it, AND the Flutter all-digits fallback works in tests. Both rows show real brand logos via a reusable `ProviderLogo` widget. `flutter analyze` + `flutter test` green; overlay `pytest` for the username resolution green.

---

## T-4 — Agent Config Sync: error + remove "OpenHands" wording (Issues #5 & #7)

**Symptom**: The Agent Config Sync screen (a) says "into your OpenHands per-user namespace" (should be PocketHands), and (b) shows the error *"repo_path /workspace/project does not exist"* + *"No repo to sync — your active chats are freeform sandboxes with no Git project attached."* Joseph asks: is the error because no project is synced into his account yet?

**Analysis (from recon)**: The error is **expected, not a bug** — it's intentional helper copy (`agent_config_sync_screen.dart` `_helperText()` / `_onSync`). The screen auto-derives the repo path from the user's most-recent active conversation that has a `selected_repository`. Joseph's active chats are **freeform sandboxes (no Git project attached)**, so there's nothing to sync — hence the message. This ties directly to T-6 (no projects show ⇒ no project-attached chats ⇒ nothing to sync). It is a *consequence* of the projects problem, not an independent bug.

**Required edits:**
1. **Wording** (Issue #7 + branding): `_HeaderBlurb` (`:521-524`) "…into your OpenHands per-user namespace…" → "…into your PocketHands workspace…". Scan the whole file for "OpenHands" and reword any rendered string.
2. **Clarify the empty-state copy** so it doesn't read like an error when it's just "nothing to sync yet". The current red `_ErrorBanner` makes a normal state look broken. Change the no-repo case so:
   - If active chats exist but none has a repo → render an **informational** (not red/error) state: "Nothing to sync yet — start a chat from a project (Projects screen) and your rules, skills and MCP config will sync automatically. You can also enter a path manually below." Use an info color, not the error banner.
   - Keep the manual-path field for power users.
3. The `repo_path /workspace/project does not exist` raw server string should NOT surface in the normal flow now that the screen leaves the field blank (per the existing bug-fix comment at lines 311-322). Verify the field is truly blank in the no-repo case and the red banner only shows on a genuine sync *failure* (real 4xx/5xx from `POST /api/v1/admin/agent-config/sync`), not on the "nothing to sync" precondition.

**Acceptance (T-4)**: No "OpenHands" in rendered strings on this screen. The "nothing to sync" state renders as neutral/info copy (PocketHands-branded), not a red error. A real sync failure still shows the red banner. `flutter analyze` + relevant `flutter test` green.

---

## T-5 — Onboarding sign-in: show GitHub AND GitLab + real logos (Issue #6)

**Symptom**: On a fresh install this morning, the initial sign-in screen showed **only** "Sign in with GitHub" — no GitLab option. Joseph wants **both** options on first login, and **real brand logos** on the buttons.

**Analysis (from recon)**: `github_signin_step.dart` already renders one button per provider in `config.hasGitHub` / `config.hasGitLab`, driven by `webClientConfigProvider` reading `/api/v1/web-client/config` → `available_providers`. When the probe fails it falls back to `WebClientConfig.githubOnly`. So GitLab was hidden because **either** (a) the server's `/api/v1/web-client/config` did not advertise `gitlab` in `available_providers` at test time (GitLab OAuth env not yet wired into `/home/claude/openhands-app.env` — the v22 deploy was mid-flight), **or** (b) the config probe failed and fell back to GitHub-only.

**Required work:**
1. **Verify the server side** advertises GitLab: confirm `GITLAB_OAUTH_CLIENT_ID` etc. are in the server env and that `/api/v1/web-client/config` returns `available_providers` including `gitlab`. Use host-diagnostics / curl `https://oh.jeltechsolutions.com/api/v1/web-client/config` (no auth needed for this config endpoint — verify). If GitLab is missing from the live config, the fix is a **deploy/env** task: ensure the GitLab OAuth creds are wired (cross-ref the v22 deploy PRD §0.2 — credentials at `~/.config/openhandapp/gitlab_oauth.env`). Document the exact env keys needed and whether they're present; if not present on WSL, this becomes a deploy step Ralph performs (push creds via the chmod-600 pipe pattern, restart `openhands-app`).
2. **Wire the GitLab sign-in button** (Flutter): the button is currently rendered **disabled** with `onPressed: null` and a stub comment ("T-LE-F2 wires this to controller.signInWithGitLab; until then it is disabled") at `github_signin_step.dart:66-74`. **Implement `OnboardingController.signInWithGitLab`** mirroring `signInWithGitHub` (opens `<base>/auth/gitlab/login?redirect=oh://auth/callback` via `flutter_web_auth_2`, captures JWT, auto-advances). The `GitLabOAuthService` already exists (`lib/core/auth/gitlab_oauth_service.dart`) with `buildLoginUrl` + callback parsing — wire it up. Make the GitLab button live (remove the disabled stub).
3. **Real logos** (Issue #6 second half): replace the `_SignInButton` icon (`Icon(Icons.code)` at `:129`) with the reusable `ProviderLogo` widget from T-3b (GitHub mark / GitLab tanuki). Keep the loading spinner state.
4. **Fallback safety**: keep GitHub-only as the failure fallback (so a config-probe failure never yields a zero-button screen), but ensure that when the server DOES advertise both, both render.

**Acceptance (T-5)**: When the server advertises both providers, the onboarding screen shows two live buttons (GitHub + GitLab) with real brand logos, and tapping GitLab actually starts the GitLab OAuth flow (lands in T-11's redirect, which T-11 fixes). `flutter analyze` + `flutter test` green. Journal documents the server-config verification + any env/deploy step taken.

---

## T-6 — Projects: "Sign-in required" / "No repositories found" with valid login (Issues #8 & #12)

**Symptom**: Right after a successful GitHub login, the Projects screen shows *"Sign-in required — Your session expired."* And even with **both** GitHub + GitLab linked (screenshot #12), it shows *"No repositories found."* Joseph expects to see his repos (owned + shared-with-me) and then chats within each project.

**Analysis (from recon)**:
- Projects calls `GET /api/v1/git/repositories/search?provider=<p>&query=<q>` (`git_repositories_service.dart:60-78`), JWT attached via `authenticatedDioProvider`.
- The service maps **both 401 AND 403** to `GitRepositoriesUnauthorized` → the screen shows "Sign-in required / session expired" (`git_repositories_service.dart:79-82`, `project_list_screen.dart:241-249`, `:487-492`).
- Seeing "session expired" *immediately after* a valid login strongly implies the JWT is fine but the server returns **403** because the user's **GitHub provider OAuth token is missing / not persisted server-side** — `/git/repositories/search` needs the *provider* token to enumerate repos, not just the app JWT. 403 (provider-token problem) is wrongly conflated with 401 (JWT expired) and shown as "session expired".
- "No repositories found" is a *separate* path: only on a genuine `200 + []`.

**Required work:**
1. **Backend (likely the real fix)**: confirm whether the GitHub/GitLab **provider OAuth tokens** are persisted at login and available to `/git/repositories/search`. Search the overlay for the repositories-search route and the token store. If the provider token is not being saved during the OAuth callback (or not scoped to read repos including org/shared repos), fix the overlay: persist the provider access token per-user at OAuth-callback time; ensure the repo-search uses it. Add an overlay `pytest` for the token-present path returning repos and token-absent returning a clear 409/"provider not connected" rather than a bare 403.
2. **Flutter — split 401 from 403** (`git_repositories_service.dart:79-82`): map **401** → `GitRepositoriesUnauthorized` ("session expired, sign in again"); map **403** → a NEW distinct state `GitRepositoriesProviderNotConnected` rendering a *non-alarming* message + action: "We couldn't read your <GitHub/GitLab> repositories. Reconnect <provider>" with a button that re-runs the provider OAuth link (Settings → Linked Providers, or inline re-auth). This stops the misleading "session expired" copy.
3. **`provider` param when "All" + only GitHub linked**: the screen always sends `provider=github` even for "All" — verify the fan-out (`searchAllLinkedProviders`, `:107-141`) is actually used for the "All" chip so both providers' repos appear. With both linked, "All" must merge GitHub + GitLab repos.
4. **Shared-with-me repos**: ensure the server repo-search returns repos the user *collaborates on*, not just owns (GitHub API `affiliation=owner,collaborator,organization_member`; GitLab `min_access_level`). If the overlay search only returns owned repos, widen it. Document the API params used.
5. After repos show, tapping a repo opens the project-detail "Chats" list (already exists, `project_detail_screen.dart`) — verify that flow is intact (no change expected; just confirm).

**Acceptance (T-6)**: After a valid GitHub-only login with a persisted provider token, Projects lists the user's GitHub repos (owned + collaborator/org). With both providers linked, "All" merges both. A genuine missing-provider-token shows the new "Reconnect <provider>" state, NOT "session expired". A true empty result still shows "No repositories found". `flutter analyze` + `flutter test` green; overlay `pytest` for the token paths green.

---

## T-7 — Knowledge Store Health: remove all "Mac" copy; reframe as the user's isolated vault (Issue #9a)

**Symptom**: The Knowledge Store Health screen says things like *"Obsidian vault lives on your Mac (not on the OpenHands server)"*, *"your vault never leaves your Mac"*, *"check Mac launchd job"*, *"run a mining pass on the Mac"*. Joseph: this is wrong — each user gets their **own isolated memory vault** (server-side, per-user container), NOT something on a Mac. Users shouldn't hear about a Mac, a launchd job, or even a Docker container. Frame it as "your own private, isolated knowledge vault that the AI can read and add to at any time."

**Analysis (from recon)**: All the Mac/launchd strings live in `pockethands/lib/features/settings/knowledge_health/knowledge_health_strings.dart` (`:23-24`, `:28-29`, `:34-37`, `:46-49`, `:50-54`, `:61-65`) and are surfaced by `knowledge_health_screen.dart`. The `KnowledgeHealthObsidianMode.localOnly` / `macTailscaleProbe` enum drives the local-only "lives on your Mac" framing. The "very stale: last mine 171.5 hours ago — check Mac launchd job" is `mempalaceHowToFix` / `miningWarning` copy.

**Required edits** (Flutter, all in `knowledge_health_strings.dart` + screen):
1. **Rewrite every string** to the per-user isolated-vault framing. NO "Mac", NO "launchd", NO "Tailscale", NO "Docker", NO "OpenHands server". Examples:
   - Obsidian secondary/fallback: "Your private knowledge vault. The PocketHands agent can search it and add notes any time."
   - MemPalace info: "Semantic memory of your past sessions and code. The agent recalls it automatically. It refreshes in the background." (See T-9 — auto-mining makes the staleness mostly invisible.)
   - Staleness "how to fix": replace "run mempalace mine on the Mac" with passive copy — since T-9 makes mining automatic, the fix copy becomes "It'll refresh automatically after your next session." (No user action / no command.)
2. **Reframe the `localOnly` mode**: since the vault is now server-side per-user (not Mac-local), the `local_only` framing is obsolete. Coordinate with the backend report (`knowledge_health_service.dart` parses `mode`). If the server still reports `local_only`, either (a) re-map the *display* so `local_only` no longer says "lives on your Mac" but "your private vault", OR (b) prefer the backend reporting a new neutral mode. Since the report shape is parsed tolerantly, the **Flutter display remap is the low-risk path** — do that, and note for Joseph that the server `mode` string semantics may want a follow-up.
3. **Remove the green/yellow/red "check Mac launchd job" tip** entirely; the freshness chip stays (green/yellow/red dot) but the explanatory tip becomes "Refreshes automatically." See T-9.
4. Branding: any "OpenHands server" here → drop entirely (don't replace with "PocketHands server" — users shouldn't think about a server; it's "your vault").

**Acceptance (T-7)**: `rg -n "Mac|launchd|Tailscale|Docker|OpenHands" pockethands/lib/features/settings/knowledge_health` returns ZERO rendered-string hits (comments OK). The screen reads as "your private, isolated, auto-refreshing knowledge vault." `flutter analyze` + `flutter test` green (update the strings tests if any assert old copy).

> **Important context for T-7 / T-8 / T-9 (Joseph's question about his data showing up)**: Joseph noted his vault shows "2.2k drawers / 22.3 MB" and asked whether it's pre-populated because his data was manually copied over, and confirmed new users should start **blank**. Ralph MUST verify: a brand-new user's MemPalace + Obsidian must be **empty/isolated** (no other user's drawers visible). If Joseph's container has 2.2k drawers because data was bind-mounted/copied from the Mac, that's a **migration artifact for Joseph only** — confirm new users get a fresh empty per-user store. Add an overlay `pytest` or a documented manual check proving a new `github:<newid>` user's knowledge-health reports 0 drawers and cannot see another user's. Note findings in the journal; this is a rule-3 isolation verification.

---

## T-8 — Forced, non-editable global memory rule + per-user opt-out that survives reinstall (Issue #9b)

**Symptom / request**: Joseph wants a **system-prompt / global rule for ALL users, non-editable**, instructing the AI to use the Obsidian MCP + MemPalace MCP to record/recall important things (memory) where appropriate. It must be **ON by default for new users**, users must be able to **opt out and opt back in**, and the preference must **persist across app uninstall/reinstall + re-login** (i.e. server-side per-user, keyed to canonical user id — not local device storage).

**Analysis (from recon)**:
- Today the ONLY memory instruction is the **editable** microagent `pockethands/.openhands/microagents/knowledge-and-memory.md` (`triggers: []`, always-loaded knowledge). It's a repo file the user can edit/remove — NOT a locked global rule.
- The Settings model HAS a `global_system_prompt` field that round-trips (`.pockethands-patches/v0/openhands/server/settings/schema.py:29`), but the agent-config-import explicitly **defers folding it** ("deferred until T-E2", `agent_config_import/core.py:223-232`). So the mechanism exists but isn't wired to inject a forced memory rule.
- Opt-out today is via Global MCPs (turning the obsidian/mempalace MCP server OFF) — but that's MCP *provisioning*, not a "should the agent use memory" behavioral switch, and it may not survive reinstall depending on where it's stored.

**Required work (backend overlay + Flutter):**
1. **Backend — inject a non-editable global memory rule into every user's agent system prompt.** Add to the overlay a server-side, NON-editable system-prompt fragment (a "managed" block) that is prepended/appended to every conversation's agent system prompt for users who have memory ENABLED. Content (concise, imperative):
   > "You have a private, persistent memory for this user via the `obsidian` and `mempalace` MCP tools. At the start of non-trivial work, search both for prior context. After completing substantive work, record durable learnings/decisions to Obsidian and distilled insights to MemPalace. Keep this memory current."
   - This must be **non-editable** by the user (it's a managed/system block, distinct from the user's own editable rules). Mark it clearly as managed so the agent-config-import / rules UI never lets the user delete it.
   - Wire it so it's actually included in the agent's system prompt at conversation start (this is the "T-E2 deferred" work — implement the minimal version: a managed block, gated by the per-user toggle).
2. **Backend — per-user `memory_enabled` preference**, stored in the user's server-side `settings.json` (same place as `default_ralph_runner_profile` / `default_sentinel_review_profile`). Default **`true`** for new users. Because it lives in server-side per-user settings keyed by canonical id, it **survives uninstall/reinstall/re-login** automatically. Add overlay get/set + `pytest` (default true; round-trips; sibling keys never clobbered — match the `ralph_runner_profile` never-clobber invariant).
   - When `memory_enabled=false`: do NOT inject the managed memory rule, AND ensure the obsidian/mempalace MCPs aren't auto-provisioned for that user (coordinate with the existing Global MCPs opt-out so the two stay consistent — ideally the single `memory_enabled` toggle drives both the rule AND the MCP provisioning).
3. **Flutter — a single clear toggle.** Add a "Memory" toggle (Settings, near Knowledge Store Health or Global MCPs) reading/writing the server-side `memory_enabled`. Copy: "Let the PocketHands agent use your private memory (recommended). The agent will recall past work and save important notes automatically." ON by default. Reconcile with the existing Global MCPs obsidian/mempalace toggles so there's one source of truth (the new `memory_enabled` should drive/replace the two separate MCP toggles, OR clearly layer over them — pick the simplest consistent model and document it).
4. The editable microagent `knowledge-and-memory.md` can stay as additional guidance, but the **forced** behavior must come from the managed system-prompt block (so removing the microagent doesn't disable memory).

**Acceptance (T-8)**: New user → `memory_enabled=true`, managed memory rule present in agent system prompt, obsidian+mempalace MCPs provisioned. Toggling off removes the rule + deprovisions the MCPs; toggling back on restores both. Preference is server-side per-user (survives reinstall) — proven by an overlay `pytest` that round-trips the setting and asserts default-true + never-clobber. Flutter toggle wired, `flutter analyze`/`flutter test` green.

---

## T-9 — Auto-mine Obsidian + MemPalace when idle / on session end (Issue #9c)

**Symptom / request**: The MemPalace store showed "very stale — last mine 171.5 h ago". Joseph wants it to **self/auto-mine when not in use** so it's almost always green, and specifically to **auto-mine on session end** (when a conversation/long session finishes) for both Obsidian and MemPalace. Manual `mempalace mine` on a Mac is no longer the model (per T-7, it's all server-side per-user).

**Analysis**: Mining is currently a manual Mac-side `mempalace mine` (referenced in the old strings + the knowledge rule). Since memory is now per-user server-side, mining must be a **server-side background job per user**, not a Mac launchd job.

**Required work (backend overlay):**
1. **Auto-mine on conversation/session end**: hook the server-side conversation-lifecycle so that when a user's conversation transitions to a terminal/idle state (completed, or idle for N minutes with no active sandbox), it triggers a per-user mine of MemPalace (ingest the conversation transcript + any code touched) and refreshes Obsidian indexing. Scope strictly per-user (the mine runs against THAT user's isolated stores only — rule 3).
2. **Idle background mine**: a lightweight periodic per-user job (e.g. every few hours) that mines if the store is stale AND the user has no active multi-day session running (Joseph: "almost always green unless there's a multi-day session running"). Skip mining while a session is actively running to avoid churn/locking.
3. **Health report reflects auto-mining**: the knowledge-health `age_hours`/`warning` should rarely go red because the background job keeps it fresh. The T-7 copy ("Refreshes automatically") depends on this actually working.
4. Implement in the overlay (`.pockethands-patches/v0/openhands/...`). Where the existing MCP catalog runs the mempalace/obsidian containers per-user, add the mining trigger. Add an overlay `pytest` or a documented dry-run proving the trigger fires on session-end for the correct user only.
5. **Do NOT** introduce any Mac dependency — no launchd, no Tailscale-back-to-Mac. Pure server-side per-user.

**Acceptance (T-9)**: On a user's session end, an automatic per-user mine is triggered for MemPalace (and Obsidian refresh), scoped to that user only. A periodic idle mine keeps stores fresh unless a session is active. Knowledge-health staleness stays green under normal use. Overlay test/dry-run proves per-user scoping. Journal documents the lifecycle hook used.

> **T-9 is the highest-uncertainty backend task.** If Ralph cannot safely implement the full lifecycle hook within the commit budget, it should ship the *smallest correct increment* (e.g. a per-user "mine now on session end" trigger without the periodic idle job), prove isolation, and leave a clearly-scoped follow-up note for Joseph rather than shipping something that could mine across users.

---

## T-10 — Sentinel model selection visibility (Issue #10)

**Symptom / question**: Joseph asks where the **Sentinel model selection** is — he remembers building a Ralph default-model picker but not a Sentinel one (or wonders if it moved into the Ralph loop).

**Analysis (from recon)**: A Sentinel picker **already exists** — `DefaultSentinelReviewProfileTile` ("Default Sentinel Review Model") in `llm_profiles_screen.dart:566`, mirroring the Ralph tile, persisting `default_sentinel_review_profile`. BUT it's hidden behind `featureSentinelReviewProfilePickerProvider` (`:441-447`) which **defaults to `false`** "until the server-side sync + Sentinel core are verified". Supporting infra exists (`sentinel_sync_chip.dart`, overlay `sentinel_sync/`), and the v22 deploy shipped the Sentinel mode-1 core.

**Required work:**
1. Since the v22 deploy has now shipped the Sentinel core + `sentinel_sync` overlay, **enable the feature flag** so the "Default Sentinel Review Model" tile is visible by default. Either flip `featureSentinelReviewProfilePickerProvider`'s default to `true`, or wire it to a real server capability check (preferred: have it read whether `sentinel_sync` is available from the server, so it self-enables when the core is deployed and hides gracefully otherwise).
2. **Verify the end-to-end plumbing** before un-hiding: confirm `default_sentinel_review_profile` round-trips in the overlay settings (test exists: `test_sentinel_review_settings_schema.py`) and that the `sentinel_sync_chip` reflects real sync status. If the server side isn't actually ready, prefer the capability-check approach so the tile only shows when functional.
3. Confirm in the journal whether Sentinel model selection is "in the Ralph loop" — it is NOT; it's its own per-user setting. Document this so Joseph's mental model is corrected.

**Acceptance (T-10)**: The "Default Sentinel Review Model" tile is visible in LLM Profiles (either flag flipped to true, or self-enabling via server capability), sits beside "Default Ralph Wiggums Loop Model", and selecting a profile persists `default_sentinel_review_profile`. `flutter analyze` + `flutter test` green.

---

## T-11 — GitLab link/sign-in: deeplink redirect hangs after "Authorize" (Issue #11)

**Symptom**: Authorizing PocketHands on gitlab.com works (account ends up linked), but the in-app browser **hangs after pressing Authorize** — it spins forever and never redirects back to the app. Joseph had to manually close it; the account *was* linked. So: the OAuth itself succeeds, but the **deeplink/redirect back to the app never fires**. Also the linked GitLab account's projects don't show (that's T-6).

**Analysis (from recon)**: The Flutter deeplink plumbing is correct and symmetric with the working GitHub flow:
- Both schemes register `oh` (iOS `Info.plist:32-35`, Android `CallbackActivity` `AndroidManifest.xml:88-97`, scheme-only so it catches both `oh://auth/callback` and `oh://auth/linked`).
- GitLab **sign-in** waits for `oh://auth/callback` (`gitlab_oauth_service.dart`), GitLab **link** waits for `oh://auth/linked?link=ok…` (`gitlab_link_service.dart:42`, `:250-262`), GitHub waits for `oh://auth/callback` — same plugin, same pattern.
- Since **GitHub works** through the exact same machinery, the hang is almost certainly **server-side**: `/auth/gitlab/login` (or `/auth/gitlab/link/callback`) does NOT 302 back to the `oh://` deeplink after the gitlab.com callback — it renders an HTML page / errors / redirects to the wrong host, so `FlutterWebAuth2.authenticate` waits forever.
- Secondary Flutter issue: there is **no timeout** on `FlutterWebAuth2.authenticate`, so a non-redirecting server = infinite silent hang.

**Required work (backend overlay + Flutter):**
1. **Backend (primary fix)**: inspect the overlay GitLab OAuth routes (`.pockethands-patches/v0/openhands/server/...` — search `gitlab`). Confirm that after gitlab.com calls back to the server, the server **issues a 302 to the `oh://auth/linked` (link) / `oh://auth/callback` (sign-in) deeplink** with the right query params, mirroring the GitHub route's behavior exactly. Common culprits:
   - The GitLab `redirect_uri` registered on gitlab.com / in env doesn't match what the server sends → gitlab errors instead of returning, OR the server returns to an `https://` page rather than the `oh://` deeplink.
   - The link route doesn't accept/validate the `?jwt=` param the Flutter link flow passes (`gitlab_link_service.dart:258-261`) → it can't complete the redirect.
   - Diff the GitHub vs GitLab route handlers; make GitLab's redirect logic identical. Add an overlay test asserting the GitLab callback returns a 302 `Location: oh://auth/{linked,callback}?...`.
2. **Flutter (defensive)**: add a **timeout** (e.g. 120 s) around `FlutterWebAuth2.authenticate` in BOTH `gitlab_oauth_service.dart` and `gitlab_link_service.dart` so a non-redirecting server converts the infinite hang into a retryable, user-visible error ("GitLab sign-in timed out — try again") instead of a frozen browser. Mirror in github service if trivial. Keep the existing cancellation handling.
3. After the redirect is fixed, the GitLab-linked account's repos should appear (T-6 handles the repo fetch / provider-token side).

**Acceptance (T-11)**: Authorizing on gitlab.com redirects back into the app automatically (no manual close), the link/sign-in completes, and a non-responding server times out with a clear error rather than hanging. Overlay test proves the GitLab callback 302s to the `oh://` deeplink. `flutter analyze` + `flutter test` green.

---

## T-12 — Chat: replace raw "Sandbox is PAUSED. Use POST …/resume" with a friendly resume action (also Issue #2's "send errored")

**Symptom**: Sending a message to a paused-sandbox conversation shows a raw, developer-facing SnackBar: *"Sandbox is PAUSED. Use POST /api/v1/sandboxes/oh-agent-server-…/resume to resume it first."* This is the error Joseph hit when "testing the sandbox chats" (Issue #2).

**Analysis (from recon)**: That string is a **server error surfaced verbatim** — `send_message_service.dart:_extractServerMessage` pulls the server `detail` and `chat_screen.dart` (`ComposerController.send`, `:921-923`) stuffs it into `lastError`, shown once via SnackBar (`:1438-1442`). A real **Resume** action already exists in the chat overflow menu (`ChatOverflowAction.resume` → `sandbox_actions_service.dart resume()` → `POST /api/v1/sandboxes/{id}/resume`), but the send path neither detects "paused" nor offers it.

**Required work (Flutter):**
1. In `ComposerController.send`, **detect the paused-sandbox error** (match on the server detail containing "PAUSED"/"resume", or — better — a structured error code if the server provides one; if not, string-match is acceptable but centralize it). When detected, do NOT show the raw curl string.
2. Instead surface a friendly, actionable state: a SnackBar (or inline composer banner) reading "This sandbox is paused. Resume it to keep chatting." with a **"Resume" action button** that calls the existing `ChatOverflowController.resume()` / `sandbox_actions_service.resume()`. On success, optionally auto-retry sending the queued message (nice-to-have; at minimum re-enable sending).
3. Do NOT expose API paths, sandbox ids, or `POST` verbs in any user-facing copy. Generalize `_extractServerMessage` consumers so other raw server strings that leak internals are likewise softened where feasible (scope conservatively — only the paused case is required here).

**Acceptance (T-12)**: Sending to a paused sandbox shows a friendly "paused — Resume" prompt with a working Resume button (no raw API path / no `POST .../resume` text). After resume, the user can send. `flutter analyze` + `flutter test` green.

---

## §1 — Cross-cutting acceptance criteria (the morning gate)

Joseph will test all of these on a **fresh install** in the morning. Ralph's deliverable is code that makes these pass; Ralph does NOT run the device tests.

- **AC-1 (branding)**: No rendered string anywhere in `pockethands/lib` says "self-hosted" or "OpenHands" except the legal attribution in `main.dart` + technical `.openhands/` path strings. No mention of subscriptions/billing introduced.
- **AC-2 (isolation)**: A definitive answer (with evidence) on whether Active Runs / conversation search / knowledge stores leak across users. Any leak fixed in the overlay with a passing isolation `pytest`. New users start with empty per-user knowledge stores.
- **AC-3 (linked providers)**: GitHub row shows a login handle (not a number); both rows show real brand logos.
- **AC-4 (onboarding)**: Fresh login shows BOTH GitHub + GitLab buttons (when server advertises both) with real logos; GitLab button is live.
- **AC-5 (projects)**: Valid login lists the user's repos (owned + shared); 403/provider-token problems show "Reconnect <provider>", not "session expired"; both providers merge under "All".
- **AC-6 (knowledge)**: No "Mac"/"launchd"/"Docker" copy; framed as the user's isolated auto-refreshing vault.
- **AC-7 (memory policy)**: Forced non-editable memory rule ON by default for new users; per-user opt-out/in that survives reinstall (server-side).
- **AC-8 (auto-mine)**: Per-user auto-mining on session end (at minimum); isolation proven.
- **AC-9 (sentinel model)**: "Default Sentinel Review Model" tile visible + persists.
- **AC-10 (gitlab redirect)**: GitLab authorize redirects back automatically; timeout on hang.
- **AC-11 (paused chat)**: Friendly Resume prompt, no raw API string.
- **AC-GREEN**: `cd pockethands && flutter analyze` clean; `flutter test` green; any touched overlay subsystem's `pytest` green.

---

## §2 — Test plan & commit budget

- **Budget**: ≤30 small commits, ≤150 LOC each. One task per commit cluster; commit after each task's code + tests are green.
- **Ordering (do Flutter-only / lowest-risk first so the morning test has the most wins even if backend tasks stall)**:
  1. T-1 (branding) → T-7 (knowledge copy) → T-12 (paused chat) → T-4 (sync copy/state) → T-10 (sentinel flag) → T-3b (logos, reusable widget) → T-5 (gitlab onboarding button + logos).
  2. Backend tasks: T-3a (github username), T-6 (provider token + 401/403 split), T-11 (gitlab redirect 302 + timeout), T-2 (isolation audit + delete UI), T-8 (memory rule + setting), T-9 (auto-mine).
- **Per-task gate**: `flutter analyze` + `flutter test` after every Flutter task; overlay `pytest <touched dir>` after every backend task.
- **Backend deploy**: overlay edits land in `.pockethands-patches/v0/...` ONLY. If a task requires the change to be LIVE for Joseph's morning test (e.g. T-5 GitLab env, T-3a username, T-6 token, T-11 redirect), Ralph follows the v22 deploy mechanism (`docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md` + runbook §2.5): rsync overlay → bump Dockerfile → rebuild image → `systemctl --user restart openhands-app`. Snapshot env files before mutation. Use the SSH cheat-sheet. If a live deploy is risky/uncertain, ship the overlay + tests and leave a clear "deploy me" note rather than a half-applied live change.
- **No E2E / Marionette / device runs** — Joseph tests in the morning.

---

## §3 — Sentinel review

After each meaningful task, call `sentinel_review` with the full `gitDiff`, Joseph's verbatim task text for that issue, `mcpToolSummaries` for any MCP/host-diagnostics calls, and the `flutter analyze`/`flutter test`/`pytest` tails as `buildOutput`/`testOutput`. Auto-mode picks strictness. The isolation tasks (T-2, T-7 verification, T-8, T-9) are security-sensitive — let Sentinel auto-escalate; address any per-user-leak finding before moving on.

---

## §4 — Journal expectations (so Joseph's morning report is useful)

For EACH task, the journal must record one of:
- **already-correct** (verified by recon — v22 deploy fixed it) — with the evidence.
- **fixed (Flutter)** — files touched + tests added.
- **fixed (Flutter + overlay)** — + whether the overlay was deployed live or left for Joseph to deploy.
- **partial / follow-up needed** — exactly what's left and why (especially T-9 if the full lifecycle hook is too big).
- **isolation verdict** (T-2, T-7, T-8) — the definitive per-user-isolation answer with evidence.

This lets Joseph's `/ralph-progress` morning report tell him precisely which of his 12 screenshots are addressed and which still need his attention.

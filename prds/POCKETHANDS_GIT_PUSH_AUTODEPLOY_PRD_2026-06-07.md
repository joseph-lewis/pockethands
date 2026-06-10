---
tags: [project-doc, pockethands, gocode, web-deploy, ci-cd, git-push, autodeploy, github-app, gitlab, webhooks, ralph-prd]
date: 2026-06-07
status: planned
---

# GoCode — Git-Push Auto-Deploy (Vercel-style Continuous Deployment) PRD

> **Ralph PRD — LARGE.** This is the "big one." It adds Vercel-style CD: connect a
> repo once, pick a branch, and every push to that branch auto-redeploys the live
> site. Builds on the shipped web-deploy pipeline
> (`POCKETHANDS_WEB_DEPLOY_AND_INSTALL_PRD_2026-06-07.md`) and should land AFTER
> the dedup/update PRD (`POCKETHANDS_WEB_INSTALL_DEDUP_UPDATE_PRD_2026-06-07.md`),
> since it reuses the persistent site model and the existing deploy path.
> Be detailed, build the whole thing end-to-end, and ship with tests. May take
> several days — that's fine.

## 0. What exists today vs. what this adds

**Today (manual only):** Tap Install → server clones the current ref → builds →
publishes to `slug.jeltechsolutions.com`. **A push to the branch does NOT
auto-redeploy.** (Confirmed by audit: `web_deploy.py` is triggered only by
`POST /api/v1/web/deploy` from the app.)

**This PRD adds:** an OPTIONAL "Connect Git for auto-deploy" feature. When a user
connects a repo + chooses a branch, a push to that branch fires a webhook to our
server, which re-runs the existing deploy pipeline automatically and updates the
live site — no app interaction needed. This is exactly Vercel's model.

## 1. How Vercel does it (researched 2026-06-07 — our north star)

- Vercel installs a **GitHub App** (not just OAuth) on the user's account/org.
  The App gets repo-scoped permissions incl. **repository hooks (read/write)** and
  **contents (read)**.
- On connect, Vercel **registers a webhook** for `push` + `pull_request` events.
- On a **push to the production branch** → Vercel clones that commit, builds,
  publishes to the live domain. Pushes to other branches → preview URLs.
- Vercel reports status back to GitHub via the `deployment_status` /
  `repository_dispatch` events (the checkmark in the PR UI). (Optional for us.)
- Auth model: the **GitHub App installation token** (short-lived, minted per
  installation) is used to clone private repos — NOT the user's personal OAuth
  token. This is the secure, revocable, least-privilege path.

**Key takeaways we will copy:**
1. GitHub **App** (installation-based) for GitHub; OAuth-app + project webhook for
   GitLab. Both OPTIONAL — manual deploy still works without connecting.
2. A single **inbound webhook endpoint** with **HMAC signature verification**.
3. Reuse the **existing deploy pipeline** as the "build job" — the webhook just
   enqueues a deploy for (repo, branch, commit).
4. **Per-user isolation**: an installation/connection belongs to exactly one
   GoCode user; a webhook can only ever redeploy sites that user owns.

## 2. Scope

| In scope | Out of scope (explicitly) |
|---|---|
| Optional GitHub App connect (install + pick repo + pick branch) | Making auto-deploy mandatory |
| Optional GitLab connect (OAuth app + project webhook) | iOS / APK auto-deploy (web only for v1) |
| Inbound webhook endpoint with HMAC verification (GitHub + GitLab) | Per-branch PREVIEW URLs (v2 — see §9 future) |
| Map push→(owned site) and re-run existing deploy pipeline | PR status checks / GitHub deployment API writeback (v2) |
| Connection management UI in the app (connect/disconnect, branch, status) | Monorepo per-subdir auto-deploy (v2 — deploy whole repo as today) |
| Deploy history / "last deployed commit" surfaced in app | Build env-var management UI (v2) |
| Full E2E tests (unit + integration + a real push on the emulator/live) | Bitbucket / Azure DevOps |

**Bitbucket/Azure explicitly deferred.** GitHub + GitLab only for v1 (matches the
providers GoCode already authenticates with).

## 3. Architecture

```
┌─────────────┐   push    ┌──────────────┐  HMAC-verified webhook  ┌────────────────────┐
│  user repo  │ ────────▶ │ GitHub/GitLab │ ──────────────────────▶ │ POST /api/v1/web/   │
│  (branch X) │           │ App / hook    │                         │ git-hook/{provider} │
└─────────────┘           └──────────────┘                         └─────────┬──────────┘
                                                                              │ resolve connection
                                                                              │ (installation→user,
                                                                              │  repo+branch→site)
                                                                              ▼
                                                                  ┌────────────────────────┐
                                                                  │ existing deploy pipeline │
                                                                  │ (clone commit → build →  │
                                                                  │  publish to slug.domain) │
                                                                  └────────────────────────┘
```

### 3.1 New persistent model: `GitConnection`

A connection links a GoCode user + a provider installation + a repo + a branch to
an owned site. Persist (server-side, per-user namespaced — mirror how
`web_registry.py` persists `WebSiteRecord`):

- `connection_id`
- `user_id` (owner — the GoCode `github:<id>` / gitlab id)
- `provider` (`github` | `gitlab`)
- `installation_id` (GitHub App installation id) OR `gitlab_project_hook_id`
- `repo_full_name` (`owner/repo`)
- `repo_id` (provider numeric id — stable across renames; prefer this for joins)
- `branch` (the branch to listen on; default = repo default branch)
- `site_slug` (the owned site this redeploys; FK to `WebSiteRecord`)
- `webhook_secret` (random per-connection secret used for HMAC verify)
- `auto_deploy_enabled` (bool — lets user pause without disconnecting)
- `created_at`, `last_event_at`, `last_deployed_commit`, `last_deploy_status`

**Isolation invariant:** a webhook event can ONLY trigger a deploy to a
`site_slug` whose `WebSiteRecord.user_id == connection.user_id`. Enforce in code
AND test it (a forged/mismatched event must be rejected).

### 3.2 Provider specifics

**GitHub (App-based — preferred):**
- Register ONE GitHub App for GoCode (operator one-time setup, §7). It has:
  permissions `contents: read`, `metadata: read`, `webhooks` via App events
  (the App itself receives `push` events for all installations — no per-repo hook
  needed). Subscribe to **push** (and **installation**/`installation_repositories`
  to track repo grants).
- User flow: app opens the App's install URL
  (`https://github.com/apps/<app-slug>/installations/new`) in a webview/browser →
  user picks repos → GitHub redirects back with `installation_id` → server stores
  it against the user.
- Clone auth: mint a short-lived **installation access token** per deploy
  (`POST /app/installations/{id}/access_tokens`, JWT-signed with the App private
  key). Use it for the git clone. Never store long-lived repo tokens.
- Inbound events arrive at the App's single webhook URL with header
  `X-Hub-Signature-256` (HMAC-SHA256 of the body with the App webhook secret).

**GitLab (OAuth + project hook):**
- Use GoCode's existing GitLab OAuth (the app already authenticates GitLab users).
- On connect: create a **project webhook** via the GitLab API
  (`POST /projects/:id/hooks`) for **push events**, with a per-connection
  `token` (GitLab sends it back in the `X-Gitlab-Token` header — verify it).
- Clone auth: use the user's GitLab token (already available to the server) or a
  project access token; prefer the least-privilege option the existing code uses.

**Read the existing webhook patterns before coding:**
`.pockethands-patches/v0/openhands/server/billing/tier_webhook.py` and
`.pockethands-patches/v0/openhands/server/push/notify_routes.py` already do
inbound webhooks; `tests/push/test_inbound_webhooks_secret_hygiene.py` and
`test_inbound_webhooks_fire.py` show the expected HMAC + secret-hygiene test
style. **Match that style** — do not invent a new webhook framework.

### 3.3 The inbound endpoint

`POST /api/v1/web/git-hook/{provider}` (provider ∈ `github`|`gitlab`):

1. **Verify signature FIRST** (before parsing trust-sensitive fields). Reject with
   401 on mismatch. Constant-time compare. (Reuse the HMAC helper from the
   existing webhook code.)
2. Parse the event. Ignore non-`push` events (200 OK, no-op) so GitHub/GitLab
   don't disable the hook.
3. Extract `repo_id`/`repo_full_name`, `ref` (branch), `after` (commit SHA),
   pusher identity.
4. Look up the matching `GitConnection` by (provider, repo_id, branch) where
   `auto_deploy_enabled = true`. No match → 200 OK, no-op (someone connected a repo
   but not this branch).
5. **Debounce / coalesce**: if a deploy for this connection is already running,
   cancel-and-supersede or queue-latest (mirror Vercel "cancel in-flight, build
   latest"). At minimum, don't run two concurrent deploys for the same slug.
6. Enqueue the existing deploy job for `(site_slug, repo, commit)`. Return 202
   quickly — do NOT block the webhook on the full build (GitHub times out hooks).
7. Update `last_event_at`, `last_deployed_commit`, `last_deploy_status` as the job
   progresses.

**Idempotency:** the same delivery id (`X-GitHub-Delivery` / GitLab equivalent)
must not trigger two deploys. Store recent delivery ids per connection.

### 3.4 Reusing the deploy pipeline

The webhook MUST call the SAME build/publish code path as the manual deploy
(`web_deploy.py`), parameterized by an explicit commit SHA. Refactor the manual
deploy into a callable `run_deploy(site_slug, repo, ref, *, trigger="manual"|
"git_push", actor)` so both the `POST /web/deploy` route and the webhook share it.
Do NOT fork a second build implementation. The slug is reused (same URL), TTL
resets — exactly like the manual redeploy in the dedup PRD.

## 4. App UX

A connection is **optional and discoverable** from the web Open/Install
affordance and/or the project's web-deploy sheet:

- **Entry point:** on the web Open button's menu (added in the dedup PRD), add
  **"Auto-deploy on push…"**. For a not-yet-deployed repo, surface it after the
  first manual deploy (you can't auto-deploy a site that doesn't exist yet) OR let
  connect+first-deploy happen together.
- **Connect flow (GitHub):** opens the GitHub App install URL in an in-app browser
  / external browser; on return, server has the installation; app shows the repo
  list grantable; user picks the repo (must match the open repo) + a **branch**
  (default = repo default branch, editable). Save → connection active.
- **Connect flow (GitLab):** uses existing GitLab auth; app calls server to create
  the project hook; user picks branch. Save → active.
- **Status surface:** the Open menu shows "Auto-deploy: ON (branch `main`) — last
  deployed `<sha7>` <relative time>" or "OFF". A spinner/last-status line while a
  push-triggered deploy is running.
- **Manage:** toggle `auto_deploy_enabled`, change branch, disconnect (removes the
  GitLab hook / leaves the GitHub App installed but deletes the connection record;
  document the difference). Disconnect must revoke server-side so no further
  deploys fire.
- **Non-mandatory:** everything still works with zero connections — manual
  Install/Update remains the default. Make that obvious in copy.

### 4.1 Empty/error states
- GitHub App not installed yet → "Install GoCode on GitHub to enable auto-deploy."
- Connection points at a branch that no longer exists → surface a clear warning,
  offer to re-pick a branch.
- Webhook verification failing repeatedly (e.g. secret rotated) → surface
  "Reconnect needed."

## 5. Security & isolation (NON-NEGOTIABLE — see AGENTS.md rule 3)

1. **HMAC verify every inbound event** before trusting ANY field. Constant-time.
2. **Per-user ownership enforced server-side:** a webhook can only redeploy a site
   the connection's `user_id` owns. A mismatched/forged event → reject + log.
   Write an explicit test where user A's webhook tries to hit user B's slug → 403.
3. **Secrets:** webhook secrets, GitHub App private key, GitLab tokens are NEVER
   committed (AGENTS.md rule 2). App private key lives as a host secret/env (§7),
   read at runtime; per-connection `webhook_secret` is generated server-side and
   stored in the per-user namespace, never returned to other users.
4. **Least-privilege clone:** GitHub uses short-lived installation tokens minted
   per deploy; GitLab uses the narrowest token the existing code already uses.
5. **No cross-user leakage:** connection list, repo list, deploy history are all
   owner-scoped (mirror `/web/sites`). Add an isolation test.
6. **Rate-limit / abuse guard:** a push-spam loop must not let one user exhaust the
   build host. Cap concurrent + per-minute deploys per user; coalesce rapid pushes
   to latest commit.
7. **Delivery replay protection:** dedupe by delivery id (§3.3).

## 6. Tasks (tracker)

- [ ] **T-G1** — Read & document existing infra: webhook patterns
  (`tier_webhook.py`, `push/notify_routes.py`, the two `tests/push/test_inbound_*`),
  the manual deploy path (`web_deploy.py`), git provider auth/token resolution, and
  the `WebSiteRecord` model. Write findings →
  `docs/test-reports/2026-06-07-git-autodeploy/infra.md`. Decide reuse points.
- [ ] **T-G2** — `GitConnection` model + per-user persistence (mirror
  `web_registry.py`). Migration-safe. Unit tests for CRUD + isolation.
- [ ] **T-G3** — Refactor manual deploy into shared `run_deploy(..., trigger,
  actor)` used by both `POST /web/deploy` and the webhook. No behavior change to
  manual deploy (regression test it).
- [ ] **T-G4** — Inbound endpoint `POST /api/v1/web/git-hook/{provider}` with HMAC
  verify (GitHub `X-Hub-Signature-256`, GitLab `X-Gitlab-Token`), push-only
  filtering, connection lookup, debounce/coalesce, delivery-id idempotency, 202
  fast-return. Tests: valid push deploys; bad signature 401; non-push no-op;
  unknown repo/branch no-op; replay deduped; cross-user forge 403.
- [ ] **T-G5** — GitHub App connect path: install-URL flow, installation callback,
  store installation→user, list grantable repos, mint installation tokens for
  clone. Tests with mocked GitHub API.
- [ ] **T-G6** — GitLab connect path: create project hook via API, store
  connection, verify token on inbound. Tests with mocked GitLab API.
- [ ] **T-G7** — Deploy job wiring: webhook enqueues `run_deploy` with the pushed
  commit; status/last-commit persisted; concurrency cap + coalesce. Tests.
- [ ] **T-G8** — Flutter connection UI: "Auto-deploy on push…" entry, GitHub/GitLab
  connect flows, branch picker, status surface, toggle, disconnect. Widget tests
  for each state (connected ON/OFF, building, error/reconnect).
- [ ] **T-G9** — Deploy history surface: last deployed commit + time + status on the
  Open menu (and optionally a small history list). Widget test.
- [ ] **T-G10** — Operator setup doc (§7): GitHub App registration + secrets +
  Caddy/webhook URL exposure. Write →
  `docs/test-reports/2026-06-07-git-autodeploy/OPERATOR_SETUP.md`.
- [ ] **T-G11** — FULL E2E on the emulator + live: register/connect a real test
  repo, push a commit to the chosen branch, observe the live site auto-update
  within minutes WITHOUT touching the app; flip OFF and confirm a push does NOT
  deploy; disconnect and confirm the hook is gone. Honest report →
  `docs/test-reports/2026-06-07-git-autodeploy/REPORT.md`.

## 7. Operator setup (one-time, human or agent-with-browser)

> Ralph: where this needs the GoCode GitHub App created, draft the exact steps and
> either (a) do it via `agent-browser` on the appropriate profile if credentials
> are available, or (b) write a crisp runbook in OPERATOR_SETUP.md and flag it as a
> human step. Do NOT block all of T-G1..T-G9 on this — mock the GitHub API in tests
> and gate only T-G11's GitHub leg on the real App existing. GitLab can be fully
> tested first if the App isn't ready.

1. Register a **GitHub App** "GoCode Deploy": homepage = oh.jeltechsolutions.com;
   webhook URL = `https://<server>/api/v1/web/git-hook/github`; webhook secret =
   generated, stored as host secret; permissions `contents:read`,`metadata:read`;
   subscribe to `push`, `installation`, `installation_repositories`. Generate +
   download the private key → store as a host secret (NOT in git), read at runtime.
2. Expose the webhook URL through Caddy (it's already a reverse proxy to
   `localhost:3000` — the new route is just another path under the existing host;
   no new TLS needed since it's under `oh.jeltechsolutions.com`). Verify GitHub can
   reach it (App → Advanced → Recent Deliveries shows 2xx).
3. GitLab: register an OAuth app (or reuse existing) with `api` scope sufficient to
   create project hooks; store client id/secret as host secrets.
4. Record the App slug / client ids in OPERATOR_SETUP.md (ids are not secret; keys
   and secrets are).

## 8. Acceptance criteria

1. A user can connect a GitHub repo (via the GoCode GitHub App) OR a GitLab repo,
   pick a branch, and enable auto-deploy — entirely optionally.
2. A **push to the connected branch** auto-redeploys the live site to the same
   slug/URL within minutes, **without any app interaction**. Proven live in T-G11.
3. A push to a NON-connected branch (or with auto-deploy OFF) does **not** deploy.
4. Every inbound webhook is **HMAC-verified**; bad signatures are rejected; forged
   cross-user events cannot deploy to another user's site (tested).
5. Manual Install/Update still works unchanged for users who never connect.
6. Connection management (connect / branch change / pause / disconnect) works and
   is owner-scoped; disconnect stops further deploys.
7. Deploy history (last commit + time + status) is visible in the app.
8. All new code has unit + integration tests; provider APIs mocked in CI; isolation
   tests present; `flutter analyze` clean; server overlay deployed + live-verified.

## 9. Future (v2 — explicitly NOT this PRD)

- Per-branch **preview URLs** (`branch-slug.jeltechsolutions.com`) like Vercel
  previews.
- PR status checks / GitHub deployment API writeback (the PR checkmark).
- Monorepo per-subdirectory deploy targets.
- Build env-var management UI.
- Bitbucket / Azure DevOps providers.
- APK / iOS auto-build on push.

## 10. Guardrails for Ralph

- Auto-deploy is **OPTIONAL** — never gate manual deploy behind it.
- **Reuse** the existing deploy pipeline (one `run_deploy`), the existing webhook
  HMAC helpers, and the existing provider auth. Don't reinvent.
- **Mock provider APIs** in tests; gate only the live GitHub leg of T-G11 on the
  real App existing. Ship GitLab fully even if the GitHub App is pending.
- **Isolation is non-negotiable** — write the cross-user forge test early.
- Secrets never in git; keys/secrets are host secrets read at runtime.
- Keep the webhook handler fast (202 + async build); never block on the build.
- Land AFTER the dedup/update PRD so the persistent site model + Open menu exist.
- Commit overlay edits BEFORE any branch switch / Ralph op (AGENTS.md rule 1 & 5).

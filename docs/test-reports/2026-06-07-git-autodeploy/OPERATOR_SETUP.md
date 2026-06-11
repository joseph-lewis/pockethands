# Git-Push Auto-Deploy — Operator Setup Runbook

> **Task:** T-G10 (PRD §7). One-time operator setup to make the Vercel-style
> Git-push auto-deploy feature live in production. This is a **human / operator**
> runbook — most of it requires signing into github.com / gitlab.com and storing
> host secrets, which Ralph cannot (and must not) do unattended.
>
> Auto-deploy is **OPTIONAL** (PRD §2 / guardrail rule 3). None of the steps below
> affect manual Install/Update — if you never do this setup, the app keeps working
> exactly as it does today; the auto-deploy connect flows simply return a clean
> `503 *_unconfigured` until the secrets exist.
>
> **All values below are READ AT RUNTIME from the environment** (every helper calls
> `os.getenv(...)` fresh per request, so you can rotate a secret without a process
> restart). **Nothing here belongs in git** (AGENTS.md rule 2 / guardrail rule 6).
> Set them as host secrets / container env on the OpenHands app server.

---

## 0. Where this plugs in

The feature is already built and unit-tested (T-G1..T-G9, GitLab fully; GitHub App
leg mocked in tests and gated live on the App below). The only thing missing in a
fresh environment is the provider registration + host secrets this doc creates.

Routes that come online once configured (all mounted in `openhands/app_server/app.py`):

| Route | Purpose | Needs |
|---|---|---|
| `GET  /api/v1/web/git/github/install-url` | Mint signed state + App install URL | `POCKETHANDS_GITHUB_APP_SLUG`, `OPENHANDS_JWT_SECRET` |
| `GET  /api/v1/web/git/github/setup` | Install callback (binds installation→user) | `OPENHANDS_JWT_SECRET` |
| `GET  /api/v1/web/git/github/installations` · `/{id}/repos` | List installations / grantable repos | App id + private key |
| `POST /api/v1/web/git/github/connect` | Create GitHub `GitConnection` | — |
| `POST /api/v1/web/git/gitlab/connect` | Register GitLab project push hook + connection | `OPENHANDS_PUBLIC_BASE_URL`, linked GitLab OAuth |
| `GET/PATCH/DELETE …/git/{provider}/connections[/{id}]` | List / toggle / disconnect | — |
| `POST /api/v1/web/git-hook/{provider}` | **Inbound webhook** (push → redeploy) | App webhook secret (GitHub) / per-conn token (GitLab) |

The inbound endpoint is the ONE public, unauthenticated path. Everything else is
JWT- and owner-scoped.

---

## 1. Register the GoCode GitHub App (one-time, human)

GitHub auto-deploy uses a **GitHub App** (installation-based, least-privilege),
NOT a personal OAuth token — exactly Vercel's model (PRD §1).

1. Go to **github.com → Settings → Developer settings → GitHub Apps → New GitHub App**
   (register under the GoCode org if you have one; otherwise a personal account).
2. Fill in:
   - **GitHub App name:** `GoCode Deploy` (the public **slug** becomes
     `gocode-deploy` — record it, it is NOT secret).
   - **Homepage URL:** `https://oh.jeltechsolutions.com`
   - **Webhook → Active:** ✅ **on**
   - **Webhook URL:** `https://oh.jeltechsolutions.com/api/v1/web/git-hook/github`
   - **Webhook secret:** generate a strong random string (e.g.
     `openssl rand -hex 32`). **Save it** — it becomes
     `POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET` (§3). Without it the inbound handler
     fail-closes (`503`) on every GitHub event — it never trusts unsigned input.
   - **Setup URL (post-installation):**
     `https://oh.jeltechsolutions.com/api/v1/web/git/github/setup`
     and tick **"Redirect on update"** so re-installs re-bind. (This is the
     `/setup` callback that recovers the user from the signed `state` and persists
     the installation→user binding.)
3. **Permissions** (Repository permissions):
   - **Contents:** `Read-only`  (clone the repo)
   - **Metadata:** `Read-only`  (mandatory baseline)
   - *(nothing else — least privilege, PRD §5.4)*
4. **Subscribe to events:**
   - ✅ **Push**
   - ✅ **Installation** *(track app installs)*
   - ✅ **Installation repositories** *(track repo grants)*
5. **Where can this app be installed:** "Any account" (so end users can install it
   on their own repos/orgs).
6. **Create the App.** Then:
   - Note the numeric **App ID** → `POCKETHANDS_GITHUB_APP_ID` (NOT secret, but
     needed to sign the App JWT).
   - Note the **public slug** from the App's public page URL
     (`https://github.com/apps/<slug>`) → `POCKETHANDS_GITHUB_APP_SLUG`.
   - Scroll to **Private keys → Generate a private key**. This downloads a
     `*.pem`. **This is a host secret** → `POCKETHANDS_GITHUB_APP_PRIVATE_KEY`
     (PEM contents, multi-line). NEVER commit it.

> **Ralph note (guardrail rule 7 / PRD §7):** if browser credentials for the
> correct Chrome profile are available, this registration *can* be driven with
> `agent-browser`. In an unattended overnight run it is treated as a human step —
> do NOT halt the loop on it; GitLab ships fully without it and the GitHub unit
> tests mock the API. Only T-G11's live GitHub leg depends on the App existing.

---

## 2. Expose the webhook URL through Caddy

Caddy already reverse-proxies `oh.jeltechsolutions.com` → `localhost:3000` (the
OpenHands app server). The inbound webhook route
`/api/v1/web/git-hook/{provider}` is **just another path under the existing host**
— there is **no new TLS or new Caddy site block to add**. The existing catch-all
proxy already routes it.

**Verify reachability** (after deploying the server image — runbook §2.5):

```bash
# Should NOT be 404. A bare GET/POST with no signature returns 4xx/503 from the
# handler (it exists), which is the success signal here.
curl -sS -o /dev/null -w '%{http_code}\n' \
  -X POST https://oh.jeltechsolutions.com/api/v1/web/git-hook/github
```

Then, once the App is registered and has at least one delivery:
**GitHub → your App → Advanced → Recent Deliveries** should show **2xx** responses.
A `401` there means the webhook secret doesn't match `POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET`;
a `503` means the secret env var is unset.

---

## 3. GitHub host secrets (set on the app server)

| Env var | Secret? | What it is | Used by |
|---|---|---|---|
| `POCKETHANDS_GITHUB_APP_SLUG` | no (public) | App public slug, e.g. `gocode-deploy` | `build_install_url` |
| `POCKETHANDS_GITHUB_APP_ID` | no (public) | Numeric App id (JWT `iss`) | App-JWT signer |
| `POCKETHANDS_GITHUB_APP_PRIVATE_KEY` | **YES** | The App's PEM private key (multi-line) | mint installation token |
| `POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET` | **YES** | App webhook secret (from §1.2) | inbound HMAC verify |
| `OPENHANDS_JWT_SECRET` | **YES** (already set) | Signs the install `state` cookie | install-url / setup |

- The slug alone enables the **install URL**; without app id + private key the
  routes that mint tokens (list repos / clone) return `503`.
- The webhook secret is **global to the App**, so the inbound GitHub signature is
  verified FIRST, before any field of the body is trusted (PRD §3.3 step 1).
- `OPENHANDS_JWT_SECRET` is reused from the existing GitLab-OAuth/state-cookie
  machinery — **no new secret is introduced** for the install→setup binding.

Example (host env / compose / k8s secret — adapt to your deployment):

```bash
export POCKETHANDS_GITHUB_APP_SLUG="gocode-deploy"
export POCKETHANDS_GITHUB_APP_ID="123456"
export POCKETHANDS_GITHUB_APP_PRIVATE_KEY="$(cat /run/secrets/gocode_github_app.pem)"
export POCKETHANDS_GITHUB_APP_WEBHOOK_SECRET="$(cat /run/secrets/gocode_gh_webhook_secret)"
# OPENHANDS_JWT_SECRET is already set for the existing auth flows.
```

---

## 4. GitLab OAuth + project hooks (one-time, human)

GitLab auto-deploy reuses GoCode's **existing GitLab OAuth** (the app already
authenticates GitLab users). On connect, the server creates a **per-project push
webhook** via the GitLab API carrying a per-connection `X-Gitlab-Token` secret
(generated server-side, stored **hashed only**). No new GitLab App is required if
OAuth login already works — but the OAuth app's scope must allow creating project
hooks.

1. **GitLab → Preferences → Applications** (or a group/instance application):
   ensure the GoCode OAuth application has the **`api`** scope (needed to
   `POST /projects/:id/hooks`). `read_user`/`read_api` alone is insufficient.
2. These OAuth env vars are **already required for GitLab login** and are reused
   here (no new ones):

   | Env var | Secret? | What it is |
   |---|---|---|
   | `GITLAB_OAUTH_CLIENT_ID` | no (public) | OAuth application id |
   | `GITLAB_OAUTH_CLIENT_SECRET` | **YES** | OAuth application secret |
   | `GITLAB_OAUTH_REDIRECT_URI` | no | Full URL to the link/callback route |

3. **`OPENHANDS_PUBLIC_BASE_URL`** must be set to the server's public origin
   (e.g. `https://oh.jeltechsolutions.com`). The GitLab `/connect` route builds
   the hook URL as `<OPENHANDS_PUBLIC_BASE_URL>/api/v1/web/git-hook/gitlab`; if it
   is unset, `/connect` returns `503 public_origin_unconfigured`. (This is the
   SAME variable the GitLab OAuth login flow already uses.)
4. **(Optional)** `POCKETHANDS_GITLAB_API_BASE` — defaults to
   `https://gitlab.com/api/v4`. Set it only for a self-managed GitLab instance.

No webhook secret is configured by the operator for GitLab: each connection mints
its own `X-Gitlab-Token` server-side and stores only its hash. Disconnecting a
GitLab connection deletes the remote project hook (so no further deploys fire) and
drops the record.

---

## 5. Persistence (host bind-mounts — do NOT lose these)

Connection + installation records persist on the host filesystem (per-user
namespaced, mirroring `web_registry.py`). Ensure these paths are on a **persistent,
bind-mounted volume** so connections survive image rebuilds:

| Env var | Default path | Holds |
|---|---|---|
| `POCKETHANDS_GIT_CONNECTION_ROOT` | `/.openhands/git-connections` | `GitConnection` records (GitHub + GitLab) — incl. hashed per-connection secrets |
| `POCKETHANDS_GITHUB_INSTALLATION_ROOT` | `/.openhands/github-installations` | installation→user bindings |

These live alongside the existing `/.openhands/...` web-site registry, so if the
web-deploy site data is already persisted, point these at the same volume.

---

## 6. Optional tuning knobs (sane defaults; rarely changed)

| Env var | Default | Meaning |
|---|---|---|
| `POCKETHANDS_GIT_HOOK_IDEMPOTENCY_MAX` | `2048` | Max remembered delivery ids (replay protection) |
| `POCKETHANDS_GIT_HOOK_IDEMPOTENCY_TTL` | `3600` | Seconds a delivery id is deduped |
| `POCKETHANDS_WEB_MAX_BUILDS` | `2` | Max concurrent deploys (push-spam guard, PRD §5.6) |

Concurrency cap + coalesce-to-latest (T-G7) reuse the manual-deploy build limits —
nothing extra to configure for auto-deploy.

---

## 7. Post-setup verification checklist

After secrets are set and the server image is deployed (runbook §2.5 — overlay →
image rebuild → live verify):

- [ ] `curl -X POST .../api/v1/web/git-hook/github` returns a handler 4xx/503 (NOT 404).
- [ ] App "Auto-deploy on push…" → GitHub shows the install URL and opens the App
      install page; GitLab shows the connect flow (no `503`).
- [ ] GitHub: install the App on a test repo → App → Advanced → Recent Deliveries
      shows **2xx**.
- [ ] GitLab: connect a test project → the project's **Settings → Webhooks** lists
      a hook pointing at `…/api/v1/web/git-hook/gitlab`.
- [ ] Full live proof of push→auto-deploy is **T-G11** (separate task) — this doc
      only stands the infrastructure up.

---

## 8. Secret hygiene (recap — guardrail rule 6 / AGENTS.md rule 2)

- The GitHub App **private key** and **webhook secret**, and the GitLab **OAuth
  client secret**, are host secrets — env / secret-store only, **never in git**.
- Per-connection GitLab tokens are generated server-side and stored **hashed**;
  they are never returned to other users and never logged.
- App IDs, the App slug, and the GitLab client id are **not secret** and are
  recorded in this doc on purpose (PRD §7.4).
- Rotating any secret needs no restart — every helper reads `os.getenv(...)` per
  request.

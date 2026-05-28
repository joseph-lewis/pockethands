# PocketHands GitLab OAuth — Deployment Runbook

> **Audience:** Joseph (you), running through this once after Ralph's
> `.pockethands-patches/v0/openhands/server/auth/` overlay lands on `main`.
> **Goal:** From a freshly-rebuilt OpenHands image with the GitLab OAuth
> overlay applied → tap **Settings → Linked Providers → Link GitLab** in
> the Flutter app, complete the in-app OAuth dance, and see a private
> gitlab.com repo in the "+ New conversation" picker badged `gitlab`.
> **Time:** ~10 minutes once the overlay is committed; the GitLab
> application registration is the slowest step (and is already done as of
> 2026-05-25 — see §0.1 of `.ralph/prd.md`).
> **Sources of truth:** PRD `.ralph/prd.md` §1.2 (API contract) + §2.2
> (link-flow state machine) + §2.5 (env vars) + master runbook
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
> (rebuild flow) + operator notes
> `.pockethands-patches/v0/openhands/server/auth/README.md` §B.

---

## TL;DR

1. Register a GitLab application at
   <https://gitlab.com/-/user_settings/applications> with redirect URI
   `https://oh.jeltechsolutions.com/auth/gitlab/link/callback` and scopes
   `read_user read_api read_repository write_repository`. **Already done
   2026-05-25** — credentials live in `~/.config/openhandapp/gitlab_oauth.env`
   on the Mac.
2. `scp` (or recreate) `gitlab_oauth.env` onto WSL at
   `/home/claude/.openhands/gitlab_oauth.env` (`chmod 600`). Already
   loaded by the systemd drop-in
   `/etc/systemd/system/openhands-app.service.d/gitlab-oauth.conf`.
3. Run the rebuild flow per
   `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
   (apply overlay → `docker build` → bump systemd image tag → restart).
4. From the Flutter app: **Settings → Linked Providers → Link GitLab**.
   Complete the OAuth dance. Confirm the GitLab username appears in the
   list.
5. Tap **+ New conversation** → confirm the chip row shows
   `[All] [GitHub] [GitLab]` → tap `[GitLab]` → confirm a private
   gitlab.com repo appears with the `gitlab` badge.

If env vars are missing or malformed, the server boots cleanly and the
link endpoints return **503 `gitlab_oauth_not_configured`** (PRD §1.5).
The Flutter screen surfaces this as "GitLab linking is not enabled on
this server." — sign-in and existing GitHub flows are unaffected.

---

## Prerequisites

- The Ralph branch carrying the GitLab-OAuth overlay (currently
  `ralph/20260525-185826`, or whatever lands on `main`) is merged. All
  T-GL-S\* / T-GL-F\* / T-GL-D\* boxes in `.ralph/tracker.md` are checked.
- You can `ssh` into the Windows host and drop into WSL as `claude`
  using the cheat sheet in `AGENTS.md` ("Server connection cheat sheet").
- The Flutter client is signed in via GitHub OAuth and has a valid JWT
  in secure storage (a GitLab link cannot be initiated without an
  existing GitHub-minted JWT — GitLab is an *attached* identity, not a
  primary login; PRD §1.1).
- `OPENHANDS_JWT_SECRET` is already set on WSL (the GitHub OAuth flow
  has been running on it since 2026-05-19). The GitLab state-cookie
  signer (`state_cookie.py`, T-GL-S4) reuses this exact secret — no new
  secret is introduced.

---

## Step 1 — Register the GitLab application (3 min, already done 2026-05-25)

> **You can skip this section if `~/.config/openhandapp/gitlab_oauth.env`
> already exists on the Mac.** It does, as of 2026-05-25 (PRD §0.1).
> Re-run only if the secret leaked, the application was revoked, or you
> are bootstrapping a new environment.

In a browser, signed in to the GitLab account that owns the PocketHands
deployment:

1. Open <https://gitlab.com/-/user_settings/applications>.
2. **Add new application** with:
   - **Name:** `PocketHands`
   - **Redirect URI:** `https://oh.jeltechsolutions.com/auth/gitlab/link/callback`
     — must match `GITLAB_OAUTH_REDIRECT_URI` byte-for-byte (a trailing
     slash mismatch produces `invalid_redirect_uri` at callback time).
   - **Confidential:** **yes** (server is the OAuth client; the secret
     never leaves WSL).
   - **Scopes:** `read_user read_api read_repository write_repository`.
     No `api` (full-write) — the upstream agent doesn't need to delete
     projects (PRD §2.2).
3. **Save**. GitLab returns an **Application ID** (non-sensitive — it's
   effectively public, it goes into the OAuth `client_id` URL parameter)
   and an **Application secret** (sensitive — treat like a database
   password).
4. Copy both into a fresh env file on the Mac:

   ```bash
   # On the Mac, AS your user:
   umask 077
   cat > ~/.config/openhandapp/gitlab_oauth.env <<'EOF'
   GITLAB_OAUTH_CLIENT_ID=<paste-application-id>
   GITLAB_OAUTH_CLIENT_SECRET=<paste-application-secret>
   GITLAB_OAUTH_REDIRECT_URI=https://oh.jeltechsolutions.com/auth/gitlab/link/callback
   EOF
   chmod 600 ~/.config/openhandapp/gitlab_oauth.env
   ```

   `POCKETHANDS_GITLAB_BASE_URL` defaults to `https://gitlab.com` and is
   intentionally omitted — self-hosted GitLab is explicitly out of scope
   for v1 (PRD §0). Add the var only when v2 enables it.

The env file is **never** committed (the file lives under `~/.config/`,
not under any git repo). The Mac copy is the source of truth — it can
be re-pushed to WSL if the WSL box is rebuilt from scratch.

---

## Step 2 — Copy the env file onto WSL (2 min, already done 2026-05-25)

> Skip if the WSL drop-in is already in place — verify with
> `ssh claude@oh.jeltechsolutions.com 'ls -la /home/claude/.openhands/gitlab_oauth.env /etc/systemd/system/openhands-app.service.d/gitlab-oauth.conf'`.
> Both should exist (`-rw------- claude claude` on the env file).

From the Mac:

```bash
scp ~/.config/openhandapp/gitlab_oauth.env \
    claude@oh.jeltechsolutions.com:/home/claude/.openhands/gitlab_oauth.env
ssh claude@oh.jeltechsolutions.com \
    'chmod 600 /home/claude/.openhands/gitlab_oauth.env && \
     ls -la /home/claude/.openhands/gitlab_oauth.env'
```

Expected `ls`: `-rw------- 1 claude claude … gitlab_oauth.env`.

Then drop the systemd unit's `EnvironmentFile` directive in
(requires `sudo` on WSL, one-time):

```bash
ssh claude@oh.jeltechsolutions.com
sudo install -d -m 755 /etc/systemd/system/openhands-app.service.d
sudo tee /etc/systemd/system/openhands-app.service.d/gitlab-oauth.conf >/dev/null <<'EOF'
[Service]
EnvironmentFile=/home/claude/.openhands/gitlab_oauth.env
EOF
sudo systemctl daemon-reload
```

After `daemon-reload`, the next `systemctl --user restart openhands-app`
(which the rebuild flow does anyway) picks up the three env vars. To
confirm the file is wired correctly without restarting yet:

```bash
systemctl --user show openhands-app -p EnvironmentFiles
# Expect a line containing /home/claude/.openhands/gitlab_oauth.env
```

If the systemd unit is the user-mode unit (under
`~/.config/systemd/user/openhands-app.service`) rather than the
system-mode unit, swap the drop-in path to
`~/.config/systemd/user/openhands-app.service.d/gitlab-oauth.conf`
(no `sudo`, no `daemon-reload --system`; use
`systemctl --user daemon-reload` instead). The FCM runbook keys off the
same user-mode unit — match that style for consistency.

---

## Step 3 — Rebuild the OpenHands image with the overlay (5 min)

Follow `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`
§2.5 verbatim — that's the canonical rebuild flow. The short version,
adapted for the GitLab-OAuth overlay:

```bash
# On WSL as claude:
cd /home/claude/openhands-build/current/openhands-upstream

# Apply the GitLab OAuth app.py overlay (T-GL-S22, idempotent — safe to rerun).
# The applier greps for `POCKETHANDS_GITLAB_OAUTH_PATCH_V1` and short-circuits
# when the marker is already present, so a stacked overlay (FCM + GitLab OAuth)
# applies cleanly even if you re-run after a partial build.
python3 .pockethands-patches/v0/tool/apply_gitlab_oauth_overlay.py \
    --target openhands/server/app.py \
    --patch .pockethands-patches/v0/openhands/server/app.py.patch

# (Optional) re-apply the FCM overlay too if you're starting from a fresh
# upstream checkout — both overlays are additive and order-independent.
# python3 .pockethands-patches/v0/tool/apply_push_overlay.py \
#     --target openhands/server/app.py \
#     --patch .pockethands-patches/v0/openhands/server/app.py.patch

# Rebuild — bump the image tag so systemd picks up the new layer.
# Pick a tag that names BOTH overlays present in the image; the FCM tag
# above is included only as a reference for diffing.
docker build \
    -f Dockerfile.pockethands \
    --build-arg UPSTREAM_IMAGE=upstream-openhands:e3d9abf \
    --build-arg OPENHANDS_BUILD_VERSION=e3d9abf-patches-gloauth-v1 \
    -t pockethands-openhands:e3d9abf-patches-gloauth-v1 \
    .

# Point the systemd unit at the new tag.
sed -i 's|pockethands-openhands:[a-z0-9-]*|pockethands-openhands:e3d9abf-patches-gloauth-v1|' \
    ~/.config/systemd/user/openhands-app.service
systemctl --user daemon-reload
systemctl --user restart openhands-app
sleep 15
systemctl --user is-active openhands-app      # expect: active
journalctl --user -u openhands-app -n 80 --no-pager | \
    grep -iE 'gitlab|oauth|linked.providers|error'
```

What you're looking for in the journal:

- No stack traces around the `openhands.server.auth.gitlab_oauth` or
  `openhands.server.auth.linked_providers` imports.
- The two routers registered (the patch calls
  `app.include_router(gitlab_oauth_router)` +
  `app.include_router(linked_providers_router)`; presence is silent on
  success — startup quiet = healthy).
- If `gitlab_oauth_not_configured` appears in the log it means the
  env vars aren't reaching the process: `systemctl --user show
  openhands-app -p Environment` should list `GITLAB_OAUTH_CLIENT_ID=` —
  if it doesn't, re-check the drop-in path (Step 2) and rerun
  `daemon-reload + restart`.

If the build fails, **leave the systemd unit pointing at the previous
working tag** — the GitLab OAuth overlay is additive, the rest of the
server runs fine without it. Capture the failing `docker build` output
for debugging; do not flip back-and-forth between tags while
investigating.

---

## Step 4 — Verify with the Flutter app (3 min)

The fastest end-to-end check uses the app you actually ship:

1. Open PocketHands on the phone (or run `flutter run -d <device>` from
   `pockethands/` if you're testing a local build).
2. Confirm you're signed in via GitHub. If not, sign in (Settings →
   account, or the first-run flow).
3. Tap **Settings → Linked Providers**. You should see:
   - **GitHub** row — your username, subtitle "Primary account", no
     action button (cannot unlink — it's the login).
   - **GitLab** row — "Not linked", trailing button **"Link GitLab"**.
   - If you instead see the banner **"GitLab linking is not enabled on
     this server."**, the server returned 503 — the env vars aren't
     loaded. Go back to Step 2 and re-verify
     `systemctl --user show openhands-app -p Environment`.
4. Tap **Link GitLab**. An in-app browser opens to
   `https://gitlab.com/oauth/authorize?...` — sign in (or confirm if
   already signed in) and tap **Authorize**.
5. GitLab redirects back through
   `https://oh.jeltechsolutions.com/auth/gitlab/link/callback?...`,
   which 302s to `oh://auth/linked?provider=gitlab&link=ok&username=<u>`.
   The in-app browser closes; you should see a success toast and the
   Linked Providers screen now shows a GitLab row with your username +
   "Linked just now".
6. Tap **+ New conversation**. The chip row above the search field
   shows `[All] [GitHub] [GitLab]`. Tap **[GitLab]** → confirm a private
   gitlab.com repo of yours appears in the list with a `gitlab` badge
   trailing.
7. Tap the gitlab repo → **Start**. Watch the agent's first turn — ask
   it `git remote -v`. The remote should be the gitlab.com URL, and
   `git status` should succeed (the agent received the OAuth token via
   `~/.openhands/users/<your-user-id>/provider_tokens.json`).

If the link succeeds but the conversation fails to clone (`git clone`
returns 401), the issue is the token shape rather than the link surface:
the upstream `GitLabService` is reading
`provider_tokens.json[gitlab].token` and getting `null` or a malformed
value. Re-verify by running T-GL-S12 (the acceptance gate test) against
the actual file:

```bash
ssh claude@oh.jeltechsolutions.com
cd /home/claude/openhands-build/current/openhands-upstream
python3 -m pytest \
    .pockethands-patches/v0/tests/gitlab_oauth/test_upstream_gitlab_service_reads_token.py \
    -v
# All cases should pass. If they don't, the README §A.4 schema is wrong
# and the link surface is writing the wrong shape — re-do T-GL-S1.
```

---

## Step 5 — Unlink a user's GitLab account (1 min)

There are two paths. **Always try curl first**; manual edits are the
break-glass only.

### Path A — curl with the user's JWT (preferred)

Replace `<SERVER>` with `https://oh.jeltechsolutions.com` and `<JWT>`
with a valid GitHub-minted Bearer JWT for the target user. The simplest
JWT source is the Flutter app's secure storage (use
`flutter secure_storage` inspector); alternately mint one on WSL via
`/auth/github/login` against the OAuth callback (same pattern as the
smoke tests in master runbook §3).

```bash
curl -i -X DELETE -H "Authorization: Bearer <JWT>" \
     "<SERVER>/api/v1/auth/linked-providers/gitlab"
# Expect: HTTP/1.1 204. Re-running the call also returns 204 (idempotent,
# T-GL-S19). The `github` key in provider_tokens.json is untouched
# (T-GL-S11, T-GL-S20 — isolation invariant).
```

To verify:

```bash
curl -s -H "Authorization: Bearer <JWT>" \
     "<SERVER>/api/v1/auth/linked-providers" | jq .
# Expect: {"providers":[{"kind":"github",...}]}  — GitLab row gone.
```

### Path B — manual edit (only if curl is unavailable)

This is the break-glass path. Use only if the user's JWT is
unobtainable AND the server is unreachable via HTTPS. Acquire `ssh`
into WSL and edit the file under a file-lock so the in-flight link
flow doesn't clobber you:

```bash
ssh claude@oh.jeltechsolutions.com
USER_ID="github:42229769"   # ← replace with the target user's sub
FILE="/home/claude/.openhands/users/${USER_ID}/provider_tokens.json"

# 1. Inspect — confirm the file exists and what keys are present.
ls -la "${FILE}"
jq 'keys' "${FILE}"     # Expect: ["github","gitlab"] (or ["github"] if not linked)

# 2. Atomic delete under flock.
python3 - <<PY
import fcntl, json, os, tempfile
path = os.environ.get("FILE") or "${FILE}"
with open(path, "r+") as fh:
    fcntl.flock(fh, fcntl.LOCK_EX)
    data = json.load(fh)
    data.pop("gitlab", None)
    fh.seek(0)
    fh.truncate()
    json.dump(data, fh, indent=2)
PY

# 3. Verify the github key survived.
jq 'keys' "${FILE}"     # Expect: ["github"]
```

The Path B recipe matches what `provider_token_store.delete_provider_token`
does internally (PRD §2.3) — same lock, same key-by-key delete, same
preservation of the `github` key. **Do NOT** `rm` or replace the whole
file: that would also remove the GitHub token and force the user to
re-sign-in.

---

## Disable / rollback

Disabling GitLab linking at the server is one line + a restart:

```bash
ssh claude@oh.jeltechsolutions.com
sudo rm /etc/systemd/system/openhands-app.service.d/gitlab-oauth.conf
sudo systemctl daemon-reload
systemctl --user restart openhands-app
```

After the restart `is_configured()` returns `False`, the two link
endpoints serve 503, and the Flutter screen surfaces the
"GitLab linking is not enabled on this server." banner. Existing GitLab
tokens **remain on disk** under each user's
`provider_tokens.json[gitlab]` — upstream `GitLabService` will still
read them. To also revoke existing tokens, sweep them with the Path B
edit above for each user, then restart.

To fully strip the overlay (image-level), redeploy the previous
overlay-free image tag. The patch is additive — no schema migration,
no DB writes outside the `~/.openhands/users/<id>/provider_tokens.json`
files that are already managed by the GitHub flow. Chat is unaffected.

To rotate the GitLab application secret:

1. GitLab UI: <https://gitlab.com/-/user_settings/applications> → the
   PocketHands app → **Renew secret**.
2. Edit `~/.config/openhandapp/gitlab_oauth.env` on the Mac with the
   new value.
3. Re-`scp` to WSL (Step 2).
4. `systemctl --user restart openhands-app`. No image rebuild needed —
   the env vars are read at request time, not bake time. Existing
   linked tokens stay valid (they're access tokens, not application
   secrets).

---

## Troubleshooting cheat sheet

| Symptom | Most likely cause | Where to look |
|---|---|---|
| "GitLab linking is not enabled on this server." banner in Flutter | env vars not reaching the process | `systemctl --user show openhands-app -p Environment \| tr ' ' '\n' \| grep GITLAB_OAUTH` |
| OAuth callback lands on `?provider=gitlab&link=failed&reason=token_exchange` | `GITLAB_OAUTH_CLIENT_SECRET` mismatch or wrong `GITLAB_OAUTH_REDIRECT_URI` | GitLab application page → **Edit** → confirm redirect URI matches byte-for-byte (no trailing slash); secret matches the env file |
| OAuth callback lands on `?provider=gitlab&link=failed&reason=userinfo` | scope `read_user` not granted on the app | GitLab application page → confirm scopes include `read_user read_api read_repository write_repository` |
| OAuth callback lands on `?provider=gitlab&link=failed&reason=network` | upstream gitlab.com unreachable from WSL | `ssh claude@oh.jeltechsolutions.com 'curl -I https://gitlab.com/'` — should be 200/301 |
| `invalid_redirect_uri` shown by GitLab during authorize step | `GITLAB_OAUTH_REDIRECT_URI` env value differs from what's registered in the GitLab application (trailing slash, http vs https, host) | match them exactly — re-edit on either side |
| 401 when listing `/api/v1/auth/linked-providers` | JWT missing or expired | sign back in on the phone, or re-mint with the master-runbook §3 OAuth flow |
| Linked Providers screen says "GitLab — Linked", but conversation start clones empty / 401 | token shape mismatch — upstream `GitLabService` got `null` for `token` | run T-GL-S12 against the live file: `pytest .pockethands-patches/v0/tests/gitlab_oauth/test_upstream_gitlab_service_reads_token.py -v`. If it fails, re-do T-GL-S1 against the running container, update README §A.4, and re-write `provider_token_store.set_provider_token` to match |
| Re-running the overlay applier errors instead of short-circuiting | the marker `POCKETHANDS_GITLAB_OAUTH_PATCH_V1` was hand-edited out | restore the fences in `openhands/server/app.py.patch`, then rerun the applier |

Container logs: `journalctl --user -u openhands-app -f` (follow).
Per-user state inspect:
`jq . /home/claude/.openhands/users/<github:id>/provider_tokens.json`.

### Known limitations (v1)

1. **No refresh-token dance.** The OAuth response's `refresh_token` is
   stored alongside the access token (`provider_tokens.json[gitlab].refresh_token`,
   README §A.4) but is **never used** in v1. GitLab.com access tokens
   default to a 2-hour TTL — when the upstream `GitLabService` next
   returns 401, the Flutter app surfaces "GitLab link expired — tap to
   re-link" and the user re-runs Step 4. A future PRD introduces the
   proactive refresh dance (PRD §1.5).
2. **gitlab.com only.** Self-hosted GitLab is explicitly out of scope
   (PRD §0); `POCKETHANDS_GITLAB_BASE_URL` is plumbed through the URL
   helpers but not exercised in v1. Leave it unset.
3. **No GitLab-as-primary login.** GitLab is an *attachment* on the
   existing `github:<id>` primary identity; there is no `gitlab:<id>`
   user namespace (PRD §5 rule 3). A user must first sign in via GitHub
   OAuth before they can link GitLab.
4. **Tokens are server-side only.** The link surface never returns the
   access or refresh tokens to clients — `GET /api/v1/auth/linked-providers`
   returns metadata only (`kind / username / linked_at`, PRD §1.2).

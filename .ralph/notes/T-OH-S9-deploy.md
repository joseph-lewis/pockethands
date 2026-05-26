# T-OH-S9 — Deploy v19 (OAuth hardening) + WSL smoke

> Iter-013, 2026-05-27. PRD: POCKETHANDS_OAUTH_HARDENING §3/§5/§6.
> Shipped Fixes A/B/C/D to the live WSL OpenHands server. No application
> code was written this iter (S1–F3 already landed the code); this is the
> deploy + smoke task.

## Image

- Built `pockethands-openhands:e3d9abf-patches-v19-oauth-hardening` on WSL
  (`/home/claude/openhands-build/current`), `Dockerfile.v19`: thin overlay
  `FROM …-v18-oauth-fix` that COPYs the full
  `patches/v0/openhands/server/auth/` overlay (the new hardening modules +
  patched `github_oauth_user_auth.py` + `templates/oauth_error.html`) into
  `/app/openhands/server/auth/`, mirrors it into the in-image
  `/.pockethands-patches` snapshot, and COPYs the
  `tests/oauth_hardening/` suite. (2.14 GB.)
- The Mac overlay was synced WSL-ward via tarball over scp →
  `C:\Users\Administrator\oh-iter13.tgz` → extracted in `patches/v0/`.
  (WSL `patches/v0/.../auth/` had held the pre-hardening May-19 module.)

## Why v19's blast radius is bounded

v18's `app.py` (unchanged in v19) imports **only**
`github_oauth_user_auth.auth_router`. That module transitively imports
`oauth_config`, `oauth_state_store`, `refresh_tokens` (all shipped) — the
GitLab overlays (`gitlab_oauth.py`, `linked_providers.py`,
`gitlab_refresher.py`, …) are shipped but **inert** (nothing imports them
at runtime), so they can't affect startup.

## Pre-deploy verification (throwaway containers — prod untouched)

- Import-check: `from …github_oauth_user_auth import auth_router` → OK;
  `oauth_config.state_ttl_seconds()` → 1800; 5 routes registered
  (`/auth/github/login` GET, `/auth/github/callback` GET,
  `/auth/github/restart` POST, `/auth/github/refresh` POST,
  `/api/v1/auth/logout` POST). Confirms Jinja2 present (module-level
  `Jinja2Templates(directory=…)` loaded).
- Render-check: `_render_oauth_error(...)` → 200, len 2110, "Try again"
  present, **0 `<script>`, 0 `onclick`, 0 external http(s)** → satisfies
  PRD §1.2/§2.6 and the S5 `test_no_javascript`/`test_no_external_requests`
  invariants.

## Deploy config (env + systemd unit)

`~/openhands-app.env` (backed up to `…bak-pre-v19-<ts>`):
- `POCKETHANDS_IMAGE=…-v19-oauth-hardening`
- `OPENHANDS_OAUTH_STATE_DIR=/.openhands/oauth_state` ← **required** so Fix D
  persists. Container `HOME=/root`; the default `~/.openhands/oauth_state`
  is on the ephemeral container layer, but `/.openhands` is the persisted
  bind mount (host `/home/claude/.openhands`).
- `OPENHANDS_OAUTH_STATE_TTL_SECONDS=1800` (matches Fix A default; explicit
  per PRD §3 for a self-documenting runbook).

`~/.config/systemd/user/openhands-app.service` (backed up to
`…bak-pre-v19-<ts>`): the unit passes env via explicit `-e VAR=${VAR}`
lines (NOT `--env-file`), so two pass-through lines were added:
`-e OPENHANDS_OAUTH_STATE_DIR=${OPENHANDS_OAUTH_STATE_DIR}` and
`-e OPENHANDS_OAUTH_STATE_TTL_SECONDS=${OPENHANDS_OAUTH_STATE_TTL_SECONDS}`.
Then `systemctl --user daemon-reload && … restart openhands-app`.
Container came up healthy (~30 s to first 302); PID 1 env confirms both
new vars.

## Smoke results (live server)

1. **login 302s** — `GET https://oh.jeltechsolutions.com/auth/github/login?redirect=oh://auth/callback`
   → 302 → `github.com/login/oauth/authorize?...&state=…`. ✅ (public URL)
2. **friendly retry page (Fix B)** —
   - bogus state: `GET …/callback?code=fake&state=bogus` → **200 `text/html`**,
     branded PocketHands page, **zero** raw-JSON `"detail"` (the §0.1
     dead-end is gone). ✅ (public URL)
   - recoverable error: valid minted state + fake code → 200 html **with the
     "Try again" button**, `action="/auth/github/restart"`, original
     `redirect` preserved in the hidden field, 0 scripts. ✅
3. **state survives restart (Fix D)** — minted a state → `/.openhands/oauth_state/<S>.json`
   (mode 0600) present → `systemctl restart` (`--rm` recreate, ephemeral
   `/root` wiped) → file **SURVIVED** → callback with the surviving state
   rendered `can_retry=True` (recovered the stored redirect from the file).
   ✅
4. **refresh in callback redirect (Fix C)** — deployed module has
   `refresh_tokens.mint(...)` + `&refresh=<rt>` append on the happy path
   (L374–384); `POST /auth/github/refresh` (anonymous, empty body) →
   `401 {"error":"invalid_refresh_token"}` (exact contract);
   `POST /api/v1/auth/logout` (no Bearer) → 401. Routes live + correct.
   The **live redirect carrying `&refresh=`** needs a real GitHub login
   (real `code`+user) → that's the manual emulator step (PRD §5 #4),
   deferred to the E2E PRD that auto-resumes after this one.

## Follow-ups (logged on the tracker)

- In-container pytest CI for the 49 server tests (prod image has no
  `pytest`; iter-013 verified via import/route/render + live smoke).
- `refresh_tokens.py`/`provider_token_store.py` use `Path.home()`=`/root`
  → per-user files land in ephemeral `/root/.openhands/users`, lost on
  restart. Needs a users-dir env override (or `/root/.openhands`→
  `/.openhands` symlink) so refresh tokens persist. (State store already
  fixed via `OPENHANDS_OAUTH_STATE_DIR`.)

## Rollback

`sed -i 's/v19-oauth-hardening/v18-oauth-fix/' ~/openhands-app.env`,
restore the unit from `…bak-pre-v19-<ts>` (drops the 2 `-e` lines),
`systemctl --user daemon-reload && … restart openhands-app`. v18 is the
last known-good image.

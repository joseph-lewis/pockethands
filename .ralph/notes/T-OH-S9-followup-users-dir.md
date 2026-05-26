# FOLLOW-UP (T-OH-S9) — persist per-user tokens via `OPENHANDS_USERS_DIR`

> Iter-015, 2026-05-27. PRD: POCKETHANDS_OAUTH_HARDENING §1.3 / §2.1 (Fix C).
> Closes the iter-013 follow-up: per-user refresh/provider token files were
> landing in the container's **ephemeral** `/root/.openhands/users` (because
> both stores resolved the tree via `Path.home()` = `/root`), so a real
> login's refresh token was LOST on every `--rm` restart — defeating Fix C's
> 90-day sliding window (degraded to 30-day re-login).

## Code change (the durable, in-repo deliverable)

Added an `OPENHANDS_USERS_DIR` env override to BOTH per-user stores, mirroring
the already-shipped `oauth_state_store.py` pattern (`ENV_STATE_DIR` /
`OPENHANDS_OAUTH_STATE_DIR`):

- `refresh_tokens.py` — new `_users_root()`; `_user_dir()` = `_users_root() / user_id`.
- `provider_token_store.py` — same `_users_root()` (shared env var so both
  stores resolve the SAME `<user_id>/` dir).

`_users_root()`: `Path(os.environ['OPENHANDS_USERS_DIR']).expanduser()` if set,
else `Path.home().joinpath('.openhands', 'users')`. Read **fresh per call** (no
import-time caching → a deploy can relocate it without a code rebuild). The env
var is left UNSET by the `$HOME`-monkeypatching test fixtures, so they keep
hitting the `Path.home()` default unchanged (backwards-compatible). Path-traversal
safety unchanged: public fns still `_validate_user_id` (regex `\A[a-z]+:[0-9]+\Z`)
before `_user_dir`; the override root is operator-controlled (systemd env), not
client input.

Local stdlib verify (both modules import only stdlib): 13/13 checks — default ==
`~/.openhands/users`, `$HOME` fallback honored, override wins + `expanduser`,
full `mint()`/`verify()` + `set_provider_token()` roundtrip lands files under
the override dir. Sentinel (thorough): **pass, 0 findings**.

## Deploy (v20, live WSL)

Thin overlay `Dockerfile.v20` `FROM …-v19-oauth-hardening` re-COPYing the auth
overlay (carrying the override) into `/app/openhands/server/auth/` + the
`/app/.pockethands-patches` snapshot. Built as
`pockethands-openhands:e3d9abf-patches-v20-users-dir` (cached base → seconds).

`~/openhands-app.env` (backed up to `…bak-pre-v20-<ts>`):
- `POCKETHANDS_IMAGE=…-v20-users-dir`
- `OPENHANDS_USERS_DIR=/.openhands/users` ← **the fix.** `/.openhands` is the
  persisted bind mount (host `/home/claude/.openhands`); `/root/.openhands` is
  ephemeral on `--rm`.

`~/.config/systemd/user/openhands-app.service` (backed up to `…bak-pre-v20-<ts>`):
added one `-e OPENHANDS_USERS_DIR=${OPENHANDS_USERS_DIR} \` pass-through after
the `OPENHANDS_OAUTH_STATE_TTL_SECONDS` line (the unit passes env via explicit
`-e VAR=${VAR}` lines, not `--env-file`). `daemon-reload` + `restart`.

## Smoke (live server)

1. **PID1 env** — `docker exec openhands-app printenv OPENHANDS_USERS_DIR` →
   `/.openhands/users`. ✅
2. **Live module resolution** — both `refresh_tokens._user_dir(...)` and
   `provider_token_store._user_dir(...)` → `/.openhands/users/github:42229769`
   (was `/root/.openhands/users/…`). ✅
3. **Persistence gold-standard** — minted a refresh token for a synthetic user,
   `systemctl --user restart openhands-app` (`--rm` recreate wipes `/root`),
   then re-`verify()` the SAME token → **SURVIVED-AND-VALID**. Refresh tokens
   now survive container restart. ✅ (synthetic user cleaned up afterward)
4. **No regression** — `/auth/github/login` 302→github (warmup ~30 s, the first
   probe at t+4 s returned 502 = app not yet listening, recovered to 302); bogus
   `/auth/github/callback` → 200 `text/html` (Fix B friendly page intact). ✅

Note: a host-side `ls` of the minted file returned "permission denied" — benign:
the container writes as `root` with the PRD-mandated `0700` dir / `0600` file, so
the WSL `claude` user can't traverse it. The mint/verify roundtrip (run as root
inside the container) proves the write+read; smoke #3 proves it's on the
persisted volume.

## Rollback

`sed -i 's/v20-users-dir/v19-oauth-hardening/' ~/openhands-app.env`, restore the
unit from `…bak-pre-v20-<ts>` (drops the 1 `-e OPENHANDS_USERS_DIR` line),
`systemctl --user daemon-reload && … restart openhands-app`. v19 is the prior
known-good image (refresh-token persistence regresses to the pre-fix behavior,
which is BC-acceptable per PRD §2.5).

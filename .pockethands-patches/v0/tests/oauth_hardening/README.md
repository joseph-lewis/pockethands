# OAuth-hardening test suite

Unit tests for the four OAuth-hardening fixes (PRD `POCKETHANDS_OAUTH_HARDENING` §3/§4):

| Fix | What | Suite | Task |
|---|---|---|---|
| A | Configurable state TTL (`OPENHANDS_OAUTH_STATE_TTL_SECONDS`, default 1800) | `test_state_ttl.py` | T-OH-S3 |
| D | File-backed state store at `~/.openhands/oauth_state/` | `test_state_store.py` | T-OH-S4 |
| B | Friendly HTML retry page on OAuth error | `test_friendly_retry.py` | T-OH-S5 |
| C | Refresh-token issuance/storage + `/refresh` + `/logout` + GitLab refresher | `test_refresh_tokens.py`, `test_refresh_endpoint.py`, `test_gitlab_refresher.py` | T-OH-S6/S7/S8 |

These files live in the `.pockethands-patches/v0/` overlay next to the code they exercise. The rebuild flow copies the overlay into the OpenHands container, where the suite runs as part of CI.

## Running locally / in the container

From the overlay root (`.pockethands-patches/v0/`):

```bash
pip install -r requirements-dev.txt        # pytest, httpx, PyYAML, ... (one-time)
pytest -xvs tests/oauth_hardening/
```

Inside the running container (per PRD §0 — the authoritative gate):

```bash
docker exec openhands-app pytest -xvs /app-overlay/tests/oauth_hardening/
```

The suite imports the overlay as the `openhands.server.auth.*` namespace; `conftest.py` inserts the v0 root onto `sys.path` and stubs the upstream `openhands.app_server.user_auth.*` symbols when the real upstream tree isn't present (unit runs outside the container). No stubbing happens in-container, where the real modules are importable.

## Shared fixtures (`conftest.py`)

All fixtures are opt-in (none `autouse`), matching the GitLab suite convention. Optional deps (`httpx`, `jwt`) are imported lazily so the conftest collects in a minimal environment.

| Fixture | Purpose |
|---|---|
| `monkeypatch_env` | Returns a callable `monkeypatch_env(**overrides)` that stamps the known-good OAuth env vars (`OPENHANDS_JWT_SECRET`, `GITHUB_OAUTH_CLIENT_ID/_SECRET`, `OPENHANDS_PUBLIC_BASE_URL`, redirect schemes, allow-list). Overrides win and may add new keys (e.g. `OPENHANDS_OAUTH_STATE_TTL_SECONDS=300`); a `None` value *deletes* the var (the "no env var" path). Returns the effective env dict. |
| `state_store_dir` | Creates a tmp dir and sets `OPENHANDS_OAUTH_STATE_DIR` to it (the env var the Fix D store reads). Returns the `Path` for file-mode / on-disk-JSON assertions. |
| `mock_github_token_endpoint` | Shared `MockGitHubHTTP` (an `httpx.MockTransport` wrapper) for GitHub's `/login/oauth/access_token` exchange. Set `token_response_status` / `token_response_body` (str body → non-JSON 502 path) / `simulate_token_timeout` to drive error paths. |
| `mock_github_user_endpoint` | The **same** `MockGitHubHTTP` instance, focused on `GET /user`. Set `user_response_status` / `user_response_body` / `simulate_user_timeout`. Requesting both endpoint fixtures in one test yields one coherent transport. |
| `frozen_time` | Pins `time.time()` to a controllable `FrozenClock` with `.advance(seconds)` and `.set(epoch)`. Drives the Fix A TTL-boundary tests deterministically. |

### Mocking the callback's HTTP calls

`github_callback()` constructs its client inline as `httpx.AsyncClient(timeout=10)`. The mock provides a one-liner to intercept it without refactoring the route:

```python
def test_callback_happy(monkeypatch, mock_github_token_endpoint):
    mock_github_token_endpoint.install_into_httpx(monkeypatch)  # binds transport
    # ... drive the callback; inspect mock_github_token_endpoint.requests
```

If a later task makes the callback's client injectable, tests can use `MockGitHubHTTP.client()` directly instead.

### Import-time env caveat

`github_oauth_user_auth.py` reads `CLIENT_ID`, `JWT_SECRET`, `ALLOWED_LOGINS`, etc. into **module-level constants at import time**. Calling `monkeypatch_env` *after* the module is imported won't change those constants — set the env before first import, `importlib.reload(...)`, or monkeypatch the module attribute directly. Fix A's TTL is read lazily via `oauth_config.state_ttl_seconds()`, so `monkeypatch_env` alone drives the TTL tests.

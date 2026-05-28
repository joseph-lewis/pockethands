# T-OH-S1 — Reconnaissance findings

> Iter-002, 2026-05-26. PRD: POCKETHANDS_OAUTH_HARDENING.
> Purpose: establish the verified base state for Fixes A/B/C/D before any patch lands.

## 1. Live WSL vs Mac overlay: `github_oauth_user_auth.py`

- **WSL live source:** `docker exec openhands-app cat /app/openhands/server/auth/github_oauth_user_auth.py` — **323 lines**. Container image: `pockethands-openhands:e3d9abf-patches-v18-oauth-fix` (matches PRD §6's "last touched by hot-fix on 2026-05-26" / v18).
- **Mac overlay BEFORE this iter:** the file was **MISSING** from `.pockethands-patches/v0/openhands/server/auth/`. The dir had only `gitlab_oauth.py`, `gitlab_oauth_config.py`, `linked_providers.py`, `permissions.py`, `provider_token_store.py`, `state_cookie.py`, `README.md`, `__init__.py`.
- **Resolution (per task line "if WSL is newer, copy WSL → Mac and commit"):** WSL is the authoritative source and Mac had nothing → copied the live 323-line file verbatim into `.pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py` (byte-identical, transported via `base64` to avoid quoting corruption; `python3 ast.parse` confirms valid syntax). This is an **overlay** file, not a live-Mac edit — consistent with AGENTS.md rule 1 (overlays are the sanctioned exception) and PRD §0 working-dir.

### Authoritative line numbers (use THESE, not the PRD's approximations)

The PRD §3/§6 cite line numbers that are **off by a few lines** vs the actual live file. The verified anchors in the now-committed overlay copy:

| What | PRD says | **Actual (live/overlay) line** | Used by |
|---|---|---|---|
| `STATE_TTL_SECONDS = 10 * 60` constant | "line 82" (§6) | **L79** | Fix A (T-OH-S3) |
| `_state_store: dict[str, tuple[str, float]] = {}` | — | **L85** | Fix D (T-OH-S4) |
| `_gc_states()` def | — | **L88–94** | Fix D (T-OH-S4) |
| `_mint_jwt()` def | — | **L96–109** | Fix C (T-OH-S6) |
| `_validate_redirect()` def | — | **L112–120** | Fix B (T-OH-S5) |
| `github_login()` — sets state w/ `time.time() + STATE_TTL_SECONDS` | "line 142" (§3 T-OH-S3) | **L138–139** (`state = csprng.token_urlsafe(32)` / `_state_store[state] = (redirect, time.time() + STATE_TTL_SECONDS)`) | Fix A (T-OH-S3) |
| `github_callback()` def | "161–166" (§6) | **L155–231** | Fix B (T-OH-S5), Fix C (T-OH-S6) |
| The bug: `pop` → `raise HTTPException(400, "Invalid or expired state")` / `"Expired state"` | "161–166" (§6) | **L158–163** | Fix B/D |
| `auth_router = APIRouter()` | — | **L124** | Fix B/C new routes (T-OH-S5/S7) |

**Action item for downstream tasks:** do NOT trust PRD line numbers; re-grep the symbol in the overlay file. Recon confirms the function bodies match the PRD's described behavior, only the line offsets drift.

### Notable existing behavior (matters for the fixes)

- `github_callback()` currently **raises** `HTTPException` on every error path (invalid/expired state at L159/163, bad token response 502 at L178, OAuth failure 400 at L182, GitHub /user failure 502 at L192/198). Fix B (T-OH-S5) must wrap this whole body in try/except and render HTML instead. **Note:** the not-allow-listed path (L203–214) does NOT raise — it 302-redirects with `?error=not_allowed&login=`. PRD §3 T-OH-S5 wants this rendered in the HTML wrapper too (`test_callback_with_user_not_allowlisted_renders_html`), so that branch needs reworking, not just the raise-paths.
- The happy-path return (L228–231) appends `?token=<jwt>`. Fix C (T-OH-S6) must also append `&refresh=<rt>`.
- `_gc_states()` runs lazily **only in `github_login()`** (L136) — NOT in callback. This is exactly the bug from §0.1 step 10 (callback popped an expired-but-not-GC'd entry). Fix D replaces the dict; the friendly page (Fix B) covers the expired path regardless.
- There is **no GitLab code** in the live container's `/app/openhands/server/auth/` (only `__init__.py`, `__pycache__`, `github_oauth_user_auth.py`). The gitlab overlays on Mac (`gitlab_oauth.py`, `state_cookie.py`, `linked_providers.py`, `provider_token_store.py`) are **NOT yet deployed to the v18 image**. T-OH-S8 (GitLab refresher) wires into `linked_providers.py` — that file exists on Mac overlay but is not in the running container. This does not block S8's *code+tests* (they run against the overlay/test copy), but the T-OH-S9 deploy step will ship gitlab for the first time. Flag for S9.

## 2. `provider_tokens.json` schema — no collision with Fix C's `refresh_tokens.json`

- Mac overlay `provider_token_store.py` owns `provider_tokens.json` at `~/.openhands/users/<user_id>/provider_tokens.json` (`PROVIDER_TOKENS_FILENAME = 'provider_tokens.json'`, L71). It is `fcntl.LOCK_EX`-guarded, validates `user_id` against `^[a-z]+:[0-9]+$`, never-clobber-other-keys invariant (writing `gitlab` preserves `github`).
- Fix C (T-OH-S6) adds **`refresh_tokens.json`** in the **same per-user dir** — a **different filename**. `grep -rn "refresh_tokens" .pockethands-patches/v0/` → **no matches**: no existing references, **no naming collision**. Confirmed safe.
- T-OH-S8's GitLab refresher mutates `provider_tokens.json[user_id].gitlab` — it must reuse `provider_token_store.py`'s locked read/write helpers to honor the never-clobber invariant (do not write the file raw).

## 3. Flutter auth plumbing (for Fix C wiring — T-OH-F1/F2/F3)

**IMPORTANT: PRD path is wrong.** PRD §1.3 / §3 reference `pockethands/lib/features/auth/...` and `deep_link_handler.dart`. Neither exists. The actual Flutter auth code lives at **`pockethands/lib/core/auth/`**:

| File | Role | Relevance |
|---|---|---|
| `pockethands/lib/core/auth/account_store.dart` | `abstract class AccountStore` (L61) + `SecureAccountStore` (L91) backed by `FlutterSecureStorage` (Android `encryptedSharedPreferences: true`). Holds the JWT + logout/clear logic. | **Token storage for T-OH-F1/F2** + logout for T-OH-F3 |
| `pockethands/lib/core/auth/github_oauth_service.dart` | Parses the `oh://auth/callback?token=<jwt>` deep link. `uri.queryParameters['token']` at **L126**, `['error']` L127, `['login']` L128. Doc comment L7 documents the callback contract. | **T-OH-F1 patches HERE** (add `?refresh=` parse), NOT a `deep_link_handler.dart` |
| `pockethands/lib/core/auth/auth_controller.dart` | Auth state controller. | Likely the "auth-state listener" T-OH-F2 emits the auth-expired event into |
| `pockethands/lib/core/auth/account.dart` | Account model. | — |
| `pockethands/lib/features/onboarding/steps/github_signin_step.dart` | Onboarding entry that kicks off the OAuth flow. | Context only |

- Deep-link receiver wiring is in `pockethands/lib/app.dart` (matches `oh://auth` / `auth/callback` grep).
- **Test dir for Flutter:** PRD says `pockethands/test/features/auth/` — that dir's existence not yet confirmed; F1/F2/F3 should create it (or place tests next to where the code actually lives, `test/core/auth/`). Decide at task time; prefer matching the source layout (`test/core/auth/`) but the PRD explicitly names `test/features/auth/` — a minor ambiguity, defer to whichever the tracker line states verbatim per task.

## 4. Environment / access confirmed working

- WSL reachable: `sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "..."'`. Avoid triple-nested quoting (inner `sh -c \"...\"` fails with a Windows "cannot find path" error) — run `docker exec openhands-app <cmd>` directly, and `base64`-encode file payloads in transit.
- `docker exec openhands-app` works; container name is `openhands-app`.
- `commands.test` / `commands.lint` in `.ralph/config.json` are no-op stubs (`echo ... && true`) — the real test gate is pytest **inside the container** (per PRD §0 / §4). Iter-local gates pass trivially; actual test greenness is verified at deploy (T-OH-S9) / in-container CI.

## 5. Summary for the loop

- ✅ Base file `github_oauth_user_auth.py` now present in Mac overlay (was missing) — unblocks T-OH-S3/S4/S5/S6/S7.
- ✅ `provider_tokens.json` schema confirmed; `refresh_tokens.json` is a new, non-colliding filename.
- ✅ Flutter auth layout mapped (`lib/core/auth/`, NOT `lib/features/auth/`); deep-link parse is in `github_oauth_service.dart` L126.
- ⚠️ Downstream tasks: use the line numbers in §1 (PRD's are stale by a few lines); GitLab overlays aren't in the running v18 image yet (S9 ships them first); Flutter paths in the PRD are wrong (use `lib/core/auth/`).

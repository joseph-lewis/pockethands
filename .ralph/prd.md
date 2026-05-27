# POCKETHANDS_SENTINEL_MULTI_TENANT

> **PocketHands side ONLY.** This PRD covers the Flutter UI tile, the
> server-side settings field, the `sentinel_sync` service that pushes
> a user's `LlmProfile` into Sentinel, and the per-user sandbox env
> plumbing that threads each user's Sentinel JWT into their MCP shim.
>
> **The Sentinel server-side work (schema migration, JWT auth plugin,
> `/v1/me/*` routes, tier-0 picker, MCP shim env-var swap) lives in a
> SIBLING PRD inside the Sentinel repo itself:**
>
> ```
> /Users/bigsms/src/Personal/Sentinal/docs/SENTINEL_CORE_MULTI_TENANT.md
> ```
>
> That sibling PRD MUST ship first (or be shipped in parallel by a
> separate Ralph loop launched in the Sentinel repo). This PRD assumes
> Sentinel already understands JWT auth, has `/v1/me/*` routes live,
> and honours `user_id`-scoped provider rows.
>
> Strategy A from the recon: each PocketHands user maps to one Sentinel
> user; PocketHands' server pushes the user's chosen `LlmProfile` into
> Sentinel via `POST /v1/me/providers`; UI surface in PocketHands is a
> single tile — **"Default Sentinel Review Model"** — on the LLM
> Profiles screen, mirroring the **"Default Ralph Wiggums Loop Model"**
> tile from `POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md`.

---

## 0. TL;DR

- **Today**: PocketHands users have no way to point Sentinel at their
  own LLM key. Every `sentinel_review` call from any user's sandbox
  hits the operator's personal OpenAI key (Mac install: bearer-token
  auth, one global provider list).
- **This PRD adds**:
  1. A new optional setting `default_sentinel_review_profile: string`
     on the per-user OH settings model.
  2. A new tile on the Flutter LLM Profiles screen labelled exactly
     **"Default Sentinel Review Model"** (sibling of the new Ralph
     tile, same picker widget).
  3. A new server-side `sentinel_sync` service that pushes the user's
     `LlmProfile` (model + base_url + api_key) to Sentinel's
     `POST /v1/me/providers` whenever it changes, and surfaces sync
     status back to the Flutter UI as a 🟢/🟠/🔴 chip.
  4. Per-user sandbox env plumbing so each user's sandbox boots with
     `SENTINEL_JWT` + `SENTINEL_BASE_URL` set, threading the user's
     identity into every Sentinel MCP call.
- **Hard external dependency**: `SENTINEL_CORE_MULTI_TENANT.md`
  (Sentinel repo) must be live in mode-1 on the WSL Sentinel instance.
- **Out of scope** (lives in the sibling PRD):
  - Sentinel's `users` table + `user_id` columns.
  - Sentinel's JWT auth plugin.
  - Sentinel's `/v1/me/*` routes.
  - Sentinel's `pickProviderAndModel` tier-0 user-default lookup.
  - Sentinel's MCP shim swap from `SENTINEL_API_TOKEN` to
    `SENTINEL_JWT`.

---

## 1. Why we're doing this

### 1.1 User pain (verbatim, 2026-05-27)

> "Question regarding Sentinel. […] For our docker / wsl server do we
> have the ability for users to add their own GPT / other AI model as
> the sentinel? Or is sentinel hardcoded with my personal GPT account?
> I think we need sentinel to be editable so people can sign in / use a
> different model for their sentinel so when I commercialise this app,
> the public users aren't using my personal GPT account with sentinel."

> "Ideally in the pockethands app they just assign one of their own
> existing AI models they can assign to sentinel? Just like how they
> assign a default model they have access to to Ralph Wiggum Loop, we
> need them to assign a default model to sentinel […] so a fresh
> context AI model can review the code right? Just as sentinel does
> already?"

### 1.2 Why split into two PRDs

Ralph's loop is repo-scoped — the loop running in `/OpenHandApp` only
sees and commits files inside `/OpenHandApp`. Sentinel lives at
`/Users/bigsms/src/Personal/Sentinal/` with its own git history,
its own remote, its own Sentinel-review surface. A single PRD spanning
both repos cannot be safely executed by either Ralph loop:

- A Ralph loop in `/OpenHandApp` cannot `git add` or `git commit` the
  Sentinel changes — they're outside the worktree.
- A Ralph loop in `/Sentinal` cannot `flutter analyze` or
  `flutter test` the PocketHands changes — different toolchain, no
  Flutter SDK rooted there.
- A single Sentinel review on a cross-repo diff is incoherent —
  Sentinel reviews ONE git remote's `HEAD`.

So we split:

- **This PRD** (in OpenHandApp): pure PocketHands work — Flutter +
  OH overlay only. Queued in OpenHandApp's Ralph queue.
- **Sibling PRD** (in Sentinel): pure Sentinel work — TypeScript
  monorepo schema/routes/auth/picker only. Queued in a separate
  Ralph loop the operator launches in the Sentinel repo.

### 1.3 Why this is parallel to (not duplicative of) the Ralph multi-model PRD

`POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md` (queue position 6) adds
**"Default Ralph Wiggums Loop Model"** — the model that drives
Ralph's autonomous build loop. This PRD adds **"Default Sentinel
Review Model"** — the model that reviews Ralph's diffs after each
iter. Different consumer, same data model (`LlmProfile`), same UX
pattern, same per-user isolation guarantees. The two settings live
side-by-side on the LLM Profiles screen.

A user might pick:
- A cheap fast model (`gpt-4o-mini`) for Ralph's main loop, because
  it makes many calls per minute.
- A stronger reviewing model (`claude-opus-4` or `gpt-5`) for
  Sentinel, because reviews are infrequent and you want sharp eyes.

The two settings are independent. They can be the same profile, or
different. The user chooses.

---

## 2. Scope

### 2.1 In scope (PocketHands repo only)

1. **OH overlay settings field**: add
   `default_sentinel_review_profile: str | None = None` to the
   per-user `UserSettings` model. Add `sentinel_sync:
   SentinelSyncStatus | None = None` for last-sync record.
2. **OH overlay sync service**: new module at
   `.pockethands-patches/v0/openhands/server/sentinel_sync/` with
   `client.py`, `service.py`, `jwt.py`, `hooks.py`, and tests.
   Triggered when the user changes the picker, edits the linked
   profile, or hits an admin "resync" endpoint.
3. **OH overlay sandbox env plumbing**: extend
   `sandbox_env.py` to inject `SENTINEL_JWT` and
   `SENTINEL_BASE_URL` into every per-user sandbox at start.
4. **OH overlay admin endpoint**:
   `POST /api/v1/admin/sentinel-sync/run-for/<user_id>` for the
   operator escape hatch; `GET /api/v1/admin/sentinel-sync/status`
   for the diagnostics screen.
5. **Flutter UI tile**: add a tile on
   `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`
   labelled exactly **"Default Sentinel Review Model"** with helper
   text *"Sentinel will use this model when reviewing your code.
   Defaults to your active profile."*. Picker reuses the
   `LlmProfile` bottom-sheet from the Ralph tile.
6. **Flutter sync status chip**: below the tile, surface
   `settings.sentinel_sync` as 🟢 / 🟠 / 🔴 with tap-to-retry on
   failure.
7. **Flutter widget tests**: same-pattern coverage as the Ralph
   tile (picker opens, selection updates the field, sync chip
   reflects state).
8. **Deploy runbook entry**: document the new
   `SENTINEL_JWT_PUBLIC_KEY` distribution step and the
   `SENTINEL_BASE_URL` env var on the OH overlay server.

### 2.2 Out of scope (lives in the Sentinel-side PRD)

- Sentinel schema changes (`users` table, `user_id` columns).
- Sentinel JWT auth plugin (`SENTINEL_MULTI_TENANT_MODE` flag).
- Sentinel `/v1/me/*` routes.
- Sentinel `pickProviderAndModel` tier-0 patch.
- Sentinel MCP shim's swap from `SENTINEL_API_TOKEN` to
  `SENTINEL_JWT`.
- Anything inside `/Users/bigsms/src/Personal/Sentinal/`.

### 2.3 Goals (must)

- **G1**. A PocketHands user logs in with GitHub, opens Settings →
  LLM Profiles, picks their model under **"Default Sentinel Review
  Model"**, and from that point every `sentinel_review` call from
  their sandbox uses their model and their API key. Zero operator
  intervention.
- **G2**. PocketHands → Sentinel sync is idempotent. Re-pushing the
  same profile is a no-op. Sync failures don't block the
  PocketHands UI; they surface in a sync-status chip on the
  settings tile.
- **G3**. Sandbox-start plumbs `SENTINEL_JWT` and
  `SENTINEL_BASE_URL` into the user's sandbox env so the Sentinel
  MCP shim picks up the right credentials automatically. No
  per-user manual setup required.
- **G4**. The operator can debug a single user's sync state via
  `POST /api/v1/admin/sentinel-sync/run-for/<user_id>` without
  asking the user to do anything.

### 2.4 Non-goals (won't)

- **N1**. No UI for editing Sentinel-specific things beyond model
  selection (review modes, role bindings, knowledge notes stay
  in Sentinel's GUI).
- **N2**. No exposure of the user's Sentinel JWT to the Flutter
  app. The JWT lives server-side, gets minted on demand for the
  sandbox env, and is never returned to the client.
- **N3**. No sync retry-on-schedule daemon for v1. Sync runs
  on-change + on-admin-trigger. If a sync fails, the chip turns
  red, the user taps to retry, done. A scheduled-retry worker
  can land later.

---

## 3. Architecture

### 3.1 The sync flow end-to-end

```
┌─────────────────── PocketHands app ──────────────────────┐
│ User: Settings → LLM Profiles                            │
│ Picks "Default Sentinel Review Model" → "GPT-4o (mine)"  │
│ Flutter: PUT /api/v1/settings                            │
│         { default_sentinel_review_profile: "gpt-4o" }    │
└─────────────────────────┬────────────────────────────────┘
                          ↓
┌─────────────────── PocketHands server (OH overlay) ──────┐
│ overlay route saves the field, then triggers sync:       │
│ 1. Read user's `LlmProfile` "gpt-4o"                     │
│      → { model, base_url, api_key }                      │
│ 2. Mint user JWT for Sentinel (same key, sentinel-aud)   │
│ 3. POST <SENTINEL_BASE_URL>/v1/me/providers              │
│      Authorization: Bearer <user-sentinel-jwt>           │
│      { name: "pockethands:gpt-4o",                       │
│        baseUrl: <profile.base_url>,                      │
│        apiToken: <profile.api_key>,                      │
│        kind: "openai_compatible",                        │
│        models: [{ name: <profile.model>, ... }],         │
│        setAsUserDefault: true }                          │
│ 4. PUT <SENTINEL_BASE_URL>/v1/me/settings                │
│      { default_model_name: <profile.model> }             │
│ 5. Record sync result on user's settings.json:           │
│      sentinel_sync: { ok: true/false, last_at, error? }  │
└──────────────────────────────────────────────────────────┘
                          ↓
─── Later, when the sandbox spawns ────────────────────────
                          ↓
┌─────────────────── Sandbox-start (per-user) ─────────────┐
│ sandbox_env.py builds the env dict:                      │
│   SENTINEL_JWT      = <user's sentinel-aud JWT>          │
│   SENTINEL_BASE_URL = <SENTINEL_BASE_URL from overlay>   │
│ MCP reconciler from MCP_PRIVACY_AND_ISOLATION Phase 4    │
│ injects these into the per-user sandbox env.             │
│ Sentinel MCP shim reads SENTINEL_JWT and sends it as     │
│ Authorization: Bearer <jwt>. Sentinel server picks the   │
│ user's model via pickProviderAndModel tier-0.            │
└──────────────────────────────────────────────────────────┘
```

### 3.2 What stays unchanged

- Sentinel's MCP tool surface (17 tools, same input schemas).
- Sentinel's review engine, prompt builder, vault.
- The OH overlay's GitHub OAuth + JWT-minting machinery (we reuse
  the existing JWT signing keys, just add an `aud=sentinel` claim).

### 3.3 The "operator default" fall-through

The Sentinel-side PRD specifies that when a user has NO provider
configured (sync never ran, or sync failed permanently), Sentinel
falls back to the operator's global provider. This means: even if
the PocketHands sync side bit-rots, no review ever errors out —
worst case, Joseph's key is used. This is a deliberate v1 trade-off
(billing leak preferred over broken reviews), and the sync-status
chip makes the situation visible so the operator notices.

---

## 4. Phase 0 — Pre-flight checks

Before any code lands, verify these seams haven't bit-rotted:

- **PF1**. `SENTINEL_CORE_MULTI_TENANT.md` (in the Sentinel repo)
  has shipped to the WSL Sentinel instance. Verify by:
  ```bash
  curl -s -H "Authorization: Bearer <test-jwt>" \
       https://sentinel.../v1/me/providers
  ```
  expects `[]` (empty list, 200 OK). If it 404s, the sibling PRD
  hasn't shipped — raise `RALPH_QUESTION` and stop.
- **PF2**. The WSL OH overlay has read access to its own JWT
  signing key (already true today for OpenHands auth). The PRD
  reuses this key to mint Sentinel-audience JWTs.
- **PF3**. `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`
  hosts the "Default Ralph Wiggums Loop Model" tile (from the
  in-flight Ralph multi-model PRD). The new Sentinel tile sits
  directly below it. If the Ralph tile hasn't landed yet, raise
  `RALPH_QUESTION` — they share the picker widget.
- **PF4**. `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4
  (per-user MCP env reconciler) has shipped — without it, every
  user's sandbox shares one global env set and we can't thread
  per-user `SENTINEL_JWT` into the Sentinel MCP shim. **If not
  yet shipped, raise `RALPH_QUESTION` and stop.**

If any of PF1–PF4 has bit-rotted, raise `RALPH_QUESTION` rather
than papering over the drift.

---

## 5. Phase 1 — Server-side settings + sync service

### 5.1 New settings fields

`.pockethands-patches/v0/openhands/server/settings/schema.py`:

```python
from datetime import datetime
from typing import Optional
from pydantic import BaseModel

class SentinelSyncStatus(BaseModel):
    """Last sync result, surfaced as a chip in the Flutter UI."""
    ok: bool
    last_at: datetime
    error: Optional[str] = None
    # Optional Sentinel-side provider id, useful for operator
    # debugging via the admin diagnostics endpoint.
    sentinel_provider_id: Optional[str] = None

class UserSettings(BaseModel):
    # ... existing fields ...
    default_ralph_runner_profile: Optional[str] = None
    default_sentinel_review_profile: Optional[str] = None   # NEW
    sentinel_sync: Optional[SentinelSyncStatus] = None       # NEW
```

`SettingsRepo.update_settings()` already does diff-aware writes;
no change to its signature. The `hooks.py` module hooks into
this path to detect when `default_sentinel_review_profile` (or
the linked `LlmProfile`) actually changes and triggers a sync.

### 5.2 New `sentinel_sync` module

```
.pockethands-patches/v0/openhands/server/sentinel_sync/
  __init__.py
  client.py        # HTTP client wrapping POST /v1/me/providers etc.
  service.py       # Idempotent sync orchestrator
  jwt.py           # Mint a sentinel-aud JWT from the user's identity
  hooks.py         # Wires into the settings-update path
  models.py        # Pydantic models for Sentinel API bodies
  tests/
    test_client.py
    test_service.py
    test_jwt.py
    test_hooks.py
```

### 5.3 `jwt.py` — mint a Sentinel-audience JWT

```python
# .pockethands-patches/v0/openhands/server/sentinel_sync/jwt.py
import time
import jwt as pyjwt
from openhands.core.config import load_app_config

SENTINEL_AUDIENCE = "sentinel"
SENTINEL_JWT_TTL_SECONDS = 30 * 24 * 3600   # 30 days

def mint_sentinel_jwt(user_id: str, login: str) -> str:
    """Mint a JWT for `user_id` with `aud=sentinel`.

    Uses the SAME RS256 private key as the OH auth flow. Sentinel
    verifies via SENTINEL_JWT_PUBLIC_KEY (the matching public key,
    distributed at deploy time).
    """
    config = load_app_config()
    private_key_pem = config.jwt_private_key_pem   # already loaded
    now = int(time.time())
    payload = {
        "sub": user_id,           # e.g. "github:1234567"
        "login": login,
        "aud": SENTINEL_AUDIENCE,
        "iat": now,
        "exp": now + SENTINEL_JWT_TTL_SECONDS,
        # Mark token kind so the OH overlay can refuse to accept
        # sentinel-aud JWTs on its own routes (defense in depth).
        "token_use": "sentinel_mcp",
    }
    return pyjwt.encode(payload, private_key_pem, algorithm="RS256")
```

### 5.4 `client.py` — thin HTTP client

```python
# .pockethands-patches/v0/openhands/server/sentinel_sync/client.py
import os
import httpx
from .models import (
    CreateProviderBody, UpdateUserSettingsBody, ProviderResponse,
)

DEFAULT_TIMEOUT = httpx.Timeout(10.0, connect=5.0)

class SentinelClient:
    def __init__(self, base_url: str | None = None,
                 timeout: httpx.Timeout = DEFAULT_TIMEOUT) -> None:
        self.base_url = base_url or os.environ["SENTINEL_BASE_URL"]
        self.timeout = timeout

    async def upsert_me_provider(
        self, jwt: str, body: CreateProviderBody,
    ) -> ProviderResponse:
        async with httpx.AsyncClient(timeout=self.timeout) as c:
            r = await c.post(
                f"{self.base_url}/v1/me/providers",
                headers={"Authorization": f"Bearer {jwt}"},
                json=body.model_dump(by_alias=True),
            )
            r.raise_for_status()
            return ProviderResponse.model_validate(r.json())

    async def put_me_settings(
        self, jwt: str, body: UpdateUserSettingsBody,
    ) -> None:
        async with httpx.AsyncClient(timeout=self.timeout) as c:
            r = await c.put(
                f"{self.base_url}/v1/me/settings",
                headers={"Authorization": f"Bearer {jwt}"},
                json=body.model_dump(by_alias=True),
            )
            r.raise_for_status()
```

### 5.5 `service.py` — idempotent orchestrator

```python
# .pockethands-patches/v0/openhands/server/sentinel_sync/service.py
import logging
from datetime import datetime
from .client import SentinelClient
from .jwt import mint_sentinel_jwt
from .models import CreateProviderBody, UpdateUserSettingsBody
from ..settings.schema import SentinelSyncStatus
from ..llm_profiles.repo import LlmProfilesRepo
from ..settings.repo import SettingsRepo

log = logging.getLogger(__name__)
PROVIDER_NAME_PREFIX = "pockethands:"

class SentinelSyncService:
    def __init__(self, settings_repo: SettingsRepo,
                 profiles_repo: LlmProfilesRepo,
                 client: SentinelClient) -> None:
        self.settings_repo = settings_repo
        self.profiles_repo = profiles_repo
        self.client = client

    async def sync_user(self, user_id: str, login: str) -> SentinelSyncStatus:
        """Push the user's selected Sentinel-review profile to
        Sentinel. Idempotent. Records result on user's settings."""
        try:
            status = await self._do_sync(user_id, login)
        except Exception as e:
            log.exception("sentinel sync failed for user=%s", user_id)
            status = SentinelSyncStatus(
                ok=False, last_at=datetime.utcnow(), error=str(e)[:500],
            )
        # Atomic write of sync status on user's settings.
        await self.settings_repo.merge(user_id, {"sentinel_sync": status})
        return status

    async def _do_sync(self, user_id: str, login: str) -> SentinelSyncStatus:
        settings = await self.settings_repo.get(user_id)
        profile_name = settings.default_sentinel_review_profile
        if not profile_name:
            return SentinelSyncStatus(ok=True, last_at=datetime.utcnow())
        profile = await self.profiles_repo.get(user_id, profile_name)
        if profile is None:
            return SentinelSyncStatus(
                ok=False, last_at=datetime.utcnow(),
                error=f"profile_not_found:{profile_name}",
            )
        jwt = mint_sentinel_jwt(user_id, login)
        provider = await self.client.upsert_me_provider(
            jwt,
            CreateProviderBody(
                name=f"{PROVIDER_NAME_PREFIX}{profile.name}",
                base_url=profile.base_url,
                api_token=profile.api_key,
                kind="openai_compatible",
                models=[{"name": profile.model}],
                set_as_user_default=True,
            ),
        )
        await self.client.put_me_settings(
            jwt,
            UpdateUserSettingsBody(default_model_name=profile.model),
        )
        return SentinelSyncStatus(
            ok=True, last_at=datetime.utcnow(),
            sentinel_provider_id=provider.id,
        )
```

### 5.6 `hooks.py` — wire into settings + profile updates

```python
# .pockethands-patches/v0/openhands/server/sentinel_sync/hooks.py
import asyncio
import logging
from .service import SentinelSyncService

log = logging.getLogger(__name__)

class SentinelSyncHooks:
    def __init__(self, service: SentinelSyncService) -> None:
        self.service = service

    async def on_settings_updated(
        self, user_id: str, login: str,
        old: dict, new: dict,
    ) -> None:
        """Triggered after SettingsRepo.update_settings()."""
        if old.get("default_sentinel_review_profile") == \
           new.get("default_sentinel_review_profile"):
            return     # no change to the selection — skip
        # Fire-and-forget; UI doesn't block on sync result.
        asyncio.create_task(self._safe_sync(user_id, login))

    async def on_profile_updated(
        self, user_id: str, login: str, profile_name: str,
    ) -> None:
        """Triggered after LlmProfilesRepo.update()."""
        settings = await self.service.settings_repo.get(user_id)
        if settings.default_sentinel_review_profile != profile_name:
            return     # not the linked profile — skip
        asyncio.create_task(self._safe_sync(user_id, login))

    async def _safe_sync(self, user_id: str, login: str) -> None:
        try:
            await self.service.sync_user(user_id, login)
        except Exception:
            log.exception("background sentinel sync raised")
```

Both hooks are registered in `app_server/app.py` via the existing
hook-registry pattern.

### 5.7 Admin endpoints

`.pockethands-patches/v0/openhands/server/sentinel_sync/admin_routes.py`:

```python
# Operator escape hatch — useful when a user reports "Sentinel is
# still using the wrong model" and the chip is stuck green.
@router.post("/api/v1/admin/sentinel-sync/run-for/{user_id}")
async def admin_run_for(user_id: str, admin: AdminAuth = Depends()):
    user = await users_repo.get(user_id)
    if user is None:
        raise HTTPException(404)
    status = await sentinel_sync.sync_user(user.id, user.login)
    return {"user_id": user_id, "status": status}

@router.get("/api/v1/admin/sentinel-sync/status")
async def admin_status(admin: AdminAuth = Depends()):
    """Aggregate sync state for the diagnostics screen."""
    counts = await sentinel_sync.summarise_all_users()
    return {"counts": counts}   # {"ok": 12, "pending": 1, "error": 2}
```

---

## 6. Phase 2 — Sandbox env plumbing

### 6.1 The problem

Each user's OH sandbox needs two new env vars so the Sentinel MCP
shim can authenticate as the user:

- `SENTINEL_JWT` — minted via `jwt.py`, lifetime 30 days, refreshed
  by a sidecar when expiry < 24h away.
- `SENTINEL_BASE_URL` — the URL of the Sentinel server (one global
  value: `https://sentinel.jeltechsolutions.com` or whatever WSL
  exposes).

These join the existing per-user env set established by
`POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4. The reconciler
already handles per-user env injection; we add two keys to its
template.

### 6.2 Where to plumb

`.pockethands-patches/v0/openhands/server/sandbox_env.py` already
builds the per-user env dict at sandbox-start time. Extend
`build_user_env(user)`:

```python
def build_user_env(user: User) -> dict[str, str]:
    env = _existing_logic(user)
    # NEW — Sentinel MCP credentials
    sentinel_base = os.environ.get("SENTINEL_BASE_URL")
    if sentinel_base:
        env["SENTINEL_BASE_URL"] = sentinel_base
        env["SENTINEL_JWT"] = mint_sentinel_jwt(user.id, user.login)
    else:
        log.warning(
            "SENTINEL_BASE_URL unset — skipping Sentinel env injection "
            "for user=%s; reviews will fall through to operator default.",
            user.id,
        )
    return env
```

If `SENTINEL_BASE_URL` is unset (e.g. on the Mac dev install where
the operator's Mac Sentinel is single-tenant), the env injection
is a no-op and the MCP shim uses the legacy `SENTINEL_API_TOKEN`
bearer — which is the desired behaviour for the dev install.

### 6.3 JWT refresh sidecar (lightweight)

The 30-day JWT lifetime is long enough that we don't need an
in-sandbox refresh daemon for v1 — the sandbox itself rarely
lives more than a few days. But sandboxes that ARE long-lived
need the JWT refreshed before expiry. Three options, in order of
preference:

1. **Refresh on sandbox restart** (v1, default). When the sandbox
   is restarted (manual or by the supervisor), `build_user_env`
   is re-called and a fresh JWT is minted. The 30-day lifetime
   means this is effectively automatic.
2. **In-sandbox refresh script** (v1.5, if needed). A small
   `sentinel-jwt-refresh.sh` cron in the sandbox that calls back
   to OH overlay's new `POST /api/v1/me/sentinel-jwt` endpoint
   when expiry < 7 days. Out of scope for this PRD unless v1
   exposes a problem.
3. **Push refresh from OH overlay** (v2). The overlay watches its
   own minted JWTs and pushes fresh ones to running sandboxes
   via a control plane. Overkill for v1.

For v1 we ship option 1.

---

## 7. Phase 3 — Flutter UI tile

### 7.1 The tile

`pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`,
directly below the "Default Ralph Wiggums Loop Model" tile:

```dart
SettingsTile(
  key: const ValueKey('default_sentinel_review_profile_tile'),
  title: const Text('Default Sentinel Review Model'),
  subtitle: Text(
    _selectedSentinelProfile == null
      ? 'Not configured — Sentinel will fall back to the operator default.'
      : 'Reviews use ${_selectedSentinelProfile!.model} via '
        '${_selectedSentinelProfile!.baseUrlPretty}.',
  ),
  leading: const Icon(Icons.policy_outlined),
  trailing: const Icon(Icons.chevron_right),
  onTap: () => _pickProfileForSentinel(context, ref),
),
```

`_pickProfileForSentinel()` reuses the same bottom-sheet builder
that the Ralph tile uses — `_LlmProfilePicker.show(ref)` — passing
a different `settingKey: 'default_sentinel_review_profile'`. Both
tiles converge on the same picker widget; the picker writes the
chosen profile name to whichever setting key it was opened for.

### 7.2 Sync status chip

Directly below the tile, render a small chip bound to
`settings.sentinel_sync`:

```dart
SentinelSyncChip(
  key: const ValueKey('sentinel_sync_chip'),
  status: settings.sentinelSync,
  onRetry: () async {
    await ref.read(adminApiProvider).resyncSentinel(user.id);
  },
),
```

States:
- `null` or `ok && last_at > 5min ago` → no chip (clean).
- `ok` recent → 🟢 "Synced 2 min ago".
- `null` and `default_sentinel_review_profile != null` → 🟠
  "Sync pending".
- `ok == false` → 🔴 "Sync failed: <error>. Tap to retry."

### 7.3 Widget tests

`pockethands/test/llm_profiles_screen_test.dart` — add a group
`Default Sentinel Review Model tile` mirroring the existing
Ralph-tile group:

- Tapping the tile opens the picker.
- Selecting a profile updates `_selectedSentinelProfile`.
- The picker calls `PUT /api/v1/settings` with the new field.
- Sync-status chip shows 🟢 when `sentinel_sync.ok == true`.
- Sync-status chip shows 🔴 + tooltip when `sentinel_sync.ok == false`.
- Tapping the 🔴 chip calls the admin retry endpoint and updates
  the chip to 🟠 then 🟢 on success.

Use the same `LlmProfilePickerMock` pattern the Ralph tile tests
introduced — share the mock to keep test surface small.

---

## 8. Testing

### 8.1 Unit tests (server-side)

- **U1**. `mint_sentinel_jwt(user_id, login)` returns a JWT
  decodable with the matching public key, contains `aud="sentinel"`,
  `sub=user_id`, `login=<login>`, `token_use="sentinel_mcp"`,
  `exp = iat + 30d`.
- **U2**. `SentinelClient.upsert_me_provider` raises on 4xx/5xx,
  returns parsed `ProviderResponse` on 200/201, includes the
  bearer token in the Authorization header.
- **U3**. `SentinelSyncService.sync_user` with no
  `default_sentinel_review_profile` → returns
  `ok=True, last_at=<now>`, no HTTP calls made.
- **U4**. `SentinelSyncService.sync_user` with a missing profile
  name → returns `ok=False, error="profile_not_found:..."`.
- **U5**. `SentinelSyncService.sync_user` on a real profile →
  upserts via POST, then PUTs settings, then writes
  `sentinel_sync` to the settings repo. All three calls happen
  in order; if step 2 fails, step 3 isn't attempted.
- **U6**. `SentinelSyncHooks.on_settings_updated` skips when the
  field didn't actually change; fires `sync_user` (async) when
  it did.
- **U7**. `SentinelSyncHooks.on_profile_updated` skips when the
  edited profile isn't the linked one.

### 8.2 Integration tests

- **I1**. End-to-end flow against a mocked Sentinel HTTP server
  (responds to `/v1/me/providers` and `/v1/me/settings`).
  Setting `default_sentinel_review_profile` via
  `PUT /api/v1/settings` triggers the sync, the mock records both
  calls, and the user's `sentinel_sync` record reflects success.
- **I2**. Admin endpoint `POST
  /api/v1/admin/sentinel-sync/run-for/<user_id>` triggers a sync
  on demand, returns the result.
- **I3**. `build_user_env(user)` includes `SENTINEL_JWT` +
  `SENTINEL_BASE_URL` when `SENTINEL_BASE_URL` env is set;
  excludes them when unset; the JWT decodes with the user's
  identity baked in.

### 8.3 Widget tests (Flutter)

Per §7.3 above — six widget tests covering tile interaction,
picker, sync-status chip transitions, and retry.

### 8.4 Manual smoke (operator does this after Ralph ships)

- **M1**. Two PocketHands accounts (operator + a test user) set
  different "Default Sentinel Review Model" picks. Each triggers
  a `sentinel_review` from their sandbox. Inspect Sentinel's
  `sentinel.db`: two distinct provider rows with two distinct
  `user_id`s; two distinct review runs.
- **M2**. Change the linked profile's API key — confirm the
  sync chip turns 🟠 then 🟢, and Sentinel's provider row
  reflects the new key (via Sentinel's `/v1/me/providers`
  GET).
- **M3**. Delete the linked profile entirely — confirm sync
  chip turns 🔴 with `error="profile_not_found:<name>"`.
- **M4**. With `SENTINEL_BASE_URL` unset in the OH overlay env,
  the new fields still save but no sync is attempted (logs
  show the warning, no HTTP calls made).

---

## 9. Rollout

### 9.1 Order of operations

1. **Land Sentinel-side PRD first.** The sibling
   `SENTINEL_CORE_MULTI_TENANT.md` ships, mode-1 is flipped on
   the WSL Sentinel instance, `/v1/me/providers` GET returns
   `[]` for a valid PocketHands JWT.
2. **Land this PRD's server-side first.** Settings field +
   sync service + admin endpoints + sandbox env plumbing land
   behind a feature flag `kPocketHandsSentinelSyncEnabled=false`
   (server-side) so the field can be set but no sync fires
   until we flip it.
3. **Land the Flutter UI tile.** Tile lands behind a feature
   flag `feature.sentinel_review_profile_picker=false` so the
   tile is hidden until everything is verified.
4. **Flip both flags on staging**, manual smoke, then flip on
   production WSL.

### 9.2 Rollback strategy

- **Sync misbehaves**: flip
  `kPocketHandsSentinelSyncEnabled=false`. The field can still
  be set but the hook is a no-op; existing synced state on
  Sentinel stays put; chip greys out.
- **Sentinel-side breaks**: independently roll back via the
  Sentinel-side PRD's own rollback procedure. PocketHands
  syncs start failing → chip goes 🔴 → operator notices →
  rolls back this PRD's flag to stop bothering Sentinel.
- **Flutter tile crashes**: flip
  `feature.sentinel_review_profile_picker=false`, hot-reload,
  tile vanishes.

### 9.3 Observability

- Server records `sentinel_sync_history` (last 20 attempts per
  user) at
  `~/.openhands-state/users/<id>/sentinel_sync_history.json`.
- `GET /api/v1/admin/sentinel-sync/status` returns aggregate
  counts: `{"ok": N, "pending": N, "error": N}` — wire into
  the diagnostics screen.
- Log every sync attempt at info level with `user_id`,
  `profile_name`, `outcome`, `duration_ms`. Errors at warning.

---

## 10. Acceptance criteria

A ✓ on every line below = ready to merge.

- ✓ **AC1**. Setting `default_sentinel_review_profile` via the
  Flutter tile pushes the user's `LlmProfile` to Sentinel, and
  subsequent `sentinel_review` calls from that user's sandbox
  bill against the user's API key.
- ✓ **AC2**. Two users with different picks get different
  reviews — verify via Sentinel `users` table + `providers`
  table + `runs` table inspection.
- ✓ **AC3**. Sync is idempotent — re-saving the same pick is
  a no-op on Sentinel (no duplicate provider rows).
- ✓ **AC4**. Renaming/deleting the linked `LlmProfile`
  surfaces a 🔴 chip with the actual error.
- ✓ **AC5**. Admin `POST /api/v1/admin/sentinel-sync/run-for/<id>`
  triggers an on-demand sync without the user doing anything.
- ✓ **AC6**. `build_user_env(user)` includes a fresh
  `SENTINEL_JWT` and `SENTINEL_BASE_URL` when configured;
  excludes them gracefully when unconfigured (legacy fallback
  path).
- ✓ **AC7**. `flutter analyze` and `flutter test` pass.
  Sentinel auto-review of the diff finds no critical issues.
- ✓ **AC8**. `POCKETHANDS_DEPLOY_RUNBOOK.md` updated with
  `SENTINEL_BASE_URL` and `SENTINEL_JWT_PUBLIC_KEY`
  distribution steps and the new admin endpoints.

---

## 11. File map (delta)

### New files
- `.pockethands-patches/v0/openhands/server/sentinel_sync/__init__.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/client.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/service.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/jwt.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/hooks.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/models.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/admin_routes.py`
- `.pockethands-patches/v0/openhands/server/sentinel_sync/tests/test_*.py`

### Modified files
- `.pockethands-patches/v0/openhands/server/settings/schema.py`
  (add `default_sentinel_review_profile`, `sentinel_sync`).
- `.pockethands-patches/v0/openhands/server/sandbox_env.py`
  (inject `SENTINEL_JWT` + `SENTINEL_BASE_URL`).
- `.pockethands-patches/v0/openhands/server/app_server/app.py`
  (register `SentinelSyncHooks` + admin routes).
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`
  (new tile + sync chip).
- `pockethands/lib/features/settings/llm_profiles/widgets/sentinel_sync_chip.dart`
  (new widget).
- `pockethands/test/llm_profiles_screen_test.dart` (new tests).
- `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md`
  (env var docs).

---

## 12. Dependencies

- **HARD external dependency** on the sibling PRD
  `SENTINEL_CORE_MULTI_TENANT.md` (in the Sentinel repo). Without
  it, `/v1/me/providers` doesn't exist on Sentinel and every sync
  call 404s.
- **HARD internal dependency** on
  `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4 (per-user
  MCP env reconciler). Without it, the per-user `SENTINEL_JWT`
  can't be threaded into each sandbox's env.
- **Soft dependency** on
  `POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md` for the
  "Default Ralph Wiggums Loop Model" tile — this PRD adds a
  sibling tile and shares the picker widget. Order matters for
  the picker; if Ralph tile hasn't landed, raise
  `RALPH_QUESTION` and stop.
- **Soft dependency** on
  `POCKETHANDS_LLM_PROFILES_OVERHAUL.md` for multi-provider
  BYOK — without it, users only have OpenAI-compatible profiles
  to pick from, which is fine for v1.

---

## 13. Open questions for the oracle

These are pre-cleared with the operator (yes_prd defaults) but
worth surfacing in case Ralph hits a fork:

- **Q1**. Push the raw API key from `LlmProfile` to Sentinel, or
  have Sentinel call back into OH to fetch it? **A**: yes_prd,
  push raw. Sentinel encrypts on receipt via its own vault.
- **Q2**. JWT lifetime? **A**: yes_prd, 30 days, matches PocketHands
  session. Refresh on sandbox restart for v1.
- **Q3**. Expose the user's Sentinel JWT to the Flutter app?
  **A**: no_prd, server-side only for v1.
- **Q4**. Schedule retry-on-failure? **A**: no_prd, manual retry
  via 🔴-chip tap for v1; scheduled retry is a v2 PRD.
- **Q5**. What if `POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md` hasn't
  landed yet? **A**: `RALPH_QUESTION` and stop — the picker
  widget is shared, ordering matters.

---

## 14. Done.

When all 8 ACs are ✓, PocketHands users can pick their own
Sentinel review model from the Flutter UI, and every review
runs against their model + their key — provided the Sentinel
side (sibling PRD) is also live in mode-1.

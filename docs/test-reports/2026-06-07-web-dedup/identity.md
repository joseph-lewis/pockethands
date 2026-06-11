# Web-Dedup — Deploy-Identity Join (T-D1)

> Resolves PRD §2 ("the deploy-identity question") BEFORE any client code is
> written. Read from the live server overlay at
> `.pockethands-patches/v0/openhands/server/routes/{web_registry.py,web_deploy.py,
> web_build_flow.py,apk_build_flow.py}`. **No guessing — every shape below is
> quoted from source with file:line.**

## TL;DR (the decision)

- **The server record ALREADY carries repo identity.** `WebSiteRecord.repo` is the
  source repo in `owner/name` form (validated by `validate_repo`), plus
  `git_provider` and `ref`. It is exposed publicly by `to_public()` as `repo`,
  `gitProvider`, `ref`.
- **Therefore T-D1a is NOT required.** No additive server field, no overlay change,
  no redeploy. The robust join already exists. (T-D1a's tracker line is explicitly
  conditional: *"only if §2 finds no repo identity on the record"* — it does not.)
- **The join is exact and 1:1 with what the client already sends.** The Flutter side
  derives `fullName` = `owner/repo` and passes it verbatim as `repo` to detect +
  deploy. So the client join is simply:
  `record.repo == fullName` (string equality, both `owner/name`).

## 1. `WebSiteRecord` — the persisted record

`web_registry.py:121-151`:

```python
@dataclass
class WebSiteRecord:
    slug: str
    user_id: str
    repo: str                         # <-- repo identity, "owner/name"
    git_provider: str
    ref: Optional[str] = None
    module_dir: str = ''
    kind: Optional[str] = None
    created_at: Optional[float] = None   # epoch seconds (wall clock)
    expires_at: Optional[float] = None   # created_at + 90d TTL
    publish_dir: Optional[str] = None
    container_id: Optional[str] = None
    url: Optional[str] = None
```

Persisted at `<root>/<user_id>/<slug>.json` (`web_registry.py:301-307`,
`record_path` 176-177). Root default `/.openhands/web-sites` (`web_registry_root`
96-107) — bind-mounted, survives image redeploys. Per-user isolation is enforced
by directory segmentation + an on-disk `user_id` re-check
(`get` 309-326, `list_for_user` 355-369).

## 2. The exact JSON shape `GET /api/v1/web/sites` returns

Route: `web_deploy.py:511-520`, router prefix `/api/v1/web` (`web_deploy.py:66`).
Owner-scoped — reads only the JWT `sub`'s segment via `list_for_user`.

```python
@web_deploy_router.get('/sites')
async def web_sites(request: Request) -> dict:
    user_id = await _require_user_id(request)
    records = await asyncio.to_thread(_site_registry.list_for_user, user_id)
    return {'sites': [r.to_public() for r in records]}
```

`to_public()` (`web_registry.py:138-151`) — the ONLY fields the phone sees
(note: `user_id`, `publish_dir`, `container_id` are deliberately NOT leaked):

```json
{
  "slug":       "my-app",
  "repo":       "owner/name",       // <-- the join key (== client fullName)
  "gitProvider":"github",
  "ref":        "main",             // nullable
  "moduleDir":  "",                 // nullable / empty for single-module
  "kind":       "vite",             // nullable (detected stack)
  "createdAt":  1717761600.0,       // epoch SECONDS (float), nullable
  "expiresAt":  1725537600.0,       // epoch SECONDS (float), nullable
  "url":        "https://my-app.jeltechsolutions.com"  // nullable
}
```

Top-level envelope is `{"sites": [ ...records... ]}`.

**Field-shape gotchas for the client model (T-D2):**
- Keys are **camelCase** (`gitProvider`, `moduleDir`, `createdAt`, `expiresAt`) —
  EXCEPT `repo`, `slug`, `url`, `kind`, `ref` which are bare. Map accordingly.
- `createdAt` / `expiresAt` are **epoch seconds as a float**, NOT millis and NOT an
  ISO string. (Set in `web_build_flow.py:715-716`: `job.created_at =
  deps.wall_clock(); job.expires_at = job.created_at + WEB_SITE_TTL_SEC`.)
  Parse with `DateTime.fromMillisecondsSinceEpoch((createdAt * 1000).round())`.
- **There is NO `status` field in `to_public()`.** See §4 — presence in the list
  already implies "ready".
- Every nullable field can be absent/null on old records — parse defensively.

## 3. The join key — server side and client side agree

**Server stores `repo` as `owner/name`:** `validate_repo` (`apk_build_flow.py:252-261`)
rejects anything not matching `owner/name` (`_REPO_RE`, no scheme, no `..`). Both
the deploy path (`web_deploy.py:340` `repo = validate_repo(body.repo)`) and the
record (`_persist_site_record` 436-452, `repo=job.repo`) use this normalized value.

**Client already sends `owner/repo` as `repo`:** in
`install_app_bar_action.dart` the field is `fullName` ("`owner/repo` — the repo to
detect + build", line 49-50) and it is passed verbatim as `repo` to every query:
`WebDetectQuery(repo: fullName, ...)` (line 63), the deploy body (line 256, 330),
etc. The in-session dedup provider is also keyed by it:
`webInstalledUrlProvider(fullName)` (lines 145, 168, 341, 384).

So the dedup join the client must implement (T-D2 `deployedSiteForRepo`):

```dart
WebSiteRecord? deployedSiteForRepo(String fullName) =>
    sites.firstWhereOrNull((s) => s.repo == fullName);
```

String equality is correct and exact — both sides are the same normalized
`owner/name`. (If we ever want provider-qualified matching, `gitProvider` is also
present, but today `fullName` alone is the key the whole detect/deploy flow uses,
so matching on `repo` alone keeps the join consistent with everything else.)

## 4. "status" / building / expired — how the client derives them (no server field)

The PRD §3.2 button matrix references `status` (ready / building / queued) and
expiry. Mapping to what the server actually provides:

- **ready:** A record only lands in the registry when the deploy reaches
  `READY` — `_persist_site_record` is called *only* inside
  `if state.job.status == WebDeployStatus.READY:` (`web_deploy.py:389-394`).
  **So any record returned by `/web/sites` is, by construction, a ready site.**
  The client treats "present in list (and not expired)" == ready/Open.
- **building / queued:** These are *live deploy-job* states
  (`WebDeployStatus.QUEUED='queued'`, `BUILDING='building'`,
  `web_build_flow.py:79-85`), tracked via the deploy SSE stream /
  `GET /api/v1/web/deploy/:id/result` (`web_deploy.py:416-433`) during an
  in-flight deploy — NOT via `/web/sites`. The client's "Building…" state (T-D4)
  comes from an in-flight deploy it just started, not from the sites list.
- **expired:** The record's `expiresAt` (epoch sec). The server's own live check is
  `now >= record.expires_at` ⇒ gone (`web_registry.py:226-227`, `live_record`).
  The client mirrors that: `expiresAt != null && nowEpoch >= expiresAt` ⇒ treat as
  expired → fall back to **Install** (PRD §3.2 row 4). TTL is 90 days
  (`WEB_SITE_TTL_SEC`, `web_build_flow.py:99-101`).

## 5. "Update / Redeploy" reuses the existing endpoint (no new route)

Confirmed PRD §1 still holds: a re-deploy by the same user keeps its slug —
`allocate_slug` returns an owned slug unchanged ("A name the SAME user already owns
is returned unchanged", `web_registry.py:255-259`, 287-291), and the READY path
re-writes the record via `_persist_site_record`, resetting `created_at`/`expires_at`
(90-day clock reset, `web_build_flow.py:715-716`). **Update = call the SAME
`POST /api/v1/web/deploy` with the same `repo` (and the recorded `slug` if we want
to be explicit).** No parallel update endpoint is needed (PRD §6 / guardrail 4).

## 6. Per-user isolation (PRD §5) — verified

`/web/sites` reads ONLY the caller's segment (`list_for_user`, `web_registry.py:355-369`)
keyed by `_require_user_id(request)` (JWT `sub`). On-disk `user_id` is re-checked per
record (line 366) so a moved/tampered file can't leak. The client never sees another
user's sites — no extra client-side filtering required.

## 7. Consequences for the remaining tracker tasks

- **T-D1a → SKIP / no-op.** Its precondition ("§2 finds no repo identity") is false.
  The next iter should mark it appropriately (it is conditional in the tracker text;
  it requires no implementation). The record already carries `repo` + `gitProvider`
  + `ref`.
- **T-D2:** Client model fields = the §2 JSON shape above (camelCase, epoch-seconds
  floats, no `status`). Join = `record.repo == fullName`. Unit tests: match /
  no-match / expired (`expiresAt` past now) / wrong-owner (server never returns it,
  so "not in list" == no-match — there is no client-side owner filter to test).
- **T-D3:** `webInstalledUrlProvider` (`web_build_service.dart:413-414`, currently
  `StateProvider.family<String?,String>((ref,repo)=>null)`) becomes derived:
  `deployedSiteForRepo(fullName)?.url`, with the in-session optimistic set kept on
  top so the button flips instantly before the cache refetch.
- **T-D4/D5/D6:** Drive button states + Update + metadata off `deployedSiteForRepo`
  and the fields above (`url`, `createdAt`→deployed-at, `expiresAt`→expires-in).

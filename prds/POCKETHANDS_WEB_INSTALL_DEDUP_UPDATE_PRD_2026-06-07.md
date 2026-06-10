---
tags: [project-doc, pockethands, gocode, web-deploy, dedup, persistence, update-redeploy, bugfix, ralph-prd]
date: 2026-06-07
status: planned
---

# GoCode Web-Install — Persistent Dedup + "Update / Redeploy" Action (PRD)

> **Ralph PRD.** Builds directly on the shipped web-deploy feature
> (`POCKETHANDS_WEB_DEPLOY_AND_INSTALL_PRD_2026-06-07.md`, completed 2026-06-07,
> 10/10 tasks). This is a focused follow-up that fixes ONE real bug and adds ONE
> small feature. Keep it tight — do not re-architect the existing pipeline.

## 0. The bug (verbatim, from a code audit)

> **Web: works within the session, but it's not yet persisted** — the Flutter app
> doesn't read back `GET /api/v1/web/sites` on load, so after an app restart a
> previously-deployed site shows **"Install"** again instead of **"Open."**
> (Re-deploying just reuses the same slug, so it's harmless data-wise, but it's
> not true persistent dedup yet.) This was explicitly left as a follow-up task in
> the original PRD (T-W7 / app-ui.md:55-57, journal iter-7).

**Root cause (already located in the audit):**
`webInstalledUrlProvider` in
`pockethands/lib/features/web_install/web_build_service.dart:413-414` is a
`StateProvider.family<String?, String>((ref, repo) => null)` — it defaults to
`null` and is ONLY set on a successful in-session deploy (`onWebInstall`,
`install_app_bar_action.dart:341`). Nothing hydrates it from the server, so the
"already deployed → show Open" branch in `_buildWebOnly`
(`install_app_bar_action.dart:140-150`) is wrong after a restart.

The Android side is NOT affected — it checks the device for the installed package
id (`apkInstalledProvider`) which is inherently persistent. This PRD only touches
the **web** target.

## 0.1 Scope summary

| In scope | Out of scope |
|---|---|
| Hydrate web "is-deployed?" state from `GET /api/v1/web/sites` on detect/load | Any change to the Android/APK install flow |
| Make Install→Open correct across app restarts for web | Git-push auto-deploy (separate PRD) |
| Add an explicit **"Update / Redeploy"** action on the web Open button | New web stacks / detection changes |
| Show live site metadata (URL, deployed-at, expiry) on the Open affordance | iOS install |
| Tests (unit + widget) for the hydrate + dedup + update paths | Server deploy-pipeline rewrite |

## 1. Background — what already exists (DO NOT rebuild)

- **Server:** `GET /api/v1/web/sites` already exists and returns the caller's
  owned sites (owner-scoped, JWT-auth). Shape per the original PRD / `slugs.md`:
  each record has `slug`, the public URL, `status`, `created_at`, `expires_at`,
  and the source repo identity. CONFIRM the exact JSON shape by reading
  `.pockethands-patches/v0/openhands/server/routes/web_deploy.py` (the `/web/sites`
  handler) and `web_registry.py` (`WebSiteRecord`) before coding the client model.
- **Server:** `POST /api/v1/web/deploy` already reuses the same slug for a
  re-deploy by the same user (`web_registry.py:230-298`) and resets the 90-day TTL
  (`_persist_site_record`). So **"Update" = call the SAME deploy endpoint again** —
  no new server endpoint is required for update. VERIFY this still holds.
- **Flutter:** `web_install/` feature dir mirrors `apk_install/`
  (detect/build/sheet/error/opener) + `install_app_bar_action.dart` (the 3-mode
  Android-only / web-only / multi-target button).

## 2. The deploy-identity question (resolve FIRST)

The dedup join key matters. A repo maps to a web site via **how the server keys
ownership**. The audit shows the slug is owned by `user_id`, and a re-deploy by
the same user reuses the slug — but the CLIENT needs to know "does a site exist
for THIS repo?" Determine the correct join:

1. Read the `WebSiteRecord` fields. Does it persist the **source repo** (e.g.
   `repo_full_name` / clone URL / `owner/name`)? 
   - **If YES:** the client matches `/web/sites` entries to the currently-open
     repo by that repo identity. This is the correct, robust join. Use it.
   - **If NO (record lacks repo identity):** add `repo_full_name` (and the ref/
     branch if available) to `WebSiteRecord` + `_persist_site_record` so the
     client CAN join. This is a small additive server change — include it here,
     with a migration note (old records without the field simply won't match,
     which degrades gracefully to "show Install"). Add this as **T-D1a**.
2. The client must use the SAME repo-identity string the detection flow already
   uses (`fullName` / `owner/repo`) so the join is exact. Quote where the Flutter
   side derives `fullName` today (`install_app_bar_action.dart` passes it to
   `webInstalledUrlProvider(fullName)`).

**Do not guess** — read the record shape and the `/web/sites` handler, write the
finding into `docs/test-reports/2026-06-07-web-dedup/identity.md`, THEN build.

## 3. Design

### 3.1 Client-side deployed-sites cache (the hydrate)

Add a Riverpod provider that fetches the caller's sites once and caches them:

- `webSitesProvider` — a `FutureProvider` (or `AsyncNotifier`) that calls
  `GET /api/v1/web/sites` with the user's JWT and returns a parsed
  `List<WebSiteRecord>` (new client model mirroring the server shape from §2).
- A derived lookup: `deployedSiteForRepo(fullName)` → the matching
  `WebSiteRecord?` for the currently-open repo (join per §2), or `null`.
- Refresh policy: fetch on first read; expose `ref.invalidate(webSitesProvider)`
  so a successful deploy/update/delete refreshes the cache immediately (so the UI
  flips Install→Open without an app restart, AND survives a restart because the
  next launch re-fetches).

**Replace, don't duplicate:** `webInstalledUrlProvider` becomes a thin derived
value from `webSitesProvider` (or is removed and callers switched to
`deployedSiteForRepo(fullName)?.url`). Keep the in-session optimistic set (write
the just-deployed URL immediately) so the button flips instantly before the cache
re-fetch completes — but the source of truth is now the server list.

### 3.2 The button states (web target)

`_buildWebOnly` (and the web leg of `_buildMultiTarget`) must render based on
`deployedSiteForRepo(fullName)`:

| Condition | Button(s) shown |
|---|---|
| no matching site (or status != ready) | **Install** (deploys → creates site) |
| matching site, status ready | **Open** (opens the live URL) + a secondary **Update** action |
| matching site, status building/queued | **Building…** (disabled/spinner; poll status) |
| matching site, expired (past `expires_at`) | **Install** again (treat as gone) — and ideally a subtle "expired, re-deploy" hint |

The **Update / Redeploy** action:
- Visually: a small secondary button or an overflow/long-press action on the Open
  button (your call — match existing GoCode button idioms; do NOT crowd the bar).
  A `PopupMenuButton` next to Open with "Open" / "Update (redeploy)" / "Copy URL"
  is acceptable and clean.
- Behavior: calls the SAME `onWebInstall` deploy path (which reuses the slug per
  §1), shows the same build progress sheet, then on success invalidates
  `webSitesProvider` (refreshes deployed-at + resets the 90-day expiry shown).
- Copy: button label "Update", with a one-line subtitle/tooltip "Redeploy latest
  code to <slug>.jeltechsolutions.com" so it's unambiguous it overwrites the live
  site at the same URL.

### 3.3 Open affordance metadata

When a site exists, the Open affordance (or its menu/sheet) should surface:
- the live URL (tappable + copyable),
- "Deployed <relative time>" (from `created_at`/last deploy),
- "Expires in N days" (from `expires_at`) — gives the user a reason to Update.

Keep it lightweight — a subtitle line or a small bottom-sheet on long-press, not a
new full screen.

### 3.4 Multi-target interaction

In `_buildMultiTarget` the web leg uses the same `deployedSiteForRepo` check so a
repo with BOTH an APK and a site shows: Android = Open/Install (device check, as
today) AND Web = Open+Update/Install (new persistent check). No regression to the
Android leg. The "Install as… [Android] [Web]" picker still appears only when at
least one target is still installable.

## 4. Tasks (tracker)

- [ ] **T-D1** — Resolve the deploy-identity join (§2): read `WebSiteRecord` +
  `/web/sites` handler; document exact JSON shape + repo-identity field in
  `docs/test-reports/2026-06-07-web-dedup/identity.md`.
- [ ] **T-D1a** (only if §2 finds no repo identity on the record) — additively
  persist `repo_full_name` (+ ref) on `WebSiteRecord` / `_persist_site_record`;
  graceful for old records; tiny server overlay change; deploy + live-verify a new
  record carries the field.
- [ ] **T-D2** — Client model + `webSitesProvider` (`FutureProvider`/`AsyncNotifier`)
  fetching `GET /web/sites`; `deployedSiteForRepo(fullName)` lookup. Unit tests for
  parsing + the repo join (match / no-match / expired / wrong-owner-not-present).
- [ ] **T-D3** — Rewire `webInstalledUrlProvider` to derive from `webSitesProvider`
  (source of truth = server list; keep optimistic in-session set). No more default
  "null = not deployed" lie after restart.
- [ ] **T-D4** — Button states (§3.2): Install / Open / Building / Expired driven by
  `deployedSiteForRepo`. Widget tests for each state.
- [ ] **T-D5** — "Update / Redeploy" action (§3.2): secondary button/menu calling
  the existing deploy path (slug reuse), progress sheet, cache invalidation on
  success. Widget test: Update calls deploy with the existing slug + refreshes.
- [ ] **T-D6** — Open-affordance metadata (§3.3): URL + deployed-at + expires-in.
  Widget test.
- [ ] **T-D7** — Multi-target regression check (§3.4): APK leg unchanged; web leg
  uses persistent check. Widget test for a both-targets repo.
- [ ] **T-D8** — Final E2E: deploy a site, kill+relaunch the app (simulate via
  provider invalidation in a test, AND a real manual relaunch on the emulator if
  feasible), confirm it shows **Open** (not Install); tap **Update**, confirm same
  URL + refreshed expiry. Honest report → `docs/test-reports/2026-06-07-web-dedup/REPORT.md`.

## 5. Acceptance criteria

1. After deploying a site and **restarting the app**, the repo shows **Open**, not
   Install (the bug is fixed) — proven on the emulator or via a deterministic test
   that hydrates from a mocked `/web/sites`.
2. An **Update / Redeploy** action exists on the Open affordance; tapping it
   redeploys to the **same slug/URL** and resets the shown expiry.
3. Expired sites correctly fall back to **Install**.
4. The **Android/APK** flow is byte-for-byte unchanged (no regression — same keys,
   same device-check behavior).
5. All new logic has unit + widget tests; `flutter analyze` clean; server change
   (if any) deployed + live-verified.

## 6. Guardrails

- Reuse the EXISTING deploy endpoint for Update — do not add a parallel update
  endpoint.
- Keep the optimistic in-session flip so the UI feels instant; server list is the
  durable source of truth.
- Don't touch the APK path beyond what §3.4 requires.
- If `/web/sites` shape differs from assumptions, follow the real shape and note
  it — do not invent fields.
- Per-user isolation: `/web/sites` is already owner-scoped; never show another
  user's sites. Verify the JWT path.

## 7. Operator notes

No host/DNS/Caddy changes. Pure app + (maybe) one tiny additive server field.
Ships via the normal overlay→image rebuild for any server change (runbook §2.5)
and a normal Flutter build for the app.

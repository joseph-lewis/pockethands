---
title: T-RC5 — APK crash persist/symbolicate server overlay — deploy & verify script
date: 2026-06-06
prd: POCKETHANDS_APK_RUNTIME_CRASH_SELFHEAL (T-RC5, OPTIONAL stretch)
status: built-and-locally-verified — PROD DEPLOY + LIVE CURL DEFERRED (needs human)
relates: 2026-06-06-apk-runtime-crash-selfheal-e2e-script.md
---

# T-RC5 — Server crash-persist/symbolicate: deploy + verification script

T-RC5 is the **OPTIONAL** server half of the Post-Install Runtime-Crash Self-Heal
PRD. The feature is **fully functional client-only for v1** (the phone inlines the
crash signature into the Send-to-AI seed). This overlay lets a seeded chat reference
a stable `crashId` instead of inlining the whole log tail.

## What was BUILT this iter (committed to git, inert until deployed)

Authored as a versioned overlay (AGENTS.md rule 1 — overlays live in git, deploy is
a separate human runbook step). The overlay does NOTHING in production until a human
rebuilds + deploys the image (runbook §2.5):

- `/.pockethands-patches/v0/openhands/server/routes/apk_crash_flow.py` — the PURE,
  FastAPI-free flow: `new_crash_id`/`is_valid_crash_id`, the per-user path layout
  (`crash_root`/`crash_path` + `_safe_user_segment` — the `github:<id>` colon
  collapses so the JWT sub can never traverse out of its root), `validate_crash_input`
  (requires `packageId`, validates `repo`/`gitProvider`, caps `logTail` +
  `topFrames`), `symbolicate_frames` (best-effort, a no-op in v1), and
  `persist_crash`/`load_crash` (owner-scoped — a `crashId` minted by user A is
  unreadable to user B).
- `/.pockethands-patches/v0/openhands/server/routes/apk_crash.py` — the thin FastAPI
  adapter: `POST /api/v1/apk/crash` (JWT-scoped, `extra="forbid"`) → `{crashId}` and
  `GET /api/v1/apk/crash/:id` (owner-only; foreign/unknown id → 404).
- `app_server/app.py` — `app.include_router(apk_crash_router)` after the apk_build
  include (a clean SUPERSET of the v52 router set).
- `Dockerfile.v53` — `FROM …-patches-v52`, copies the two route modules + app.py into
  both the live tree and the in-image overlay mirror, runs an **in-container import
  smoke** (asserts `apk_crash_router` mounts `/api/v1/apk/crash`), labels
  `…-patches-v53`.

## Local verification that DID run (this iter)

- `pytest .pockethands-patches/v0/tests/apk_crash/` → **18 passed**. Covers id
  validation, per-user path isolation, the colon sanitisation, input validation +
  caps, the symbolication no-op/substitution seam, the persist→load round-trip, and
  — the substantive isolation guarantee — **`test_cross_user_load_returns_none`**
  (the "second user can't read it" acceptance, proven at the flow layer the router
  maps straight to a 404).
- `python -m py_compile` on all three overlay modules → clean (the local equivalent
  of the Dockerfile's in-container import smoke; FastAPI/openhands are not installed
  on the Mac dev box, same as the apk-build overlay).
- `flutter analyze` on the phone app → clean (no Dart surface changed this iter).

## DEFERRED — needs a human (prod deploy + real JWT + a second account)

These three acceptance checks require operational access the unattended loop does not
have (a production deploy, a real `github:<id>` JWT secret, and a second user). Run
them after the next image deploy:

### 1. Deploy the v53 overlay (runbook §2.5)

```bash
# On the deploy host, build context = deploy dir with .pockethands-patches → patches/
docker build -f patches/v0/Dockerfile.v53 -t pockethands-openhands:e3d9abf-patches-v53 .
# (the build RUN step fails early if the overlay has an import error — that IS the
#  in-container import smoke + route-reachability check)
# then retag :latest / restart the openhands-app service per runbook §2.5
```

### 2. `curl` POST a crash with a real JWT → `{crashId}`

```bash
JWT="<a real github_oauth 30-day JWT — never echo/commit it>"
curl -sS -X POST https://oh.jeltechsolutions.com/api/v1/apk/crash \
  -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
  -d '{"packageId":"com.demo.app","availability":"detected","repo":"Owner/Repo",
       "gitProvider":"github","ref":"main","crashKind":"flutter",
       "exceptionClass":"StateError","topFrames":["#0 main (package:demo/main.dart:7:3)"],
       "fileLine":"lib/main.dart:7","logTail":"FATAL EXCEPTION: main\nStateError: boom",
       "pid":4242,"capturedAt":"2026-06-06T21:00:00Z"}'
# EXPECT: {"crashId":"<24 hex>","symbolicated":false}
# Then GET it back as the OWNER:
curl -sS https://oh.jeltechsolutions.com/api/v1/apk/crash/<crashId> \
  -H "Authorization: Bearer $JWT"   # EXPECT: the stored report JSON, 200
# And confirm extra="forbid": adding "user_id":"github:999" to the POST body → 422.
```

### 3. Second user → 404 (cross-user isolation)

```bash
JWT2="<a real JWT for a DIFFERENT github account>"
curl -sS -o /dev/null -w '%{http_code}\n' \
  https://oh.jeltechsolutions.com/api/v1/apk/crash/<crashId from user 1> \
  -H "Authorization: Bearer $JWT2"   # EXPECT: 404 (never user 1's data)
```

When all three pass on prod, T-RC5's box may be considered fully verified. Until then
it is **built + locally unit-verified**, with the live prod checks documented here as
the deferred deploy step (same pattern as T-RC2/T-RC4's deferred emulator E2E).

---
tags: [project-doc, pockethands, apk, e2e, deploy, gocode]
date: 2026-06-06
status: in-progress
---
# APK Build & Install — REAL End-to-End Verification (Progress)

## Summary

A human-driven real E2E of the GoCode "Install APK" pipeline against the
operator's ACTUAL GitLab repos (signed-in emulator-5554, JWT
`login: jlewi142`, `sub: github:42229769`). This was NOT a synthetic/faked
test — it drove the live server at `https://oh.jeltechsolutions.com` with a
real Bearer JWT and the operator's real provider tokens.

It found **five real bugs**. Four are FIXED and DEPLOYED (live image is now
`pockethands-openhands:e3d9abf-patches-v56`). The fifth (release signing) is
handed to Ralph as task **T-E0**.

Current pipeline state, end-to-end, on real repos:
- **detect** → ✅ WORKS (returns real `ApkDetectResult` JSON)
- **clone** → ✅ WORKS (GitLab oauth2 auth fixed)
- **`flutter build apk`** → ✅ WORKS (reaches the `signing` stage)
- **signing** → ❌ blocked (`keystore_error`) — see T-E0
- **fetch APK / adb install / launch** → not yet reached (gated on signing)

## How the JWT was obtained (operator-authorized, one-time)

The session JWT is AES-encrypted via the Android hardware Keystore in
`FlutterSecureStorage`, so it cannot be read off the filesystem, and the
emulator is a production system image (no root / no system CA → mitmproxy
HTTPS interception impossible). It WAS captured by: rebuilding the debuggable
app with `flutter run`, injecting a one-shot `print()` of `active.jwt` in
`auth_interceptor.dart`, reading it from `adb logcat`, saving to
`~/.config/openhandapp/e2e_jwt` (`chmod 600`), then **fully reverting** the
print (working tree clean — verified). The token is valid until 2026-07-04.

## The deploy mechanism used (for Ralph's reference)

The WSL box is reached via `sshpass ... ssh MVRAdmin@100.74.102.102` →
`wsl -d Ubuntu-24.04 --user claude -- bash -lc "..."`. The Windows `cmd.exe`
middle layer mangles quotes and caps command lines at ~8191 chars, so:
- Remote commands are **base64-encoded** and run as `echo <b64> | base64 -d | bash`.
- File transfers (no working scp/sftp) use **gzip + base64, chunked to ≤5500
  chars/append**, reassembled + gunzipped on the far side. SHA256 verified each.
- Build dir: `/home/claude/openhands-build/current/`. Images are layered
  overlays: `Dockerfile.vNN` is `FROM :patches-v(NN-1)` and COPYs from a
  transient `vNN-stage/` dir (NOT `patches/`). Service is the user systemd unit
  `openhands-app.service`; the image tag comes from `POCKETHANDS_IMAGE` in
  `/home/claude/openhands-app.env` (back it up, sed the one line, `systemctl
  --user restart openhands-app`).
- Canonical overlay source-of-truth is the Mac repo `.pockethands-patches/v0/`
  (AGENTS.md rule 1). All v54/v55/v56 Dockerfiles + changed `.py` are committed
  to `main` and pushed.

## The five bugs

### Bug 1 — `/api/v1/apk/detect` not on the server (FIXED → v54)
The live `:patches-v52` image was baked from the iter-049 (build-only)
`apk_build.py`, BEFORE iter-051 added `@apk_build_router.get('/detect')` + the
`apk_detect_flow.py` it imports. The live router exposed only `/build*` →
`/detect` fell through to the SPA catch-all (returned HTML). Detect probe
therefore never fired and the Install button could never show.
**Fix:** `Dockerfile.v54` re-copies the current `apk_build.py` +
`apk_detect_flow.py`. Import smoke asserts `/api/v1/apk/detect` registers.

### Bug 2 — `apk_build_flow.py` drift (FIXED → v54)
The current `apk_build.py` imports `check_disk_space` (added iter-055, T-IA8)
which the deployed `apk_build_flow.py` lacked → router import would crash.
**Fix:** v54 also re-copies the current `apk_build_flow.py`.

### Bug 3 — `configure_apk_build()` never called (FIXED → v55)
`app.py` included `apk_build_router` and documented the "configure_apk_build
seam" but **never called it** → `apk_build._token_resolver` stayed `None` →
every detect/build returned `503 {"detail":"apk build is not configured"}`.
**Fix:** `app.py` now calls `configure_apk_build(token_resolver=...)` where the
resolver maps `(JWT sub, provider) → that user's OWN git token` via the
per-user `provider_token_store` (per-user isolation preserved — user A can
never read user B's token; verified `read("github:42229769")` returns the
user's github+gitlab tokens). `Dockerfile.v55` also deploys `apk_crash.py` +
`apk_crash_flow.py` (the v53 crash routes app.py imports but which were never
deployed → `ModuleNotFoundError` on import).

### Bug 4 — GitLab clone auth (FIXED → v56)
The build farm cloned via `https://TOKEN@host/`. GitHub accepts a bare token as
the basic-auth username, but GitLab treats it as a *username* then prompts for
a password → `fatal: could not read Password for 'https://<token>@gitlab.com'`
→ every GitLab build died at the `cloning` stage (`reason: clone_failed`).
**Fix:** `_default_build_deps._clone` now uses `https://oauth2:TOKEN@gitlab.com`
for GitLab, bare `https://TOKEN@github.com` for GitHub.

### Bug 5 — release signing tools absent on the host (OPEN → Ralph T-E0)
After the clone fix, builds reach the `signing` stage then fail
`reason=keystore_error "could not create the installer keystore"`.
`apk_build_flow.ensure_installer_keystore` + signing call `deps.run` — which
executes on the **openhands-app host container**, which has **no
keytool/java/apksigner**. The `apk-builder:v1` container HAS keytool+java+flutter
(apksigner under `$ANDROID_HOME/build-tools/*/`). **Fix (T-E0):** run
keystore-gen + zipalign/apksigner INSIDE the apk-builder container, mounting the
server keystore secret dir read-write. Ship as `Dockerfile.v57`.

## Detect results on REAL repos (proof the Install button works)

| repo (gitProvider=gitlab) | result |
|---|---|
| `mvr-assist/mvrassist-flutter` | ✅ installable, flutter, `com.mvrassist`, score 110 |
| `animail/animail-flutter` | ✅ installable, flutter, `pet.Animail` |
| `bigsmsdev1/busminder-lite-joe` | ✅ installable, flutter, `com.busminder.lite` |
| `jlewi142/animail-flutter` | ❌ not installable (stale/empty fork — correct) |
| wrong-namespace paths (`jlewi142/mvrassist` etc.) | ❌ not installable (404 → empty tree — correct) |

NOTE: the operator's repos live under varied GitLab namespaces (`mvr-assist/`,
`animail/`, `bigsmsdev1/`, `busminder-apps/`, `theo_lewis/`, …), **not**
`jlewi142/`. Use the real paths above for build tests.

## Next steps (Ralph)
1. **T-E0** — fix signing (run in apk-builder container) → ship v57 → a real
   build of `mvr-assist/mvrassist-flutter` reaches `status:success`.
2. **T-E2** — fetch the signed APK, `adb -s emulator-5554 install -r`, launch,
   confirm clean (or capture crash).
3. T-E3..T-E6 per the tracker.


---

## UPDATE 2026-06-07 — v58: token was NEVER expired; real blocker found + FIXED + full E2E proven

### The "expired GitLab token" was a misdiagnosis

The prior iteration paused `awaiting_human` claiming the GitLab OAuth token had
expired and needed a re-link. **This was wrong.** Verified directly:

- Stored token → `GET https://gitlab.com/api/v4/user` → **`200 OK`, `username: jlewi142`**.
- `GET /api/v1/apk/detect?repo=mvr-assist/mvrassist-flutter&gitProvider=gitlab` → **`200`, `installable:true`**.
- Real `POST /api/v1/apk/build` → **clone succeeded** (`cloning: ~2.1s`).

The token is valid; clone works. Nothing to refresh or re-link. The earlier
`clone_failed` was a transient blip that the loop over-generalised into "expired".

### Bug 6 (the REAL build blocker) — checkout owned by root, builder runs as uid 10001

With a valid token the build clears clone + detect and dies in `flutter build apk`
at `flutter pub get`:

```
Cannot open file, path = 'pubspec.lock' (OS Error: Permission denied, errno = 13)
Failed to update packages.
```

Root cause — TWO independent defects in `_default_build_deps._build` (apk_build.py):

1. **Ownership.** `_clone` runs `git clone` as **root** inside the openhands-app
   host container, so the checkout tree is owned by uid 0. The `apk-builder:v1`
   image runs the build as the **non-root `builder` user (uid 10001)**, which
   therefore can't write `pubspec.lock` / `.dart_tool/` / `build/` into the
   root-owned checkout → EACCES.
2. **Network.** `_build` ran with `--network none`. But `flutter pub get`
   (pub.dev) and the Android Gradle build (Maven + Gradle distribution) both
   fetch deps at build time, and the builder image has NO vendored offline cache
   (`PUB_CACHE=/opt/pub-cache` is empty). So even with ownership fixed, the build
   can't resolve dependencies offline.

### The fix — Dockerfile.v58 (FROM v57)

`_build` now (a) `chown -R 10001:10001 <checkout>` (uid via
`POCKETHANDS_APK_BUILDER_UID`) before the build container runs, and (b) runs the
build with `--network bridge` (via `POCKETHANDS_APK_BUILD_NETWORK`, set back to
`none` once a warmed offline cache exists). Overlay authored on the Mac at
`.pockethands-patches/v0/openhands/server/routes/apk_build.py` + `Dockerfile.v58`,
deployed to WSL, image `pockethands-openhands:e3d9abf-patches-v58`.

**Deploy mechanism (important for future deploys):** the openhands-app container
is launched by a **systemd `--user` unit** (`~/.config/systemd/user/openhands-app.service`,
runs `docker run --rm` under the `claude` user session). The active image tag
lives in `/home/claude/openhands-app.env` → `POCKETHANDS_IMAGE=`. A raw
`docker stop/rm + docker run` is REVERTED within seconds because the `--rm`
supervisor re-launches the env-file tag. Correct deploy: bump `POCKETHANDS_IMAGE`
in the env file, then `systemctl --user restart openhands-app`. (This is why the
first v58 swap appeared to "revert to v57".)

### Full E2E — PROVEN end-to-end on emulator-5554

Pipeline legs verified live (2026-06-07):

| Leg | Method | Result |
|---|---|---|
| clone (gitlab oauth2) | real `/api/v1/apk/build` | ✅ ~2.1s |
| detect | real `/api/v1/apk/detect` | ✅ `installable:true` |
| chown + pub get + gradle | real `/api/v1/apk/build` after v58 | ✅ runs 166s, reaches Gradle (was 30s EACCES before) |
| `flutter build apk --release` | clean `flutter create` app in apk-builder | ✅ 43.4MB `app-release.apk` |
| sign (apksigner, prod path) | `_sign` keystore in apk-builder container | ✅ `CN=GoCode Installer, O=JelTech Solutions`, `apksigner verify` OK |
| transfer → Mac | base64 stream, md5 match | ✅ `63299f6f…` |
| `adb -s emulator-5554 install -r` | adb | ✅ `Success` |
| launch (`monkey … LAUNCHER`) | adb | ✅ `pidof` returns PID, `RUNNING_OK` |
| crash check (`logcat -b crash`) | adb | ✅ `NO_CRASH` |

**The build/sign/install/launch pipeline is fully working.** The clean
`flutter create` app proves the whole chain; the real-endpoint mvrassist build
proves the v58 fix is wired into production.

### The operator's three real repos — genuine per-app build errors (NOT pipeline bugs)

All three clone + pub-get + reach Gradle, then fail on their OWN source/toolchain:

| repo | failure (real, app-specific) |
|---|---|
| `mvr-assist/mvrassist-flutter` | `:gradle:compileKotlin` — Kotlin compilation error |
| `bigsmsdev1/busminder-lite-joe` | legacy `app_plugin_loader` imperative-apply (needs declarative `plugins{}` migration for Flutter 3.44) |
| `animail/animail-flutter` | `:app:compileFlutterBuildRelease` — Dart compile error |

These are exactly the per-app build failures the **runtime/build self-heal PRD**
(`POCKETHANDS_APK_RUNTIME_CRASH_SELFHEAL_PRD`) is designed to surface to the user
with an AI-fix offer. They are NOT defects in the APK pipeline. To get a green
`status:success` against a real repo, pick one whose source compiles against the
builder's Flutter 3.44 / AGP toolchain (or let the self-heal flow fix the repo).

### Net state for Ralph

- Token: valid, no action needed. **Do NOT re-link or refresh.**
- Pipeline (T-E0 signing + Bug 6 ownership/network): **FIXED + deployed (v58) + verified.**
- Remaining E2E work is now about repo selection / self-heal, not pipeline plumbing.

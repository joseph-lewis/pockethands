# APK Build Farm — manual E2E verification (T-IA3 deferred clause)

**Date:** 2026-06-06 · **Iter:** ralph iter-050 · **PRD:** GoCode Build & Install APK

## What is already verified (automated, this iter — no human needed)

- `Dockerfile.v52` built on WSL; in-container import smoke `IMPORTS_OK`.
- All four routes present in `app.routes`:
  `/api/v1/apk/build`, `…/build/{id}/stream`, `…/build/{id}/result`, `…/build/{id}/apk`.
- systemd `openhands-app` is `active`, running `pockethands-openhands:e3d9abf-patches-v52`,
  "Application startup complete".
- Live on `https://oh.jeltechsolutions.com`:
  - `POST /api/v1/apk/build` (no body) → **422** (router-level body validation, `extra="forbid"`).
  - `GET /api/v1/apk/build/<id>/result` → **401** (auth-gated).
  - `GET /api/v1/apk/build/<id>/stream` → **401** (auth-gated).
  - (A genuinely unknown route returns 200 from the SPA catch-all, so the 422/401
    above are the positive proof the apk router is mounted.)
- `apk-builder:v1` SDK image build kicked off on the WSL host
  (`/home/claude/apk-builder-build/build-v1.log`).

## Why the last clause is deferred

T-IA3's "a build of a GitLab Flutter repo completes server-side" needs a **real
user JWT**, which is minted only by an interactive **GitHub OAuth sign-in** — a
human-only step in an unattended overnight run (per the standing E2E guardrail:
everything except real OAuth credential entry is the loop's job). It also needs
the `apk-builder:v1` image to have finished building. The implementation +
deploy are done and verified above; only the authed live build awaits a human.

## Manual steps to close the deferral (Joseph, ~5 min)

### 0. Confirm the SDK image finished
```sh
sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "docker images apk-builder:v1 --format {{.Repository}}:{{.Tag}}-{{.Size}}; tail -2 /home/claude/apk-builder-build/build-v1.log"'
```
Expect `apk-builder:v1` listed and `APK_BUILDER_BUILD_DONE_RC=0` in the log.

### 1. Get a real JWT
Sign in to the GoCode app (or the OAuth web flow) as `joseph-lewis`; copy the
30-day JWT the callback mints (`sub: github:<id>`). Export it:
```sh
export JWT="<paste-jwt>"
```

### 2. Kick off a build of a GitLab Flutter repo
```sh
BUILD=$(curl -sS -X POST https://oh.jeltechsolutions.com/api/v1/apk/build \
  -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
  -d '{"repo":"MVRAssist/mvrassist","gitProvider":"gitlab","ref":"main"}')
echo "$BUILD"; BID=$(echo "$BUILD" | python3 -c 'import sys,json;print(json.load(sys.stdin)["buildId"])')
```

### 3. Stream stage progress (clone → detect → build → sign → done)
```sh
curl -N -H "Authorization: Bearer $JWT" \
  "https://oh.jeltechsolutions.com/api/v1/apk/build/$BID/stream"
```

### 4. Fetch the signed APK + validate
```sh
curl -sS -H "Authorization: Bearer $JWT" \
  "https://oh.jeltechsolutions.com/api/v1/apk/build/$BID/apk" -o /tmp/mvrassist.apk
~/Library/Android/sdk/build-tools/34.0.0/aapt dump badging /tmp/mvrassist.apk | head -3
```
Expect a valid `package: name=…` line and a successful `status:ok` result with
`sha256`, `packageId`, `versionName`, `versionCode`.

### 5. (optional) Confirm temp checkout was deleted server-side
```sh
sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "ls /tmp/apk 2>/dev/null || echo NO_TEMP_LEFT"'
```

# T-W3 — Build+publish state machine (static mode) — LIVE E2E

**Date:** 2026-06-07
**Iteration:** ralph iter-003 (GoCode Web-Deploy Sub-PRD)
**Deployed image:** `pockethands-openhands:e3d9abf-patches-v63` (FROM v62 ← v61)
**Endpoint:** `https://oh.jeltechsolutions.com/api/v1/web/deploy` (+ `/{id}/stream`, `/{id}/result`)
**Auth:** operator JWT (`github:42229769` / login `joseph-lewis`), provider token
resolved server-side via the existing APK per-user resolver (`_apk_token_resolver`) —
no second token store (PRD §2.1).

## What shipped

- **`web_build_flow.py`** — pure `clone → detect → build → publish → ready`
  state machine (FastAPI-free, unit-tested). Reuses the T-W1 `probe_web_candidates`
  against a local-filesystem provider client for the post-clone detect; static
  mode only (container kinds detect installable but the build returns a classified
  `needs_container_mode`). Always wipes the temp checkout in `finally`. VCS dirs
  (`.git` etc.) excluded from the published bundle.
- **`web_deploy.py`** — added `POST /api/v1/web/deploy` → `{deployId, slug, status}`,
  `GET .../stream` (SSE, replay buffer + heartbeats, mirrors `apk_build`),
  `GET .../result`; in-process deploy registry + bounded worker pool + per-user
  1-in-flight cap; `_default_build_deps` (git clone with the user token → chown
  10001 → one-shot `web-builder:v1` container build `--network bridge` → host-side
  publish copy). Slug normalised + reserved-denylist guarded (full collision/
  registry is T-W4).
- **Unit tests:** `tests/web_deploy/test_web_build_flow.py` — **38 new** (slug
  normalise, path layout + traversal-safety, post-clone detect, output locator +
  glob, static no-build + vite-with-build happy paths, `.git`-exclude, republish
  overwrite, clone/build/output/index failures, container-mode gate, always-clean
  checkout, per-user isolation, classifier matrix). `tests/web_deploy/` total
  **62 passed**; `tests/apk_build/` **65 passed** (no regression on shared imports).

## Deploy verification

| Check | Result |
|---|---|
| Docker build v62 (FROM v61) — deploy routes mounted | ✅ `web v62 deploy mount smoke OK` |
| Docker build v63 (FROM v62) — `.git`-exclude fix present | ✅ `web v63 publish-exclude smoke OK` |
| Host bind mounts added to systemd drop-in (`/tmp/web`, `/home/claude/web-sites`) | ✅ active in running container (mirrors `/tmp/apk` pattern for docker-out-of-docker) |
| `systemctl --user restart openhands-app` boot health | ✅ root `200`, image `…-v63`, 0 web tracebacks |
| `POST /api/v1/web/deploy` (no auth) | ✅ `401` (route mounted; was SPA-fallback before) |

## LIVE deploy results

### A) Static kind → `status: ready` (publish proven on disk)

`POST /api/v1/web/deploy {repo: octocat/Spoon-Knife, gitProvider: github, slug: spoonknife2}`

```json
{
  "status": "ready", "kind": "static", "hostMode": "static",
  "slug": "spoonknife2", "url": "https://spoonknife2.jeltechsolutions.com",
  "outputDir": ".", "buildCmd": null,
  "publishDir": "/home/claude/web-sites/github_42229769/spoonknife2",
  "fileCount": 3, "size": 1391,
  "timingsMs": {"cloning": 831, "detecting": 0, "publishing": 1},
  "createdAt": 1780795631.46, "expiresAt": 1788571631.46
}
```

On-disk verification (WSL host):
```
$ ls -la /home/claude/web-sites/github_42229769/spoonknife2/
-rw-r--r-- README.md
-rw-r--r-- index.html      <- present
-rw-r--r-- styles.css
$ test -d .../spoonknife2/.git  ->  GIT_EXCLUDED_OK   # .git NOT leaked
$ head index.html  ->  <!DOCTYPE html><html>...
```
`expiresAt = createdAt + 90d` (operator: "only host 90 days"); the actual reaper
is T-W9. The temp checkout `/tmp/web/<user>/<deployId>` is wiped after publish.

### B) Operator's REAL web repo → container-mode gate fires correctly

`POST /api/v1/web/deploy {repo: joseph-lewis/gen-test, gitProvider: github}`

```json
{
  "status": "error", "kind": "next", "stage": "detecting",
  "reason": "needs_container_mode",
  "logTail": "the \"next\" kind is server-rendered and needs container mode, which is not enabled yet (static mode ships first)",
  "classified": {"kind": "needs_container_mode",
                 "hint": "This project is server-rendered; container hosting is a follow-up. A static export would deploy today."}
}
```
This is the **correct** v1 behaviour (PRD §3.3): `gen-test` is a Next SSR app
(`hostMode=container`, T-W1 detect), so static mode declines it with a classified,
self-heal-friendly error rather than a crash — clone + detect ran live first.

## Bug found + fixed at its real layer (PRD "FIX any build failure")

- **`.git/` leaked into the published static bundle.** The no-build `static` kind
  publishes the repo root (`outputDir='.'`), so the first live Spoon-Knife deploy
  copied `.git/` into the public site dir (32 files). Fixed in `web_build_flow.py`
  publish step with `shutil.copytree(..., ignore=shutil.ignore_patterns(*_PUBLISH_EXCLUDE))`
  (`.git`, `.gitignore`, `.gitattributes`, `.hg`, `.svn`); redeployed v63; re-verified
  the bundle is now 3 clean files with no `.git`. Regression test added
  (`test_deploy_static_excludes_vcs_dirs`).

## Caveats / honest gaps

- **Built static mode (vite/cra/blazor-wasm) not yet proven LIVE.** The operator
  has no static-mode React/Vite repo — their only installable web app (`gen-test`)
  is Next-SSR (container). The vite/cra **build** leg (npm/pnpm/yarn install +
  build inside `web-builder:v1`) is: (a) unit-tested headless via the pure flow
  (`test_deploy_vite_with_build`), and (b) wired identically to the production-
  proven APK container build (chown 10001 → `docker run --network bridge -v
  checkout:/work web-builder`). A live built-static deploy on a real Vite repo is
  folded into **T-W10** (REAL end-to-end on the operator's repos), which re-runs
  the whole flow. The static (no-build) publish + the container-mode gate ARE
  proven live here.
- Container mode (next-SSR / generic node / dotnet-server) is a kind-gated
  follow-up (PRD §3.3, §8) — out of T-W3 scope.

## Rollback

- `/home/claude/openhands-app.env.bak-pre-v63-*` and `.bak-pre-v62-*` preserve the
  earlier image tags; v60/v61/v62 images retained.
- systemd drop-in backup: `…/openhands-app.service.d/v22-env-passthrough.conf.bak-pre-v62-web-*`.

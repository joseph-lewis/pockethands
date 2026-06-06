# apk-builder — server-side APK build image

Disposable, non-root, resource-capped Docker image that the GoCode server uses to
build a **release Android APK** from a cloned user repo (GoCode "Install" feature,
PRD §3.1). One image, built once, versioned `apk-builder:vN`, cached on the host.

This is **not** an mcp-catalog entry — see the header comment in `Dockerfile` for
why (catalog validator forbids the disk/privileges a release build needs).

## What's inside (all PINNED)

| Tool | Pinned version | Notes |
|---|---|---|
| JDK | `eclipse-temurin:17.0.13_11-jdk-jammy` | base image |
| Android cmdline-tools | `11076708` (11.0) | `sdkmanager` |
| Android platform | `android-34` | compileSdk 34 |
| Android build-tools | `34.0.0` | `aapt`, `apksigner`, … |
| Gradle (system fallback) | `8.7` | repos with `./gradlew` use the wrapper |
| Flutter | `3.44.1` (stable) | matches local dev tooling (PRD §1.3) |

All SDK licenses are accepted at build time (`yes | sdkmanager --licenses`) so no
build ever stalls on an interactive prompt. The container runs as **uid 10001
(non-root)** with `/workspace` as the bind-mount point for the per-user checkout.

To bump any version, edit the matching `ARG` in `Dockerfile` and rebuild a new
`apk-builder:vN` (never reuse a tag — see runbook §2.5 deploy discipline).

## Build (on the WSL host — multi-GB, build once and cache)

```bash
docker build -t apk-builder:v1 builds/apk-builder/
```

> The image is multi-GB (Android SDK + Flutter + JDK). Build it on the deploy
> (WSL) host where the GoCode server runs, not on a dev laptop — see PRD §1.3 /
> §3.1. The first build downloads the SDK, Flutter, and the Dart engine.

## Smoke verification (T-IA1 acceptance — run on the WSL host)

```bash
# 1. toolchain present
docker run --rm apk-builder:v1 bash -lc 'flutter --version'
docker run --rm apk-builder:v1 bash -lc 'sdkmanager --list | head -40'

# 2. build a trivial Flutter app to an APK end-to-end (non-root, offline-ish)
docker run --rm apk-builder:v1 bash -lc '
  cd /workspace &&
  flutter create demo &&
  cd demo &&
  flutter build apk --release &&
  ls -lh build/app/outputs/flutter-apk/app-release.apk'
```

Pass criteria: `flutter --version` prints `3.44.1`, `sdkmanager --list` shows the
installed `platforms;android-34` + `build-tools;34.0.0`, and the demo build emits
a non-empty `app-release.apk`.

### Record on first successful build (fill in after the WSL smoke run)

| Metric | Value |
|---|---|
| Image size (`docker images apk-builder:v1`) | _TBD on WSL host_ |
| First-build time (cold cache, `flutter create demo` → APK) | _TBD on WSL host_ |

> The WSL-host `docker build` + smoke run is the live verification step; the
> Dockerfile itself is validated locally with `docker build --check` (BuildKit
> lint, no multi-GB build) during the iteration that authored it.

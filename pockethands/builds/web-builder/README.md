# web-builder — server-side web build image

Disposable, non-root, resource-capped Docker image that the GoCode server uses to
build a **publishable web bundle** from a cloned user repo (GoCode "Install → Web"
feature, PRD §3.2). One image, built once, versioned `web-builder:vN`, cached on
the host.

This is **not** an mcp-catalog entry — same rationale as `apk-builder`: the
catalog validator forbids the disk/privileges a multi-toolchain build needs.

## What's inside (all PINNED)

| Tool | Pinned version | Notes |
|---|---|---|
| Node.js | `node:22.11.0-bookworm` | base image, LTS "Jod" |
| pnpm | `9.12.3` (via Corepack) | repos with `packageManager` field win per-repo |
| yarn | `1.22.22` (via Corepack) | classic default for broad repo compatibility |
| .NET SDK | `8.0.404` | Blazor-WASM `dotnet publish -c Release` |

> **No baked static server.** The build container only *builds* — the produced
> `outputDir` is copied out and served by the app server's `web_host.py`
> (PRD §3.3). A global `npm install -g serve` was intentionally dropped: it
> reliably wedges this host's intermittently-flaky WSL→registry networking, which
> would make the image non-reproducible. If an ad-hoc local serve is ever needed,
> Node LTS provides it on demand via `npx serve`. See
> `docs/test-reports/2026-06-07-web-deploy-e2e/builder.md` + the guardrail lesson.

Corepack is enabled so any repo that pins its own `packageManager` (pnpm/yarn
version) is honoured at build time; the versions above are the activated defaults
for repos that don't pin. The container runs as **uid 10001 (non-root)** with
`/workspace` as the bind-mount point for the per-user checkout.

To bump any version, edit the matching `ARG` in `Dockerfile` and rebuild a new
`web-builder:vN` (never reuse a tag — see runbook §2.5 deploy discipline).

## Build (on the WSL host — multi-GB, build once and cache)

```bash
docker build -t web-builder:v1 builds/web-builder/
```

> Build it on the deploy (WSL) host where the GoCode server runs, not on a dev
> laptop — see PRD §3.2. The first build downloads Node deps + the .NET 8 SDK.

## Smoke verification (T-W2 acceptance — run on the WSL host)

```bash
docker run --rm web-builder:v1 bash -lc 'node -v; pnpm -v; yarn -v; dotnet --version'
```

Pass criteria: all four version strings print — `node` is `v22.11.0`, `pnpm`
`9.12.3`, `yarn` `1.22.22`, and `dotnet --version` reports `8.0.404`.

### Recorded on first successful build

See `docs/test-reports/2026-06-07-web-deploy-e2e/builder.md` for the image size,
build time, and captured version output from the live WSL-host build.

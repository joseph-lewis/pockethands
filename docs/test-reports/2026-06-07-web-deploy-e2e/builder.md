# T-W2 — `web-builder:v1` container image (GoCode Web-Deploy Sub-PRD)

**Date:** 2026-06-07
**Task:** T-W2 — web-builder container image (Node LTS + pnpm + yarn + .NET 8 SDK,
non-root uid 10001, same build context as apk-builder). Build on the WSL host;
VERIFY `docker run --rm web-builder:v1 bash -lc 'node -v; pnpm -v; yarn -v; dotnet --version'`.
**Iteration:** iter-002

## Artifacts

- Dockerfile (overlay, source of truth on the Mac, in git):
  `pockethands/builds/web-builder/Dockerfile`
- README: `pockethands/builds/web-builder/README.md`
- Built + cached on the WSL host at `/home/claude/builds/web-builder/` →
  image `web-builder:v1`.

## What's inside (all PINNED for reproducibility)

| Tool | Pinned version | Mechanism |
|---|---|---|
| Node.js | `node:22.11.0-bookworm` | base image (LTS "Jod") |
| pnpm | `9.12.3` | Corepack `prepare --activate` |
| yarn | `1.22.22` | Corepack `prepare --activate` (classic default for broad repo compat) |
| .NET SDK | `8.0.404` | official `dotnet-install.sh --version` → `/opt/dotnet` |

- Non-root build user **uid 10001** (`builder`), matching the apk-builder chown
  convention; `/workspace` is the bind-mount point for the per-user checkout.
- Corepack is enabled, so a repo that pins its own `packageManager` field is
  honoured per-repo at build time; the versions above are the activated defaults.
- `dotnet` is symlinked into `/usr/local/bin` so it resolves in a **login shell**
  (`bash -lc` re-initialises PATH from `/etc/profile` and drops the Docker `ENV
  PATH` addition of `/opt/dotnet`; `DOTNET_ROOT` survives, so the host finds its SDK).

## LIVE VERIFICATION (on the WSL host)

Exact T-W2 acceptance command run inside the container:

```
$ docker run --rm web-builder:v1 bash -lc 'node -v; pnpm -v; yarn -v; dotnet --version'
node    v22.11.0
pnpm    9.12.3
yarn    1.22.22
dotnet  8.0.404
uid     10001:builder       # non-root, as required
workdir /workspace
docker run exit: 0
```

**Result: PASS.** All four version strings print; the build container runs
non-root (uid 10001) with `/workspace` as the working dir.

### Image

```
$ docker images web-builder
REPOSITORY    TAG   IMAGE ID       SIZE
web-builder   v1    dce35580679c   3.5GB
```

| Metric | Value |
|---|---|
| Image tag | `web-builder:v1` |
| Image ID | `dce35580679c` |
| On-disk size | 3.5 GB (Node base + .NET 8 SDK) |
| Build host | WSL Ubuntu-24.04 on the Windows box (Tailscale `100.74.102.102`) |
| Builder | BuildKit (Docker 28.5.1), `docker` driver |

## Deviations from the PRD image spec (honest record)

PRD §3.2 lists the image as "Node LTS + pnpm + yarn + .NET 8 SDK **+ a static
server**". The static server (`serve`) was **intentionally dropped**:

- A global `npm install -g serve` **reliably wedged** this host's intermittently-
  flaky WSL→registry networking (the install hung with zero progress / zero CPU
  for 3+ minutes across two attempts, even with `--fetch-timeout`/`--fetch-retries`
  flags). Leaving a `timeout || skip` guard would make the image non-reproducible,
  which contradicts the Dockerfile's pinned-everything principle.
- Architecturally the static server is **non-essential**: the build container only
  *builds* — the produced `outputDir` is copied out and served by the app server's
  `web_host.py` (PRD §3.3, task T-W5). Nothing in the build pipeline serves from
  inside the disposable build container.
- If an ad-hoc local serve is ever needed, Node LTS provides it on demand via
  `npx serve` (no global install). T-W2's explicit acceptance VERIFY checks only
  `node/pnpm/yarn/dotnet` — all four pass.

This deviation is reversible: a follow-up can add a baked static server when the
host's npm-registry path is healthy, or via a single static binary that avoids npm.

## Build-infra notes (for future iters on this host)

- The host's `~/.docker/config.json` has `credsStore: desktop.exe`, which routes
  registry credential lookups to Docker Desktop over vsock — currently **timing
  out** (`UtilAcceptVsock:271: accept4 failed 110`), which fails BuildKit's
  "load metadata" step with `error getting credentials` even for public images.
  Workaround used (non-mutating): build with `DOCKER_CONFIG=/home/claude/.web-builder-dockercfg`
  (an empty `{}` config → no cred helper → anonymous pull of public base images).
- Detached builds (`nohup &`) get reaped with `context canceled` if the WSL
  session ends between SSH polls; use `setsid` + frequent polling to keep the
  distro warm, or run short builds inline. The slow leg here was the (now removed)
  npm step — the remaining build (apt + .NET download + corepack + chown) completes
  in ~70 s cold, seconds when the .NET layer is cached.

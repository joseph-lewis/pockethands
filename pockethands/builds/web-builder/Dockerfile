# web-builder — server-side one-shot WEB build container (GoCode "Install → Web" feature)
#
# Purpose (PRD §3.2): clone a user's GitHub/GitLab web repo and build it to a
# publishable static bundle — `npm/pnpm/yarn … run build` for Node web apps
# (Vite/CRA/Next-export), `dotnet publish` for Blazor-WASM, or publish-as-is for a
# static HTML site — then the container is destroyed. Launched as a disposable,
# resource-capped, NON-ROOT container per build (mirrors apk-builder /
# docker_sandbox_service.containers.run), one build at a time, `--network bridge`
# so the package manager can fetch deps.
#
# Deliberately NOT an mcp-catalog entry (same rationale as apk-builder): the
# catalog validator forbids the disk footprint a multi-toolchain build wants, and
# is meant for long-running MCP servers. This image is built once, versioned
# `web-builder:vN`, and cached on the host (Node + .NET 8 SDK = multi-GB).
#
# EVERY external version is PINNED (no `:latest` image tags, explicit tool
# versions) so a rebuild is reproducible. To bump any tool, change the ARG below
# and rebuild a new `web-builder:vN`.

# ---- base: Node.js 22 LTS ("Jod") on Debian bookworm, pinned patch ----
# Debian bookworm base makes the .NET 8 SDK install clean (glibc, libicu present).
FROM node:22.11.0-bookworm

# Single place to pin/bump every external dependency.
#   - PNPM_VERSION / YARN_VERSION are activated via Corepack (Node-bundled); a repo
#     with its own `packageManager` field still wins (Corepack honours it per-repo).
#     YARN defaults to classic 1.x for the broadest compatibility with arbitrary
#     repos that just run `yarn install` with no pinned packageManager.
#   - DOTNET_SDK_VERSION 8.0.x for Blazor-WASM (`dotnet publish -c Release`).
# Static-server note: the build container only BUILDS — the produced outputDir is
# copied out and served by the app server's `web_host.py` (PRD §3.3), so NO static
# server is baked into this image. If an ad-hoc local serve is ever needed, Node
# LTS provides it on demand via `npx serve` (no global install — a global
# `npm install -g serve` was dropped because it reliably wedges this host's
# intermittently-flaky WSL→registry networking, which would make the image
# non-reproducible; see docs/test-reports/.../builder.md + the guardrail lesson).
ARG PNPM_VERSION=9.12.3
ARG YARN_VERSION=1.22.22
ARG DOTNET_SDK_VERSION=8.0.404

ENV DEBIAN_FRONTEND=noninteractive \
    DOTNET_ROOT=/opt/dotnet \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 \
    PNPM_HOME=/opt/pnpm \
    COREPACK_HOME=/opt/corepack \
    NPM_CONFIG_CACHE=/opt/npm-cache

# ---- OS deps (.NET runtime needs libicu; curl/git for fetches) ----
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl git ca-certificates libicu72 \
    && rm -rf /var/lib/apt/lists/*

# ---- .NET 8 SDK (pinned) via the official install script into /opt/dotnet ----
# dotnet-install.sh is the host-agnostic installer (no apt repo pinning drift);
# --version pins the exact SDK build for reproducibility.
RUN curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh && \
    chmod +x /tmp/dotnet-install.sh && \
    /tmp/dotnet-install.sh --version ${DOTNET_SDK_VERSION} --install-dir ${DOTNET_ROOT} && \
    rm /tmp/dotnet-install.sh
ENV PATH=${PATH}:${DOTNET_ROOT}
# Symlink the dotnet host into /usr/local/bin so it resolves even in a LOGIN shell.
# `bash -lc` (used by the orchestrator + the T-W2 smoke) re-initialises PATH from
# /etc/profile and drops Docker ENV PATH additions like ${DOTNET_ROOT}; the env
# var DOTNET_ROOT itself survives, so the symlinked host still locates its SDK.
RUN ln -s ${DOTNET_ROOT}/dotnet /usr/local/bin/dotnet

# ---- pnpm + yarn via Corepack (Node-bundled), pinned + activated globally ----
# Activating both writes shims to a shared dir on PATH; a repo's own
# `packageManager` field still overrides per-repo at build time.
RUN corepack enable && \
    corepack prepare pnpm@${PNPM_VERSION} --activate && \
    corepack prepare yarn@${YARN_VERSION} --activate

# (No baked static server — see the static-server note in the ARG block above.)

# ---- non-root build user ----
# All cache/tool dirs are chowned to uid 10001 (the same convention apk-builder
# uses) so a non-root build can resolve npm/pnpm/yarn/nuget deps and write the
# build output without touching the host as root.
RUN useradd -m -u 10001 -s /bin/bash builder && \
    mkdir -p ${PNPM_HOME} ${COREPACK_HOME} ${NPM_CONFIG_CACHE} ${DOTNET_ROOT} /workspace && \
    chown -R 10001:10001 \
        ${PNPM_HOME} ${COREPACK_HOME} ${NPM_CONFIG_CACHE} ${DOTNET_ROOT} /workspace

USER 10001:10001
WORKDIR /workspace

# The orchestrator bind-mounts the per-user temp checkout at /workspace (RW) and
# runs the detected build command inside the module dir, e.g.:
#   npm ci && npm run build              (Vite/CRA/generic Node)
#   pnpm install && pnpm run build       (pnpm repos)
#   dotnet publish -c Release            (Blazor-WASM)
# then copies out the detected outputDir (dist/, build/, out/, wwwroot) and
# destroys the container.
CMD ["bash"]

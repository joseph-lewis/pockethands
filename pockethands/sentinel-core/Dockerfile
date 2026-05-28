# syntax=docker/dockerfile:1.7
# ---------------------------------------------------------------------------
# Sentinel CORE — shared single instance (Option A topology, 2026-05-27).
#
# This image is NOT part of the per-user MCP catalog. The catalog still ships
# per-user `sentinel` shims (category C) that bridge stdio → HTTP and point
# at THIS shared core via `SENTINEL_CORE_URL=http://oh-mcp-sentinel-core:7777`
# on the docker network.
#
# Tenant isolation lives in the CORE code (multi-tenant mode 1, JWT auth,
# `user_id`-scoped repos). The shared core is what makes the operator's
# review history a single pane of glass while each PocketHands user only
# sees their own data.
#
# Build context: the parent dir of this Dockerfile, with a `sentinel-core-src.tgz`
# tarball placed alongside (we tar the Sentinel monorepo source on the Mac, sync
# it to WSL, and Docker extracts it inside the image so better-sqlite3's native
# binding compiles against the container's linux ABI — NOT the Mac's arm64).
# ---------------------------------------------------------------------------

FROM node:22-bookworm-slim AS base
ENV PNPM_HOME=/pnpm
ENV PATH=$PNPM_HOME:$PATH
# better-sqlite3 needs a C toolchain to compile its native binding against
# the linux/amd64 (WSL) runtime.
RUN apt-get update \
  && apt-get install -y --no-install-recommends python3 make g++ git ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*
RUN corepack enable && corepack prepare pnpm@10.17.1 --activate
WORKDIR /app

# ---- extract: pull the monorepo source out of the bundled tarball ---------
FROM base AS extracted
COPY sentinel-core-src.tgz /tmp/src.tgz
RUN tar xzf /tmp/src.tgz -C /app && rm /tmp/src.tgz

# ---- deps: install workspace deps + rebuild better-sqlite3 from source ----
FROM extracted AS deps
ENV npm_config_build_from_source=true
RUN pnpm install --frozen-lockfile

# ---- build: compile TypeScript to dist/ -----------------------------------
FROM deps AS build
RUN pnpm --filter @sentinel/shared build && pnpm --filter @sentinel/core build

# ---- runtime: minimal image with node + built artefacts --------------------
FROM node:22-bookworm-slim AS runtime
WORKDIR /app
RUN apt-get update \
  && apt-get install -y --no-install-recommends curl ca-certificates \
  && rm -rf /var/lib/apt/lists/*
ENV NODE_ENV=production

# Copy the whole workspace (node_modules included) because the core imports
# `@sentinel/shared` at runtime via pnpm workspace links. Native modules are
# linux-native because they were rebuilt inside `deps`.
COPY --from=build /app /app

# Default env — values that flip between Mac/local and WSL/multi-tenant
# deploys are pushed via docker-compose `environment:` at run time.
ENV SENTINEL_HOST=0.0.0.0
ENV SENTINEL_PORT=7777
ENV SENTINEL_DB_PATH=/data/sentinel.db
ENV SENTINEL_LOG_LEVEL=info
ENV SENTINEL_LOCAL_ONLY=false
# Multi-tenant mode is the whole point of this image — but we still let the
# operator force it OFF for emergency single-tenant fallback.
ENV SENTINEL_MULTI_TENANT_MODE=1
ENV SENTINEL_JWT_AUDIENCE=sentinel

EXPOSE 7777

# Run as nobody:nogroup. /data must be chowned 65534:65534 on the host
# before mounting (the deploy runbook does this).
USER 65534:65534

# Send SIGTERM on `docker stop` so Core's shutdown handler runs (closes the
# DB cleanly + WAL checkpoint). Without this, an unclean shutdown can leave
# the WAL un-checkpointed and the next start hits
# `database disk image is malformed`.
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=3s --start-period=15s --retries=3 \
  CMD curl -fsS http://127.0.0.1:7777/health || exit 1

CMD ["node", "apps/core/dist/main.js"]

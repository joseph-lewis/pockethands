FROM node:20-slim
WORKDIR /app

# IMPORTANT: this Dockerfile is BUILT IN A CONTEXT that the server-side
# reconciler injects (see Phase G T-AP-G3). The build context is the
# build_from directory PLUS a tarball at dist.tgz containing the user's
# Sentinel dist + node_modules (production deps bundled by `pnpm deploy
# --prod --legacy` per T-AP-G6-Sc-G; the bundled node_modules avoids
# runtime `ERR_MODULE_NOT_FOUND` for `@modelcontextprotocol/sdk` because
# the Sentinal monorepo uses pnpm workspaces — no package-lock.json, so
# runtime `npm ci` cannot resolve `workspace:*` deps).
COPY dist.tgz /tmp/dist.tgz
RUN tar xzf /tmp/dist.tgz -C /app && rm /tmp/dist.tgz

# T-AP-G6-Sc-N (path B' supergateway): mcpo 0.0.20's
# `_process_schema_property` (Python) throws `AssertionError: Custom field
# not found` on nested `$ref` chains emitted by `zod-to-json-schema`
# (sentinel-mcp's source). No mcpo release > 0.0.20 exists. Replaced with
# supergateway (TypeScript stdio→HTTP bridge using
# `@modelcontextprotocol/sdk`'s canonical schema handling) which avoids
# that custom-walker codepath entirely. Pin supergateway to a known
# version so future rebuilds don't drift.
RUN apt-get update && \
    apt-get install -y --no-install-recommends curl && \
    rm -rf /var/lib/apt/lists/* && \
    npm install -g supergateway@3.4.3

# Run as nobody:nogroup
RUN useradd -u 65534 -m -d /app/home nobody-app 2>/dev/null || true
USER 65534:65534

# Explicit NODE_PATH so module resolution from /app/dist/main.js finds
# the bundled deps regardless of cwd. Node already falls back to walking
# up from the script path; this is belt-and-braces.
ENV NODE_PATH=/app/node_modules
# This shim is STATELESS — the canonical SQLite DB lives in the shared
# Sentinel core (oh-mcp-sentinel-core). The /data volume is kept as a
# scratch dir for future shim-local caches (e.g. tool-schema cache);
# the shim does NOT write SQLite there. The reconciler injects
# SENTINEL_CORE_URL=http://oh-mcp-sentinel-core:7777 + SENTINEL_JWT
# (per-user, minted by the OpenHands server) so each user authenticates
# as themselves against the shared mode-1 core.
ENV PORT=7777
EXPOSE 7777

# supergateway binds 0.0.0.0:7777 and spawns `node /app/dist/main.js` as
# a child whose stdio it pipes JSON-RPC over (default outputTransport=sse
# when --stdio is used). --healthEndpoint /health exposes a GET /health
# that returns "ok" so the sentinel.yml healthcheck (curl -f
# http://localhost:7777/health) succeeds.
CMD ["supergateway", "--stdio", "node /app/dist/main.js", "--port", "7777", "--healthEndpoint", "/health"]

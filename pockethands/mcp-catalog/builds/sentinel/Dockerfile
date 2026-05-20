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

# T-AP-G6-Sc-L (path A): @sentinel/mcp uses StdioServerTransport (look for
# `StdioServerTransport` import + `process.stdin.on('close', ...)` shutdown
# handler in apps/mcp/dist/main.js). In a detached container with no MCP
# host writing to stdin, stdin closes on startup, the handler runs, and
# the process exits cleanly — so the container logs "[sentinel-mcp]
# connected ..." then rc=0, producing a restart loop. Wrap with mcpo
# (Python MCP-to-HTTP bridge) so stdio is supplied by mcpo over an HTTP
# listener on :7777. Pin mcpo so future rebuilds don't drift onto a
# release with different CLI flags or /health behavior.
RUN apt-get update && \
    apt-get install -y --no-install-recommends python3 python3-pip curl && \
    rm -rf /var/lib/apt/lists/* && \
    pip install --no-cache-dir --break-system-packages 'mcpo==0.0.20'

# Run as nobody:nogroup
RUN useradd -u 65534 -m -d /app/home nobody-app 2>/dev/null || true
USER 65534:65534

# Explicit NODE_PATH so module resolution from /app/dist/main.js finds
# the bundled deps regardless of cwd. Node already falls back to walking
# up from the script path; this is belt-and-braces.
ENV NODE_PATH=/app/node_modules
ENV SENTINEL_DB_PATH=/data/sentinel.db
ENV PORT=7777
EXPOSE 7777

# mcpo binds 0.0.0.0:7777 and spawns `node /app/dist/main.js` as a child
# whose stdio it pipes JSON-RPC over. /health is provided by mcpo itself.
CMD ["mcpo", "--host", "0.0.0.0", "--port", "7777", "--", "node", "/app/dist/main.js"]

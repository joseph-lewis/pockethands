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

# Health endpoint must exist on /health — Sentinel Core already does this
CMD ["node", "/app/dist/main.js"]

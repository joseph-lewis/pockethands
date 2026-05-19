FROM node:20-slim
WORKDIR /app

# IMPORTANT: this Dockerfile is BUILT IN A CONTEXT that the server-side
# reconciler injects (see Phase G T-AP-G3). The build context is the
# build_from directory PLUS a tarball at /sentinel-dist.tgz containing the
# user's Sentinel dist. Without that tarball, build fails — which is the
# correct behavior (forces user to populate it once).
ARG SENTINEL_DIST_TGZ=/sentinel-dist.tgz
COPY ${SENTINEL_DIST_TGZ} /tmp/dist.tgz
RUN tar xzf /tmp/dist.tgz -C /app && rm /tmp/dist.tgz

# Run as nobody:nogroup
RUN useradd -u 65534 -m -d /app/home nobody-app 2>/dev/null || true
USER 65534:65534

ENV SENTINEL_DB_PATH=/data/sentinel.db
ENV PORT=7777
EXPOSE 7777

# Health endpoint must exist on /health — Sentinel Core already does this
CMD ["node", "/app/dist/main.js"]

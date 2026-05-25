# oh-mcp-marionette — per-user Marionette MCP server container.
#
# PRD §9.8 specified npm `@marionette/mcp` on `node:20-slim`. That package
# does NOT exist on the npm registry (verified iter-013: HTTP 404 for
# `https://registry.npmjs.org/@marionette/mcp`). The deployed reality is
# the Dart pub package `marionette_mcp` at ^0.5.0 (joseph's Mac config
# `claude_desktop_config.json` runs `dart run marionette_mcp` from a
# Flutter project dir; pubspec.yaml in `Hub2One/` shows
# `marionette_mcp: ^0.5.0` as a dev_dependency). This Dockerfile builds
# on `dart:stable-sdk` instead and pins via `pubspec.lock` (the Dart
# lockfile, equivalent to `package-lock.json` for npm). PRD §9.8
# directional intent — "MCP server in container, pinned via lockfile" —
# is preserved.
#
# Wrapping pattern follows the sentinel build (oh-mcp-sentinel/Dockerfile):
# stdio MCP server inside the container, exposed as HTTP on the catalog
# port (8930 per marionette.yml) via `supergateway` (TypeScript bridge,
# same `npm install -g supergateway@3.4.3` pin as sentinel).
FROM dart:stable-sdk AS deps

WORKDIR /app

# Copy lockfile pair, fetch all pinned Dart deps into the pub cache.
# Two-stage build keeps the runtime image small (no Dart SDK in final
# image — only the resolved package cache + a minimal Dart runtime).
COPY pubspec.yaml pubspec.lock /app/
RUN dart pub get --enforce-lockfile

# ----- runtime stage -----
# `dart:stable-sdk` is heavy (~900MB). We need the Dart runtime (~200MB)
# plus Node.js for supergateway. Using the SDK image as runtime is the
# simplest path; if image size becomes a concern, switch to
# `dart:stable-runtime` and copy snapshots in via AOT compile. For now
# we run from source (interpreted) — matches the joseph-Mac pattern.
FROM dart:stable-sdk

WORKDIR /app

# Install Node.js (for supergateway) + curl (for diagnostics).
# nodejs from Debian's repos in dart:stable-sdk (bookworm) ships Node 18,
# which satisfies supergateway 3.4.3's >=18 requirement.
RUN apt-get update && \
    apt-get install -y --no-install-recommends nodejs npm curl ca-certificates && \
    rm -rf /var/lib/apt/lists/* && \
    npm install -g supergateway@3.4.3

# Bring the resolved Dart deps + project pubspec from the deps stage.
# Cache is placed at /opt/pub-cache and pointed at via $PUB_CACHE so
# `dart pub get --offline` resolves the same package set regardless of
# whether the container runs as root or non-root.
COPY --from=deps /root/.pub-cache /opt/pub-cache
COPY --from=deps /app/.dart_tool /app/.dart_tool
COPY pubspec.yaml pubspec.lock /app/
ENV PUB_CACHE=/opt/pub-cache

# Entrypoint: handles Flutter VM service URI from env, falls back to
# launching marionette_mcp stdio under supergateway on PORT.
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# Run as non-root (uid 65534 = nobody on Debian). uid 65534 already
# exists as the system `nobody` user, so useradd would fail silently
# (suppressed with `|| true`) and skip the `-m` home-dir creation — we
# therefore mkdir + chown explicitly. ENV HOME is set so dart pub's
# per-user state (~/.dart-tool, ~/.pub-cache resolution lookups) lands
# in a writable place at runtime.
RUN useradd -u 65534 -m -d /home/marionette-app nobody-app 2>/dev/null || true
RUN mkdir -p /home/marionette-app && \
    chown -R 65534:65534 /app /home/marionette-app /opt/pub-cache
ENV HOME=/home/marionette-app
USER 65534:65534

# Flutter VM service URI is injected per-launch by the reconciler when
# the Windows-bridge starts the user's emulator + app (T-AP2-MAR2/MAR3).
# Default fallback unset; entrypoint logs a warning and still starts
# supergateway so `tools/list` succeeds (server registers tools without
# a live VM service — Marionette's `connect` tool is what binds later).
ENV PORT=8930
ENV MCP_HTTP_HOST=0.0.0.0

EXPOSE 8930

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

FROM python:3.12-slim

# MemPalace v3.x is pip-installable. PRD §9's <0.5 pin is stale; current major is 3.x.
# MemPalace v3.x's MCP server is stdio-only — wrap it in mcpo (OpenWebUI's stdio→HTTP bridge)
# so the catalog YAML's port: 8765 + curl healthcheck stay valid. See answered/Q-20260519T215509Z-...md.
RUN pip install --no-cache-dir 'mempalace>=3.3,<4' 'mcpo>=0.0.10'

RUN useradd -u 65534 -m -d /home/mempalace-app nobody-app 2>/dev/null || true
USER 65534:65534

ENV MEMPALACE_DB_PATH=/data/mempalace.db
ENV PORT=8765
EXPOSE 8765

# mcpo exposes the stdio MCP server as HTTP on $PORT with /openapi.json + standard endpoints.
CMD ["mcpo", "--host", "0.0.0.0", "--port", "8765", "--", "python", "-m", "mempalace.mcp_server", "--palace", "/data"]

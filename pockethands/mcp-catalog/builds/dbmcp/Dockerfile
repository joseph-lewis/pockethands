FROM python:3.12-slim

# Install MS ODBC Driver 18 + pyodbc + DBMCP source (injected at build context).
# Uses Microsoft's official packages-microsoft-prod.deb installer — this
# bootstraps the apt keyring + sources file in one step and is republished by
# Microsoft on every signing-key rotation, so it survives future rotations.
# ${VERSION_ID%%.*} adapts to whichever Debian major the python:3.12-slim base
# currently resolves to (12=bookworm, 13=trixie); both
# packages.microsoft.com/config/debian/{12,13}/packages-microsoft-prod.deb URLs
# confirmed to exist.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg apt-transport-https unixodbc-dev \
    && . /etc/os-release \
    && curl -fsSL -o /tmp/packages-microsoft-prod.deb \
        "https://packages.microsoft.com/config/debian/${VERSION_ID%%.*}/packages-microsoft-prod.deb" \
    && dpkg -i /tmp/packages-microsoft-prod.deb \
    && rm /tmp/packages-microsoft-prod.deb \
    && apt-get update \
    && ACCEPT_EULA=Y apt-get install -y --no-install-recommends msodbcsql18 \
    && rm -rf /var/lib/apt/lists/*

COPY dbmcp-source /opt/dbmcp

# The dbmcp source (mirror of the upstream dbmcp SQL Server MCP repo) ships with a flat layout —
# `server.py` + four `fix_*.py` files at /opt/dbmcp top level, no packages.
# `pip install /opt/dbmcp` triggers a setuptools wheel build that refuses
# flat-layout-multiple-modules ("Multiple top-level modules discovered..."),
# so we install only the runtime dependencies from requirements.txt and run
# server.py directly via its absolute path in CMD (no module resolution
# required — see CMD at the bottom of this file).
RUN pip install --no-cache-dir -r /opt/dbmcp/requirements.txt

# PYTHONPATH lists /opt/dbmcp/server (forward-compat for a future packaged
# layout where server/ becomes a package dir) then /opt/dbmcp (current flat
# layout — where server.py lives, used by any future `from fix_procedures
# import ...` cross-module imports). The CMD invokes server.py by absolute
# path so PYTHONPATH isn't strictly required to launch it.
ENV PYTHONPATH=/opt/dbmcp/server:/opt/dbmcp

RUN useradd -u 65534 -m -d /home/dbmcp-app nobody-app 2>/dev/null || true

RUN mkdir -p /opt/dbmcp/backups && chown 65534:65534 /opt/dbmcp/backups && chmod 0755 /opt/dbmcp/backups

USER 65534:65534

ENV PORT=5050
EXPOSE 5050

CMD ["python", "/opt/dbmcp/server.py", "--host", "0.0.0.0", "--port", "5050"]

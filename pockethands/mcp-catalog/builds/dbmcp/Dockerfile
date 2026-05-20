FROM python:3.12-slim

# Install MS ODBC Driver 18 + pyodbc + DBMCP source (injected at build context).
# Uses the deb822/signed-by apt-repo pattern (per [2026-05-20 06:58] iter-025 lesson) —
# the legacy keyring CLI was removed from Debian 12+ slim bases. ${VERSION_ID%%.*}
# adapts to whichever Debian major the python:3.12-slim base currently resolves to
# (12=bookworm, 13=trixie); both packages.microsoft.com/debian/{12,13}/prod repos
# confirmed to exist.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg apt-transport-https unixodbc-dev \
    && install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://packages.microsoft.com/keys/microsoft.asc \
        | gpg --dearmor -o /etc/apt/keyrings/microsoft.gpg \
    && chmod a+r /etc/apt/keyrings/microsoft.gpg \
    && . /etc/os-release \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/microsoft.gpg] https://packages.microsoft.com/debian/${VERSION_ID%%.*}/prod ${VERSION_CODENAME} main" \
        > /etc/apt/sources.list.d/mssql.list \
    && apt-get update \
    && ACCEPT_EULA=Y apt-get install -y --no-install-recommends msodbcsql18 \
    && rm -rf /var/lib/apt/lists/*

COPY dbmcp-source /opt/dbmcp
RUN pip install --no-cache-dir /opt/dbmcp

RUN useradd -u 65534 -m -d /home/dbmcp-app nobody-app 2>/dev/null || true
USER 65534:65534

ENV PORT=5050
EXPOSE 5050

CMD ["python", "-m", "dbmcp.server", "--http", "--port", "5050", "--host", "0.0.0.0"]

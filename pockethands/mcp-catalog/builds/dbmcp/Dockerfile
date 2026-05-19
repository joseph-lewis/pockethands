FROM python:3.12-slim

# Install MS ODBC Driver 18 + pyodbc + DBMCP source (injected at build context)
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl gnupg apt-transport-https unixodbc-dev \
    && curl https://packages.microsoft.com/keys/microsoft.asc | apt-key add - \
    && curl https://packages.microsoft.com/config/debian/12/prod.list > /etc/apt/sources.list.d/mssql.list \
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

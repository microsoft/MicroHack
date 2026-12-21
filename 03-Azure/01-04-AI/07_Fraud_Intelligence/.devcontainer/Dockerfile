# Python 3.13 matches the Azure Functions runtime of the Financial Evidence MCP (azure-functions 2.x needs 3.13).
FROM mcr.microsoft.com/devcontainers/python:3.13-bookworm

USER root

RUN curl -sSL https://packages.microsoft.com/config/debian/12/packages-microsoft-prod.deb \
        -o /tmp/packages-microsoft-prod.deb \
    && dpkg -i /tmp/packages-microsoft-prod.deb \
    && rm /tmp/packages-microsoft-prod.deb \
    && apt-get update \
    && apt-get install -y --no-install-recommends azure-functions-core-tools-4 \
    && rm -rf /var/lib/apt/lists/*
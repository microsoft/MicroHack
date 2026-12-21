# Ubuntu 24.04: Playwright (Challenge 4) does not support newer releases yet.
FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        make \
        sqlite3 \
    && rm -rf /var/lib/apt/lists/*

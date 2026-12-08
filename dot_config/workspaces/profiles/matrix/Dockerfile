FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl \
    dnsutils iputils-ping netcat-openbsd traceroute mtr-tiny \
    iproute2 tcpdump nmap pipx \
    postgresql-client \
    && rm -rf /var/lib/apt/lists/* \
    && export PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin \
    && pipx install ansible-core && pipx inject ansible-core ansible \
    && su -s /bin/sh vscode -c 'ansible-playbook --version >/dev/null'

ENV PATH="/home/vscode/.local/bin:${PATH}"

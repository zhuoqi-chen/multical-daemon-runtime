FROM node:22-bookworm-slim

ARG MULTICA_VERSION=0.14.1
ARG CODEX_VERSION=0.174.0
ARG PLAYWRIGHT_CLI_VERSION=0.1.25
ARG TARGETARCH
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright-browsers \
    PYTHONUNBUFFERED=1

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git openssh-client jq unzip zip rsync ripgrep \
    bash zsh procps iproute2 dnsutils build-essential pkg-config \
    python3 python3-pip python3-venv pipx fonts-noto-cjk \
    && rm -rf /var/lib/apt/lists/*

# Use the official release and verify the archive before installing.
RUN set -eu; \
    archive="multica-cli-${MULTICA_VERSION}-linux-${TARGETARCH}.tar.gz"; \
    url="https://github.com/multica-ai/multica/releases/download/v${MULTICA_VERSION}"; \
    tmp="$(mktemp -d)"; cd "$tmp"; \
    curl -fsSL --retry 3 "$url/$archive" -o "$archive"; \
    curl -fsSL --retry 3 "$url/checksums.txt" -o checksums.txt; \
    grep -F "  $archive" checksums.txt | sha256sum -c -; \
    tar -xzf "$archive" -C /usr/local/bin multica; \
    chmod +x /usr/local/bin/multica; cd /; rm -rf "$tmp"

RUN npm install -g "@openai/codex@${CODEX_VERSION}" "@playwright/cli@${PLAYWRIGHT_CLI_VERSION}" pnpm \
    && playwright-cli install-browser chromium --with-deps \
    && rm -rf /var/lib/apt/lists/* /root/.npm

RUN ln -s /usr/bin/python3 /usr/local/bin/python

# Keep the official Lark CLI and its Agent Skills on the same release.
ARG LARK_CLI_VERSION=1.0.100
RUN npm install -g "@larksuite/cli@${LARK_CLI_VERSION}" \
    && mkdir -p /opt/lark-skills \
    && curl -fsSL --retry 3 "https://codeload.github.com/larksuite/cli/tar.gz/refs/tags/v${LARK_CLI_VERSION}" \
       | tar -xz -C /opt/lark-skills --strip-components=2 "cli-${LARK_CLI_VERSION}/skills" \
    && test -f /opt/lark-skills/lark-shared/SKILL.md \
    && lark-cli --version

# Pin the exact GitLab CLI release, including the requested build hash.
RUN set -eu; \
    archive="glab_1.130.0_linux_${TARGETARCH}.tar.gz"; \
    url="https://gitlab.com/gitlab-org/cli/-/releases/v1.130.0/downloads"; \
    tmp="$(mktemp -d)"; cd "$tmp"; \
    curl -fsSL --retry 3 "$url/$archive" -o "$archive"; \
    curl -fsSL --retry 3 "$url/checksums.txt" -o checksums.txt; \
    grep -F "  $archive" checksums.txt | sha256sum -c -; \
    tar -xzf "$archive"; \
    install -m 755 bin/glab /usr/local/bin/glab; \
    test "$(glab --version)" = "glab 1.130.0 (9b430a11f)"; \
    cd /; rm -rf "$tmp"

COPY glab-config.yml /opt/glab-config.yml
COPY --chmod=755 start-multica.sh /usr/local/bin/start-multica
ENV HOME=/home/node \
    NPM_CONFIG_PREFIX=/home/node/.local \
    PLAYWRIGHT_MCP_BROWSER=chromium \
    PATH=/home/node/.local/bin:$PATH

USER node
WORKDIR /home/node
RUN mkdir -p .multica .codex .local/bin multica_workspaces \
    && playwright-cli install --skills=agents --global \
    && multica version && codex --version && node --version \
    && python3 --version && playwright-cli --version

CMD ["/usr/local/bin/start-multica"]

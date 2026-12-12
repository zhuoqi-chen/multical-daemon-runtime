# syntax=docker/dockerfile:1

FROM docker:29.8.2-cli AS docker_cli
FROM node:22-bookworm-slim

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright-browsers \
    PYTHONUNBUFFERED=1

# Stable base dependencies come first, before any CLI version arguments.
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git openssh-client jq unzip zip rsync ripgrep \
    bash zsh procps iproute2 dnsutils build-essential pkg-config \
    python3 python3-pip python3-venv pipx fonts-noto-cjk \
    && rm -rf /var/lib/apt/lists/* \
    && ln -s /usr/bin/python3 /usr/local/bin/python

# Merge generated model settings without discarding unrelated native Codex settings.
RUN python3 -m pip install --no-cache-dir --target /opt/runtime-python tomlkit==0.13.3
COPY --from=docker_cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker_cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
RUN docker --version && docker compose version && docker buildx version

# Package downloads persist in the builder cache, not in the final image.
RUN --mount=type=cache,target=/root/.npm \
    npm install -g pnpm

# Pin the GitLab CLI release.
# Declare version arguments only when needed: every later RUN implicitly uses them.
ARG TARGETARCH
ARG GLAB_VERSION=1.130.0
RUN set -eu; \
    archive="glab_${GLAB_VERSION}_linux_${TARGETARCH}.tar.gz"; \
    url="https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads"; \
    tmp="$(mktemp -d)"; cd "$tmp"; \
    curl -fsSL --retry 3 "$url/$archive" -o "$archive"; \
    curl -fsSL --retry 3 "$url/checksums.txt" -o checksums.txt; \
    grep -F "  $archive" checksums.txt | sha256sum -c -; \
    tar -xzf "$archive"; \
    install -m 755 bin/glab /usr/local/bin/glab; \
    test "$(glab --version | awk '{print $2}')" = "$GLAB_VERSION"; \
    cd /; rm -rf "$tmp"

# Keep the official Lark CLI and its Agent Skills on the same release.
ARG LARK_CLI_VERSION=1.0.100
RUN --mount=type=cache,target=/root/.npm \
    npm install -g "@larksuite/cli@${LARK_CLI_VERSION}" \
    && mkdir -p /opt/lark-skills \
    && curl -fsSL --retry 3 "https://codeload.github.com/larksuite/cli/tar.gz/refs/tags/v${LARK_CLI_VERSION}" \
       | tar -xz -C /opt/lark-skills --strip-components=2 "cli-${LARK_CLI_VERSION}/skills" \
    && test -f /opt/lark-skills/lark-shared/SKILL.md \
    && lark-cli --version

# Run a native subcommand during installation so the npm wrapper sets executable permissions before USER node.
ARG GUANCLI_VERSION=1.0.79
RUN --mount=type=cache,target=/root/.npm \
    GUAN_SKIP_INSTALL_SKILL=1 npm install -g "@guandata/guancli@${GUANCLI_VERSION}" \
    && test "$(guancli version)" = "$GUANCLI_VERSION" \
    && guancli auth login --help >/dev/null \
    && mkdir -p /opt/guancli-skills \
    && cp -R "$(npm root -g)/@guandata/guancli/skills/guancli" /opt/guancli-skills/ \
    && test -f /opt/guancli-skills/guancli/SKILL.md

# Keep the expensive browser install independent of Multica and Codex upgrades.
ARG PLAYWRIGHT_CLI_VERSION=0.1.26
RUN --mount=type=cache,target=/root/.npm \
    npm install -g "@playwright/cli@${PLAYWRIGHT_CLI_VERSION}" \
    && playwright-cli install-browser chromium --with-deps \
    && rm -rf /var/lib/apt/lists/*

# Frequently updated CLIs come last; keep Codex in its own install layer.
ARG MULTICA_VERSION=0.15.0
RUN set -eu; \
    archive="multica-cli-${MULTICA_VERSION}-linux-${TARGETARCH}.tar.gz"; \
    url="https://github.com/multica-ai/multica/releases/download/v${MULTICA_VERSION}"; \
    tmp="$(mktemp -d)"; cd "$tmp"; \
    curl -fsSL --retry 3 "$url/$archive" -o "$archive"; \
    curl -fsSL --retry 3 "$url/checksums.txt" -o checksums.txt; \
    grep -F "  $archive" checksums.txt | sha256sum -c -; \
    tar -xzf "$archive" -C /usr/local/bin multica; \
    chmod +x /usr/local/bin/multica; cd /; rm -rf "$tmp"

ARG CODEX_VERSION=0.177.3
RUN --mount=type=cache,target=/root/.npm \
    npm install -g "@openai/codex@${CODEX_VERSION}"

ENV HOME=/home/node \
    NPM_CONFIG_PREFIX=/home/node/.local \
    PLAYWRIGHT_MCP_BROWSER=chromium \
    PLAYWRIGHT_MCP_USER_DATA_DIR=/home/node/.browser-profiles/default \
    PATH=/opt/runtime/bin:/home/node/.local/bin:$PATH

USER node
WORKDIR /home/node
RUN mkdir -p .multica .codex .local/bin multica_workspaces \
    && playwright-cli install --skills=agents --global \
    && multica version && codex --version && node --version \
    && python3 --version && playwright-cli --version && guancli auth login --help >/dev/null

# Source changes must not invalidate dependency installation or Skill generation.
COPY docker/runtime/runtime-secrets.sh /usr/local/lib/runtime-secrets.sh
COPY --chmod=755 docker/runtime/lark-cli-wrapper.sh /opt/runtime/bin/lark-cli
COPY --chmod=755 docker/runtime/start-multica.sh /usr/local/bin/start-multica

CMD ["/usr/local/bin/start-multica"]

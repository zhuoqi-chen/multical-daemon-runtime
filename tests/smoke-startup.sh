#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Use the built image with synthetic credentials, isolated HOME and no network.
image="$(docker compose config --images | head -1)"
fixture="$(mktemp)"
trap 'rm -- "$fixture"' EXIT
chmod 644 "$fixture"
cat > "$fixture" <<'CREDENTIALS'
MULTICA_PAT=synthetic-multica
MODEL_API_KEY=synthetic-model
GLAB_PAT=synthetic-glab
LARK_APP_SECRET=synthetic-lark
GUANCLI_PAT=gdpat_smoke
CREDENTIALS

docker run --rm --network none --entrypoint bash \
  --mount "type=bind,src=$fixture,dst=/run/secrets/runtime_credentials,readonly" \
  --mount "type=bind,src=$PWD/docker/runtime/start-multica.sh,dst=/usr/local/bin/start-multica,readonly" \
  --mount "type=bind,src=$PWD/docker/runtime/runtime-secrets.sh,dst=/usr/local/lib/runtime-secrets.sh,readonly" \
  --mount "type=bind,src=$PWD/docker/runtime/lark-cli-wrapper.sh,dst=/opt/runtime/bin/lark-cli,readonly" \
  "$image" -ec '
    export HOME=/tmp/smoke-home
    mkdir -p "$HOME" /tmp/mock-bin
    export PATH="/tmp/mock-bin:$PATH"
    export CODEX_MODEL=smoke-model CODEX_MODEL_PROVIDER=smoke
    export CODEX_PROVIDER_NAME=Smoke CODEX_BASE_URL=http://example.invalid/v1
    export MULTICA_DEVICE_NAME=Smoke MULTICA_DAEMON_MAX_CONCURRENT_TASKS=2
    export LARK_APP_ID=cli_smoke LARK_DEFAULT_AS=bot

    printf "%s\n" "#!/bin/bash" "exit 1" > /tmp/mock-bin/glab
    cp /tmp/mock-bin/glab /tmp/mock-bin/lark-cli
    cat > /tmp/mock-bin/codex <<'"'"'STUB'"'"'
#!/usr/bin/env bash
read -r secret
[[ "$secret" == synthetic-model ]]
STUB
    cat > /tmp/mock-bin/multica <<'"'"'STUB'"'"'
#!/usr/bin/env bash
case "$*" in
    *"login --token") read -r secret; [[ "$secret" == synthetic-multica ]];;
    *"daemon start"*) [[ " $* " == *" --max-concurrent-tasks 2 "* && " $* " == *" --workspaces-root ${MULTICA_WORKSPACES_ROOT:-$HOME/multica_workspaces} "* ]];;
    *) exit 1;;
esac
STUB
    cat > /tmp/mock-bin/guancli <<'"'"'STUB'"'"'
#!/usr/bin/env bash
set -eu
case "$*" in
    "auth login --url https://zhihuiya.guandatacloud.com --profile multica-runtime --default")
        read -r method
        read -r pat
        [[ "$method" == 3 && "$pat" == gdpat_smoke ]]
        if [[ -n "${GUANCLI_CONFIG_DIR:-}" ]]; then
            printf "%s\n" "$GUANCLI_CONFIG_DIR" > "$HOME/staged-config-dir"
        else
            touch "$HOME/pat-configured"
        fi
        ;;
    "auth status --profile multica-runtime")
        [[ "$GUANCLI_CONFIG_DIR" == "$(cat "$HOME/staged-config-dir")" ]]
        if [[ "${GUANCLI_SMOKE_REJECT:-0}" == 1 ]]; then
            printf "PAT:        无效\n"
        else
            printf "PAT:        有效\n"
        fi
        ;;
    *) exit 1;;
esac
STUB
    chmod +x /tmp/mock-bin/*
    output="$(bash /usr/local/bin/start-multica 2>&1)"
    grep -q "GitLab CLI setup failed; Multica startup will continue" <<< "$output"
    grep -q "Lark CLI setup failed; Multica startup will continue" <<< "$output"
    echo "PASS: optional setup failures do not block daemon startup and concurrency is forwarded"
    grep -q "GuanCLI PAT verified and configured" <<< "$output"
    test -f "$HOME/.agents/skills/guancli/SKILL.md"
    test -f "$HOME/pat-configured"
    test ! -e "$(cat "$HOME/staged-config-dir")"
    rm "$HOME/pat-configured"
    output="$(GUANCLI_SMOKE_REJECT=1 bash /usr/local/bin/start-multica 2>&1)"
    grep -q "GuanCLI setup failed; Multica startup will continue" <<< "$output"
    test ! -e "$HOME/pat-configured"
    test ! -e "$(cat "$HOME/staged-config-dir")"
    echo "PASS: only a server-verified GuanCLI PAT reaches the runtime profile"
    if output="$(MULTICA_DAEMON_MAX_CONCURRENT_TASKS=0 bash /usr/local/bin/start-multica 2>&1)"; then
        echo "FAIL: invalid concurrency accepted" >&2; exit 1
    fi
    grep -q "must be a positive integer" <<< "$output"
    echo "PASS: invalid concurrency is rejected"
    MULTICA_WORKSPACES_ROOT=/tmp/dood-workspaces bash /usr/local/bin/start-multica >/dev/null 2>&1
    test -d /tmp/dood-workspaces
    echo "PASS: custom workspace root is forwarded"
    if MULTICA_WORKSPACES_ROOT=relative bash /usr/local/bin/start-multica >/dev/null 2>&1; then
        echo "FAIL: relative workspace root accepted" >&2; exit 1
    fi

    # Exercise the real pinned glab against persisted settings, without a network.
    rm /tmp/mock-bin/glab
    export GLAB_HOST=git.patsnap.com
    unset GLAB_API_PROTOCOL
    mkdir -p "$HOME/.config/glab-cli"
    printf "check_update: false\n" > "$HOME/.config/glab-cli/config.yml"
    chmod 600 "$HOME/.config/glab-cli/config.yml"
    glab config set api_protocol https --host "$GLAB_HOST"
    glab config set git_protocol ssh --host "$GLAB_HOST"
    glab config set token synthetic-other-host --host other.example
    for protocol in http https http; do
        if [[ "$protocol" == https ]]; then
            export GLAB_API_PROTOCOL=https
        else
            unset GLAB_API_PROTOCOL
        fi
        bash /usr/local/bin/start-multica >/dev/null 2>&1
        [[ "$(glab config get api_protocol --host "$GLAB_HOST")" == "$protocol" ]]
        [[ "$(glab config get token --host "$GLAB_HOST")" == synthetic-glab ]]
        [[ "$(glab config get git_protocol --host "$GLAB_HOST")" == ssh ]]
        [[ "$(glab config get token --host other.example)" == synthetic-other-host ]]
    done
    echo "PASS: GitLab API defaults to HTTP, migrates old settings, supports HTTPS and preserves SSH/other credentials"
    output="$(GLAB_API_PROTOCOL=invalid bash /usr/local/bin/start-multica 2>&1)"
    grep -q "GLAB_API_PROTOCOL must be http or https" <<< "$output"
    grep -q "GitLab CLI setup failed; Multica startup will continue" <<< "$output"
    [[ "$(glab config get api_protocol --host "$GLAB_HOST")" == http ]]
    echo "PASS: invalid GitLab protocol does not change saved settings or block startup"
'

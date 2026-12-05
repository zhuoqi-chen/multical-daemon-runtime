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
CREDENTIALS

docker run --rm --network none --entrypoint bash \
  --mount "type=bind,src=$fixture,dst=/run/secrets/runtime_credentials,readonly" \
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
    chmod +x /tmp/mock-bin/*
    output="$(/usr/local/bin/start-multica 2>&1)"
    grep -q "GitLab CLI setup failed; Multica startup will continue" <<< "$output"
    grep -q "Lark CLI setup failed; Multica startup will continue" <<< "$output"
    echo "PASS: optional setup failures do not block daemon startup and concurrency is forwarded"
    if output="$(MULTICA_DAEMON_MAX_CONCURRENT_TASKS=0 /usr/local/bin/start-multica 2>&1)"; then
        echo "FAIL: invalid concurrency accepted" >&2; exit 1
    fi
    grep -q "must be a positive integer" <<< "$output"
    echo "PASS: invalid concurrency is rejected"
    MULTICA_WORKSPACES_ROOT=/tmp/dood-workspaces /usr/local/bin/start-multica >/dev/null 2>&1
    test -d /tmp/dood-workspaces
    echo "PASS: custom workspace root is forwarded"
    if MULTICA_WORKSPACES_ROOT=relative /usr/local/bin/start-multica >/dev/null 2>&1; then
        echo "FAIL: relative workspace root accepted" >&2; exit 1
    fi
'

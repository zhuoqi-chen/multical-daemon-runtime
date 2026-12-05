#!/usr/bin/env bash
set -euo pipefail

if [[ ! -s /run/secrets/multica_pat || ! -r /run/secrets/multica_pat ]]; then
    echo "Missing or unreadable Multica PAT: ./secrets/multica-pat" >&2
    exit 1
fi

if [[ ! -s /run/secrets/model_api_key || ! -r /run/secrets/model_api_key ]]; then
    echo "Missing or unreadable model API key: ./secrets/model-api-key" >&2
    exit 1
fi

# Covers initial authentication and key rotation without exposing the key in argv.
codex login --with-api-key < /run/secrets/model_api_key

multica --profile container login --token < /run/secrets/multica_pat
if [[ -n "${MULTICA_WORKSPACE:-}" ]]; then
    multica --profile container workspace switch "$MULTICA_WORKSPACE"
fi

exec multica --profile container daemon start --foreground --no-auto-update \
    --device-name "$MULTICA_DEVICE_NAME" \
    --workspaces-root "$HOME/multica_workspaces"

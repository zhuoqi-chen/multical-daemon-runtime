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

# Refresh official skills in the persistent home so existing volumes get them too.
mkdir -p "$HOME/.agents/skills"
cp -R /opt/lark-skills/. "$HOME/.agents/skills/"

# Native app credentials let lark-cli obtain and renew tenant access tokens.
# This is a separate mode from injecting a short-lived user/tenant token.
if [[ -n "${LARK_APP_ID:-}" || -n "${LARK_APP_SECRET:-}" ]]; then
    if [[ -z "${LARK_APP_ID:-}" || -z "${LARK_APP_SECRET:-}" ]]; then
        echo "Lark app mode requires LARK_APP_ID and LARK_APP_SECRET." >&2
        exit 1
    fi
    if [[ -n "${LARKSUITE_CLI_APP_ID:-}" || -n "${LARKSUITE_CLI_APP_SECRET:-}" || -n "${LARKSUITE_CLI_USER_ACCESS_TOKEN:-}" || -n "${LARKSUITE_CLI_TENANT_ACCESS_TOKEN:-}" ]]; then
        echo "Choose either Lark app credentials or external token mode, not both." >&2
        exit 1
    fi
    printf '%s\n' "$LARK_APP_SECRET" | lark-cli config init --name multica-runtime \
        --app-id "$LARK_APP_ID" --app-secret-stdin --brand "${LARK_APP_BRAND:-feishu}" >/dev/null
    lark-cli profile use multica-runtime >/dev/null
    lark-cli config default-as "${LARK_DEFAULT_AS:-bot}" >/dev/null
    unset LARK_APP_SECRET
    echo "Lark CLI application profile configured."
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

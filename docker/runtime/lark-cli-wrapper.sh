#!/usr/bin/env bash
set -euo pipefail
source /usr/local/lib/runtime-secrets.sh

# External access tokens must reach lark-cli even if the agent filters its
# inherited environment; native app/OAuth mode needs no process-wide secrets.
user_token="$(runtime_secret LARK_USER_ACCESS_TOKEN)"
tenant_token="$(runtime_secret LARK_TENANT_ACCESS_TOKEN)"
if [[ -n "$user_token" || -n "$tenant_token" ]]; then
    app_secret="$(runtime_secret LARK_APP_SECRET)"
    if [[ -n "$app_secret" || ( -n "$user_token" && -n "$tenant_token" ) ]] || \
       [[ -n "$user_token" && "${LARK_DEFAULT_AS:-bot}" != user ]] || \
       [[ -n "$tenant_token" && "${LARK_DEFAULT_AS:-bot}" != bot ]]; then
        echo "Invalid Lark credential mode: configure one matching identity." >&2
        exit 1
    fi
    unset app_secret
    export LARKSUITE_CLI_APP_ID="${LARK_APP_ID:?LARK_APP_ID required for token mode}"
    export LARKSUITE_CLI_BRAND="${LARK_APP_BRAND:-feishu}"
    export LARKSUITE_CLI_DEFAULT_AS="${LARK_DEFAULT_AS:-bot}"
    export LARKSUITE_CLI_USER_ACCESS_TOKEN="$user_token"
    export LARKSUITE_CLI_TENANT_ACCESS_TOKEN="$tenant_token"
fi
exec /usr/local/bin/lark-cli "$@"

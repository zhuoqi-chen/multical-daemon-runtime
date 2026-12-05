#!/usr/bin/env bash
set -euo pipefail
source /usr/local/lib/runtime-secrets.sh

if [[ ! -r "$RUNTIME_SECRETS_FILE" ]]; then
    echo "Missing or unreadable credentials file: ./secrets/runtime.env" >&2
    exit 1
fi

multica_pat="$(runtime_secret MULTICA_PAT)"
model_api_key="$(runtime_secret MODEL_API_KEY)"
glab_pat="$(runtime_secret GLAB_PAT)"
lark_app_secret="$(runtime_secret LARK_APP_SECRET)"
lark_user_token="$(runtime_secret LARK_USER_ACCESS_TOKEN)"
lark_tenant_token="$(runtime_secret LARK_TENANT_ACCESS_TOKEN)"

if [[ -z "$multica_pat" || -z "$model_api_key" ]]; then
    echo "MULTICA_PAT and MODEL_API_KEY are required in secrets/runtime.env." >&2
    exit 1
fi

# Refresh official skills in the persistent home so existing volumes get them too.
mkdir -p "$HOME/.agents/skills"
cp -R /opt/lark-skills/. "$HOME/.agents/skills/"

# Update only the managed Codex settings; preserve any other local settings.
PYTHONPATH=/opt/runtime-python python3 - <<'PYCODE'
import os
from pathlib import Path
import tempfile
import tomlkit

path = Path.home() / ".codex/config.toml"
path.parent.mkdir(parents=True, exist_ok=True)
config = tomlkit.parse(path.read_text()) if path.exists() else tomlkit.document()
provider = os.environ["CODEX_MODEL_PROVIDER"]
config["model"] = os.environ["CODEX_MODEL"]
config["model_provider"] = provider
config["cli_auth_credentials_store"] = "file"
if "model_providers" not in config:
    config["model_providers"] = tomlkit.table()
if provider not in config["model_providers"]:
    config["model_providers"][provider] = tomlkit.table()
settings = config["model_providers"][provider]
settings["name"] = os.environ["CODEX_PROVIDER_NAME"]
settings["base_url"] = os.environ["CODEX_BASE_URL"]
settings["wire_api"] = "responses"
settings["requires_openai_auth"] = True
with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
    f.write(tomlkit.dumps(config))
    tmp = f.name
os.replace(tmp, path)
PYCODE

# Configure the default GitLab server without overwriting other stored credentials.
glab_host="${GLAB_HOST:-git.patsnap.com}"
glab config set host "$glab_host" --global >/dev/null
glab config set check_update false --global >/dev/null

if [[ -n "$glab_pat" ]]; then
    if printf '%s\n' "$glab_pat" | timeout 30s glab auth login \
        --hostname "$glab_host" --stdin --insecure-storage >/dev/null 2>&1; then
        echo "GitLab CLI authentication configured."
    else
        echo "Warning: GitLab CLI credential setup failed; check GitLab connectivity and GLAB_PAT. Multica startup will continue." >&2
    fi
fi
unset glab_pat

# Native app credentials let lark-cli obtain and renew tenant access tokens.
if [[ -n "$lark_app_secret" || -n "$lark_user_token" || -n "$lark_tenant_token" ]]; then
    if [[ -z "${LARK_APP_ID:-}" ]]; then
        echo "LARK_APP_ID is required for configured Lark credentials." >&2
        exit 1
    fi
    if [[ -n "$lark_app_secret" && ( -n "$lark_user_token" || -n "$lark_tenant_token" ) ]] || \
       [[ -n "$lark_user_token" && -n "$lark_tenant_token" ]]; then
        echo "Choose exactly one Lark credential mode." >&2
        exit 1
    fi
    if [[ -n "$lark_app_secret" ]]; then
        printf '%s\n' "$lark_app_secret" | lark-cli config init --name multica-runtime \
            --app-id "$LARK_APP_ID" --app-secret-stdin --brand "${LARK_APP_BRAND:-feishu}" >/dev/null
        lark-cli profile use multica-runtime >/dev/null
        lark-cli config default-as "${LARK_DEFAULT_AS:-bot}" >/dev/null
        echo "Lark CLI application profile configured."
    elif [[ -n "$lark_user_token" && "${LARK_DEFAULT_AS:-bot}" != user ]] || \
         [[ -n "$lark_tenant_token" && "${LARK_DEFAULT_AS:-bot}" != bot ]]; then
        echo "LARK_DEFAULT_AS must match the supplied Lark access token." >&2
        exit 1
    fi
fi
unset lark_app_secret lark_user_token lark_tenant_token

# Cover initial authentication and key rotation without exposing keys in argv.
printf '%s\n' "$model_api_key" | codex login --with-api-key
unset model_api_key

printf '%s\n' "$multica_pat" | multica --profile container login --token
unset multica_pat
if [[ -n "${MULTICA_WORKSPACE:-}" ]]; then
    multica --profile container workspace switch "$MULTICA_WORKSPACE"
fi

exec multica --profile container daemon start --foreground --no-auto-update \
    --device-name "$MULTICA_DEVICE_NAME" \
    --workspaces-root "$HOME/multica_workspaces"

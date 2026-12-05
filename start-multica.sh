#!/usr/bin/env bash
set -euo pipefail
source /usr/local/lib/runtime-secrets.sh

if [[ ! -r "$RUNTIME_SECRETS_FILE" ]]; then
    echo "Missing or unreadable credentials file: ./secrets/runtime.env" >&2
    exit 1
fi

multica_pat="$(runtime_secret MULTICA_PAT)"
model_api_key="$(runtime_secret MODEL_API_KEY)"
if [[ -z "$multica_pat" || -z "$model_api_key" ]]; then
    echo "MULTICA_PAT and MODEL_API_KEY are required in secrets/runtime.env." >&2
    exit 1
fi

max_concurrent_tasks="${MULTICA_DAEMON_MAX_CONCURRENT_TASKS:-2}"
if [[ ! "$max_concurrent_tasks" =~ ^[1-9][0-9]*$ ]]; then
    echo "MULTICA_DAEMON_MAX_CONCURRENT_TASKS must be a positive integer." >&2
    exit 1
fi

workspaces_root="${MULTICA_WORKSPACES_ROOT:-$HOME/multica_workspaces}"
if [[ "$workspaces_root" != /* ]] || ! mkdir -p "$workspaces_root" || [[ ! -w "$workspaces_root" ]]; then
    echo "Multica workspaces root must be an absolute, writable directory." >&2
    exit 1
fi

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

# Optional integrations must not prevent the core daemon from starting.
# Explicit returns are needed because these functions run inside conditionals.
configure_glab() {
    local glab_pat glab_host
    glab_pat="$(runtime_secret GLAB_PAT)" || return 1
    glab_host="${GLAB_HOST:-git.patsnap.com}"
    timeout 10s glab config set host "$glab_host" --global >/dev/null 2>&1 || return 1
    timeout 10s glab config set check_update false --global >/dev/null 2>&1 || return 1
    if [[ -n "$glab_pat" ]]; then
        printf '%s\n' "$glab_pat" | timeout 30s glab auth login \
            --hostname "$glab_host" --stdin --insecure-storage >/dev/null 2>&1 || return 1
        echo "GitLab CLI credentials configured (API connectivity not checked)."
    fi
}

configure_lark() {
    local app_secret user_token tenant_token
    mkdir -p "$HOME/.agents/skills" || return 1
    cp -R /opt/lark-skills/. "$HOME/.agents/skills/" || return 1
    app_secret="$(runtime_secret LARK_APP_SECRET)" || return 1
    user_token="$(runtime_secret LARK_USER_ACCESS_TOKEN)" || return 1
    tenant_token="$(runtime_secret LARK_TENANT_ACCESS_TOKEN)" || return 1
    if [[ -z "$app_secret" && -z "$user_token" && -z "$tenant_token" ]]; then
        return 0
    fi
    if [[ -z "${LARK_APP_ID:-}" ]]; then
        echo "Warning: LARK_APP_ID is required for configured Lark credentials." >&2
        return 1
    fi
    if [[ -n "$app_secret" && ( -n "$user_token" || -n "$tenant_token" ) ]] || \
       [[ -n "$user_token" && -n "$tenant_token" ]]; then
        echo "Warning: Choose exactly one Lark credential mode." >&2
        return 1
    fi
    if [[ -n "$app_secret" ]]; then
        printf '%s\n' "$app_secret" | timeout 30s lark-cli config init --name multica-runtime \
            --app-id "$LARK_APP_ID" --app-secret-stdin --brand "${LARK_APP_BRAND:-feishu}" >/dev/null 2>&1 || return 1
        timeout 10s lark-cli profile use multica-runtime >/dev/null 2>&1 || return 1
        timeout 10s lark-cli config default-as "${LARK_DEFAULT_AS:-bot}" >/dev/null 2>&1 || return 1
        echo "Lark CLI application profile configured."
    elif [[ -n "$user_token" && "${LARK_DEFAULT_AS:-bot}" != user ]] || \
         [[ -n "$tenant_token" && "${LARK_DEFAULT_AS:-bot}" != bot ]]; then
        echo "Warning: LARK_DEFAULT_AS must match the supplied Lark access token." >&2
        return 1
    fi
}

configure_glab || echo "Warning: GitLab CLI setup failed; Multica startup will continue. Run ./doctor.sh for diagnostics." >&2
configure_lark || echo "Warning: Lark CLI setup failed; Multica startup will continue. Run ./doctor.sh for diagnostics." >&2

# Cover initial authentication and key rotation without exposing keys in argv.
printf '%s\n' "$model_api_key" | timeout 30s codex login --with-api-key
unset model_api_key

printf '%s\n' "$multica_pat" | timeout 45s multica --profile container login --token
unset multica_pat
if [[ -n "${MULTICA_WORKSPACE:-}" ]]; then
    timeout 45s multica --profile container workspace switch "$MULTICA_WORKSPACE"
fi

exec multica --profile container daemon start --foreground --no-auto-update \
    --device-name "$MULTICA_DEVICE_NAME" \
    --max-concurrent-tasks "$max_concurrent_tasks" \
    --workspaces-root "$workspaces_root"

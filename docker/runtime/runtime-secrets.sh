#!/usr/bin/env bash

RUNTIME_SECRETS_FILE=/run/secrets/runtime_credentials

# Read literal KEY=VALUE data, never execute the credentials file as a script.
runtime_secret() {
    local key="$1"
    [[ -r "$RUNTIME_SECRETS_FILE" ]] || return 0
    awk -v key="$key" '
        index($0, key "=") == 1 {
            if (seen++) exit 2
            sub(/\r$/, "")
            print substr($0, length(key) + 2)
        }
    ' "$RUNTIME_SECRETS_FILE"
}

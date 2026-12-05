#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Use a separate Compose project, synthetic credentials and a disposable workspace.
export DOOD_SMOKE_IMAGE="$(docker compose -f docker-compose.yml config --images | head -1)"
export DOOD_SOCKET_PATH="${DOOD_SOCKET_PATH:-/var/run/docker.sock}"
if [[ "$(uname -s)" == Darwin ]]; then
    export DOOD_SOCKET_GID="${DOOD_SOCKET_GID:-0}"
else
    export DOOD_SOCKET_GID="${DOOD_SOCKET_GID:-$(stat -Lc %g "$DOOD_SOCKET_PATH")}"
fi
mkdir -p workspaces
fixture="$(mktemp -d "$PWD/workspaces/smoke-XXXXXX")"
export DOOD_WORKSPACES_ROOT="$fixture"
export DOOD_SMOKE_PROJECT="dood-smoke-$(basename "$fixture" | tr '[:upper:]' '[:lower:]')"
compose=(docker compose -p "$DOOD_SMOKE_PROJECT" -f docker-compose.yml -f docker-compose.dood.yml -f "$fixture/override.yml")

cleanup() {
    "${compose[@]}" down --volumes >/dev/null 2>&1 || true
    docker image rm "$DOOD_SMOKE_PROJECT:probe" >/dev/null 2>&1 || true
    for file in override.yml credentials.env Dockerfile marker app.yml; do
        if [[ -f "$fixture/$file" ]]; then rm -- "$fixture/$file"; fi
    done
    rmdir "$fixture"
}
trap cleanup EXIT

cat > "$fixture/override.yml" <<'YAML'
services:
  daemon:
    image: ${DOOD_SMOKE_IMAGE}
    environment:
      DOOD_SMOKE_IMAGE: ${DOOD_SMOKE_IMAGE}
      DOOD_SMOKE_PROJECT: ${DOOD_SMOKE_PROJECT}
secrets:
  runtime_credentials:
    file: ${DOOD_WORKSPACES_ROOT}/credentials.env
YAML
printf '%s\n' 'MULTICA_PAT=synthetic' 'MODEL_API_KEY=synthetic' > "$fixture/credentials.env"

"${compose[@]}" run --rm --no-deps --pull never --entrypoint bash daemon -ec '
    test "$(id -u)" = 1000
    docker version --format "{{.Server.Version}}"
    docker compose version
    docker buildx version
    cd "$MULTICA_WORKSPACES_ROOT"
    printf "%s\n" dood-ok > marker
    printf "%s\n" "FROM scratch" "COPY marker /marker" > Dockerfile
    docker buildx build --load -t "$DOOD_SMOKE_PROJECT:probe" .
    cat > app.yml <<YAML
services:
  check:
    image: $DOOD_SMOKE_IMAGE
    entrypoint: ["/bin/sh", "-ec"]
    command: ["grep -qx dood-ok /marker"]
    volumes:
      - ./marker:/marker:ro
YAML
    app=(docker compose -p "$DOOD_SMOKE_PROJECT-app" -f app.yml)
    trap '\''"${app[@]}" down >/dev/null 2>&1 || true'\'' EXIT
    "${app[@]}" up --abort-on-container-exit --exit-code-from check --pull never
    echo "PASS: Docker client, Buildx build, Compose and relative bind mount"
'
test "$(cat "$fixture/marker")" = dood-ok
echo "PASS: workspace is shared with the host"

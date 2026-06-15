#!/usr/bin/env bash
# ################ Update base Docker images ###############################
set -eu pipefail # Enable strict error handling

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- logger (matches deploy.sh) -----------------------------------------
DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-}"
log() {
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$ts] $*"
    if [ -n "$DEPLOY_LOG_FILE" ]; then
        echo "[$ts] $*" >> "$DEPLOY_LOG_FILE"
    fi
}

pull_image() {
    local image="$1"
    log "Pulling ${image}"
    if docker pull "$image"; then
        log "Pull ${image} -- ok"
    else
        local rc=$?
        log "ERROR: docker pull ${image} failed (exit ${rc})"
        log "Previously pulled image (if any): $(docker image inspect "$image" --format '{{.Id}} {{.Created}}' 2>/dev/null || echo 'none')"
        return "$rc"
    fi
}

log "Updating Docker base images"
pull_image ubuntu:latest
pull_image nginx:latest
log "Docker base images update complete"

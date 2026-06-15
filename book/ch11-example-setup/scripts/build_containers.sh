#!/usr/bin/env bash
# ################ Build and restart all container tiers ###################
set -eu pipefail # Enable strict error handling

# ################ Set up environment for shared vars #####################
# Script's working directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELATIVE_PATH="${SCRIPT_DIR}/../../.."
# Repo cloned here -- allow override for testing / custom layouts
REPO_PATH="${REPO_PATH:-$(realpath "$RELATIVE_PATH")}"
# ############### END Set up environment ##################################

DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-}"
log() {
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$ts] $*"
    if [ -n "$DEPLOY_LOG_FILE" ]; then
        echo "[$ts] $*" >> "$DEPLOY_LOG_FILE"
    fi
}

BASE_DIR="${REPO_PATH}/book/ch11-example-setup/containers/base-images"
CORE_DIR="${REPO_PATH}/book/ch11-example-setup/containers/core-app"
WEB_DIR="${REPO_PATH}/book/ch11-example-setup/containers/web-servers"

# --------------- snapshot: what was running before we touch anything -----
snapshot_containers() {
    docker ps --format '{{.Names}}' 2>/dev/null || true
}

PRE_RUNNING="$(snapshot_containers)"
log "Build started -- containers currently running: ${PRE_RUNNING:-none}"

# Track which tiers completed so we can report on partial failure
BUILT_TIERS=""
FAILED_TIER=""

build_tier() {
    local name="$1"
    local dir="$2"
    shift 2
    local cmd=("$@")

    log "Building tier: ${name}"
    cd "${dir}"
    if "${cmd[@]}"; then
        log "Tier ${name} -- build ok"
        BUILT_TIERS="${BUILT_TIERS} ${name}"
    else
        local rc=$?
        log "ERROR: tier ${name} build FAILED (exit ${rc})"
        FAILED_TIER="${name}"
        return "$rc"
    fi
}

restart_tier() {
    local name="$1"
    local dir="$2"
    shift 2
    local extra_args=("$@")

    log "Restarting tier: ${name}"
    cd "${dir}"
    if docker compose up -d --remove-orphans "${extra_args[@]}"; then
        log "Tier ${name} -- restarted"
    else
        local rc=$?
        log "WARNING: tier ${name} restart FAILED (exit ${rc})"
        return "$rc"
    fi
}

# --------------- builds --------------------------------------------------
# Use `if !` pattern so set -e doesn't exit on build_tier failure —
# we want to continue to the reporting section below.
if ! build_tier "base-images"  "${BASE_DIR}" docker compose build linux-example-base; then true; fi
if [ -z "${FAILED_TIER}" ]; then
    if ! build_tier "python-base"  "${BASE_DIR}" docker compose build python-example-base; then true; fi
fi
if [ -z "${FAILED_TIER}" ]; then
    if ! build_tier "core-app"     "${CORE_DIR}" docker compose build; then true; fi
fi
if [ -z "${FAILED_TIER}" ]; then
    if ! build_tier "web-servers"  "${WEB_DIR}"  docker compose build; then true; fi
fi

# --------------- restarts (only if all builds passed) --------------------
if [ -z "${FAILED_TIER}" ]; then
    log "All builds passed -- restarting running containers"
    restart_tier "core-app"    "${CORE_DIR}"
    restart_tier "web-servers" "${WEB_DIR}" nginx
else
    log "Skipping restarts because tier ${FAILED_TIER} failed"
fi

# --------------- post-build state report ---------------------------------
POST_RUNNING="$(snapshot_containers)"
log "Build complete -- containers now running: ${POST_RUNNING:-none}"

# diff pre/post
if [ "${PRE_RUNNING}" != "${POST_RUNNING}" ]; then
    log "Container state CHANGED during build:"
    log "  before: ${PRE_RUNNING:-none}"
    log "  after:  ${POST_RUNNING:-none}"
else
    log "Container state unchanged by build"
fi

log "Build summary: built=[${BUILT_TIERS} ] failed=[${FAILED_TIER:-none}]"

# If a tier failed, exit nonzero AFTER reporting
if [ -n "${FAILED_TIER}" ]; then
    log "Recovery hint: only tiers [${BUILT_TIERS} ] were rebuilt."
    log "  Tier ${FAILED_TIER} and any tier after it were NOT rebuilt."
    log "  Running containers still serve the PREVIOUS image for those tiers."
    exit 1
fi

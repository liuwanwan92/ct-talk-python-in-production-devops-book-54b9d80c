# ################ Set up environment for shared vars #####################
set -eu pipefail # Enable strict error handling
# Script's working directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELATIVE_PATH="${SCRIPT_DIR}/../../.."
# Repo cloned here -- allow override for testing / custom layouts
REPO_PATH="${REPO_PATH:-$(realpath "$RELATIVE_PATH")}"
# ############### END Set up environment ##################################

DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-}"

# ---- structured logger --------------------------------------------------
log() {
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$ts] $*"
    if [ -n "$DEPLOY_LOG_FILE" ]; then
        echo "[$ts] $*" >> "$DEPLOY_LOG_FILE"
    fi
}

# ---- per-step tracker ----------------------------------------------------
STEP_RESULTS=""
mark_step() {
    # mark_step STEP_NAME ok|fail [detail]
    local step="$1" status="$2" detail="${3:-}"
    STEP_RESULTS="${STEP_RESULTS}${step}=${status}"
    [ -n "$detail" ] && STEP_RESULTS="${STEP_RESULTS}(${detail})"
    STEP_RESULTS="${STEP_RESULTS} "
}

# ---- snapshot helpers ----------------------------------------------------
snapshot_running_containers() {
    if command -v docker &>/dev/null; then
        docker ps --format '{{.Names}} {{.Status}}' 2>/dev/null || true
    fi
}

# --------------- main -----------------------------------------------------
log "Deploy started"
log "REPO_PATH=${REPO_PATH}"

# pre-flight: record what is currently running
PRE_CONTAINERS="$(snapshot_running_containers)"
if [ -n "$PRE_CONTAINERS" ]; then
    log "Pre-existing containers: ${PRE_CONTAINERS}"
else
    log "No containers running before deploy"
fi

STEPS_PASSED=0
STEPS_FAILED=0

run_step() {
    local name="$1"
    local script="$2"
    log "Step: ${name} -- starting"
    if "${REPO_PATH}/book/ch11-example-setup/scripts/${script}"; then
        log "Step: ${name} -- completed"
        mark_step "$name" ok
        STEPS_PASSED=$((STEPS_PASSED + 1))
    else
        local rc=$?
        log "Step: ${name} -- FAILED (exit ${rc})"
        mark_step "$name" fail "exit ${rc}"
        STEPS_FAILED=$((STEPS_FAILED + 1))
        # report state at point of failure
        log "Container state at failure:"
        snapshot_running_containers | while IFS= read -r line; do log "  ${line}"; done
        log "Deploy summary: ${STEPS_PASSED} passed, ${STEPS_FAILED} failed -- ${STEP_RESULTS}"
        return "$rc"
    fi
}

run_step "update-images"  "update-images.sh"
run_step "update-source"  "update-source.sh"
run_step "build-containers" "build_containers.sh"

log "Deploy summary: ${STEPS_PASSED} passed, ${STEPS_FAILED} failed -- ${STEP_RESULTS}"

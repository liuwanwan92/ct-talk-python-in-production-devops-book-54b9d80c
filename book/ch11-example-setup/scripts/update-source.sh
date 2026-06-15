# ################ Set up environment for shared vars #####################
set -eu pipefail # Enable strict error handling
# Script's working directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELATIVE_PATH="${SCRIPT_DIR}/../../.."
# Repo cloned here — allow override for testing / custom layouts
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

INFRA_DIR="${REPO_PATH}/book"
APP_SRC_DIR="${REPO_PATH}/book/ch11-example-setup/containers/core-app/video-collector-docker/src/htmx-python-course"
STATIC_DEST="/cluster-data/nginx/static/video-collector"
STATIC_SRC="${APP_SRC_DIR}/code/ch7_infinite_scroll/ch7_final_video_collector/static"

# --------------- infrastructure repo pull --------------------------------
log "Updating infrastructure code"
cd "${INFRA_DIR}"

# pre-flight: detect uncommitted local changes
if git status --porcelain 2>/dev/null | grep -q .; then
    log "WARNING: infrastructure repo has uncommitted local changes — git pull may conflict"
    git status --porcelain 2>/dev/null | head -10 | while IFS= read -r line; do
        log "  ${line}"
    done
fi

if git pull; then
    log "Infrastructure code update — ok"
else
    rc=$?
    log "ERROR: infrastructure git pull failed (exit ${rc})"
    log "Local changes preserved — no files overwritten"
    exit "$rc"
fi

# --------------- app source pull -----------------------------------------
log "Updating HTMX sample app code"
if [ -d "${APP_SRC_DIR}/.git" ]; then
    cd "${APP_SRC_DIR}"
    if git status --porcelain 2>/dev/null | grep -q .; then
        log "WARNING: app repo has uncommitted local changes"
    fi
    if git pull; then
        log "HTMX sample app update — ok"
    else
        rc=$?
        log "ERROR: app git pull failed (exit ${rc})"
        log "Local app changes preserved — no files overwritten"
        exit "$rc"
    fi
else
    log "WARNING: app source dir ${APP_SRC_DIR} not a git repo — skipping pull"
fi

# --------------- static files sync ---------------------------------------
log "Updating static files"
if [ -d "${STATIC_SRC}" ]; then
    if [ -d "${STATIC_DEST}" ]; then
        # count files before for reporting
        BEFORE_COUNT=$(find "${STATIC_DEST}" -type f 2>/dev/null | wc -l)
        log "Existing static files in ${STATIC_DEST}: ${BEFORE_COUNT} file(s)"
    else
        log "Static destination ${STATIC_DEST} does not exist — will be created"
    fi
    mkdir -p "${STATIC_DEST}"
    cp -r "${STATIC_SRC}/"* "${STATIC_DEST}/"
    AFTER_COUNT=$(find "${STATIC_DEST}" -type f 2>/dev/null | wc -l)
    log "Static files updated — ${AFTER_COUNT} file(s) now in ${STATIC_DEST}"
else
    log "WARNING: static source ${STATIC_SRC} not found — skipping static file sync"
fi

log "Source update complete"

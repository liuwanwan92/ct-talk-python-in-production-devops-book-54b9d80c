#!/usr/bin/env bash
# =============================================================================
# test_static_file_paths.sh - Validates that the deep static file path segment
# (ch7_infinite_scroll/ch7_final_video_collector) is consistent across all
# three files that reference it.
#
# If the upstream htmx-python-course repo reorganizes its directory structure,
# all three references must be updated together.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="static-paths"
begin_tests "Static File Path Consistency"

CH11="book/ch11-example-setup"
DOCKERFILE="${CH11}/containers/core-app/video-collector-docker/Dockerfile"
UPDATE_SRC="${CH11}/scripts/update-source.sh"
SETUP_HOST="${CH11}/setup-host-server.sh"
SEGMENT="ch7_infinite_scroll/ch7_final_video_collector"

# ---- Each file contains the path segment ------------------------------------

assert_file_contains "${DOCKERFILE}" \
    "${SEGMENT}" \
    "Dockerfile COPY references ${SEGMENT}" \
    "The Dockerfile must COPY from the htmx-python-course static directory. If upstream reorganized, update this path."

assert_file_contains "${UPDATE_SRC}" \
    "${SEGMENT}" \
    "update-source.sh cp references ${SEGMENT}" \
    "The update script must copy from the same path. If upstream reorganized, update this."

assert_file_contains "${SETUP_HOST}" \
    "${SEGMENT}" \
    "setup-host-server.sh cp references ${SEGMENT}" \
    "The host setup guide must reference the same path. If upstream reorganized, update this."

# ---- Cross-reference: all three use identical segment -----------------------

DF_MATCH=0
US_MATCH=0
SH_MATCH=0

if [ -f "${REPO_ROOT}/${DOCKERFILE}" ]; then
    DF_MATCH=$(grep -c "${SEGMENT}" "${REPO_ROOT}/${DOCKERFILE}" 2>/dev/null) || DF_MATCH=0
fi
if [ -f "${REPO_ROOT}/${UPDATE_SRC}" ]; then
    US_MATCH=$(grep -c "${SEGMENT}" "${REPO_ROOT}/${UPDATE_SRC}" 2>/dev/null) || US_MATCH=0
fi
if [ -f "${REPO_ROOT}/${SETUP_HOST}" ]; then
    SH_MATCH=$(grep -c "${SEGMENT}" "${REPO_ROOT}/${SETUP_HOST}" 2>/dev/null) || SH_MATCH=0
fi

if [ "$DF_MATCH" -gt 0 ] && [ "$US_MATCH" -gt 0 ] && [ "$SH_MATCH" -gt 0 ]; then
    pass "All 3 files share identical static path segment (${SEGMENT})"
else
    fail "Static path segment inconsistency detected" \
        "The path segment '${SEGMENT}' appears in: Dockerfile(${DF_MATCH}x), update-source.sh(${US_MATCH}x), setup-host-server.sh(${SH_MATCH}x). All must be >= 1. If the upstream htmx-python-course repo reorganized, update all three files."
fi

# ---- Static dest path consistency -------------------------------------------
# setup-host-server.sh copies to /cluster-data/nginx/static/video-collector
# nginx serves from alias /static/video-collector (via NGINX_STATIC:/static/ mount)

assert_file_contains "${SETUP_HOST}" \
    "/cluster-data/nginx/static/video-collector" \
    "setup-host-server.sh copies static files to /cluster-data/nginx/static/video-collector" \
    "The host setup script must copy static files to the path that nginx expects."

assert_file_contains "${UPDATE_SRC}" \
    "/cluster-data/nginx/static/video-collector" \
    "update-source.sh copies static files to /cluster-data/nginx/static/video-collector" \
    "The update script must copy to the same destination as setup-host-server.sh."

# ---- Summary ----------------------------------------------------------------

finish_tests

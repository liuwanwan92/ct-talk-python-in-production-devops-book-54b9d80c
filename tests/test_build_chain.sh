#!/usr/bin/env bash
# =============================================================================
# test_build_chain.sh - Validates Dockerfile FROM chains match compose image
# names and that build order is correct.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="build-chain"
begin_tests "Build Chain"

CH11="book/ch11-example-setup/containers"
CH08="book/ch08-docker-performance-tips/faster-docker-example"

# ---- Ch11 base-images -------------------------------------------------------

assert_file_contains "${CH11}/base-images/compose.yaml" \
    "linux-example-base:" \
    "base-images compose defines linux-example-base service" \
    "The service name 'linux-example-base' should be defined in base-images/compose.yaml."

assert_file_contains "${CH11}/base-images/compose.yaml" \
    "python-example-base:" \
    "base-images compose defines python-example-base service" \
    "The service name 'python-example-base' should be defined in base-images/compose.yaml."

assert_file_contains "${CH11}/base-images/compose.yaml" \
    "depends_on" \
    "python-example-base has depends_on" \
    "python-example-base should depend on linux-example-base to ensure correct build order."

assert_dockerfile_from "${CH11}/base-images/linuxbase/Dockerfile" \
    "ubuntu" \
    "linuxbase Dockerfile: FROM ubuntu" \
    "The linux base image should build from ubuntu:latest."

assert_dockerfile_from "${CH11}/base-images/pythonbase/Dockerfile" \
    "linux-example-base" \
    "pythonbase Dockerfile: FROM linux-example-base" \
    "The python base must build on linux-example-base (image name must match compose 'image:' value)."

# ---- Ch11 core-app ----------------------------------------------------------

assert_dockerfile_from "${CH11}/core-app/video-collector-docker/Dockerfile" \
    "python-example-base" \
    "video-collector Dockerfile: FROM python-example-base" \
    "The app image must build on python-example-base. This is the link between base-images and core-app."

assert_file_contains "${CH11}/core-app/compose.yaml" \
    "build: video-collector-docker" \
    "core-app compose build context points to video-collector-docker" \
    "The build context should be the video-collector-docker directory."

# ---- Ch11 build order -------------------------------------------------------

BUILD_SCRIPT="book/ch11-example-setup/scripts/build_containers.sh"
if [ -f "${REPO_ROOT}/${BUILD_SCRIPT}" ]; then
    line_base=$(_grep_n "base-images" "${REPO_ROOT}/${BUILD_SCRIPT}" | head -1 | cut -d: -f1) || line_base=0
    line_core=$(_grep_n "core-app" "${REPO_ROOT}/${BUILD_SCRIPT}" | head -1 | cut -d: -f1) || line_core=0
    line_web=$(_grep_n "web-servers" "${REPO_ROOT}/${BUILD_SCRIPT}" | head -1 | cut -d: -f1) || line_web=0

    if [ "$line_base" -gt 0 ] && [ "$line_core" -gt 0 ] && [ "$line_web" -gt 0 ]; then
        if [ "$line_base" -lt "$line_core" ] && [ "$line_core" -lt "$line_web" ]; then
            pass "build_containers.sh: correct build order (base < core < web)"
        else
            fail "build_containers.sh: incorrect build order" \
                "Build order is base-images(line ${line_base}) -> core-app(line ${line_core}) -> web-servers(line ${line_web}). These must be in ascending order because each tier depends on the previous image."
        fi
    else
        fail "build_containers.sh: cannot determine build order" \
            "Could not find all three build targets (base-images, core-app, web-servers) in the script."
    fi
else
    fail "build_containers.sh: file missing, cannot check build order" \
        "The build script is missing from ${BUILD_SCRIPT}."
fi

# ---- Ch08 build chain -------------------------------------------------------

assert_dockerfile_from "${CH08}/linuxbase/Dockerfile" \
    "ubuntu" \
    "Ch08 linuxbase Dockerfile: FROM ubuntu" \
    "The ch08 linux base should build from ubuntu:latest."

assert_dockerfile_from "${CH08}/pythonbase/Dockerfile" \
    "linuxbase-faster" \
    "Ch08 pythonbase Dockerfile: FROM linuxbase-faster" \
    "The ch08 python base must build on linuxbase-faster (must match compose image name)."

assert_dockerfile_from "${CH08}/webapp/Dockerfile" \
    "pythonbase-faster" \
    "Ch08 webapp Dockerfile: FROM pythonbase-faster" \
    "The ch08 webapp must build on pythonbase-faster (must match compose image name)."

# Check compose image names match Dockerfile FROM values
assert_file_contains "${CH08}/compose.yaml" \
    "image: linuxbase-faster" \
    "Ch08 compose: linuxbase-faster image name defined" \
    "The compose image name must match the FROM in pythonbase/Dockerfile."

assert_file_contains "${CH08}/compose.yaml" \
    "image: pythonbase-faster" \
    "Ch08 compose: pythonbase-faster image name defined" \
    "The compose image name must match the FROM in webapp/Dockerfile."

# ---- Summary ----------------------------------------------------------------

finish_tests

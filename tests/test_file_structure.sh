#!/usr/bin/env bash
# =============================================================================
# test_file_structure.sh - Verify all expected directories and files exist.
#
# This is the first line of defense: if ch11-example-setup/ gets renamed or
# files are moved, this module fires before anything else tries to read them.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="file-structure"
begin_tests "File Structure"

# ---- Ch11 directories -------------------------------------------------------

CH11="book/ch11-example-setup"

assert_dir_exists "${CH11}" \
    "Ch11 example setup directory exists" \
    "Expected book/ch11-example-setup/ to exist. Was it renamed or moved?"

assert_dir_exists "${CH11}/containers" \
    "Ch11 containers directory exists" \
    "Expected ${CH11}/containers/ to exist."

assert_dir_exists "${CH11}/containers/base-images" \
    "Ch11 base-images directory exists" \
    "Expected ${CH11}/containers/base-images/ to exist."

assert_dir_exists "${CH11}/containers/core-app" \
    "Ch11 core-app directory exists" \
    "Expected ${CH11}/containers/core-app/ to exist."

assert_dir_exists "${CH11}/containers/web-servers" \
    "Ch11 web-servers directory exists" \
    "Expected ${CH11}/containers/web-servers/ to exist."

assert_dir_exists "${CH11}/scripts" \
    "Ch11 scripts directory exists" \
    "Expected ${CH11}/scripts/ to exist."

# ---- Ch11 compose files -----------------------------------------------------

assert_file_exists "${CH11}/containers/base-images/compose.yaml" \
    "base-images compose.yaml exists" \
    "The compose file for base image builds is missing."

assert_file_exists "${CH11}/containers/core-app/compose.yaml" \
    "core-app compose.yaml exists" \
    "The compose file for the video-collector app is missing."

assert_file_exists "${CH11}/containers/web-servers/compose.yaml" \
    "web-servers compose.yaml exists" \
    "The compose file for nginx + certbot is missing."

# ---- Ch11 Dockerfiles -------------------------------------------------------

assert_file_exists "${CH11}/containers/base-images/linuxbase/Dockerfile" \
    "linuxbase Dockerfile exists" \
    "The Dockerfile for the linux base image is missing."

assert_file_exists "${CH11}/containers/base-images/pythonbase/Dockerfile" \
    "pythonbase Dockerfile exists" \
    "The Dockerfile for the python base image is missing."

assert_file_exists "${CH11}/containers/core-app/video-collector-docker/Dockerfile" \
    "video-collector Dockerfile exists" \
    "The Dockerfile for the video-collector app is missing."

# ---- Ch11 nginx config ------------------------------------------------------

assert_file_exists "${CH11}/containers/web-servers/local-nginx.conf" \
    "local-nginx.conf exists" \
    "The main nginx configuration file is missing."

assert_file_exists "${CH11}/containers/web-servers/nginx-base-configs/video-collector.nginx" \
    "video-collector.nginx site config exists" \
    "The nginx site configuration for video-collector is missing."

# ---- Ch11 env templates -----------------------------------------------------

assert_file_exists "${CH11}/containers/core-app/dot-env-template.sh" \
    "core-app env template exists" \
    "The .env template for core-app is missing."

assert_file_exists "${CH11}/containers/web-servers/dot-env-template.sh" \
    "web-servers env template exists" \
    "The .env template for web-servers is missing."

# ---- Ch11 scripts -----------------------------------------------------------

assert_file_exists "${CH11}/scripts/deploy.sh" \
    "deploy.sh exists" \
    "The deployment orchestrator script is missing."

assert_file_exists "${CH11}/scripts/build_containers.sh" \
    "build_containers.sh exists" \
    "The container build script is missing."

assert_file_exists "${CH11}/scripts/update-images.sh" \
    "update-images.sh exists" \
    "The Docker image update script is missing."

assert_file_exists "${CH11}/scripts/update-source.sh" \
    "update-source.sh exists" \
    "The source code update script is missing."

assert_file_exists "${CH11}/scripts/create-docker-compose-service.sh" \
    "create-docker-compose-service.sh exists" \
    "The systemd service creation script is missing."

assert_file_exists "${CH11}/setup-host-server.sh" \
    "setup-host-server.sh exists" \
    "The host setup guide script is missing."

# ---- Ch08 directory and files -----------------------------------------------

CH08="book/ch08-docker-performance-tips/faster-docker-example"

assert_dir_exists "${CH08}" \
    "Ch08 faster-docker-example directory exists" \
    "Expected ${CH08}/ to exist. Was it renamed?"

assert_file_exists "${CH08}/compose.yaml" \
    "Ch08 compose.yaml exists" \
    "The compose file for the ch08 Docker example is missing."

assert_file_exists "${CH08}/linuxbase/Dockerfile" \
    "Ch08 linuxbase Dockerfile exists" \
    "The ch08 linux base Dockerfile is missing."

assert_file_exists "${CH08}/pythonbase/Dockerfile" \
    "Ch08 pythonbase Dockerfile exists" \
    "The ch08 python base Dockerfile is missing."

assert_file_exists "${CH08}/webapp/Dockerfile" \
    "Ch08 webapp Dockerfile exists" \
    "The ch08 webapp Dockerfile is missing."

# ---- Summary ----------------------------------------------------------------

finish_tests

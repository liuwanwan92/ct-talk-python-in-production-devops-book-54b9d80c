# shellcheck shell=bash
# check_layout <chapter_dir>
#
# Asserts that the ch11 example tree still has its key files at the exact
# relative paths that the host script, compose files, deploy scripts and the
# book all reference. If a directory is moved or renamed, this is the first
# thing that fails -- with the missing path named explicitly.

check_layout() {
  local base=$1
  section "Layout: example files are where the book and scripts expect them"

  local why="The host script, compose files and docs reference this exact relative path; moving or renaming it silently breaks the walkthrough."

  # Listed in LC_ALL=C sorted order so output is deterministic across runs.
  local rel
  for rel in \
    "containers/base-images/compose.yaml" \
    "containers/base-images/linuxbase/Dockerfile" \
    "containers/base-images/pythonbase/Dockerfile" \
    "containers/core-app/compose.yaml" \
    "containers/core-app/dot-env-template.sh" \
    "containers/core-app/video-collector-docker/Dockerfile" \
    "containers/web-servers/compose.yaml" \
    "containers/web-servers/dot-env-template.sh" \
    "containers/web-servers/local-nginx.conf" \
    "containers/web-servers/nginx-base-configs/video-collector.nginx" \
    "scripts/build_containers.sh" \
    "scripts/create-docker-compose-service.sh" \
    "scripts/deploy.sh" \
    "scripts/update-images.sh" \
    "scripts/update-source.sh" \
    "setup-host-server.sh" \
  ; do
    expect_file "${base}/${rel}" "${why}"
  done
}

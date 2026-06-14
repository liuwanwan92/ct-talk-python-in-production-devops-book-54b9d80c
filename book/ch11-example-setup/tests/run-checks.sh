#!/usr/bin/env bash
#
# run-checks.sh -- offline verification for the ch11 example setup.
#
# Statically chains the host init script, the container compose examples and
# the generated reverse-proxy config and checks they still agree with each
# other. No docker, no nginx and no network are required by default, so the
# suite is safe to run anywhere and produces identical output on repeated runs.
#
# Usage:
#   bash run-checks.sh [options]
#
# Options:
#   -v, --verbose      Show extra contextual lines.
#       --no-color     Disable ANSI colors (also honored via NO_COLOR=1).
#       --with-docker  Additionally run `docker compose config` if docker exists
#                      (skipped cleanly otherwise). Off by default.
#       --selftest     Run the suite's own tests against good/bad fixtures.
#   -h, --help         Show this help and exit.
#
# Exit status: 0 if every check passed, 1 if any check failed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# CHAPTER_DIR can be overridden (used by the self-tests); defaults to the
# ch11-example-setup directory that contains this tests/ folder.
CHAPTER_DIR="${CH11_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

VERBOSE=0
NO_COLOR="${NO_COLOR:-0}"
WITH_DOCKER=0
RUN_SELFTEST=0

usage() { sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^#\{1,2\} \{0,1\}//; s/^#$//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    -v|--verbose)   VERBOSE=1 ;;
    --no-color)     NO_COLOR=1 ;;
    --with-docker)  WITH_DOCKER=1 ;;
    --selftest)     RUN_SELFTEST=1 ;;
    -h|--help)      usage; exit 0 ;;
    *) printf 'Unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

export VERBOSE NO_COLOR

if [ "${RUN_SELFTEST}" = "1" ]; then
  selftest_args=()
  [ "${NO_COLOR}" = "1" ] && selftest_args+=(--no-color)
  exec bash "${SCRIPT_DIR}/selftest.sh" "${selftest_args[@]+"${selftest_args[@]}"}"
fi

# shellcheck source=lib/assert.sh
. "${SCRIPT_DIR}/lib/assert.sh"
# shellcheck source=checks/check_layout.sh
. "${SCRIPT_DIR}/checks/check_layout.sh"
# shellcheck source=checks/check_compose.sh
. "${SCRIPT_DIR}/checks/check_compose.sh"
# shellcheck source=checks/check_reverse_proxy.sh
. "${SCRIPT_DIR}/checks/check_reverse_proxy.sh"
# shellcheck source=checks/check_host_script.sh
. "${SCRIPT_DIR}/checks/check_host_script.sh"

if [ ! -d "${CHAPTER_DIR}" ]; then
  printf 'error: chapter directory not found: %s\n' "${CHAPTER_DIR}" >&2
  exit 2
fi

printf '%sch11 example setup -- offline verification%s\n' "${C_BOLD}" "${C_RESET}"
printf 'chapter dir: %s\n' "${CHAPTER_DIR}"

check_layout         "${CHAPTER_DIR}"
check_compose        "${CHAPTER_DIR}"
check_reverse_proxy  "${CHAPTER_DIR}"
check_host_script    "${CHAPTER_DIR}"
[ "${WITH_DOCKER}" = "1" ] && check_compose_docker "${CHAPTER_DIR}"

if summary; then
  exit 0
else
  exit 1
fi

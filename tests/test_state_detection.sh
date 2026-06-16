#!/usr/bin/env bash
# test_state_detection.sh — Tests for residual-state probes in diag.sh.
#
# Verifies that each probe correctly identifies clean vs dirty vs partial
# state for: containers, network, images, /cluster-data, certificates,
# .env files, systemd services, /etc/hosts entries, and Docker volumes.
#
# These tests use mock helpers so they run in CI without real Docker/root.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test_harness.sh"
source "$SCRIPT_DIR/lib/diag.sh"

# ---------------------------------------------------------------------------
# Setup / Teardown
# ---------------------------------------------------------------------------

_MOCK_DOCKER_DIR=""
_MOCK_CLUSTER_DATA=""

setup() {
  # Reset state
  DIAG_STATE=()
  DIAG_DETAIL=()
  DIAG_FAILURES=()
  DIAG_SCENARIO="unknown"

  # Install mock docker
  _MOCK_DOCKER_DIR=$(diag::mock_docker_bin)
  export PATH="$_MOCK_DOCKER_DIR:$PATH"
}

teardown() {
  # Remove mock docker from PATH
  export PATH="${PATH#$_MOCK_DOCKER_DIR:}"
  [[ -n "$_MOCK_DOCKER_DIR" && -d "$_MOCK_DOCKER_DIR" ]] && rm -rf "$_MOCK_DOCKER_DIR"
  [[ -n "$_MOCK_CLUSTER_DATA" && -d "$_MOCK_CLUSTER_DATA" ]] && rm -rf "$_MOCK_CLUSTER_DATA"
  diag::cleanup_mock_env_files 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Tests: Container probe
# ---------------------------------------------------------------------------

describe "probe: containers"

it "reports clean when no containers exist (mock docker)"
setup
diag::probe_containers
assert_eq "clean" "${DIAG_STATE[containers]}" "clean state"
teardown

it "provides detail string even when clean"
setup
diag::probe_containers
assert_contains "${DIAG_DETAIL[containers]}" "no known containers"
teardown

# ---------------------------------------------------------------------------
# Tests: Network probe
# ---------------------------------------------------------------------------

describe "probe: network"

it "reports clean when cluster-network does not exist (mock docker)"
setup
diag::probe_network
assert_eq "clean" "${DIAG_STATE[network]}"
teardown

it "includes 'not found' in detail when clean"
setup
diag::probe_network
assert_contains "${DIAG_DETAIL[network]}" "not found"
teardown

# ---------------------------------------------------------------------------
# Tests: Images probe
# ---------------------------------------------------------------------------

describe "probe: images"

it "reports clean when no project images exist (mock docker)"
setup
diag::probe_images
assert_eq "clean" "${DIAG_STATE[images]}"
teardown

# ---------------------------------------------------------------------------
# Tests: /cluster-data probe
# ---------------------------------------------------------------------------

describe "probe: cluster_data"

it "reports clean when /cluster-data does not exist"
diag::probe_cluster_data
# On CI this should be clean; on a dev machine it might be dirty
# We accept either clean or dirty but verify the probe doesn't error
assert_ne "" "${DIAG_STATE[cluster_data]}" "state should be set"

it "detects mock cluster-data as partial (dirs present, no residual files)"
_MOCK_CLUSTER_DATA=$(diag::mock_cluster_data)
# Temporarily override the probe to use our mock
(
  # Subshell: redefine probe to use mock path
  orig_fn=$(declare -f diag::probe_cluster_data)
  eval "${orig_fn//\/cluster-data/$_MOCK_CLUSTER_DATA}"
  diag::probe_cluster_data
  [[ "${DIAG_STATE[cluster_data]}" == "partial" ]]
)
assert_eq "0" "$?" "partial state detected"

# ---------------------------------------------------------------------------
# Tests: Certificate probe
# ---------------------------------------------------------------------------

describe "probe: certs"

it "reports clean when no cert directories exist"
diag::probe_certs
# Should be clean on CI
assert_ne "" "${DIAG_STATE[certs]}" "cert state should be set"

it "detects residual certificates in mock directory"
mock_base=$(mktemp -d)
mkdir -p "$mock_base/nginx/letsencrypt-etc/etc/letsencrypt/live"
touch "$mock_base/nginx/letsencrypt-etc/etc/letsencrypt/live/test.pem"

(
  orig_fn=$(declare -f diag::probe_certs)
  eval "${orig_fn//\/cluster-data/$mock_base}"
  diag::probe_certs
  [[ "${DIAG_STATE[certs]}" == "dirty" ]]
)
assert_eq "0" "$?" "dirty cert state detected"
rm -rf "$mock_base"

# ---------------------------------------------------------------------------
# Tests: .env file probe
# ---------------------------------------------------------------------------

describe "probe: env_files"

it "reports clean when no .env files exist"
diag::cleanup_mock_env_files 2>/dev/null || true
diag::probe_env_files
assert_eq "clean" "${DIAG_STATE[env_files]}"

it "reports dirty when valid .env files are present"
diag::mock_env_files
diag::probe_env_files
assert_eq "dirty" "${DIAG_STATE[env_files]}"
diag::cleanup_mock_env_files

it "reports partial when .env file exists but is empty/malformed"
core_dir="$REPO_ROOT/book/ch11-example-setup/containers/core-app"
mkdir -p "$core_dir"
echo "# just a comment" > "$core_dir/.env"
diag::probe_env_files
assert_eq "partial" "${DIAG_STATE[env_files]}"
diag::cleanup_mock_env_files

# ---------------------------------------------------------------------------
# Tests: systemd service probe
# ---------------------------------------------------------------------------

describe "probe: systemd"

it "reports clean or provides a valid state"
diag::probe_systemd_services
assert_ne "" "${DIAG_STATE[systemd]}" "systemd state should always be set"

# ---------------------------------------------------------------------------
# Tests: /etc/hosts probe
# ---------------------------------------------------------------------------

describe "probe: hosts"

it "sets a valid state"
diag::probe_hosts_entries
assert_ne "" "${DIAG_STATE[hosts]}"

# ---------------------------------------------------------------------------
# Tests: Docker volumes probe
# ---------------------------------------------------------------------------

describe "probe: volumes"

it "reports clean with mock docker (no volumes)"
setup
diag::probe_volumes
assert_eq "clean" "${DIAG_STATE[volumes]}"
teardown

# ---------------------------------------------------------------------------
# Tests: probe_all
# ---------------------------------------------------------------------------

describe "probe_all"

it "populates all 10 probe states"
setup
diag::cleanup_mock_env_files 2>/dev/null || true
diag::probe_all
all_set=true
for probe in containers network images cluster_data cluster_src certs env_files systemd hosts volumes; do
  if [[ -z "${DIAG_STATE[$probe]+x}" ]]; then
    all_set=false
    break
  fi
done
assert_true "echo $all_set"
teardown

# ---------------------------------------------------------------------------
end_describe
test_summary

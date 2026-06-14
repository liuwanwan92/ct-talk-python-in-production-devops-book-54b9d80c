#!/usr/bin/env bash
# =============================================================================
# test_network_consistency.sh - Validates the Docker network configuration is
# consistent across all compose files and the host setup script.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="network"
begin_tests "Network Consistency"

CH11="book/ch11-example-setup/containers"
SETUP_SCRIPT="book/ch11-example-setup/setup-host-server.sh"

# ---- core-app compose network -----------------------------------------------

assert_file_contains "${CH11}/core-app/compose.yaml" \
    "cluster-network" \
    "core-app compose references cluster-network" \
    "The video-collector must be on cluster-network to be reachable by nginx."

assert_file_contains "${CH11}/core-app/compose.yaml" \
    "external: true" \
    "core-app compose declares cluster-network as external" \
    "The network must be external - it is created once by setup-host-server.sh, not per compose project."

# ---- web-servers compose network --------------------------------------------

assert_file_contains "${CH11}/web-servers/compose.yaml" \
    "cluster-network" \
    "web-servers compose references cluster-network" \
    "Nginx must be on the same cluster-network to reach the video-collector."

assert_file_contains "${CH11}/web-servers/compose.yaml" \
    "external: true" \
    "web-servers compose declares cluster-network as external" \
    "The network must be external - it is created once by setup-host-server.sh."

# ---- setup-host-server.sh network creation ----------------------------------

assert_file_contains "${SETUP_SCRIPT}" \
    "docker network create.*cluster-network" \
    "setup-host-server.sh creates cluster-network" \
    "The host setup script must create the Docker network."

assert_file_contains "${SETUP_SCRIPT}" \
    "--subnet=174\\.44\\.0\\.0/16" \
    "setup-host-server.sh uses subnet 174.44.0.0/16" \
    "The setup script must create cluster-network with the correct subnet for static IPs to work."

# ---- Static IP within subnet ------------------------------------------------

COMPOSE_IP=""
if [ -f "${REPO_ROOT}/${CH11}/core-app/compose.yaml" ]; then
    COMPOSE_IP=$(extract_value_after "ipv4_address:" "${CH11}/core-app/compose.yaml")
fi

if [ -n "$COMPOSE_IP" ]; then
    # Extract first two octets to verify /16 membership
    IP_PREFIX=$(echo "$COMPOSE_IP" | cut -d. -f1-2)
    if [ "$IP_PREFIX" = "174.44" ]; then
        pass "Static IP ${COMPOSE_IP} falls within 174.44.0.0/16 subnet"
    else
        fail "Static IP ${COMPOSE_IP} is OUTSIDE the 174.44.0.0/16 subnet" \
            "A /16 subnet covers 174.44.0.0-174.44.255.255. The IP ${COMPOSE_IP} does not fall in this range."
    fi
else
    fail "Cannot extract ipv4_address from core-app compose" \
        "The compose file may be missing or the ipv4_address field is not set."
fi

# ---- Ch08 should NOT use cluster-network ------------------------------------

CH08_COMPOSE="book/ch08-docker-performance-tips/faster-docker-example/compose.yaml"
assert_file_not_contains "${CH08_COMPOSE}" \
    "cluster-network" \
    "Ch08 compose does NOT reference cluster-network" \
    "Ch08 is a standalone example and should not depend on the ch11 network."

# ---- Summary ----------------------------------------------------------------

finish_tests

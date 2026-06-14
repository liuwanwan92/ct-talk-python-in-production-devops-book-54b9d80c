#!/usr/bin/env bash
# verify_rerun.sh - Re-run stress test for ch11 deployment
#
# Simulates partial cleanup and re-run scenarios that cause the
# "false success" problem: deployment scripts report success but
# the NGINX->App proxy chain is silently broken.
#
# Usage:
#   ./verify_rerun.sh             # Run safe scenarios (no destructive ops)
#   ./verify_rerun.sh --full      # Run all scenarios including destructive ones
#   ./verify_rerun.sh --scenario N  # Run only scenario N
#
# Exit codes:
#   0 = All scenarios passed
#   1 = At least one scenario failed

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CH11_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$CH11_DIR/../../.." && pwd)"

source "${SCRIPT_DIR}/lib_test_helpers.sh"

# --- Configuration ---
APP_CONTAINER="video-collector"
NGINX_CONTAINER="nginx"
APP_PORT=15000
APP_STATIC_IP="174.44.0.100"
APP_NETWORK="cluster-network"
EXPECTED_SUBNET="174.44.0.0/16"
CORE_APP_DIR="${CH11_DIR}/containers/core-app"
WEB_SERVERS_DIR="${CH11_DIR}/containers/web-servers"
VERIFY_SCRIPT="${SCRIPT_DIR}/verify_deployment.sh"
STABILIZE_WAIT=45

MODE="safe"
SINGLE_SCENARIO=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --full)
            MODE="full"
            shift
            ;;
        --scenario)
            SINGLE_SCENARIO="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: $0 [--full] [--scenario N]"
            echo ""
            echo "Re-run stress test: simulates partial cleanup scenarios"
            echo "and verifies the proxy chain survives."
            echo ""
            echo "  --full       Include destructive scenarios (network removal)"
            echo "  --scenario N Run only scenario N (1-8)"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            shift
            ;;
    esac
done

# --- Scenario tracking ---
SCENARIO_TOTAL=0
SCENARIO_PASSED=0
SCENARIO_FAILED=0
SCENARIO_RESULTS=()

# Run a named scenario
run_scenario() {
    local scenario_num="$1"
    local scenario_name="$2"
    local scenario_func="$3"

    SCENARIO_TOTAL=$((SCENARIO_TOTAL + 1))
    echo ""
    echo -e "${_CLR_BOLD}=========================================================${_CLR_RESET}"
    echo -e "${_CLR_BOLD}  Scenario $scenario_num: $scenario_name${_CLR_RESET}"
    echo -e "${_CLR_BOLD}=========================================================${_CLR_RESET}"

    # Run the scenario function
    $scenario_func
    local scenario_rc=$?

    # Run verification
    echo ""
    echo -e "${_CLR_CYAN}  Running acceptance test...${_CLR_RESET}"
    local verify_output
    verify_output=$("$VERIFY_SCRIPT" --quiet 2>&1)
    local verify_rc=$?
    echo "$verify_output" | while IFS= read -r line; do
        echo "    $line"
    done

    if [[ $verify_rc -eq 0 ]]; then
        SCENARIO_PASSED=$((SCENARIO_PASSED + 1))
        SCENARIO_RESULTS+=("[PASS] Scenario $scenario_num: $scenario_name")
        echo -e "  ${_CLR_GREEN}${_CLR_BOLD}>>> Scenario $scenario_num: PASSED${_CLR_RESET}"
    else
        SCENARIO_FAILED=$((SCENARIO_FAILED + 1))
        SCENARIO_RESULTS+=("[FAIL] Scenario $scenario_num: $scenario_name")
        echo -e "  ${_CLR_RED}${_CLR_BOLD}>>> Scenario $scenario_num: FAILED${_CLR_RESET}"
        # Dump proxy chain diagnostics on failure for quick root-cause identification
        dump_proxy_chain_state
    fi
    echo ""
}

# ====================================================================
# SCENARIO FUNCTIONS
# ====================================================================

# --- Scenario 1: Verify current state (baseline) ---
scenario_baseline() {
    echo "  Just running the acceptance test against current deployment."
    echo "  This establishes whether the system is healthy right now."
}

# --- Scenario 2: Idempotent re-run (deploy again, no changes) ---
scenario_idempotent_rerun() {
    echo "  Running build_containers.sh again without any changes."
    echo "  A correct deployment should be idempotent."
    echo ""
    echo -e "  ${_CLR_CYAN}Running: build_containers.sh${_CLR_RESET}"
    local build_output
    build_output=$(bash "${CH11_DIR}/scripts/build_containers.sh" 2>&1)
    local rc=$?
    echo "$build_output" | while IFS= read -r line; do
        echo "    | $line"
    done
    echo "  build_containers.sh exit code: $rc"

    echo "  Waiting ${STABILIZE_WAIT}s for containers to stabilize..."
    sleep "$STABILIZE_WAIT"
}

# --- Scenario 3: Kill app container, wait for auto-restart ---
scenario_kill_app() {
    echo "  Killing the app container (simulating OOM/crash)."
    echo "  With restart:unless-stopped, it should auto-recover."
    echo ""
    if docker_container_is_running "$APP_CONTAINER"; then
        echo -e "  ${_CLR_CYAN}Killing $APP_CONTAINER...${_CLR_RESET}"
        docker kill "$APP_CONTAINER" 2>&1 || true
        echo "  Waiting for auto-restart (up to 60s)..."
        wait_for_container_running "$APP_CONTAINER" 60 || true
        echo "  Waiting ${STABILIZE_WAIT}s for app to become ready..."
        sleep "$STABILIZE_WAIT"
        # Wait specifically for port to be bound (catches Granian startup lag)
        wait_for_http_healthy "http://127.0.0.1:${APP_PORT}/" 45 || true
    else
        echo "  App container not running, skipping kill."
    fi
}

# --- Scenario 4: Kill NGINX container, wait for auto-restart ---
scenario_kill_nginx() {
    echo "  Killing the NGINX container."
    echo ""
    if docker_container_is_running "$NGINX_CONTAINER"; then
        echo -e "  ${_CLR_CYAN}Killing $NGINX_CONTAINER...${_CLR_RESET}"
        docker kill "$NGINX_CONTAINER" 2>&1 || true
        echo "  Waiting for auto-restart (up to 60s)..."
        wait_for_container_running "$NGINX_CONTAINER" 60 || true
        echo "  Waiting ${STABILIZE_WAIT}s for NGINX to become ready..."
        sleep "$STABILIZE_WAIT"
    else
        echo "  NGINX container not running, skipping kill."
    fi
}

# --- Scenario 5: Compose down core-app, then re-deploy ---
scenario_partial_cleanup_app() {
    echo "  Running 'docker compose down' ONLY in core-app directory."
    echo "  This simulates partial cleanup that removes the app but"
    echo "  leaves NGINX running (and the network intact)."
    echo ""
    echo -e "  ${_CLR_CYAN}docker compose down (core-app)...${_CLR_RESET}"
    cd "$CORE_APP_DIR"
    docker compose down 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo "  Waiting 5s..."
    sleep 5

    echo -e "  ${_CLR_CYAN}Re-deploying via build_containers.sh...${_CLR_RESET}"
    bash "${CH11_DIR}/scripts/build_containers.sh" 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo "  Waiting ${STABILIZE_WAIT}s for stabilization..."
    sleep "$STABILIZE_WAIT"
    wait_for_container_running "$APP_CONTAINER" 60 || true
    # Extra wait for Granian to bind port (the most common false-success cause)
    wait_for_http_healthy "http://127.0.0.1:${APP_PORT}/" 45 || true
}

# --- Scenario 6: Compose down web-servers, then re-deploy ---
scenario_partial_cleanup_nginx() {
    echo "  Running 'docker compose down' ONLY in web-servers directory."
    echo "  This removes NGINX but leaves the app running."
    echo ""
    echo -e "  ${_CLR_CYAN}docker compose down (web-servers)...${_CLR_RESET}"
    cd "$WEB_SERVERS_DIR"
    docker compose down 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo "  Waiting 5s..."
    sleep 5

    echo -e "  ${_CLR_CYAN}Re-deploying via build_containers.sh...${_CLR_RESET}"
    bash "${CH11_DIR}/scripts/build_containers.sh" 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo "  Waiting ${STABILIZE_WAIT}s for stabilization..."
    sleep "$STABILIZE_WAIT"
    wait_for_container_running "$NGINX_CONTAINER" 60 || true
}

# --- Scenario 7: Network removed and recreated (destructive) ---
scenario_network_recreate() {
    echo "  WARNING: This is a DESTRUCTIVE scenario."
    echo "  Removing and recreating the cluster-network."
    echo "  Containers will lose network attachment."
    echo ""

    # Stop all containers first
    echo -e "  ${_CLR_CYAN}Stopping all containers...${_CLR_RESET}"
    cd "$CORE_APP_DIR" && docker compose down 2>&1 | while IFS= read -r line; do echo "    | $line"; done
    cd "$WEB_SERVERS_DIR" && docker compose down 2>&1 | while IFS= read -r line; do echo "    | $line"; done

    # Remove the network
    echo -e "  ${_CLR_CYAN}Removing $APP_NETWORK...${_CLR_RESET}"
    docker network rm "$APP_NETWORK" 2>&1 || true
    sleep 2

    # Recreate the network
    echo -e "  ${_CLR_CYAN}Recreating $APP_NETWORK...${_CLR_RESET}"
    docker network create -d bridge "$APP_NETWORK" --subnet="$EXPECTED_SUBNET" 2>&1
    sleep 2

    # Full re-deploy
    echo -e "  ${_CLR_CYAN}Full re-deploy via build_containers.sh...${_CLR_RESET}"
    bash "${CH11_DIR}/scripts/build_containers.sh" 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo "  Waiting ${STABILIZE_WAIT}s for stabilization..."
    sleep "$STABILIZE_WAIT"
    wait_for_container_running "$APP_CONTAINER" 60 || true
    wait_for_container_running "$NGINX_CONTAINER" 60 || true
    wait_for_http_healthy "http://127.0.0.1:${APP_PORT}/" 30 || true
}

# --- Scenario 8: Rapid double deploy ---
scenario_rapid_double_deploy() {
    echo "  Running build_containers.sh twice in quick succession."
    echo "  This tests whether the deployment is safe against"
    echo "  accidental double-runs (common in CI or scripted environments)."
    echo ""

    echo -e "  ${_CLR_CYAN}First run...${_CLR_RESET}"
    bash "${CH11_DIR}/scripts/build_containers.sh" 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo -e "  ${_CLR_CYAN}Second run (immediately after)...${_CLR_RESET}"
    bash "${CH11_DIR}/scripts/build_containers.sh" 2>&1 | while IFS= read -r line; do
        echo "    | $line"
    done

    echo "  Waiting ${STABILIZE_WAIT}s for stabilization..."
    sleep "$STABILIZE_WAIT"
    wait_for_container_running "$APP_CONTAINER" 60 || true
    wait_for_container_running "$NGINX_CONTAINER" 60 || true
    wait_for_http_healthy "http://127.0.0.1:${APP_PORT}/" 30 || true
}

# ====================================================================
# MAIN EXECUTION
# ====================================================================

echo ""
echo -e "${_CLR_BOLD}  Re-Run Stress Test: ch11 Deployment${_CLR_RESET}"
echo -e "  Mode: $MODE"
echo -e "  $(date)"
echo ""

# Pre-flight: verify the acceptance test script exists
if [[ ! -x "$VERIFY_SCRIPT" ]]; then
    echo -e "${_CLR_RED}ERROR: verify_deployment.sh not found or not executable${_CLR_RESET}"
    echo "Expected at: $VERIFY_SCRIPT"
    exit 2
fi

# Pre-flight: verify docker is running
if ! docker info &>/dev/null; then
    echo -e "${_CLR_RED}ERROR: Docker daemon is not running${_CLR_RESET}"
    exit 2
fi

# Define scenario list
declare -A SCENARIO_NAMES
declare -A SCENARIO_FUNCS
declare -A SCENARIO_MODES

SCENARIO_NAMES[1]="Baseline verification (no changes)"
SCENARIO_FUNCS[1]="scenario_baseline"
SCENARIO_MODES[1]="safe"

SCENARIO_NAMES[2]="Idempotent re-run (deploy again, no cleanup)"
SCENARIO_FUNCS[2]="scenario_idempotent_rerun"
SCENARIO_MODES[2]="safe"

SCENARIO_NAMES[3]="Kill app container (test auto-restart + proxy recovery)"
SCENARIO_FUNCS[3]="scenario_kill_app"
SCENARIO_MODES[3]="safe"

SCENARIO_NAMES[4]="Kill NGINX container (test auto-restart)"
SCENARIO_FUNCS[4]="scenario_kill_nginx"
SCENARIO_MODES[4]="safe"

SCENARIO_NAMES[5]="Partial cleanup: compose down core-app + re-deploy"
SCENARIO_FUNCS[5]="scenario_partial_cleanup_app"
SCENARIO_MODES[5]="safe"

SCENARIO_NAMES[6]="Partial cleanup: compose down web-servers + re-deploy"
SCENARIO_FUNCS[6]="scenario_partial_cleanup_nginx"
SCENARIO_MODES[6]="safe"

SCENARIO_NAMES[7]="Network removed and recreated + full re-deploy"
SCENARIO_FUNCS[7]="scenario_network_recreate"
SCENARIO_MODES[7]="full"

SCENARIO_NAMES[8]="Rapid double deploy (idempotency stress)"
SCENARIO_FUNCS[8]="scenario_rapid_double_deploy"
SCENARIO_MODES[8]="safe"

# Determine which scenarios to run
SCENARIOS_TO_RUN=()
if [[ -n "$SINGLE_SCENARIO" ]]; then
    SCENARIOS_TO_RUN=("$SINGLE_SCENARIO")
else
    for i in 1 2 3 4 5 6 7 8; do
        if [[ "$MODE" == "full" ]] || [[ "${SCENARIO_MODES[$i]}" == "safe" ]]; then
            SCENARIOS_TO_RUN+=("$i")
        fi
    done
fi

# Run scenarios
for num in "${SCENARIOS_TO_RUN[@]}"; do
    if [[ -z "${SCENARIO_NAMES[$num]+x}" ]]; then
        echo "Unknown scenario: $num"
        continue
    fi
    run_scenario "$num" "${SCENARIO_NAMES[$num]}" "${SCENARIO_FUNCS[$num]}"
done

# ====================================================================
# SCENARIO SUMMARY
# ====================================================================
echo ""
echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
echo -e "${_CLR_BOLD}  RE-RUN STRESS TEST SUMMARY${_CLR_RESET}"
echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
echo "  Scenarios run:    $SCENARIO_TOTAL"
echo -e "  ${_CLR_GREEN}Passed:         $SCENARIO_PASSED${_CLR_RESET}"
if [[ $SCENARIO_FAILED -gt 0 ]]; then
    echo -e "  ${_CLR_RED}Failed:         $SCENARIO_FAILED${_CLR_RESET}"
else
    echo "  Failed:         $SCENARIO_FAILED"
fi
echo ""

for result in "${SCENARIO_RESULTS[@]}"; do
    if [[ "$result" == *"[PASS]"* ]]; then
        echo -e "  ${_CLR_GREEN}$result${_CLR_RESET}"
    else
        echo -e "  ${_CLR_RED}$result${_CLR_RESET}"
    fi
done

echo ""
if [[ $SCENARIO_FAILED -gt 0 ]]; then
    echo -e "${_CLR_RED}${_CLR_BOLD}  OVERALL: FAILED${_CLR_RESET}"
    echo ""
    echo "  Some re-run scenarios exposed broken proxy chains."
    echo "  Run verify_deployment.sh --diagnose for full details."
    exit 1
else
    echo -e "${_CLR_GREEN}${_CLR_BOLD}  OVERALL: ALL SCENARIOS PASSED${_CLR_RESET}"
    exit 0
fi

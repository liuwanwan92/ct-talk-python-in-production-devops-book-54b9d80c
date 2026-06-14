#!/usr/bin/env bash
# verify_rerun.sh - Re-run stress test for ch08 faster-docker-example
#
# Tests that the simple Flask app survives re-build and re-run cycles.
#
# Usage:
#   ./verify_rerun.sh
#
# Exit codes:
#   0 = All scenarios passed
#   1 = At least one scenario failed

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXAMPLE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERIFY_SCRIPT="${SCRIPT_DIR}/verify_deployment.sh"

APP_CONTAINER="uv-docker-app"
APP_PORT=8080

echo ""
echo "  Re-Run Stress Test: ch08 Faster Docker Example"
echo "  $(date)"
echo ""

if [[ ! -x "$VERIFY_SCRIPT" ]]; then
    echo "ERROR: verify_deployment.sh not found at $VERIFY_SCRIPT"
    exit 2
fi

if ! docker info &>/dev/null; then
    echo "ERROR: Docker not running"
    exit 2
fi

TOTAL=0; PASSED=0; FAILED=0; RESULTS=()

# Color helpers
_CLR_GREEN='\033[0;32m'
_CLR_RED='\033[0;31m'
_CLR_BOLD='\033[1m'
_CLR_RESET='\033[0m'
if [[ ! -t 1 ]] || [[ -n "${NO_COLOR:-}" ]]; then
    _CLR_GREEN=''; _CLR_RED=''; _CLR_BOLD=''; _CLR_RESET=''
fi

# Wait for HTTP 2xx with timeout
wait_for_http() {
    local url="$1" timeout="${2:-30}"
    local elapsed=0 code="000"
    while [[ $elapsed -lt $timeout ]]; do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || echo "000")
        if [[ "$code" =~ ^2[0-9][0-9]$ ]]; then return 0; fi
        sleep 3
        elapsed=$((elapsed + 3))
    done
    echo "  Warning: HTTP $code after ${timeout}s wait"
    return 1
}

run_scenario() {
    local num="$1" name="$2"; shift 2
    TOTAL=$((TOTAL + 1))
    echo ""
    echo -e "${_CLR_BOLD}=== Scenario $num: $name ===${_CLR_RESET}"

    "$@"
    local rc=$?

    echo "  Running acceptance test..."
    "$VERIFY_SCRIPT" 2>&1 | while IFS= read -r line; do echo "    $line"; done
    local vrc=${PIPESTATUS[0]}

    if [[ $vrc -eq 0 ]]; then
        PASSED=$((PASSED + 1))
        RESULTS+=("[PASS] Scenario $num: $name")
        echo -e "  ${_CLR_GREEN}${_CLR_BOLD}>>> Scenario $num: PASSED${_CLR_RESET}"
    else
        FAILED=$((FAILED + 1))
        RESULTS+=("[FAIL] Scenario $num: $name")
        echo -e "  ${_CLR_RED}${_CLR_BOLD}>>> Scenario $num: FAILED${_CLR_RESET}"
        # Diagnostic dump
        echo "  ── Diagnostics ──"
        echo "  container status: $(docker inspect --format='{{.State.Status}}' "$APP_CONTAINER" 2>/dev/null || echo 'not found')"
        echo "  port $APP_PORT open: $( (echo > /dev/tcp/127.0.0.1/$APP_PORT) 2>/dev/null && echo yes || echo no )"
        echo "  recent logs:"
        docker logs --tail 10 "$APP_CONTAINER" 2>&1 | while IFS= read -r line; do echo "    | $line"; done
    fi
}

# Scenario 1: Baseline
run_scenario 1 "Baseline" true

# Scenario 2: Rebuild and restart
scenario_rebuild() {
    echo "  Rebuilding images and restarting..."
    cd "$EXAMPLE_DIR"
    docker compose build linuxbase-faster 2>&1 | tail -3
    docker compose build pythonbase-faster 2>&1 | tail -3
    docker compose build uv-docker-app 2>&1 | tail -3
    docker compose up -d --remove-orphans uv-docker-app 2>&1
    echo "  Waiting for app to start (up to 45s)..."
    wait_for_http "http://127.0.0.1:${APP_PORT}/" 45 || true
}
run_scenario 2 "Full rebuild + restart" scenario_rebuild

# Scenario 3: Kill and auto-restart
scenario_kill() {
    if docker inspect "$APP_CONTAINER" &>/dev/null; then
        echo "  Killing $APP_CONTAINER..."
        docker kill "$APP_CONTAINER" 2>&1 || true
        echo "  Waiting 30s for auto-restart..."
        sleep 30
        # Check if it came back
        local status
        status=$(docker inspect --format='{{.State.Status}}' "$APP_CONTAINER" 2>/dev/null || echo "gone")
        if [[ "$status" != "running" ]]; then
            echo "  Container did not auto-restart, starting manually..."
            cd "$EXAMPLE_DIR"
            docker compose up -d uv-docker-app 2>&1
            sleep 15
        fi
    else
        echo "  Container not found, starting fresh..."
        cd "$EXAMPLE_DIR"
        docker compose up -d uv-docker-app 2>&1
        sleep 15
    fi
}
run_scenario 3 "Kill container + recovery" scenario_kill

# Scenario 4: Compose down + up
scenario_compose_cycle() {
    echo "  docker compose down..."
    cd "$EXAMPLE_DIR"
    docker compose down 2>&1
    echo "  docker compose up -d..."
    docker compose up -d uv-docker-app 2>&1
    echo "  Waiting for app to start (up to 45s)..."
    wait_for_http "http://127.0.0.1:${APP_PORT}/" 45 || true
}
run_scenario 4 "Compose down + up cycle" scenario_compose_cycle

# Summary
echo ""
echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
echo -e "${_CLR_BOLD}  RE-RUN STRESS TEST SUMMARY${_CLR_RESET}"
echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
echo "  Total: $TOTAL  Passed: $PASSED  Failed: $FAILED"
echo ""
for r in "${RESULTS[@]}"; do
    if [[ "$r" == *"[PASS]"* ]]; then
        echo -e "  ${_CLR_GREEN}$r${_CLR_RESET}"
    else
        echo -e "  ${_CLR_RED}$r${_CLR_RESET}"
    fi
done
echo ""
if [[ $FAILED -gt 0 ]]; then
    echo -e "  ${_CLR_RED}${_CLR_BOLD}OVERALL: FAILED${_CLR_RESET}"
    exit 1
else
    echo -e "  ${_CLR_GREEN}${_CLR_BOLD}OVERALL: ALL SCENARIOS PASSED${_CLR_RESET}"
    exit 0
fi

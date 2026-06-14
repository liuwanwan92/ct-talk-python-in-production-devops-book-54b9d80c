#!/usr/bin/env bash
# verify_deployment.sh - Acceptance test for ch08 faster-docker-example
#
# Simpler than ch11: single Flask app on port 8080, no NGINX proxy.
# Verifies that the 3-tier image build chain produces a working container.
#
# Usage:
#   ./verify_deployment.sh
#   ./verify_deployment.sh --build-and-test  # Build images, start, then verify
#
# Exit codes:
#   0 = All checks passed
#   1 = At least one check failed

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXAMPLE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# --- Minimal test framework (self-contained for ch08) ---
_CLR_GREEN='\033[0;32m'
_CLR_RED='\033[0;31m'
_CLR_YELLOW='\033[0;33m'
_CLR_CYAN='\033[0;36m'
_CLR_BOLD='\033[1m'
_CLR_RESET='\033[0m'
TEST_TOTAL=0; TEST_PASSED=0; TEST_FAILED=0; TEST_WARNED=0
FAILURE_DETAILS=()
CURRENT_LAYER=""

if [[ ! -t 1 ]] || [[ -n "${NO_COLOR:-}" ]]; then
    _CLR_GREEN=''; _CLR_RED=''; _CLR_YELLOW=''; _CLR_CYAN=''
    _CLR_BOLD=''; _CLR_RESET=''
fi

layer_header() {
    CURRENT_LAYER="$1"
    echo ""; echo -e "${_CLR_BOLD}=== Layer: $1 ===${_CLR_RESET}"
}
test_pass() {
    TEST_TOTAL=$((TEST_TOTAL + 1)); TEST_PASSED=$((TEST_PASSED + 1))
    echo -e "  ${_CLR_GREEN}[PASS]${_CLR_RESET} $1"
}
test_fail() {
    TEST_TOTAL=$((TEST_TOTAL + 1)); TEST_FAILED=$((TEST_FAILED + 1))
    echo -e "  ${_CLR_RED}[FAIL]${_CLR_RESET} $1"
    if [[ -n "${2:-}" ]]; then
        FAILURE_DETAILS+=("[$CURRENT_LAYER] $1 :: $2")
        echo "$2" | while IFS= read -r line; do
            echo -e "         $line"
        done
    else
        FAILURE_DETAILS+=("[$CURRENT_LAYER] $1")
    fi
}
test_warn() {
    TEST_TOTAL=$((TEST_TOTAL + 1)); TEST_WARNED=$((TEST_WARNED + 1))
    echo -e "  ${_CLR_YELLOW}[WARN]${_CLR_RESET} $1"
}
print_summary() {
    echo ""
    echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
    echo -e "  Total: $TEST_TOTAL  Passed: $TEST_PASSED  Failed: $TEST_FAILED  Warnings: $TEST_WARNED"
    if [[ $TEST_FAILED -gt 0 ]]; then
        echo -e "  ${_CLR_RED}${_CLR_BOLD}RESULT: FAILED${_CLR_RESET}"
        for d in "${FAILURE_DETAILS[@]}"; do echo -e "  ${_CLR_RED}- $d${_CLR_RESET}"; done
    else
        echo -e "  ${_CLR_GREEN}${_CLR_BOLD}RESULT: ALL CHECKS PASSED${_CLR_RESET}"
    fi
    echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
    echo ""
}

# --- Configuration ---
APP_CONTAINER="uv-docker-app"
APP_PORT=8080
BASE_LINUX="linuxbase-faster"
BASE_PYTHON="pythonbase-faster"

BUILD_AND_TEST=false
for arg in "$@"; do
    case "$arg" in
        --build-and-test) BUILD_AND_TEST=true ;;
        --help|-h)
            echo "Usage: $0 [--build-and-test]"
            echo "Acceptance test for ch08 faster-docker-example."
            exit 0
            ;;
    esac
done

echo ""
echo -e "${_CLR_BOLD}  Acceptance Test: ch08 Faster Docker Example${_CLR_RESET}"
echo -e "  $(date)"
echo ""

# ====================================================================
# LAYER 0: PREREQUISITES
# ====================================================================
layer_header "0 - Prerequisites"

if docker info &>/dev/null; then
    test_pass "Docker daemon is running"
else
    test_fail "Docker daemon not running" "Start: sudo systemctl start docker"
fi

if docker compose version &>/dev/null; then
    test_pass "Docker Compose plugin available"
else
    test_fail "Docker Compose plugin missing"
fi

if command -v curl &>/dev/null; then
    test_pass "curl available"
else
    test_fail "curl missing" "Install: sudo apt-get install curl"
fi

# ====================================================================
# LAYER 1: IMAGE BUILD CHAIN
# ====================================================================
layer_header "1 - Docker Images"

# Check all 3 images exist
for img in "$BASE_LINUX" "$BASE_PYTHON" "$APP_CONTAINER"; do
    if docker image inspect "$img" &>/dev/null; then
        test_pass "Image exists: $img"
    else
        test_fail "Image missing: $img" \
            "Build: cd $EXAMPLE_DIR && docker compose build"
    fi
done

# Check image dependency chain (pythonbase depends on linuxbase, app depends on pythonbase)
if docker image inspect "$BASE_LINUX" &>/dev/null; then
    linux_id=$(docker image inspect --format='{{.Id}}' "$BASE_LINUX" 2>/dev/null)
    python_parents=$(docker image inspect --format='{{.Parent}}' "$BASE_PYTHON" 2>/dev/null || echo "")
    # Note: with BuildKit, Parent may be empty. Check history instead.
    if docker history "$BASE_PYTHON" 2>/dev/null | head -20 | grep -q "$BASE_LINUX" 2>/dev/null; then
        test_pass "Image chain: $BASE_PYTHON built from $BASE_LINUX"
    else
        test_warn "Cannot verify image dependency chain (BuildKit may hide this)"
    fi
fi

# ====================================================================
# LAYER 2: CONTAINER STATE
# ====================================================================
layer_header "2 - Container State"

status=$(docker inspect --format='{{.State.Status}}' "$APP_CONTAINER" 2>/dev/null || echo "not found")
if [[ "$status" == "running" ]]; then
    test_pass "Container $APP_CONTAINER is running"
else
    test_fail "Container $APP_CONTAINER not running (status: $status)" \
        "Start: cd $EXAMPLE_DIR && docker compose up -d uv-docker-app"
fi

# Check port binding
if (echo > /dev/tcp/127.0.0.1/$APP_PORT) 2>/dev/null; then
    test_pass "Port $APP_PORT bound on 127.0.0.1"
else
    if [[ "$status" == "running" ]]; then
        test_fail "Port $APP_PORT not bound on 127.0.0.1" \
            "Container running but port not mapped.
Check: docker port $APP_CONTAINER"
    fi
fi

# ====================================================================
# LAYER 3: APPLICATION HEALTH
# ====================================================================
layer_header "3 - Application Health"

if [[ "$status" == "running" ]]; then
    # Check Granian process
    if docker exec "$APP_CONTAINER" pgrep -f granian &>/dev/null; then
        test_pass "Granian process running inside container"
    else
        test_fail "Granian process not found" \
            "Container running but WSGI server missing.
Logs: $(docker logs --tail 10 "$APP_CONTAINER" 2>&1)"
    fi

    # Check port listening
    if docker exec "$APP_CONTAINER" bash -c "echo > /dev/tcp/127.0.0.1/$APP_PORT" 2>/dev/null; then
        test_pass "Port $APP_PORT listening inside container"
    else
        test_fail "Port $APP_PORT not listening inside container"
    fi

    # HTTP check from inside
    internal_code=$(docker exec "$APP_CONTAINER" \
        curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
        http://127.0.0.1:${APP_PORT}/ 2>/dev/null || echo "000")
    if [[ "$internal_code" =~ ^2[0-9][0-9]$ ]]; then
        test_pass "App responds inside container (HTTP $internal_code)"
    elif [[ "$internal_code" == "000" ]]; then
        test_fail "App connection refused inside container"
    else
        test_warn "App returned HTTP $internal_code inside container"
    fi
fi

# ====================================================================
# LAYER 4: END-TO-END HTTP
# ====================================================================
layer_header "4 - End-to-End HTTP"

if [[ "$status" == "running" ]]; then
    http_probe() {
        local url="$1"
        local tmpfile=$(mktemp)
        local code=$(curl -s -o "$tmpfile" -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || echo "000")
        local body=$(cat "$tmpfile" 2>/dev/null || echo "")
        rm -f "$tmpfile"
        echo "$code"
        echo "$body"
    }

    # Simple check
    response=$(curl -s --max-time 10 "http://127.0.0.1:${APP_PORT}/" 2>/dev/null)
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:${APP_PORT}/" 2>/dev/null || echo "000")

    if [[ "$code" =~ ^2[0-9][0-9]$ ]]; then
        test_pass "External HTTP: $code"
        # Check expected content
        if echo "$response" | grep -qi "hello"; then
            test_pass "Response contains expected content (hello)"
        else
            test_warn "Response does not contain expected 'hello' text" \
                "Body (first 200 chars): ${response:0:200}"
        fi
    elif [[ "$code" == "000" ]]; then
        test_fail "External HTTP: connection refused on port $APP_PORT"
    else
        test_fail "External HTTP returned $code" \
            "Expected 200, got $code"
    fi
else
    echo -e "  Skipping HTTP checks (container not running)"
fi

# ====================================================================
# LAYER 5: RE-RUN IDEMPOTENCY
# ====================================================================
layer_header "5 - Re-Run Idempotency"

# Quick check: does docker compose up -d change anything?
if [[ "$status" == "running" ]]; then
    cd "$EXAMPLE_DIR"
    up_output=$(docker compose up -d uv-docker-app 2>&1)
    if echo "$up_output" | grep -q "is up-to-date"; then
        test_pass "docker compose up -d is idempotent (container up-to-date)"
    elif echo "$up_output" | grep -q "Recreated"; then
        test_warn "docker compose up -d recreated the container" \
            "This may indicate configuration drift between compose.yaml
and the running container."
    elif echo "$up_output" | grep -q "Started"; then
        test_warn "docker compose up -d started a new container" \
            "Previous container may not have been running."
    else
        test_pass "docker compose up -d completed"
    fi
fi

# ====================================================================
# RESULTS
# ====================================================================
print_summary

if [[ $TEST_FAILED -gt 0 ]]; then exit 1; else exit 0; fi

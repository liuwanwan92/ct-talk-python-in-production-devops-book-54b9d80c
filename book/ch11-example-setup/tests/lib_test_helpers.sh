#!/usr/bin/env bash
# lib_test_helpers.sh - Shared test utilities for acceptance testing
# Source this file from verify_deployment.sh and verify_rerun.sh
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib_test_helpers.sh"

# Strict mode for THIS file (correctly using -o pipefail)
set -o pipefail
# We do NOT set -e because the test harness must survive individual failures.

# --- Color and formatting ---
if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
    _CLR_GREEN='\033[0;32m'
    _CLR_RED='\033[0;31m'
    _CLR_YELLOW='\033[0;33m'
    _CLR_CYAN='\033[0;36m'
    _CLR_BOLD='\033[1m'
    _CLR_DIM='\033[2m'
    _CLR_RESET='\033[0m'
else
    _CLR_GREEN='' ; _CLR_RED='' ; _CLR_YELLOW='' ; _CLR_CYAN=''
    _CLR_BOLD='' ; _CLR_DIM='' ; _CLR_RESET=''
fi

# --- Counters ---
TEST_TOTAL=0
TEST_PASSED=0
TEST_FAILED=0
TEST_WARNED=0
TEST_SKIPPED=0
CURRENT_LAYER=""
FAILURE_DETAILS=()

# --- Output primitives ---
log_info()  { echo -e "${_CLR_CYAN}[INFO]${_CLR_RESET}  $*"; }
log_warn()  { echo -e "${_CLR_YELLOW}[WARN]${_CLR_RESET}  $*" >&2; }
log_error() { echo -e "${_CLR_RED}[ERROR]${_CLR_RESET} $*" >&2; }

layer_header() {
    CURRENT_LAYER="$1"
    echo ""
    echo -e "${_CLR_BOLD}=== Layer: $1 ===${_CLR_RESET}"
}

# --- Test result recording ---
test_pass() {
    local description="$1"
    TEST_TOTAL=$((TEST_TOTAL + 1))
    TEST_PASSED=$((TEST_PASSED + 1))
    echo -e "  ${_CLR_GREEN}[PASS]${_CLR_RESET} $description"
}

test_fail() {
    local description="$1"
    local detail="${2:-}"
    TEST_TOTAL=$((TEST_TOTAL + 1))
    TEST_FAILED=$((TEST_FAILED + 1))
    echo -e "  ${_CLR_RED}[FAIL]${_CLR_RESET} $description"
    if [[ -n "$detail" ]]; then
        echo "$detail" | while IFS= read -r line; do
            echo -e "         ${_CLR_DIM}${line}${_CLR_RESET}"
        done
        FAILURE_DETAILS+=("[$CURRENT_LAYER] $description :: $detail")
    else
        FAILURE_DETAILS+=("[$CURRENT_LAYER] $description")
    fi
}

test_warn() {
    local description="$1"
    local detail="${2:-}"
    TEST_TOTAL=$((TEST_TOTAL + 1))
    TEST_WARNED=$((TEST_WARNED + 1))
    echo -e "  ${_CLR_YELLOW}[WARN]${_CLR_RESET} $description"
    if [[ -n "$detail" ]]; then
        echo "$detail" | while IFS= read -r line; do
            echo -e "         ${_CLR_DIM}${line}${_CLR_RESET}"
        done
    fi
}

test_skip() {
    local description="$1"
    local reason="${2:-}"
    TEST_TOTAL=$((TEST_TOTAL + 1))
    TEST_SKIPPED=$((TEST_SKIPPED + 1))
    echo -e "  ${_CLR_DIM}[SKIP] $description${_CLR_RESET}"
    if [[ -n "$reason" ]]; then
        echo -e "         ${_CLR_DIM}Reason: ${reason}${_CLR_RESET}"
    fi
}

# --- Summary and exit code ---
print_summary() {
    echo ""
    echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
    echo -e "${_CLR_BOLD}  ACCEPTANCE TEST SUMMARY${_CLR_RESET}"
    echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
    echo -e "  Total checks:   $TEST_TOTAL"
    echo -e "  ${_CLR_GREEN}Passed:       $TEST_PASSED${_CLR_RESET}"
    if [[ $TEST_FAILED -gt 0 ]]; then
        echo -e "  ${_CLR_RED}Failed:       $TEST_FAILED${_CLR_RESET}"
    else
        echo -e "  Failed:       $TEST_FAILED"
    fi
    if [[ $TEST_WARNED -gt 0 ]]; then
        echo -e "  ${_CLR_YELLOW}Warnings:     $TEST_WARNED${_CLR_RESET}"
    else
        echo -e "  Warnings:     $TEST_WARNED"
    fi
    echo -e "  Skipped:      $TEST_SKIPPED"
    echo -e "${_CLR_BOLD}=======================================================${_CLR_RESET}"
    if [[ $TEST_FAILED -gt 0 ]]; then
        echo ""
        echo -e "${_CLR_RED}${_CLR_BOLD}  RESULT: FAILED${_CLR_RESET}"
        echo ""
        echo -e "${_CLR_RED}  Failure details:${_CLR_RESET}"
        local i=1
        for detail in "${FAILURE_DETAILS[@]}"; do
            echo -e "    ${_CLR_RED}${i}. ${detail}${_CLR_RESET}"
            i=$((i + 1))
        done
    elif [[ $TEST_WARNED -gt 0 ]]; then
        echo ""
        echo -e "${_CLR_YELLOW}${_CLR_BOLD}  RESULT: PASSED WITH WARNINGS${_CLR_RESET}"
    else
        echo ""
        echo -e "${_CLR_GREEN}${_CLR_BOLD}  RESULT: ALL CHECKS PASSED${_CLR_RESET}"
    fi
    echo ""
}

# Exit codes: 0 = all passed, 1 = at least one failure
result_exit_code() {
    if [[ $TEST_FAILED -gt 0 ]]; then echo 1; else echo 0; fi
}

# --- Prerequisite checks ---
require_command() {
    local cmd="$1"
    local hint="${2:-}"
    if command -v "$cmd" &>/dev/null; then
        test_pass "Command available: $cmd"
        return 0
    else
        test_fail "Command missing: $cmd" "$hint"
        return 1
    fi
}

require_docker_running() {
    if docker info &>/dev/null; then
        test_pass "Docker daemon is running"
        return 0
    else
        test_fail "Docker daemon is not running or not accessible" \
            "Run: sudo systemctl start docker"
        return 1
    fi
}

# --- Docker inspection helpers ---
docker_container_is_running() {
    local container_name="$1"
    local state
    state=$(docker inspect --format='{{.State.Status}}' "$container_name" 2>/dev/null) || return 1
    [[ "$state" == "running" ]]
}

docker_container_exists() {
    local container_name="$1"
    docker inspect "$container_name" &>/dev/null
}

docker_container_status() {
    local container_name="$1"
    docker inspect --format='{{.State.Status}}' "$container_name" 2>/dev/null || echo "<not found>"
}

docker_container_uptime_seconds() {
    local container_name="$1"
    local started_at
    started_at=$(docker inspect --format='{{.State.StartedAt}}' "$container_name" 2>/dev/null) || { echo 0; return; }
    if [[ "$started_at" == "0001-01-01T00:00:00Z" ]] || [[ -z "$started_at" ]]; then
        echo 0; return
    fi
    local start_epoch now_epoch
    start_epoch=$(date -d "$started_at" +%s 2>/dev/null) || { echo 0; return; }
    now_epoch=$(date +%s)
    echo $(( now_epoch - start_epoch ))
}

docker_container_restart_count() {
    local container_name="$1"
    docker inspect --format='{{.RestartCount}}' "$container_name" 2>/dev/null || echo "<unknown>"
}

docker_container_ip() {
    local container_name="$1"
    local network_name="$2"
    docker inspect --format="{{.NetworkSettings.Networks.${network_name}.IPAddress}}" \
        "$container_name" 2>/dev/null || echo ""
}

docker_container_on_network() {
    local container_name="$1"
    local network_name="$2"
    local ip
    ip=$(docker_container_ip "$container_name" "$network_name")
    [[ -n "$ip" ]] && [[ "$ip" != "null" ]] && [[ "$ip" != "<no value>" ]]
}

docker_container_health() {
    local container_name="$1"
    docker inspect \
        --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
        "$container_name" 2>/dev/null || echo "<not found>"
}

docker_container_restart_policy() {
    local container_name="$1"
    docker inspect --format='{{.HostConfig.RestartPolicy.Name}}' \
        "$container_name" 2>/dev/null || echo "<not found>"
}

docker_container_pid1_cmd() {
    local container_name="$1"
    docker inspect --format='{{.Path}}' "$container_name" 2>/dev/null || echo "<not found>"
}

docker_container_has_process() {
    local container_name="$1"
    local process_pattern="$2"
    docker exec "$container_name" pgrep -f "$process_pattern" &>/dev/null
}

docker_container_port_listening() {
    local container_name="$1"
    local port="$2"
    if docker exec "$container_name" sh -c \
        "ss -tln 2>/dev/null | grep -q ':${port} '" 2>/dev/null; then
        return 0
    fi
    if docker exec "$container_name" sh -c \
        "netstat -tln 2>/dev/null | grep -q ':${port} '" 2>/dev/null; then
        return 0
    fi
    if docker exec "$container_name" bash -c \
        "echo > /dev/tcp/127.0.0.1/${port}" 2>/dev/null; then
        return 0
    fi
    if docker exec "$container_name" sh -c \
        "curl -sf --max-time 3 http://127.0.0.1:${port}/ >/dev/null 2>&1" 2>/dev/null; then
        return 0
    fi
    return 1
}

# --- Network inspection helpers ---
docker_network_exists() {
    local network_name="$1"
    docker network inspect "$network_name" &>/dev/null
}

docker_network_subnet() {
    local network_name="$1"
    docker network inspect \
        --format='{{(index .IPAM.Config 0).Subnet}}' \
        "$network_name" 2>/dev/null || echo ""
}

docker_network_driver() {
    local network_name="$1"
    docker network inspect --format='{{.Driver}}' "$network_name" 2>/dev/null || echo ""
}

docker_network_containers() {
    local network_name="$1"
    docker network inspect \
        --format='{{range $k, $v := .Containers}}{{$v.Name}}={{$v.IPv4Address}} {{end}}' \
        "$network_name" 2>/dev/null || echo ""
}

# --- HTTP probe functions ---
http_status_code() {
    local url="$1"
    shift
    curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@" "$url" 2>/dev/null || echo "000"
}

HTTP_PROBE_CODE="000"
HTTP_PROBE_BODY=""

http_probe() {
    local url="$1"
    shift
    local tmpfile
    tmpfile=$(mktemp)
    HTTP_PROBE_CODE=$(curl -s -o "$tmpfile" -w '%{http_code}' --max-time 10 "$@" "$url" 2>/dev/null) || HTTP_PROBE_CODE="000"
    HTTP_PROBE_BODY=$(cat "$tmpfile" 2>/dev/null) || HTTP_PROBE_BODY=""
    rm -f "$tmpfile"
}

http_is_healthy() {
    local url="$1"
    shift
    local code
    code=$(http_status_code "$url" "$@")
    [[ "$code" =~ ^2[0-9][0-9]$ ]]
}

docker_http_status_code() {
    local container_name="$1"
    local url="$2"
    shift 2
    docker exec "$container_name" curl -s -o /dev/null -w '%{http_code}' \
        --max-time 10 "$@" "$url" 2>/dev/null || echo "000"
}

# --- Port reachability from host ---
tcp_port_open() {
    local host="$1"
    local port="$2"
    local timeout="${3:-3}"
    if (echo > "/dev/tcp/$host/$port") 2>/dev/null; then
        return 0
    fi
    if command -v nc &>/dev/null; then
        nc -z -w "$timeout" "$host" "$port" &>/dev/null && return 0
    fi
    return 1
}

# --- Inter-container connectivity ---
docker_can_reach() {
    local from_container="$1"
    local target_host="$2"
    local target_port="$3"
    local timeout="${4:-5}"
    if docker exec "$from_container" curl -sf --max-time "$timeout" \
        "http://${target_host}:${target_port}/" &>/dev/null; then
        return 0
    fi
    if docker exec "$from_container" bash -c \
        "echo > /dev/tcp/${target_host}/${target_port}" 2>/dev/null; then
        return 0
    fi
    if docker exec "$from_container" wget -q --timeout="$timeout" -O /dev/null \
        "http://${target_host}:${target_port}/" 2>/dev/null; then
        return 0
    fi
    return 1
}

# --- Diagnostic capture ---
capture_container_diagnostics() {
    local container_name="$1"
    local output=""
    output+="--- Container: ${container_name} ---\n"
    if ! docker_container_exists "$container_name"; then
        output+="  STATUS: Container does not exist\n"
        echo -e "$output"
        return
    fi
    local status
    status=$(docker_container_status "$container_name")
    output+="  STATUS: ${status}\n"
    if [[ "$status" == "running" ]]; then
        local uptime
        uptime=$(docker_container_uptime_seconds "$container_name")
        output+="  UPTIME: ${uptime}s\n"
        output+="  RESTARTS: $(docker_container_restart_count "$container_name")\n"
        output+="  HEALTH: $(docker_container_health "$container_name")\n"
        output+="  RESTART_POLICY: $(docker_container_restart_policy "$container_name")\n"
        output+="  PID1: $(docker_container_pid1_cmd "$container_name")\n"
        local networks
        networks=$(docker inspect \
            --format='{{range $k, $v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}}' \
            "$container_name" 2>/dev/null)
        output+="  NETWORKS: ${networks}\n"
        local ports
        ports=$(docker inspect \
            --format='{{range $p, $conf := .NetworkSettings.Ports}}{{$p}} -> {{(index $conf 0).HostPort}} {{end}}' \
            "$container_name" 2>/dev/null)
        output+="  PORTS: ${ports}\n"
        output+="  RECENT LOGS (last 20 lines):\n"
        local logs
        logs=$(docker logs --tail 20 "$container_name" 2>&1)
        output+="$(echo "$logs" | while IFS= read -r line; do echo "    | $line"; done)\n"
    fi
    echo -e "$output"
}

capture_network_diagnostics() {
    local network_name="$1"
    local output=""
    output+="--- Network: ${network_name} ---\n"
    if ! docker_network_exists "$network_name"; then
        output+="  STATUS: Network does not exist\n"
        echo -e "$output"
        return
    fi
    output+="  DRIVER: $(docker_network_driver "$network_name")\n"
    output+="  SUBNET: $(docker_network_subnet "$network_name")\n"
    output+="  ATTACHED CONTAINERS: $(docker_network_containers "$network_name")\n"
    echo -e "$output"
}

capture_all_diagnostics() {
    local output=""
    output+="\n${_CLR_BOLD}=== FULL DIAGNOSTIC CAPTURE ===${_CLR_RESET}\n\n"
    output+="--- Docker Version ---\n"
    output+="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)\n\n"
    output+="--- Docker Compose Version ---\n"
    output+="$(docker compose version 2>/dev/null || echo unknown)\n\n"
    output+="--- Running Containers ---\n"
    output+="$(docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null)\n\n"
    output+="--- Docker Networks ---\n"
    output+="$(docker network ls --format 'table {{.Name}}\t{{.Driver}}\t{{.Scope}}' 2>/dev/null)\n\n"
    for ctr in video-collector nginx certbot; do
        output+="$(capture_container_diagnostics "$ctr")\n"
    done
    output+="$(capture_network_diagnostics "cluster-network")\n"
    echo -e "$output"
}

# --- Wait helpers ---
wait_for_container_running() {
    local container_name="$1"
    local timeout="${2:-60}"
    local interval=2
    local elapsed=0
    log_info "Waiting for container '$container_name' to be running (timeout: ${timeout}s)..."
    while [[ $elapsed -lt $timeout ]]; do
        if docker_container_is_running "$container_name"; then
            log_info "Container '$container_name' is running after ${elapsed}s"
            return 0
        fi
        sleep "$interval"
        elapsed=$((elapsed + interval))
    done
    log_error "Timed out waiting for container '$container_name' after ${timeout}s"
    return 1
}

wait_for_http_healthy() {
    local url="$1"
    local timeout="${2:-60}"
    shift 2 2>/dev/null || shift $#
    local interval=3
    local elapsed=0
    local last_code="000"
    log_info "Waiting for HTTP 2xx from '$url' (timeout: ${timeout}s)..."
    while [[ $elapsed -lt $timeout ]]; do
        last_code=$(http_status_code "$url" "$@" 2>/dev/null)
        if [[ "$last_code" =~ ^2[0-9][0-9]$ ]]; then
            log_info "HTTP endpoint '$url' returned $last_code after ${elapsed}s"
            return 0
        fi
        sleep "$interval"
        elapsed=$((elapsed + interval))
    done
    log_error "Timed out waiting for HTTP 2xx from '$url' after ${timeout}s (last code: $last_code)"
    return 1
}

wait_for_container_reachable() {
    local from_container="$1"
    local target_host="$2"
    local target_port="$3"
    local timeout="${4:-60}"
    local interval=3
    local elapsed=0
    log_info "Waiting for $from_container to reach $target_host:$target_port (timeout: ${timeout}s)..."
    while [[ $elapsed -lt $timeout ]]; do
        if docker_can_reach "$from_container" "$target_host" "$target_port" 5; then
            log_info "Reachability confirmed after ${elapsed}s"
            return 0
        fi
        sleep "$interval"
        elapsed=$((elapsed + interval))
    done
    log_error "Timed out: $from_container cannot reach $target_host:$target_port after ${timeout}s"
    return 1
}

# --- Known-issues detection ---
check_script_pipefail_bug() {
    local script_path="$1"
    local script_name
    script_name=$(basename "$script_path")
    if [[ ! -f "$script_path" ]]; then
        test_skip "pipefail check for $script_name" "File not found: $script_path"
        return
    fi
    # Look for buggy pattern: set -eu pipefail (without -o)
    if grep -q 'set -eu pipefail' "$script_path" 2>/dev/null; then
        if ! grep -q 'set -euo pipefail' "$script_path" 2>/dev/null; then
            test_warn "Script $script_name: 'set -eu pipefail' does NOT enable pipefail" \
                "Correct: 'set -euo pipefail'. Without '-o', the word pipefail
is treated as a positional arg, not a shell option.
Pipeline errors will NOT cause the script to exit."
            return
        fi
    fi
    if grep -q 'set -euo pipefail' "$script_path" 2>/dev/null; then
        test_pass "Script $script_name has correct 'set -euo pipefail'"
    elif grep -q 'set.*-o pipefail' "$script_path" 2>/dev/null; then
        test_pass "Script $script_name has pipefail enabled (alternate syntax)"
    else
        test_warn "Script $script_name has no pipefail protection" \
            "Consider adding 'set -euo pipefail' for robust error handling."
    fi
}

check_compose_healthcheck() {
    local compose_path="$1"
    local service_name="$2"
    if [[ ! -f "$compose_path" ]]; then
        test_skip "Healthcheck review for $service_name" "Compose file not found"
        return
    fi
    # Check if healthcheck is commented out
    if grep -q '^[[:space:]]*#[[:space:]]*healthcheck:' "$compose_path" 2>/dev/null; then
        test_warn "Service $service_name has healthcheck COMMENTED OUT" \
            "The healthcheck is defined but disabled. Docker cannot detect
if the app process becomes unresponsive inside the container."
    elif grep -q '^[[:space:]]*healthcheck:' "$compose_path" 2>/dev/null; then
        if grep -A5 'healthcheck:' "$compose_path" | grep -q 'service nginx status' 2>/dev/null; then
            test_warn "Service $service_name healthcheck only tests 'service nginx status'" \
                "This does NOT verify backend reachability or proxy chain health.
A 502 response still passes this healthcheck."
        else
            test_pass "Service $service_name has an active healthcheck"
        fi
    else
        test_warn "Service $service_name has NO healthcheck defined" \
            "Consider adding a healthcheck to detect unresponsive services."
    fi
}

# --- Scenario helpers (used by verify_rerun.sh) ---
scenario_header() {
    local num="$1" total="$2" title="$3"
    echo ""
    echo -e "${_CLR_BOLD}═══ Scenario ${num}/${total}: ${title} ═══${_CLR_RESET}"
}

scenario_step() {
    local label="$1"
    echo -e "  ${_CLR_CYAN}[${label}]${_CLR_RESET}"
}

# --- Proxy chain diagnostic dump ---
dump_proxy_chain_state() {
    echo -e "${_CLR_DIM}"
    echo "  ── Proxy Chain Diagnostics ──"

    echo "  [nginx container]"
    local nginx_status
    nginx_status=$(docker_container_status "nginx")
    echo "    status:   ${nginx_status}"
    if [[ "$nginx_status" == "running" ]]; then
        echo "    health:   $(docker_container_health "nginx")"
        echo "    uptime:   $(docker_container_uptime_seconds "nginx")s"
        echo "    restarts: $(docker_container_restart_count "nginx")"
    fi

    echo "  [video-collector container]"
    local app_status
    app_status=$(docker_container_status "video-collector")
    echo "    status:   ${app_status}"
    if [[ "$app_status" == "running" ]]; then
        local app_ip
        app_ip=$(docker_container_ip "video-collector" "cluster-network")
        echo "    IP:       ${app_ip}"
        echo "    health:   $(docker_container_health "video-collector")"
        echo "    uptime:   $(docker_container_uptime_seconds "video-collector")s"
        echo "    restarts: $(docker_container_restart_count "video-collector")"

        echo "  [connectivity]"
        if [[ -n "$app_ip" ]] && [[ "$app_ip" != "<no value>" ]]; then
            if docker_can_reach "nginx" "$app_ip" "15000" 3; then
                echo "    nginx → app (${app_ip}:15000): reachable"
            else
                echo "    nginx → app (${app_ip}:15000): UNREACHABLE"
            fi
            local internal_code
            internal_code=$(docker_http_status_code "nginx" "http://${app_ip}:15000/" 2>/dev/null)
            echo "    nginx HTTP → app: ${internal_code}"
        fi
    fi

    echo "  [end-to-end]"
    local proxy_code direct_code
    proxy_code=$(http_status_code "http://localhost:80/" -H "Host: video-collector-test.com" 2>/dev/null)
    direct_code=$(http_status_code "http://localhost:15000/" 2>/dev/null)
    echo "    host → nginx:80 (proxy):    ${proxy_code}"
    echo "    host → app:15000 (direct):  ${direct_code}"

    echo -e "${_CLR_RESET}"
}

# --- Systemd ordering check ---
check_systemd_ordering() {
    local service_name="$1"
    local unit_file="/etc/systemd/system/${service_name}.service"
    if [[ ! -f "$unit_file" ]]; then
        test_skip "Systemd ordering check for $service_name" "Unit file not found: $unit_file"
        return
    fi
    if [[ "$service_name" == "web-servers" ]]; then
        if grep -q "After=.*core-app" "$unit_file"; then
            test_pass "Systemd $service_name has After= dependency on core-app"
        else
            test_warn "Systemd $service_name has NO After= dependency on core-app" \
                "On reboot, nginx may start before the app container is ready,
causing transient 502 errors. Consider adding:
  After=docker.service core-app.service
  Requires=core-app.service"
        fi
    else
        test_pass "Systemd $service_name unit file exists"
    fi
}

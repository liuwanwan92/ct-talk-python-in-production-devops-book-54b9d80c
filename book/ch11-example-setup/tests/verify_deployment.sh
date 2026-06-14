#!/usr/bin/env bash
# verify_deployment.sh - Acceptance test for ch11 production deployment
#
# Verifies that the NGINX -> App proxy chain is actually working,
# not just that deployment scripts exited with code 0.
#
# Usage:
#   ./verify_deployment.sh              # Run all checks
#   ./verify_deployment.sh --diagnose   # Run checks + dump full diagnostics on failure
#   ./verify_deployment.sh --quiet      # Suppress INFO messages
#
# Exit codes:
#   0 = All checks passed
#   1 = At least one check failed

set -o pipefail

# --- Resolve paths ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTS_DIR="$SCRIPT_DIR"
CH11_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$CH11_DIR/../../.." && pwd)"

source "${TESTS_DIR}/lib_test_helpers.sh"

# --- Configuration ---
APP_CONTAINER="video-collector"
APP_PORT=15000
APP_STATIC_IP="174.44.0.100"
APP_NETWORK="cluster-network"
NGINX_CONTAINER="nginx"
NGINX_HTTP_PORT=80
NGINX_HOST_HEADER="video-collector-test.com"
EXPECTED_SUBNET="174.44.0.0/16"

DIAGNOSE_ON_FAIL=false
QUIET=false

for arg in "$@"; do
    case "$arg" in
        --diagnose) DIAGNOSE_ON_FAIL=true ;;
        --quiet)    QUIET=true ;;
        --help|-h)
            echo "Usage: $0 [--diagnose] [--quiet]"
            echo "Acceptance test for ch11 Docker deployment."
            exit 0
            ;;
        *) echo "Unknown argument: $arg" >&2; exit 2 ;;
    esac
done

if $QUIET; then
    log_info() { :; }
fi

echo ""
echo -e "${_CLR_BOLD}  Acceptance Test: ch11 Production Deployment${_CLR_RESET}"
echo -e "  $(date)"
echo ""

# ====================================================================
# LAYER 0: PREREQUISITES
# ====================================================================
layer_header "0 - Prerequisites"

require_docker_running || true
require_command "curl" "Install: sudo apt-get install curl" || true
require_command "docker" "Install Docker: see setup-host-server.sh" || true

if docker compose version &>/dev/null; then
    test_pass "Docker Compose plugin is available"
else
    test_fail "Docker Compose plugin is not available" \
        "Install: sudo apt-get install docker-compose-plugin"
fi

# ====================================================================
# LAYER 1: NETWORK INFRASTRUCTURE
# ====================================================================
layer_header "1 - Network Infrastructure"

if docker_network_exists "$APP_NETWORK"; then
    test_pass "Docker network exists: $APP_NETWORK"
else
    test_fail "Docker network does not exist: $APP_NETWORK" \
        "Create: docker network create -d bridge cluster-network --subnet=${EXPECTED_SUBNET}"
fi

actual_subnet=$(docker_network_subnet "$APP_NETWORK")
if [[ "$actual_subnet" == "$EXPECTED_SUBNET" ]]; then
    test_pass "Network subnet correct: $actual_subnet"
elif [[ -n "$actual_subnet" ]]; then
    test_fail "Network subnet mismatch" \
        "Expected: $EXPECTED_SUBNET  Actual: $actual_subnet
NGINX proxy_pass relies on static IP ${APP_STATIC_IP} within this subnet."
else
    test_skip "Network subnet check" "Network does not exist"
fi

actual_driver=$(docker_network_driver "$APP_NETWORK")
if [[ "$actual_driver" == "bridge" ]]; then
    test_pass "Network driver is bridge"
elif [[ -n "$actual_driver" ]]; then
    test_warn "Network driver is $actual_driver (expected bridge)"
fi

# ====================================================================
# LAYER 2: CONTAINER STATE
# ====================================================================
layer_header "2 - Container State"

# --- App Container ---
if docker_container_is_running "$APP_CONTAINER"; then
    test_pass "Container $APP_CONTAINER is running"
else
    actual_status=$(docker_container_status "$APP_CONTAINER")
    test_fail "Container $APP_CONTAINER is not running (status: $actual_status)" \
        "$(capture_container_diagnostics "$APP_CONTAINER")"
fi

app_ip=$(docker_container_ip "$APP_CONTAINER" "$APP_NETWORK")
if [[ "$app_ip" == "$APP_STATIC_IP" ]]; then
    test_pass "App has correct static IP: $app_ip"
elif [[ -n "$app_ip" ]] && [[ "$app_ip" != "null" ]] && [[ "$app_ip" != "<no value>" ]]; then
    test_fail "App has WRONG static IP" \
        "Expected: $APP_STATIC_IP  Actual: $app_ip
NGINX proxy_pass is hardcoded to http://${APP_STATIC_IP}:${APP_PORT}"
else
    if docker_container_is_running "$APP_CONTAINER"; then
        test_fail "App has NO IP on $APP_NETWORK" \
            "Container running but not attached to cluster-network.
This happens after partial cleanup where docker compose down
removes network attachment but network is recreated without re-attach."
    else
        test_skip "App IP check" "Container not running"
    fi
fi

if docker_container_on_network "$APP_CONTAINER" "$APP_NETWORK"; then
    test_pass "App attached to $APP_NETWORK"
fi

# --- NGINX Container ---
if docker_container_is_running "$NGINX_CONTAINER"; then
    test_pass "Container $NGINX_CONTAINER is running"
else
    actual_status=$(docker_container_status "$NGINX_CONTAINER")
    test_fail "Container $NGINX_CONTAINER is not running (status: $actual_status)" \
        "$(capture_container_diagnostics "$NGINX_CONTAINER")"
fi

if docker_container_on_network "$NGINX_CONTAINER" "$APP_NETWORK"; then
    test_pass "NGINX attached to $APP_NETWORK"
else
    if docker_container_is_running "$NGINX_CONTAINER"; then
        test_fail "NGINX NOT attached to $APP_NETWORK" \
            "NGINX needs cluster-network to reach app at ${APP_STATIC_IP}.
Run: docker network inspect cluster-network"
    fi
fi

# Check for stale containers
orphans=$(docker ps -a --filter "label=com.docker.compose.project" \
    --format '{{.Names}}: {{.Status}}' 2>/dev/null \
    | grep -E '(core-app|web-servers|video-collector|nginx)' \
    | grep -v 'running' || true)
if [[ -n "$orphans" ]]; then
    test_warn "Non-running containers from compose projects found" \
        "$orphans"
else
    test_pass "No stale compose containers"
fi

# ====================================================================
# LAYER 3: INDIVIDUAL SERVICE HEALTH (Internal)
# ====================================================================
layer_header "3 - Individual Service Health"

if ! docker_container_is_running "$APP_CONTAINER"; then
    test_skip "App internal health" "Container not running"
else
    # Check Granian process
    if docker_container_has_process "$APP_CONTAINER" "granian"; then
        test_pass "Granian process running inside app container"
    else
        test_fail "Granian process NOT found in app container" \
            "Container running but WSGI server missing.
Entrypoint may have crashed but container stays alive.
Recent logs:
$(docker logs --tail 10 "$APP_CONTAINER" 2>&1)"
    fi

    # Check port listening
    if docker_container_port_listening "$APP_CONTAINER" "$APP_PORT"; then
        test_pass "App port $APP_PORT listening inside container"
    else
        test_fail "App port $APP_PORT NOT listening inside container" \
            "Granian should bind to 0.0.0.0:${APP_PORT}.
Check: docker logs $APP_CONTAINER"
    fi

    # HTTP from inside
    internal_code=$(docker_http_status_code "$APP_CONTAINER" "http://127.0.0.1:${APP_PORT}/")
    if [[ "$internal_code" =~ ^2[0-9][0-9]$ ]] || [[ "$internal_code" =~ ^3[0-9][0-9]$ ]]; then
        test_pass "App responds inside container (HTTP $internal_code)"
    elif [[ "$internal_code" == "000" ]]; then
        test_fail "App connection refused inside container" \
            "curl to 127.0.0.1:${APP_PORT} from inside container failed.
Process may be starting up or crashed."
    else
        test_warn "App returned HTTP $internal_code inside container" \
            "Server responds but with non-2xx. May be normal (404 on /)."
    fi
fi

if ! docker_container_is_running "$NGINX_CONTAINER"; then
    test_skip "NGINX internal health" "Container not running"
else
    if docker_container_has_process "$NGINX_CONTAINER" "nginx"; then
        test_pass "NGINX process running inside container"
    else
        test_fail "NGINX process NOT found inside container"
    fi

    if docker_container_port_listening "$NGINX_CONTAINER" "80"; then
        test_pass "NGINX port 80 listening inside container"
    else
        test_fail "NGINX port 80 NOT listening inside container" \
            "Check: docker logs $NGINX_CONTAINER"
    fi

    if docker exec "$NGINX_CONTAINER" nginx -t &>/dev/null; then
        test_pass "NGINX config syntax valid"
    else
        test_fail "NGINX config has syntax errors" \
            "$(docker exec "$NGINX_CONTAINER" nginx -t 2>&1)"
    fi
fi

# ====================================================================
# LAYER 4: HOST-LEVEL PORT BINDING
# ====================================================================
layer_header "4 - Host-Level Port Binding"

if tcp_port_open "127.0.0.1" "$APP_PORT"; then
    test_pass "App port $APP_PORT accessible from host"
else
    if docker_container_is_running "$APP_CONTAINER"; then
        test_fail "App port $APP_PORT NOT accessible from host" \
            "Container running but port not bound on 127.0.0.1:${APP_PORT}.
Check: docker port $APP_CONTAINER"
    else
        test_skip "App host port" "Container not running"
    fi
fi

if tcp_port_open "0.0.0.0" "$NGINX_HTTP_PORT" 2>/dev/null \
    || tcp_port_open "127.0.0.1" "$NGINX_HTTP_PORT"; then
    test_pass "NGINX port $NGINX_HTTP_PORT accessible from host"
else
    if docker_container_is_running "$NGINX_CONTAINER"; then
        test_fail "NGINX port $NGINX_HTTP_PORT NOT accessible from host" \
            "Container running but port not bound.
Note: port 80 may require root or specific capabilities."
    else
        test_skip "NGINX host port" "Container not running"
    fi
fi

# ====================================================================
# LAYER 5: END-TO-END PROXY CHAIN (THE CRITICAL CHECK)
# ====================================================================
layer_header "5 - End-to-End Proxy Chain"

# This layer catches the "false success" problem: deploy scripts
# exit 0 while the proxy chain is silently broken.

# 5a: Direct access to app
if docker_container_is_running "$APP_CONTAINER"; then
    direct_code=$(http_status_code "http://127.0.0.1:${APP_PORT}/")
    if [[ "$direct_code" =~ ^2[0-9][0-9]$ ]] || [[ "$direct_code" =~ ^3[0-9][0-9]$ ]]; then
        test_pass "Direct app access via host:$APP_PORT (HTTP $direct_code)"
    elif [[ "$direct_code" == "000" ]]; then
        test_fail "Direct app access: connection refused on port $APP_PORT" \
            "App running but not reachable from host. Port mapping broken.
Check: docker port $APP_CONTAINER"
    else
        test_warn "Direct app access returned HTTP $direct_code"
    fi
fi

# 5b: NGINX -> App proxy chain
if docker_container_is_running "$NGINX_CONTAINER" \
    && docker_container_is_running "$APP_CONTAINER"; then

    # Can NGINX reach the app?
    if docker_can_reach "$NGINX_CONTAINER" "$APP_STATIC_IP" "$APP_PORT" 5; then
        test_pass "NGINX can reach app at ${APP_STATIC_IP}:${APP_PORT}"
    else
        test_fail "NGINX CANNOT reach app at ${APP_STATIC_IP}:${APP_PORT}" \
            "ROOT CAUSE of silent 502. Deploy script exited 0 but proxy broken.
Causes: app lost network attachment, wrong IP, network recreated
without re-attach, or app still starting.
Network state: $(docker_network_containers "$APP_NETWORK")"
    fi

    # Full proxy chain via HTTP
    proxy_code=$(http_status_code "http://127.0.0.1:${NGINX_HTTP_PORT}/" \
        -H "Host: ${NGINX_HOST_HEADER}")

    if [[ "$proxy_code" =~ ^2[0-9][0-9]$ ]]; then
        test_pass "Proxy chain OK: NGINX:80 -> App:${APP_PORT} (HTTP $proxy_code)"
    elif [[ "$proxy_code" == "502" ]]; then
        nginx_err=$(docker exec "$NGINX_CONTAINER" tail -5 /var/log/nginx/error.log 2>/dev/null || echo "could not read logs")
        test_fail "PROXY BROKEN: NGINX returns 502 Bad Gateway" \
            "NGINX running but upstream unreachable. Classic false-success.
Users see 502 error page while deploy reported success.
NGINX error log:
$nginx_err"
    elif [[ "$proxy_code" == "504" ]]; then
        test_fail "PROXY BROKEN: NGINX returns 504 Gateway Timeout" \
            "NGINX reaches app IP but app not responding.
Granian may be hung or overloaded."
    elif [[ "$proxy_code" == "503" ]]; then
        test_fail "PROXY BROKEN: NGINX returns 503 Service Unavailable"
    elif [[ "$proxy_code" == "000" ]]; then
        test_fail "Cannot connect to NGINX on port $NGINX_HTTP_PORT" \
            "Connection refused."
    elif [[ "$proxy_code" =~ ^3[0-9][0-9]$ ]]; then
        follow_code=$(http_status_code "http://127.0.0.1:${NGINX_HTTP_PORT}/" \
            -H "Host: ${NGINX_HOST_HEADER}" -L)
        if [[ "$follow_code" =~ ^2[0-9][0-9]$ ]]; then
            test_pass "Proxy chain OK after redirect (HTTP $follow_code)"
        else
            test_warn "Proxy redirect leads to HTTP $follow_code"
        fi
    else
        test_warn "Proxy returned unexpected HTTP $proxy_code"
    fi

    # 5c: Static files
    static_code=$(http_status_code "http://127.0.0.1:${NGINX_HTTP_PORT}/static/" \
        -H "Host: ${NGINX_HOST_HEADER}")
    if [[ "$static_code" =~ ^2[0-9][0-9]$ ]]; then
        test_pass "Static files via NGINX (HTTP $static_code)"
    elif [[ "$static_code" == "403" ]]; then
        test_warn "Static files: 403 (directory listing may be off)" \
            "Try: /static/video-collector/css/site.css"
    elif [[ "$static_code" == "404" ]]; then
        test_warn "Static files: 404 Not Found" \
            "Check: is /cluster-data/nginx/static/video-collector populated?"
    elif [[ "$static_code" == "000" ]]; then
        test_fail "Cannot connect for static check" "Connection refused"
    else
        test_warn "Static files returned HTTP $static_code"
    fi

else
    if ! docker_container_is_running "$NGINX_CONTAINER"; then
        test_skip "Proxy chain" "NGINX not running"
    fi
    if ! docker_container_is_running "$APP_CONTAINER"; then
        test_skip "Proxy chain" "App not running"
    fi
fi

# ====================================================================
# LAYER 6: CONFIGURATION AUDIT & RESILIENCE
# ====================================================================
layer_header "6 - Configuration Audit"

# Restart policies
for ctr in "$APP_CONTAINER" "$NGINX_CONTAINER"; do
    if docker_container_exists "$ctr"; then
        policy=$(docker_container_restart_policy "$ctr")
        if [[ "$policy" == "unless-stopped" ]] || [[ "$policy" == "always" ]]; then
            test_pass "$ctr restart policy: $policy"
        else
            test_warn "$ctr restart policy is $policy" \
                "Production should use unless-stopped or always."
        fi
    fi
done

# Uptime checks
if docker_container_is_running "$APP_CONTAINER"; then
    app_uptime=$(docker_container_uptime_seconds "$APP_CONTAINER")
    app_restarts=$(docker_container_restart_count "$APP_CONTAINER")
    if [[ "$app_uptime" -lt 30 ]]; then
        test_warn "App uptime only ${app_uptime}s (recently restarted?)" \
            "May be crash-looping. Restart count: $app_restarts"
    else
        test_pass "App uptime: ${app_uptime}s (restarts: $app_restarts)"
    fi
fi

if docker_container_is_running "$NGINX_CONTAINER"; then
    nginx_uptime=$(docker_container_uptime_seconds "$NGINX_CONTAINER")
    nginx_restarts=$(docker_container_restart_count "$NGINX_CONTAINER")
    if [[ "$nginx_uptime" -lt 10 ]]; then
        test_warn "NGINX uptime only ${nginx_uptime}s"
    else
        test_pass "NGINX uptime: ${nginx_uptime}s (restarts: $nginx_restarts)"
    fi
fi

# Healthcheck audit
check_compose_healthcheck \
    "${CH11_DIR}/containers/core-app/compose.yaml" \
    "video-collector"

check_compose_healthcheck \
    "${CH11_DIR}/containers/web-servers/compose.yaml" \
    "nginx"

# Script pipefail audit
for script in deploy.sh build_containers.sh update-source.sh update-images.sh; do
    check_script_pipefail_bug "${CH11_DIR}/scripts/${script}"
done

# Systemd ordering
if [[ -f "/etc/systemd/system/core-app.service" ]] \
    && [[ -f "/etc/systemd/system/web-servers.service" ]]; then
    if grep -q "After=core-app" /etc/systemd/system/web-servers.service 2>/dev/null; then
        test_pass "Systemd: web-servers depends on core-app"
    else
        test_warn "Systemd: web-servers has NO dependency on core-app" \
            "NGINX may start before app is ready.
Add After=core-app.service to web-servers.service [Unit]."
    fi
else
    test_skip "Systemd ordering" "Service files not found on this host"
fi

# ====================================================================
# RESULTS
# ====================================================================
print_summary

if [[ $TEST_FAILED -gt 0 ]] && $DIAGNOSE_ON_FAIL; then
    capture_all_diagnostics
fi

exit $(result_exit_code)

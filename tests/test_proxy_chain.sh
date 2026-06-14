#!/usr/bin/env bash
# =============================================================================
# test_proxy_chain.sh - THE CRITICAL MODULE
#
# Validates that the three files forming the reverse proxy chain agree on
# IP address and port:
#   1. core-app/compose.yaml        -> ipv4_address + port mapping
#   2. video-collector Dockerfile   -> --port in ENTRYPOINT
#   3. video-collector.nginx        -> proxy_pass http://IP:PORT
#
# If any one of these drifts, nginx silently fails to reach the app.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="proxy-chain"
begin_tests "Proxy Chain (Critical)"

CH11="book/ch11-example-setup/containers"
COMPOSE_APP="${CH11}/core-app/compose.yaml"
DOCKERFILE_APP="${CH11}/core-app/video-collector-docker/Dockerfile"
NGINX_SITE="${CH11}/web-servers/nginx-base-configs/video-collector.nginx"

# ---- Extract values ---------------------------------------------------------

# IP from compose: ipv4_address: 174.44.0.100
COMPOSE_IP=""
if [ -f "${REPO_ROOT}/${COMPOSE_APP}" ]; then
    COMPOSE_IP=$(extract_value_after "ipv4_address:" "$COMPOSE_APP")
fi

# Port mapping from compose: "127.0.0.1:15000:15000"
COMPOSE_MAPPING=""
COMPOSE_HOST_PORT=""
COMPOSE_CONTAINER_PORT=""
if [ -f "${REPO_ROOT}/${COMPOSE_APP}" ]; then
    COMPOSE_MAPPING=$(_grep_o "127\.0\.0\.1:[0-9]+:[0-9]+" "${REPO_ROOT}/${COMPOSE_APP}" | head -1) || true
    if [ -n "$COMPOSE_MAPPING" ]; then
        COMPOSE_HOST_PORT=$(echo "$COMPOSE_MAPPING" | cut -d: -f2)
        COMPOSE_CONTAINER_PORT=$(echo "$COMPOSE_MAPPING" | cut -d: -f3)
    fi
fi

# Port from Dockerfile ENTRYPOINT: "--port","15000"
DOCKERFILE_PORT=""
if [ -f "${REPO_ROOT}/${DOCKERFILE_APP}" ]; then
    DOCKERFILE_PORT=$(_grep_o '"--port","[0-9]+"' "${REPO_ROOT}/${DOCKERFILE_APP}" | grep -oE '[0-9]+') || true
fi

# From nginx: proxy_pass http://174.44.0.100:15000
NGINX_TARGET=""
NGINX_IP=""
NGINX_PORT=""
if [ -f "${REPO_ROOT}/${NGINX_SITE}" ]; then
    NGINX_TARGET=$(extract_first_match "proxy_pass http://[0-9.]+:[0-9]+" "$NGINX_SITE")
    if [ -n "$NGINX_TARGET" ]; then
        NGINX_ADDR=$(echo "$NGINX_TARGET" | sed 's|proxy_pass http://||')
        NGINX_IP=$(echo "$NGINX_ADDR" | cut -d: -f1)
        NGINX_PORT=$(echo "$NGINX_ADDR" | cut -d: -f2)
    fi
fi

# ---- Assertions -------------------------------------------------------------

# 1. Compose IP == nginx proxy_pass IP
if [ -n "$COMPOSE_IP" ] && [ -n "$NGINX_IP" ]; then
    if [ "$COMPOSE_IP" = "$NGINX_IP" ]; then
        pass "Compose IP matches nginx proxy_pass IP (${COMPOSE_IP})"
    else
        fail "Compose IP does NOT match nginx proxy_pass IP" \
            "nginx proxy_pass targets ${NGINX_IP} but core-app compose assigns ${COMPOSE_IP}. These must match for nginx to reach the app. Check: ${COMPOSE_APP} (ipv4_address) and ${NGINX_SITE} (proxy_pass)."
    fi
else
    fail "Cannot compare IPs - extraction failed" \
        "COMPOSE_IP='${COMPOSE_IP}', NGINX_IP='${NGINX_IP}'. One of the source files may be missing or malformed."
fi

# 2. Dockerfile port == nginx proxy_pass port
if [ -n "$DOCKERFILE_PORT" ] && [ -n "$NGINX_PORT" ]; then
    if [ "$DOCKERFILE_PORT" = "$NGINX_PORT" ]; then
        pass "Dockerfile port matches nginx proxy_pass port (${DOCKERFILE_PORT})"
    else
        fail "Dockerfile port does NOT match nginx proxy_pass port" \
            "nginx proxy_pass targets port ${NGINX_PORT} but the video-collector Dockerfile ENTRYPOINT listens on port ${DOCKERFILE_PORT}. Update --port in ${DOCKERFILE_APP} and proxy_pass in ${NGINX_SITE} to agree."
    fi
else
    fail "Cannot compare ports - extraction failed" \
        "DOCKERFILE_PORT='${DOCKERFILE_PORT}', NGINX_PORT='${NGINX_PORT}'. One of the source files may be missing or malformed."
fi

# 3. Compose container port == Dockerfile port
if [ -n "$COMPOSE_CONTAINER_PORT" ] && [ -n "$DOCKERFILE_PORT" ]; then
    if [ "$COMPOSE_CONTAINER_PORT" = "$DOCKERFILE_PORT" ]; then
        pass "Compose container port matches Dockerfile port (${COMPOSE_CONTAINER_PORT})"
    else
        fail "Compose container port does NOT match Dockerfile port" \
            "The compose port mapping exposes container port ${COMPOSE_CONTAINER_PORT} but the app listens on ${DOCKERFILE_PORT}. Traffic will not reach the app."
    fi
else
    fail "Cannot compare compose and Dockerfile ports" \
        "COMPOSE_CONTAINER_PORT='${COMPOSE_CONTAINER_PORT}', DOCKERFILE_PORT='${DOCKERFILE_PORT}'."
fi

# 4. Compose host port == container port (consistency)
if [ -n "$COMPOSE_HOST_PORT" ] && [ -n "$COMPOSE_CONTAINER_PORT" ]; then
    if [ "$COMPOSE_HOST_PORT" = "$COMPOSE_CONTAINER_PORT" ]; then
        pass "Compose host port matches container port (${COMPOSE_HOST_PORT}:${COMPOSE_CONTAINER_PORT})"
    else
        fail "Compose host port differs from container port" \
            "Host:container mapping is ${COMPOSE_HOST_PORT}:${COMPOSE_CONTAINER_PORT}. This is valid but may confuse readers."
    fi
fi

# 5. Ch08: Dockerfile port 8080 matches compose port mapping
CH08="book/ch08-docker-performance-tips/faster-docker-example"
CH08_DOCKERFILE="${CH08}/webapp/Dockerfile"
CH08_COMPOSE="${CH08}/compose.yaml"

CH08_DF_PORT=""
CH08_COMPOSE_PORT=""
if [ -f "${REPO_ROOT}/${CH08_DOCKERFILE}" ]; then
    CH08_DF_PORT=$(_grep_o '"--port","[0-9]+"' "${REPO_ROOT}/${CH08_DOCKERFILE}" | grep -oE '[0-9]+') || true
    if [ -z "$CH08_DF_PORT" ]; then
        CH08_DF_PORT=$(_grep_o -- "--port [0-9]+" "${REPO_ROOT}/${CH08_DOCKERFILE}" | grep -oE '[0-9]+') || true
    fi
fi
if [ -f "${REPO_ROOT}/${CH08_COMPOSE}" ]; then
    CH08_MAPPING=$(_grep_o "127\.0\.0\.1:[0-9]+:[0-9]+" "${REPO_ROOT}/${CH08_COMPOSE}" | head -1) || true
    if [ -n "$CH08_MAPPING" ]; then
        CH08_COMPOSE_PORT=$(echo "$CH08_MAPPING" | cut -d: -f3)
    fi
fi

if [ -n "$CH08_DF_PORT" ] && [ -n "$CH08_COMPOSE_PORT" ]; then
    if [ "$CH08_DF_PORT" = "$CH08_COMPOSE_PORT" ]; then
        pass "Ch08: Dockerfile port matches compose port (${CH08_DF_PORT})"
    else
        fail "Ch08: Dockerfile port does NOT match compose port" \
            "Dockerfile uses --port ${CH08_DF_PORT} but compose maps to container port ${CH08_COMPOSE_PORT}."
    fi
else
    fail "Ch08: Cannot compare ports" \
        "CH08_DF_PORT='${CH08_DF_PORT}', CH08_COMPOSE_PORT='${CH08_COMPOSE_PORT}'."
fi

# ---- Summary ----------------------------------------------------------------

finish_tests

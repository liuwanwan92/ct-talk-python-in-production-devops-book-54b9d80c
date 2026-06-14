#!/usr/bin/env bash
# =============================================================================
# test_volume_mount_alignment.sh - Validates that compose volume mount targets
# match the paths referenced inside nginx configuration files.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="volume-mount"
begin_tests "Volume Mount Alignment"

CH11="book/ch11-example-setup/containers"
COMPOSE_WEB="${CH11}/web-servers/compose.yaml"
COMPOSE_APP="${CH11}/core-app/compose.yaml"
NGINX_MAIN="${CH11}/web-servers/local-nginx.conf"
NGINX_SITE="${CH11}/web-servers/nginx-base-configs/video-collector.nginx"

# ---- sites-enabled mount vs nginx include -----------------------------------

assert_file_contains "${COMPOSE_WEB}" \
    "NGINX_SITES_ENABLED.*:/etc/nginx/sites-enabled" \
    "web-servers compose mounts NGINX_SITES_ENABLED to /etc/nginx/sites-enabled" \
    "The compose file should map the sites-enabled directory into the container."

assert_file_contains "${NGINX_MAIN}" \
    "include.*/etc/nginx/sites-enabled/" \
    "local-nginx.conf includes from /etc/nginx/sites-enabled/" \
    "The nginx main config must include site configs from the same path that compose mounts."

# ---- static files mount vs nginx alias -------------------------------------

assert_file_contains "${COMPOSE_WEB}" \
    "NGINX_STATIC.*:/static" \
    "web-servers compose mounts NGINX_STATIC to /static/" \
    "The compose file should map the static files directory into the container."

assert_file_contains "${NGINX_SITE}" \
    "alias /static/video-collector" \
    "video-collector.nginx aliases /static/video-collector" \
    "The nginx site config should serve static files from the mounted /static/ path."

# ---- local-nginx.conf mount source exists -----------------------------------

assert_file_contains "${COMPOSE_WEB}" \
    "local-nginx.conf.*:/etc/nginx/nginx.conf" \
    "web-servers compose mounts local-nginx.conf as /etc/nginx/nginx.conf" \
    "The main nginx config should be mounted from the local file."

assert_file_exists "${CH11}/web-servers/local-nginx.conf" \
    "local-nginx.conf source file exists" \
    "The local nginx config file must exist for the compose mount to work."

# ---- core-app logs mount ----------------------------------------------------

assert_file_contains "${COMPOSE_APP}" \
    "APP_LOGS.*:/logs" \
    "core-app compose mounts APP_LOGS to /logs" \
    "The compose file should map the log directory into the container."

# ---- nginx logs mount vs nginx log paths ------------------------------------

assert_file_contains "${COMPOSE_WEB}" \
    "NGINX_LOGS.*:/var/log/nginx" \
    "web-servers compose mounts NGINX_LOGS to /var/log/nginx/" \
    "The compose file should map the log directory into the container."

assert_file_contains "${NGINX_MAIN}" \
    "error_log.*/var/log/nginx/error.log" \
    "local-nginx.conf error_log is under /var/log/nginx/ mount" \
    "The error_log path must be within the mounted log directory."

assert_file_contains "${NGINX_MAIN}" \
    "access_log.*/var/log/nginx/access.log" \
    "local-nginx.conf access_log is under /var/log/nginx/ mount" \
    "The access_log path must be within the mounted log directory."

# ---- letsencrypt mounts consistency -----------------------------------------

assert_file_contains "${COMPOSE_WEB}" \
    "NGINX_LETS_ENCRYPT_ETC.*:/etc/letsencrypt" \
    "web-servers compose mounts NGINX_LETS_ENCRYPT_ETC to /etc/letsencrypt/" \
    "The compose file should map the Let's Encrypt cert storage directory."

assert_file_contains "${COMPOSE_WEB}" \
    "CERTBOT_WWW.*:/var/www/certbot" \
    "web-servers compose mounts CERTBOT_WWW to /var/www/certbot/" \
    "The compose file should map the certbot webroot for ACME challenges."

# ---- certbot shares volumes with nginx --------------------------------------

assert_file_contains "${COMPOSE_WEB}" \
    "NGINX_LETSENCRYPT_WWW.*:/var/www/letsencrypt" \
    "web-servers compose mounts NGINX_LETSENCRYPT_WWW for nginx" \
    "The compose file should map the Let's Encrypt webroot for nginx."

# ---- Summary ----------------------------------------------------------------

finish_tests

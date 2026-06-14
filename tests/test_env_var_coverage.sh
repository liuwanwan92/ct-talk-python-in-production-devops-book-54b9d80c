#!/usr/bin/env bash
# =============================================================================
# test_env_var_coverage.sh - Validates that every ${VAR} referenced in compose
# files has a corresponding definition in the matching dot-env-template.sh.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="env-var-coverage"
begin_tests "Environment Variable Coverage"

CH11="book/ch11-example-setup/containers"

# ---- Helper: extract ${VAR} from a compose file -----------------------------

extract_compose_vars() {
    local file="$1"
    _grep_o '\$\{[A-Z_]+\}' "${REPO_ROOT}/${file}" | sed 's/[\${}]//g' | sort -u
}

# ---- Helper: extract VAR= from a template file ------------------------------

extract_template_vars() {
    local file="$1"
    sed 's/\r$//' "${REPO_ROOT}/${file}" | grep -E '^[A-Z_]+=' | cut -d= -f1 | sort -u
}

# ---- core-app: APP_LOGS ----------------------------------------------------

assert_file_contains "${CH11}/core-app/compose.yaml" \
    '\$\{APP_LOGS\}' \
    "core-app compose uses \${APP_LOGS}" \
    "The compose file should reference \${APP_LOGS} for log volume mounting."

assert_file_contains "${CH11}/core-app/dot-env-template.sh" \
    "^APP_LOGS=" \
    "core-app template defines APP_LOGS" \
    "The dot-env-template.sh must define APP_LOGS so compose can interpolate it."

# ---- web-servers: each variable individually --------------------------------

WEB_VARS="NGINX_STATIC NGINX_LOGS NGINX_SITES_ENABLED NGINX_LETS_ENCRYPT_ETC NGINX_LETSENCRYPT_WWW CERTBOT_WWW"

for var in $WEB_VARS; do
    assert_file_contains "${CH11}/web-servers/compose.yaml" \
        "\\\$\{${var}\}" \
        "web-servers compose uses \${${var}}" \
        "The compose file should reference \${${var}} for volume mounting."

    assert_file_contains "${CH11}/web-servers/dot-env-template.sh" \
        "^${var}=" \
        "web-servers template defines ${var}" \
        "The dot-env-template.sh must define ${var} so compose can interpolate it."
done

# ---- Bulk check: all compose vars covered by template -----------------------

# core-app
CORE_COMPOSE_VARS=$(extract_compose_vars "${CH11}/core-app/compose.yaml")
CORE_TEMPLATE_VARS=$(extract_template_vars "${CH11}/core-app/dot-env-template.sh")
CORE_MISSING=""
for v in $CORE_COMPOSE_VARS; do
    if ! echo "$CORE_TEMPLATE_VARS" | grep -q "^${v}$"; then
        CORE_MISSING="${CORE_MISSING} ${v}"
    fi
done
if [ -z "$CORE_MISSING" ]; then
    pass "core-app: all compose vars covered by template"
else
    fail "core-app: compose vars missing from template:${CORE_MISSING}" \
        "These variables are used in core-app/compose.yaml but not defined in core-app/dot-env-template.sh."
fi

# web-servers
WEB_COMPOSE_VARS=$(extract_compose_vars "${CH11}/web-servers/compose.yaml")
WEB_TEMPLATE_VARS=$(extract_template_vars "${CH11}/web-servers/dot-env-template.sh")
WEB_MISSING=""
for v in $WEB_COMPOSE_VARS; do
    if ! echo "$WEB_TEMPLATE_VARS" | grep -q "^${v}$"; then
        WEB_MISSING="${WEB_MISSING} ${v}"
    fi
done
if [ -z "$WEB_MISSING" ]; then
    pass "web-servers: all compose vars covered by template"
else
    fail "web-servers: compose vars missing from template:${WEB_MISSING}" \
        "These variables are used in web-servers/compose.yaml but not defined in web-servers/dot-env-template.sh."
fi

# ---- base-images: no env vars expected --------------------------------------

assert_file_not_contains "${CH11}/base-images/compose.yaml" \
    '\$\{[A-Z_]+\}' \
    "base-images compose has no \${VAR} references (self-contained)" \
    "Base image builds should not require external environment variables."

# ---- Summary ----------------------------------------------------------------

finish_tests

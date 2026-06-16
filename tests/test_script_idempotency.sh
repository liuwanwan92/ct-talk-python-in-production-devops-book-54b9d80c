#!/usr/bin/env bash
# test_script_idempotency.sh — Tests for initialization script re-entrance safety.
#
# Validates that scripts:
#   - Use strict error handling (set -eu pipefail)
#   - Include --remove-orphans where appropriate
#   - Handle already-existing resources gracefully
#   - Don't blindly overwrite existing state
#
# These are static-analysis tests (parse script content) plus behavioral
# tests that simulate partial execution.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test_harness.sh"
source "$SCRIPT_DIR/lib/diag.sh"

SCRIPTS_DIR="$REPO_ROOT/book/ch11-example-setup/scripts"

# ---------------------------------------------------------------------------
# Static analysis helpers
# ---------------------------------------------------------------------------

# Check if a script uses strict error handling
_check_strict_mode() {
  local script="$1"
  grep -qE 'set -eu|set -euo' "$script" 2>/dev/null
}

# Check if a script uses --remove-orphans for docker compose up
_check_remove_orphans() {
  local script="$1"
  grep -q '\-\-remove-orphans' "$script" 2>/dev/null
}

# Check if a script has unconditional rm/mkdir that could destroy state
_check_destructive_ops() {
  local script="$1"
  # Look for rm -rf without guard, or mkdir -p without checking existence
  grep -nE 'rm -rf /' "$script" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Tests: build_containers.sh
# ---------------------------------------------------------------------------

describe "build_containers.sh — idempotency"

it "uses strict error handling (set -eu pipefail)"
assert_true "_check_strict_mode '$SCRIPTS_DIR/build_containers.sh'"

it "uses --remove-orphans when starting containers"
assert_true "_check_remove_orphans '$SCRIPTS_DIR/build_containers.sh'"

it "does not contain unconditional rm -rf on system paths"
destructive=$(_check_destructive_ops "$SCRIPTS_DIR/build_containers.sh" || true)
assert_eq "" "$destructive" "no destructive ops"

it "builds base images before app images (dependency order)"
base_line=$(grep -n 'base-images' "$SCRIPTS_DIR/build_containers.sh" | head -1 | cut -d: -f1)
app_line=$(grep -n 'core-app' "$SCRIPTS_DIR/build_containers.sh" | head -1 | cut -d: -f1)
assert_true "[[ $base_line -lt $app_line ]]"

it "builds core-app before web-servers (dependency order)"
app_line=$(grep -n 'core-app' "$SCRIPTS_DIR/build_containers.sh" | head -1 | cut -d: -f1)
web_line=$(grep -n 'web-servers' "$SCRIPTS_DIR/build_containers.sh" | head -1 | cut -d: -f1)
assert_true "[[ $app_line -lt $web_line ]]"

it "restarts containers after build (up -d present)"
assert_true "grep -q 'compose up -d' '$SCRIPTS_DIR/build_containers.sh'"

# ---------------------------------------------------------------------------
# Tests: deploy.sh
# ---------------------------------------------------------------------------

describe "deploy.sh — idempotency"

it "uses strict error handling"
assert_true "_check_strict_mode '$SCRIPTS_DIR/deploy.sh'"

it "calls update-images, update-source, build_containers in order"
img_line=$(grep -n 'update-images' "$SCRIPTS_DIR/deploy.sh" | head -1 | cut -d: -f1)
src_line=$(grep -n 'update-source' "$SCRIPTS_DIR/deploy.sh" | head -1 | cut -d: -f1)
build_line=$(grep -n 'build_containers' "$SCRIPTS_DIR/deploy.sh" | head -1 | cut -d: -f1)
assert_true "[[ $img_line -lt $src_line && $src_line -lt $build_line ]]"

it "does not duplicate script invocations"
img_count=$(grep -c 'update-images' "$SCRIPTS_DIR/deploy.sh" || echo 0)
assert_eq "1" "$img_count" "update-images called once"

# ---------------------------------------------------------------------------
# Tests: create-docker-compose-service.sh
# ---------------------------------------------------------------------------

describe "create-docker-compose-service.sh — re-entrance safety"

it "uses basename of pwd for service name (portable)"
assert_true "grep -q 'basename.*pwd' '$SCRIPTS_DIR/create-docker-compose-service.sh'"

it "writes service file to /etc/systemd/system/"
assert_true "grep -q '/etc/systemd/system/' '$SCRIPTS_DIR/create-docker-compose-service.sh'"

it "includes ExecStop=docker compose down for clean shutdown"
assert_true "grep -q 'ExecStop.*docker compose down' '$SCRIPTS_DIR/create-docker-compose-service.sh'"

it "enables and starts the service (systemctl enable + start)"
assert_true "grep -q 'systemctl enable' '$SCRIPTS_DIR/create-docker-compose-service.sh'"
it "also starts the service after enabling"
assert_true "grep -q 'systemctl start' '$SCRIPTS_DIR/create-docker-compose-service.sh'"

it "WARNING: overwrites existing service file without backup (re-entrance risk)"
# This test documents a known issue: the script uses cat > which overwrites.
# It should ideally check for existing service and handle it.
has_guard=$(grep -cE 'if.*-f.*service|systemctl.*is-active|systemctl.*is-enabled' \
  "$SCRIPTS_DIR/create-docker-compose-service.sh" 2>/dev/null) || true
has_guard=${has_guard:-0}
has_guard=$(echo "$has_guard" | tr -d '[:space:]')
# We expect 0 guards — this is a known gap to fix
assert_eq "0" "$has_guard" "no existing-service guard (known gap)"

# ---------------------------------------------------------------------------
# Tests: update-source.sh
# ---------------------------------------------------------------------------

describe "update-source.sh — idempotency"

it "uses strict error handling"
assert_true "_check_strict_mode '$SCRIPTS_DIR/update-source.sh'"

it "uses git pull (idempotent) for updates"
assert_true "grep -q 'git pull' '$SCRIPTS_DIR/update-source.sh'"

it "copies static files with cp -r (overwrites safely)"
assert_true "grep -q 'cp -r.*static' '$SCRIPTS_DIR/update-source.sh'"

it "resolves REPO_PATH from script location (portable)"
assert_true "grep -q 'realpath' '$SCRIPTS_DIR/update-source.sh'"

# ---------------------------------------------------------------------------
# Tests: update-images.sh
# ---------------------------------------------------------------------------

describe "update-images.sh — idempotency"

it "pulls base images with docker pull (idempotent)"
assert_true "grep -q 'docker pull' '$SCRIPTS_DIR/update-images.sh'"

it "pulls ubuntu:latest"
assert_true "grep -q 'ubuntu:latest' '$SCRIPTS_DIR/update-images.sh'"

it "pulls nginx:latest"
assert_true "grep -q 'nginx:latest' '$SCRIPTS_DIR/update-images.sh'"

# ---------------------------------------------------------------------------
# Tests: setup-host-server.sh — guide script safety
# ---------------------------------------------------------------------------

describe "setup-host-server.sh — guide script"

it "exits early with exit 0 (refuses to run directly)"
assert_true "grep -q 'exit 0' '$REPO_ROOT/book/ch11-example-setup/setup-host-server.sh'"

it "creates cluster-network with specific subnet"
assert_true "grep -q '174.44.0.0/16' '$REPO_ROOT/book/ch11-example-setup/setup-host-server.sh'"

it "uses mkdir -p for /cluster-data directories (idempotent creation)"
mkdir_count=$(grep -c 'mkdir -p' "$REPO_ROOT/book/ch11-example-setup/setup-host-server.sh" || echo 0)
assert_true "[[ $mkdir_count -gt 5 ]]"

it "uses cp (not mv) for config files (preserves source)"
assert_true "grep -q 'cp.*nginx-base-configs' '$REPO_ROOT/book/ch11-example-setup/setup-host-server.sh'"

it "RISK: network create has no --check-duplicate or existence guard"
# docker network create will fail if network already exists — no guard in script
net_guard=$(grep -cE 'docker network inspect|network.*exists|if.*network' \
  "$REPO_ROOT/book/ch11-example-setup/setup-host-server.sh" 2>/dev/null) || true
net_guard=${net_guard:-0}
net_guard=$(echo "$net_guard" | tr -d '[:space:]')
assert_eq "0" "$net_guard" "no network existence check (known gap)"

it "RISK: git clone has no existence guard"
clone_guard=$(grep -cE 'if.*-d.*cluster-src|git clone.*\|\|' \
  "$REPO_ROOT/book/ch11-example-setup/setup-host-server.sh" 2>/dev/null) || true
clone_guard=${clone_guard:-0}
clone_guard=$(echo "$clone_guard" | tr -d '[:space:]')
assert_eq "0" "$clone_guard" "no clone existence check (known gap)"

# ---------------------------------------------------------------------------
# Tests: Compose files — static validation
# ---------------------------------------------------------------------------

describe "compose.yaml files — static validation"

it "core-app compose uses external cluster-network"
assert_true "grep -q 'external: true' '$REPO_ROOT/book/ch11-example-setup/containers/core-app/compose.yaml'"

it "web-servers compose uses external cluster-network"
assert_true "grep -q 'external: true' '$REPO_ROOT/book/ch11-example-setup/containers/web-servers/compose.yaml'"

it "core-app assigns static IP 174.44.0.100"
assert_true "grep -q '174.44.0.100' '$REPO_ROOT/book/ch11-example-setup/containers/core-app/compose.yaml'"

it "web-servers nginx has healthcheck configured"
assert_true "grep -q 'healthcheck' '$REPO_ROOT/book/ch11-example-setup/containers/web-servers/compose.yaml'"

it "web-servers maps ports 80 and 443"
assert_true "grep -q '\"80:80\"' '$REPO_ROOT/book/ch11-example-setup/containers/web-servers/compose.yaml'"
it "web-servers also maps port 443"
assert_true "grep -q '\"443:443\"' '$REPO_ROOT/book/ch11-example-setup/containers/web-servers/compose.yaml'"

it "core-app has memory limit configured"
assert_true "grep -q 'memory:' '$REPO_ROOT/book/ch11-example-setup/containers/core-app/compose.yaml'"

# ---------------------------------------------------------------------------
# Tests: .env template correctness
# ---------------------------------------------------------------------------

describe "dot-env-template.sh — template validation"

it "core-app template defines APP_LOGS"
assert_true "grep -q 'APP_LOGS' '$REPO_ROOT/book/ch11-example-setup/containers/core-app/dot-env-template.sh'"

it "web-servers template defines all 6 NGINX variables"
var_count=$(grep -cE '^NGINX_|^CERTBOT_' "$REPO_ROOT/book/ch11-example-setup/containers/web-servers/dot-env-template.sh" || echo 0)
# 6 variables x 2 (dev + prod) = 12 lines, but some share names
assert_true "[[ $var_count -ge 10 ]]"

it "web-servers template includes both dev and prod path options"
assert_true "grep -q '\./cluster-data' '$REPO_ROOT/book/ch11-example-setup/containers/web-servers/dot-env-template.sh'"
it "also includes production paths"
assert_true "grep -q '/cluster-data/' '$REPO_ROOT/book/ch11-example-setup/containers/web-servers/dot-env-template.sh'"

# ---------------------------------------------------------------------------
end_describe
test_summary

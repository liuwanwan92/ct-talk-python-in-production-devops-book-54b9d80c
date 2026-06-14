# #############################################################################
# idempotency-rerun.sh — REAL end-to-end self-test of the deploy/verify loop.
#
# This is the on-host proof behind the unit tests: it actually deploys the ch11
# stack, then INDUCES the kinds of residual state a partial-cleanup re-run
# leaves behind, and asserts verify-deployment.sh catches each one instead of
# reporting a false success. Finally it cleanly redeploys and asserts recovery.
#
# Unlike verify-deployment.sh, this script MUTATES docker state on purpose. It
# only runs on a host already set up per setup-host-server.sh (cluster-network
# created, .env files present, images built / app source cloned).
#
# Requires a working docker. With no docker it SKIPs (exit 77) — never a false
# pass — so it is safe to run anywhere (e.g. CI without docker).
#
#   bash idempotency-rerun.sh
#
# Exit: 0 all assertions held · 1 an assertion failed · 77 skipped (no docker)
# #############################################################################
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELATIVE_PATH="${SCRIPT_DIR}/../../.."
REPO_PATH="$(realpath "$RELATIVE_PATH")"
CH11="${REPO_PATH}/book/ch11-example-setup"

CORE_APP="${CH11}/containers/core-app"
WEB="${CH11}/containers/web-servers"
VERIFY="${CH11}/scripts/verify-deployment.sh"
APP_CN="${APP_CN:-video-collector}"
NGINX_CN="${NGINX_CN:-nginx}"
NET="${NET:-cluster-network}"

# ---- gate: no docker -> SKIP (never a false pass) ---------------------------
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "SKIP: docker is not available — idempotency-rerun.sh needs a live cluster."
  echo "      (The decision logic is covered by tests/test-verify-deployment.sh,"
  echo "       which runs anywhere.)"
  exit 77
fi

RUNS=0
FAILS=0
EMPTY_SITES="$(mktemp -d 2>/dev/null || echo "${TMPDIR:-/tmp}/empty-sites.$$")"
mkdir -p "$EMPTY_SITES"

# Best-effort: leave the host in a healthy, real-config state on the way out.
restore() {
  echo "-- restoring stack to clean state --"
  ( cd "$CORE_APP" && docker compose up -d --remove-orphans ) >/dev/null 2>&1 || true
  ( cd "$WEB" && docker network connect "$NET" "$APP_CN" ) >/dev/null 2>&1 || true
  ( cd "$WEB" && docker compose up -d --force-recreate nginx --remove-orphans ) >/dev/null 2>&1 || true
  rm -rf "$EMPTY_SITES" 2>/dev/null || true
}
trap restore EXIT

bring_up() {
  ( cd "$CORE_APP" && docker compose up -d --remove-orphans ) \
    && ( cd "$WEB" && docker compose up -d nginx --remove-orphans )
}

# expect EXPECTED_RC LABEL — run the verifier, compare its exit code.
expect() {
  local expected="$1" label="$2" rc=0 out
  out="$(bash "$VERIFY" 2>&1)" || rc=$?
  RUNS=$((RUNS + 1))
  if [ "$rc" = "$expected" ]; then
    echo "  ok   - ${label} (exit ${rc})"
  else
    FAILS=$((FAILS + 1))
    echo "  FAIL - ${label}: expected exit ${expected}, got ${rc}"
    printf '%s\n' "$out" | sed 's/^/        | /'
  fi
}

echo "== idempotency / residual-state re-run self-test =="

# ---- Phase A: clean deploy must pass ----------------------------------------
echo "-- Phase A: clean deploy --"
if ! bring_up; then
  echo "ERROR: initial deploy failed. Is this host set up per setup-host-server.sh"
  echo "       (cluster-network created, .env present, images built)?"
  exit 1
fi
expect 0 "A. clean deploy -> PASS"

# ---- Phase B: induce residual state a partial re-run leaves, expect FAIL -----
echo "-- Phase B: partial-cleanup re-runs --"

# B1: nginx re-created against an EMPTY sites-enabled (the 200-welcome-page trap).
( cd "$WEB" && NGINX_SITES_ENABLED="$EMPTY_SITES" docker compose up -d --force-recreate nginx ) >/dev/null 2>&1 || true
expect 12 "B1. nginx serving default page (empty sites-enabled) -> exit 12"
# restore nginx to the real config
( cd "$WEB" && docker compose up -d --force-recreate nginx ) >/dev/null 2>&1 || true

# B2: app killed, nginx left up -> there is no app to reach (cannot-verify guard,
#     proving we never report success when the app is missing after a teardown).
docker kill "$APP_CN" >/dev/null 2>&1 || true
expect 3 "B2. app killed behind a healthy nginx -> exit 3 (no false PASS)"
( cd "$CORE_APP" && docker compose up -d --remove-orphans ) >/dev/null 2>&1 || true

# B3: app left running but detached from cluster-network -> nginx's upstream IP
#     no longer matches the app (stale/identity failure).
docker network disconnect "$NET" "$APP_CN" >/dev/null 2>&1 || true
expect 10 "B3. app off the cluster network -> exit 10 (upstream identity)"
docker network connect "$NET" "$APP_CN" >/dev/null 2>&1 || true
( cd "$CORE_APP" && docker compose up -d --force-recreate --remove-orphans ) >/dev/null 2>&1 || true

# ---- Phase C: a clean redeploy must recover -> PASS again --------------------
echo "-- Phase C: clean redeploy --"
bring_up >/dev/null 2>&1 || true
expect 0 "C. clean redeploy -> PASS (recovered)"

echo
if [ "$FAILS" -eq 0 ]; then
  echo "PASSED: ${RUNS}/${RUNS} re-run assertions held"
  exit 0
fi
echo "FAILED: ${FAILS}/${RUNS} re-run assertions failed"
exit 1

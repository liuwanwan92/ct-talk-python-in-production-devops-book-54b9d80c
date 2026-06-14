# #############################################################################
# test-verify-deployment.sh — unit tests for the deployment verifier.
#
# Runs ANYWHERE (no docker needed): the verifier's external calls are funnelled
# through $DOCKER/$CURL, which we point at argv-branching fakes whose canned
# output mirrors real `docker`/`curl` shapes. Each scenario reproduces one
# "false success after re-run" mode and asserts the verifier returns the right
# exit code AND a diagnostic that names the broken layer.
#
# These tests prove the DECISION LOGIC. The real end-to-end proof against a live
# cluster is tests/idempotency-rerun.sh (which needs docker and SKIPs without it).
#
#   bash test-verify-deployment.sh
# #############################################################################
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERIFIER="${SCRIPT_DIR}/../scripts/verify-deployment.sh"
FAKES="${SCRIPT_DIR}/fakes"
FIXTURES="${SCRIPT_DIR}/fixtures"

# shellcheck source=lib-assert.sh
source "${SCRIPT_DIR}/lib-assert.sh"

# Boom-stubs: if the verifier ever calls a BARE `docker`/`curl` (seam bypassed),
# these shadow them on PATH and fail loudly instead of hitting the real binary.
SHIM="$(mktemp -d 2>/dev/null || echo "${TMPDIR:-/tmp}/verify-shim.$$")"
mkdir -p "$SHIM"
trap 'rm -rf "$SHIM"' EXIT
for b in docker curl; do
  {
    echo '#!/usr/bin/env bash'
    echo "echo \"BOOM: bare ${b} was called — the verifier bypassed its command seam\" >&2"
    echo 'exit 99'
  } > "${SHIM}/${b}"
  chmod +x "${SHIM}/${b}"
done

export SC_FIXTURES="$FIXTURES"

# Clear all scenario knobs between cases (SC_FIXTURES is intentionally kept).
scenario() {
  unset SC_DOCKER_MISSING SC_NGINX_STATE SC_APP_STATE SC_APP_IP SC_APP_IMAGE \
        SC_DUMP_FILE SC_INT_BODY_FILE SC_INT_STATUS \
        SC_EXT_BODY_FILE SC_EXT_STATUS SC_HOST_STATUS 2>/dev/null || true
}

echo "== verify-deployment.sh unit tests =="

# ---- S1: fully healthy chain -> PASS ----------------------------------------
scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-healthy.txt"
run_verifier
assert_rc 0 "$RC" "S1 healthy chain -> PASS"
assert_contains "$OUT" "PASS" "S1 reports PASS"

# ---- S2: app container Up but the app returns 502 -> app layer (11) ----------
scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-healthy.txt"
export SC_INT_STATUS=502
run_verifier
assert_rc 11 "$RC" "S2 app Up but 502 -> exit 11"
assert_contains "$OUT" "application layer" "S2 names the application layer"

# ---- S3: empty sites-enabled -> nginx default welcome page (200) -------------
#     The headline false-success: external 200, but it is NOT the app.
scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-empty.txt"
export SC_EXT_BODY_FILE="${FIXTURES}/nginx-welcome.html" SC_EXT_STATUS=200
export SC_INT_BODY_FILE="${FIXTURES}/app-index.html"     SC_INT_STATUS=200
run_verifier
assert_rc 12 "$RC" "S3 empty sites + 200 welcome page -> exit 12"
assert_contains "$OUT" "welcome page" "S3 identifies the nginx default welcome page"

# ---- S4: stale/orphan upstream — running app IP != proxy_pass target (10) -----
scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-healthy.txt"
export SC_APP_IP="174.44.0.137"
run_verifier
assert_rc 10 "$RC" "S4 app IP != proxy_pass target -> exit 10"
assert_contains "$OUT" "identity" "S4 names upstream identity"

# ---- S5: re-run with residual state — external vs internal must stay consistent
#     First run clean (PASS); then a partial cleanup leaves nginx serving its
#     default page while the app is still healthy. The verifier must catch that
#     the external result (200 welcome) and the internal state (app) DIVERGE,
#     not report a second false success.
scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-healthy.txt"
run_verifier
assert_rc 0 "$RC" "S5a first run (clean state) -> PASS"

scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-empty.txt"
export SC_EXT_BODY_FILE="${FIXTURES}/nginx-welcome.html" SC_EXT_STATUS=200
export SC_INT_BODY_FILE="${FIXTURES}/app-index.html"     SC_INT_STATUS=200
run_verifier
assert_rc 12 "$RC" "S5b re-run with leftover state -> exit 12 (false success caught)"
assert_contains "$OUT" "DIVERGE" "S5b shows external-vs-internal divergence evidence"

# ---- S6: docker absent -> cannot verify (3), never a false PASS --------------
scenario
export SC_DOCKER_MISSING=1
run_verifier
assert_rc 3 "$RC" "S6 docker unavailable -> exit 3"
assert_contains "$OUT" "cannot verify" "S6 says cannot verify (not a false PASS)"

# ---- S7: config loaded + app healthy, but external body != internal body -----
#     Isolates the body-equality gate: nginx is up and serving our block, the
#     app is healthy internally, yet what reaches the outside differs from what
#     the app serves (e.g. a stale/cached or split-routed response). This is the
#     "external result must equal internal actual state" check on its own -> 13.
scenario
export SC_DUMP_FILE="${FIXTURES}/nginx-T-healthy.txt"
export SC_INT_BODY_FILE="${FIXTURES}/app-index.html" SC_INT_STATUS=200
export SC_EXT_BODY_FILE="${FIXTURES}/app-stale.html" SC_EXT_STATUS=200
run_verifier
assert_rc 13 "$RC" "S7 external body != internal body -> exit 13 (divergence)"
assert_contains "$OUT" "differs from the internal app response" "S7 reports the body divergence"

finish

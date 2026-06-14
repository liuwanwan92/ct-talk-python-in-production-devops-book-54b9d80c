# lib-assert.sh — tiny dependency-free assertion harness for the ch11 tests.
# Sourced by test-verify-deployment.sh. No bats, no external tools.
#
# Expects the caller to have set: VERIFIER, FAKES, SHIM (and any SC_* scenario
# env). run_verifier captures the verifier's combined output in OUT and its
# exit code in RC.

CHECKS_RUN=0
CHECKS_FAILED=0
OUT=""
RC=0

pass() { echo "  ok   - $*"; }
fail() { CHECKS_FAILED=$((CHECKS_FAILED + 1)); echo "  FAIL - $*"; }

assert_rc() {  # expected actual label
  CHECKS_RUN=$((CHECKS_RUN + 1))
  if [ "$1" = "$2" ]; then
    pass "$3 (exit $2)"
  else
    fail "$3 — expected exit $1, got $2"
    echo "        ---- verifier output ----"
    printf '%s\n' "$OUT" | sed 's/^/        | /'
    echo "        -------------------------"
  fi
}

assert_contains() {  # haystack needle label
  CHECKS_RUN=$((CHECKS_RUN + 1))
  if printf '%s' "$1" | grep -qF -- "$2"; then
    pass "$3"
  else
    fail "$3 — output did not contain: $2"
  fi
}

# Run the verifier with the command seam pointed at the fakes and a boom-stub
# shim ahead on PATH (so any stray bare docker/curl is caught, not silently run).
# RETRIES/INTERVAL are pinned small so deterministic fakes never make us sleep.
run_verifier() {
  local rc=0 out
  out="$(PATH="${SHIM}:${PATH}" DOCKER="${FAKES}/docker" CURL="${FAKES}/curl" \
         RETRIES=2 INTERVAL=0 \
         bash "$VERIFIER" "$@" 2>&1)" || rc=$?
  OUT="$out"
  RC="$rc"
}

finish() {
  echo
  if [ "$CHECKS_FAILED" -eq 0 ]; then
    echo "PASSED: ${CHECKS_RUN}/${CHECKS_RUN} checks"
    exit 0
  fi
  echo "FAILED: ${CHECKS_FAILED}/${CHECKS_RUN} checks failed"
  exit 1
}

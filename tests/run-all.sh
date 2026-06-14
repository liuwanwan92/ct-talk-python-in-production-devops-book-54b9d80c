#!/usr/bin/env bash
# =============================================================================
# run-all.sh - Discovers and runs all test_*.sh modules, aggregates results.
#
# Each module runs in an isolated subshell so one crash does not stop others.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

printf "${_C_BOLD}Talk Python in Production - Validation Suite${_C_RESET}\n"
printf "  Repo root: %s\n  Platform: %s\n  Date: %s\n" \
    "${REPO_ROOT}" "${TEST_OS}" "$(date '+%Y-%m-%d %H:%M:%S')"

GRAND_PASS=0
GRAND_FAIL=0
GRAND_SKIP=0
MODULE_RESULTS=""
EXIT_CODE=0

for test_file in "${SCRIPT_DIR}"/test_*.sh; do
    [ -f "$test_file" ] || continue
    test_name="$(basename "$test_file" .sh)"

    # Run module in subshell, capture output and exit code
    output=$(bash "$test_file" 2>&1) && rc=0 || rc=$?

    # Parse "Results: X passed, Y failed, Z skipped"
    results_line=$(echo "$output" | grep "Results:" | tail -1) || true
    p=$(echo "$results_line" | grep -oE '[0-9]+ passed' | grep -oE '[0-9]+') || p=0
    f=$(echo "$results_line" | grep -oE '[0-9]+ failed' | grep -oE '[0-9]+') || f=0
    s=$(echo "$results_line" | grep -oE '[0-9]+ skipped' | grep -oE '[0-9]+') || s=0

    GRAND_PASS=$((GRAND_PASS + p))
    GRAND_FAIL=$((GRAND_FAIL + f))
    GRAND_SKIP=$((GRAND_SKIP + s))

    # Print module output
    echo "$output"

    if [ "$rc" -ne 0 ]; then
        MODULE_RESULTS="${MODULE_RESULTS}  ${_C_RED}x${_C_RESET} ${test_name}\n"
        EXIT_CODE=1
    else
        MODULE_RESULTS="${MODULE_RESULTS}  ${_C_GREEN}v${_C_RESET} ${test_name}\n"
    fi
done

# ---- Grand summary ----------------------------------------------------------

printf "\n${_C_BOLD}==================== GRAND SUMMARY ====================${_C_RESET}\n"
printf "Modules:\n"
printf "${MODULE_RESULTS}"
printf "\n  %d passed, %d failed, %d skipped (total: %d)\n" \
    "$GRAND_PASS" "$GRAND_FAIL" "$GRAND_SKIP" \
    "$((GRAND_PASS + GRAND_FAIL + GRAND_SKIP))"

if [ "$EXIT_CODE" -eq 0 ]; then
    printf "\n${_C_GREEN}${_C_BOLD}All checks passed.${_C_RESET} Your book companion repo is consistent.\n"
else
    printf "\n${_C_RED}${_C_BOLD}Some checks failed.${_C_RESET} See details above.\n"
    printf "Each failure explains what to fix and where.\n"
fi

exit $EXIT_CODE

#!/usr/bin/env bash
# run_all.sh — Test runner for the diagnostic test suite.
#
# Runs all test_*.sh files in tests/ and reports aggregate results.
# Supports:
#   --filter PATTERN   Only run tests whose filename matches PATTERN
#   --json             Also write a JSON report to tests/report.json
#   --verbose          Show full test output (default: summary only on failure)
#   -h, --help         Show usage
#
# Exit codes:
#   0  All tests passed
#   1  One or more tests failed
#   2  Usage error

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------------------------------------------------------------------
# Args
# ---------------------------------------------------------------------------

FILTER=""
JSON_REPORT=false
VERBOSE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --filter)
      FILTER="$2"
      shift 2
      ;;
    --json)
      JSON_REPORT=true
      shift
      ;;
    --verbose)
      VERBOSE=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--filter PATTERN] [--json] [--verbose]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Discover tests
# ---------------------------------------------------------------------------

declare -a TEST_FILES=()
for f in "$SCRIPT_DIR"/test_*.sh; do
  [[ -f "$f" ]] || continue
  base=$(basename "$f")
  if [[ -n "$FILTER" && "$base" != *"$FILTER"* ]]; then
    continue
  fi
  TEST_FILES+=("$f")
done

if [[ ${#TEST_FILES[@]} -eq 0 ]]; then
  echo "No test files found${FILTER:+ matching '$FILTER'}." >&2
  exit 2
fi

# ---------------------------------------------------------------------------
# Run tests
# ---------------------------------------------------------------------------

TOTAL_SUITES=${#TEST_FILES[@]}
PASSED_SUITES=0
FAILED_SUITES=0
declare -a FAILED_NAMES=()

echo "========================================"
echo " Test Suite Runner"
echo " $(date -u +"%Y-%m-%d %H:%M:%S UTC")"
echo " Suites: $TOTAL_SUITES"
echo "========================================"
echo ""

# Colors (if terminal supports it)
if [[ -t 1 ]]; then
  RED='\033[0;31m'
  GREEN='\033[0;32m'
  YELLOW='\033[0;33m'
  BOLD='\033[1m'
  NC='\033[0m'
else
  RED='' GREEN='' YELLOW='' BOLD='' NC=''
fi

AGG_PASS=0
AGG_FAIL=0
AGG_SKIP=0

for test_file in "${TEST_FILES[@]}"; do
  suite_name=$(basename "$test_file" .sh)
  printf "${BOLD}%-45s${NC} " "$suite_name"

  output=""
  exit_code=0

  if [[ "$VERBOSE" == "true" ]]; then
    echo ""
    bash "$test_file"
    exit_code=$?
    echo ""
  else
    output=$(bash "$test_file" 2>&1)
    exit_code=$?
  fi

  if [[ $exit_code -eq 0 ]]; then
    echo -e "${GREEN}PASS${NC}"
    (( PASSED_SUITES++ )) || true
  else
    echo -e "${RED}FAIL${NC}"
    (( FAILED_SUITES++ )) || true
    FAILED_NAMES+=("$suite_name")
    # Show output on failure (unless verbose already showed it)
    if [[ "$VERBOSE" != "true" ]]; then
      echo "$output" | sed 's/^/    /'
    fi
  fi

  # Parse TAP summary from output
  if [[ "$VERBOSE" != "true" ]]; then
    local_pass=$(echo "$output" | grep -oP '(?<=# Passed: )\d+' || echo 0)
    local_fail=$(echo "$output" | grep -oP '(?<=# Failed: )\d+' || echo 0)
    local_skip=$(echo "$output" | grep -oP '(?<=# Skipped: )\d+' || echo 0)
    AGG_PASS=$(( AGG_PASS + local_pass ))
    AGG_FAIL=$(( AGG_FAIL + local_fail ))
    AGG_SKIP=$(( AGG_SKIP + local_skip ))
  fi
done

# ---------------------------------------------------------------------------
# Aggregate summary
# ---------------------------------------------------------------------------

echo ""
echo "========================================"
echo " Aggregate Results"
echo "========================================"
echo -e " Suites:  ${GREEN}$PASSED_SUITES passed${NC}, ${RED}$FAILED_SUITES failed${NC}, $TOTAL_SUITES total"

if [[ "$VERBOSE" != "true" ]]; then
  echo -e " Tests:   ${GREEN}$AGG_PASS passed${NC}, ${RED}$AGG_FAIL failed${NC}, ${YELLOW}$AGG_SKIP skipped${NC}"
fi

if [[ ${#FAILED_NAMES[@]} -gt 0 ]]; then
  echo ""
  echo -e "${RED}Failed suites:${NC}"
  for name in "${FAILED_NAMES[@]}"; do
    echo "  - $name"
  done
fi

echo "========================================"

# ---------------------------------------------------------------------------
# JSON report (optional)
# ---------------------------------------------------------------------------

if [[ "$JSON_REPORT" == "true" ]]; then
  report_file="$SCRIPT_DIR/report.json"
  {
    echo "{"
    echo "  \"timestamp\": \"$(date -u +"%Y-%m-%dT%H:%M:%SZ")\","
    echo "  \"suites_total\": $TOTAL_SUITES,"
    echo "  \"suites_passed\": $PASSED_SUITES,"
    echo "  \"suites_failed\": $FAILED_SUITES,"
    echo "  \"tests_passed\": $AGG_PASS,"
    echo "  \"tests_failed\": $AGG_FAIL,"
    echo "  \"tests_skipped\": $AGG_SKIP,"
    echo "  \"failed_suites\": ["
    first_json=true
    for name in "${FAILED_NAMES[@]}"; do
      if [[ "$first_json" == "true" ]]; then first_json=false; else echo ","; fi
      printf '    "%s"' "$name"
    done
    echo ""
    echo "  ]"
    echo "}"
  } > "$report_file"
  echo "JSON report: $report_file"
fi

# ---------------------------------------------------------------------------
# Exit
# ---------------------------------------------------------------------------

[[ $FAILED_SUITES -eq 0 ]]

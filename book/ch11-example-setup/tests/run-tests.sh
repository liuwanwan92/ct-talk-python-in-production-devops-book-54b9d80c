#!/usr/bin/env bash
# run-tests.sh — discover and run every test_*.sh in this directory, aggregate
# results, and exit non-zero if any suite fails. Zero external dependencies:
# pure bash, no bats, no docker, no root required.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fail=0 ran=0
for t in "$HERE"/test_*.sh; do
  [ -f "$t" ] || continue
  ran=$((ran + 1))
  echo "==> $(basename "$t")"
  if bash "$t"; then :; else fail=$((fail + 1)); fi
  echo
done

if [ "$ran" -eq 0 ]; then
  echo "run-tests: no test_*.sh found in $HERE" >&2
  exit 1
fi

if [ "$fail" -eq 0 ]; then
  echo "ALL SUITES PASSED ($ran suite(s))"
else
  echo "$fail/$ran SUITE(S) FAILED" >&2
fi
[ "$fail" -eq 0 ]

#!/usr/bin/env bash
# test_classify_failure.sh — feed each captured failure log to classify-failure.sh
# and assert it attributes the failure to the expected init-path ID(s), and that
# an unrecognised log is reported as unattributed (exit 30).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib/assert.sh"
CLASSIFY="$(cd "$HERE/../diagnostics" && pwd)/classify-failure.sh"
FIX="$HERE/fixtures/logs"

# expect: <logfile> <comma-separated-ids> [<expected-rc>=0]
expect() {
  local f="$1" want="$2" wrc="${3:-0}" rc=0 out got
  out="$(bash "$CLASSIFY" --quiet "$FIX/$f")" || rc=$?
  got="$(printf '%s' "$out" | tr '\n' ',' | sed 's/,$//')"
  assert_eq "$want" "$got" "classify $f -> ids"
  assert_eq "$wrc"  "$rc"  "classify $f -> exit $wrc"
}

main() {
  expect clone-exists.log            git-src
  expect network-exists.log          docker-network
  expect network-external-missing.log docker-network
  expect env-missing.log             env-files
  expect daemon-down.log             docker-daemon
  expect systemd-exists.log          systemd-services
  expect proxy-tls.log               proxy-tls
  expect docker-images-denied.log    docker-images
  expect ohmyzsh-exists.log          ohmyzsh
  expect uv-already.log              uv-tool
  expect dns-fail.log                proxy-tls
  expect multi.log                   git-src,docker-network
  expect unknown.log                 "" 30           # unattributed

  t_summary "test_classify_failure"
}
main

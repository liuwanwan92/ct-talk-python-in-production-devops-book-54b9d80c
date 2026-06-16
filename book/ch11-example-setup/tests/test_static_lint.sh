#!/usr/bin/env bash
# test_static_lint.sh — assert lint-idempotency.sh flags the known residual /
# non-idempotent operations in the real example scripts (so a future edit that
# silently changes one is caught), and that it correctly does NOT flag the
# corrected static-copy form in update-source.sh.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib/assert.sh"
REPO="$(cd "$HERE/.." && pwd)"
LINT="$REPO/diagnostics/lint-idempotency.sh"
SETUP="$REPO/setup-host-server.sh"
UPDATE_SRC="$REPO/scripts/update-source.sh"

main() {
  # IDs found in setup-host-server.sh (column 2 of the --quiet output).
  local ids
  ids="$(bash "$LINT" --quiet "$SETUP" | cut -f2)"

  assert_contains "$ids" "git-src"          "lint: flags git clone"
  assert_contains "$ids" "docker-network"   "lint: flags docker network create"
  assert_contains "$ids" "docker-containers" "lint: flags docker run hello-world"
  assert_contains "$ids" "git-config"       "lint: flags credential.helper / placeholder identity"
  assert_contains "$ids" "uv-tool"          "lint: flags uv tool install (no --force)"
  assert_contains "$ids" "zshrc-aliases"    "lint: flags appended aliases"
  assert_contains "$ids" "apt-docker-repo"  "lint: flags docker apt repo/keyring"
  assert_contains "$ids" "ohmyzsh"          "lint: flags oh-my-zsh installer"
  assert_contains "$ids" "data-dirs"        "lint: flags cp -r static double-nest"
  assert_contains "$ids" "etc-hosts"        "lint: flags hosts entry"

  # Discrimination: the corrected 'static/*' copy in update-source.sh must NOT
  # be flagged as the data-dirs double-nest bug.
  local us
  us="$(bash "$LINT" --quiet "$UPDATE_SRC" | cut -f2 || true)"
  assert_not_contains "$us" "data-dirs" "lint: does NOT flag corrected static/* copy"

  t_summary "test_static_lint"
}
main

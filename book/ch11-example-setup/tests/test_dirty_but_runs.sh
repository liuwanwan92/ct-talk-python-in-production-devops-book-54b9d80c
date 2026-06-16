#!/usr/bin/env bash
# test_dirty_but_runs.sh — the "no false negative" guard. Pollution that lets a
# rerun *superficially continue* but silently breaks things (wrong subnet, static
# double-nest, duplicate hosts line, leftover service, duplicate git helper) must
# be surfaced as dirty-latent (exit 10) and attributed to its init-path — never
# reported as clean.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib/assert.sh"
source "$HERE/lib/sandbox.sh"
source "$HERE/lib/seed.sh"

diag() { DIAG_OUT="$(run_diagnose --quiet)"; DIAG_RC=$?; }

# assert_latent <label> <id>: current sandbox must diagnose dirty-latent (exit 10),
# flag <id> at LATENT, and must NOT be reported clean.
assert_latent() {
  local label="$1" id="$2"
  diag
  assert_eq 10 "$DIAG_RC" "$label: exit 10 (dirty-latent)"
  assert_contains "$DIAG_OUT" $'verdict\tdirty-latent' "$label: verdict dirty-latent"
  assert_contains "$DIAG_OUT" "$id"$'\t'"LATENT" "$label: $id flagged latent"
  assert_not_contains "$DIAG_OUT" $'verdict\tclean' "$label: not silently clean"
}

main() {
  sandbox_new; seed_network_wrong_subnet; assert_latent "wrong-subnet"   docker-network
  sandbox_new; seed_static_nested;        assert_latent "static-nested"  data-dirs
  sandbox_new; seed_hosts_dup;            assert_latent "hosts-dup"      etc-hosts
  sandbox_new; seed_service_left web-servers; assert_latent "service-left" systemd-services
  sandbox_new; seed_gitconfig_dup;        assert_latent "gitconfig-dup"  git-config

  sandbox_cleanup_all
  t_summary "test_dirty_but_runs"
}
main

#!/usr/bin/env bash
# test_idempotency.sh — the "no false positive" guard. Genuinely re-entrant
# residue (safe to run over) must NEVER be reported as blocking or latent: a
# correct rerun should not be flagged as a failure. Each safe state is seeded in
# isolation so a regression that over-escalates one check is caught precisely.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib/assert.sh"
source "$HERE/lib/sandbox.sh"
source "$HERE/lib/seed.sh"

diag() { DIAG_OUT="$(run_diagnose --quiet)"; DIAG_RC=$?; }

# assert_safe <label>: current sandbox must diagnose as safe-to-rerun (exit 0,
# no BLOCKING and no LATENT lines).
assert_safe() {
  local label="$1"
  diag
  assert_eq 0 "$DIAG_RC" "$label: exit 0 (safe to rerun)"
  assert_not_contains "$DIAG_OUT" "BLOCKING" "$label: not blocking"
  assert_not_contains "$DIAG_OUT" "LATENT" "$label: not latent"
}

main() {
  sandbox_new; seed_network_ok;        assert_safe "network-correct-subnet"
  sandbox_new; seed_data_dirs_ok;      assert_safe "static-tree-correct"
  sandbox_new; seed_hello_world_left;  assert_safe "leftover-hello-world"
  sandbox_new; seed_ohmyzsh;           assert_safe "ohmyzsh-present"
  sandbox_new; seed_uv_pls;            assert_safe "uv-pls-installed"
  sandbox_new; seed_apt_docker_repo;   assert_safe "apt-docker-repo-present"
  sandbox_new; seed_zshrc_dup_alias;   assert_safe "zshrc-dup-alias"
  sandbox_new; seed_gitconfig_ok;      assert_safe "gitconfig-clean"

  # Composite: several safe residues together still must not block/latent.
  sandbox_new
  seed_network_ok; seed_data_dirs_ok; seed_hello_world_left; seed_ohmyzsh
  assert_safe "composite-all-benign"

  sandbox_cleanup_all
  t_summary "test_idempotency"
}
main

#!/usr/bin/env bash
# test_diagnose.sh — the headline scenario matrix: fresh / re-entrant rerun /
# non-re-entrant rerun (blocking) / incomplete rollback (latent) / switched dir.
# Each scenario seeds a fresh sandbox and asserts diagnose's verdict + the
# specific init-path IDs + the process exit code.
#
# NOTE: no `set -e` — diagnose.sh exits non-zero by design (10/20); we capture
# and assert those codes, so aborting on them would defeat the test.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib/assert.sh"
source "$HERE/lib/sandbox.sh"
source "$HERE/lib/seed.sh"

# diag: run diagnose --quiet against the current sandbox; set DIAG_OUT/DIAG_RC.
diag() { DIAG_OUT="$(run_diagnose --quiet)"; DIAG_RC=$?; }

test_fresh() {  # brand-new machine: nothing present -> clean
  sandbox_new; seed_fresh
  diag
  assert_eq 0 "$DIAG_RC" "fresh: exit 0"
  assert_contains "$DIAG_OUT" $'verdict\tclean' "fresh: verdict clean"
  assert_not_contains "$DIAG_OUT" "BLOCKING" "fresh: no blocking residue"
  assert_not_contains "$DIAG_OUT" "LATENT" "fresh: no latent residue"
}

test_reentrant_rerun() {  # safe residue only -> re-entrant-ok, never blocking
  sandbox_new
  seed_network_ok          # BENIGN: network present with correct subnet
  seed_data_dirs_ok        # OK: static tree correct (no double-nest)
  seed_hello_world_left    # BENIGN: leftover exited container
  diag
  assert_eq 0 "$DIAG_RC" "reentrant: exit 0"
  assert_contains "$DIAG_OUT" $'verdict\tre-entrant-ok' "reentrant: verdict re-entrant-ok"
  assert_not_contains "$DIAG_OUT" "BLOCKING" "reentrant: no blocking"
  assert_not_contains "$DIAG_OUT" "LATENT" "reentrant: no latent"
}

test_rerun_clone_present() {  # /cluster-src non-empty -> clone will refuse
  sandbox_new; seed_clone_present
  diag
  assert_eq 20 "$DIAG_RC" "clone-present: exit 20"
  assert_contains "$DIAG_OUT" $'verdict\tdirty-blocking' "clone-present: dirty-blocking"
  assert_contains "$DIAG_OUT" $'git-src\tBLOCKING' "clone-present: git-src blocking"
}

test_switched_dir_env() {  # web-servers given core-app's .env (missing NGINX_*)
  sandbox_new; seed_env_contaminated_websrv
  diag
  assert_eq 20 "$DIAG_RC" "switched-dir: exit 20"
  assert_contains "$DIAG_OUT" $'verdict\tdirty-blocking' "switched-dir: dirty-blocking"
  assert_contains "$DIAG_OUT" $'env-files\tBLOCKING' "switched-dir: env-files blocking"
}

test_incomplete_rollback() {  # service + hosts line left after a partial rollback
  sandbox_new
  seed_service_left core-app
  seed_hosts_dup
  diag
  assert_eq 10 "$DIAG_RC" "incomplete-rollback: exit 10"
  assert_contains "$DIAG_OUT" $'verdict\tdirty-latent' "incomplete-rollback: dirty-latent"
  assert_contains "$DIAG_OUT" $'systemd-services\tLATENT' "incomplete-rollback: systemd-services latent"
  assert_contains "$DIAG_OUT" $'etc-hosts\tLATENT' "incomplete-rollback: etc-hosts latent"
  assert_not_contains "$DIAG_OUT" "BLOCKING" "incomplete-rollback: nothing blocking"
}

test_wrong_subnet() {  # network present but wrong subnet -> static IP misbehaves
  sandbox_new; seed_network_wrong_subnet
  diag
  assert_eq 10 "$DIAG_RC" "wrong-subnet: exit 10"
  assert_contains "$DIAG_OUT" $'docker-network\tLATENT' "wrong-subnet: docker-network latent"
}

main() {
  test_fresh
  test_reentrant_rerun
  test_rerun_clone_present
  test_switched_dir_env
  test_incomplete_rollback
  test_wrong_subnet
  sandbox_cleanup_all
  t_summary "test_diagnose"
}
main

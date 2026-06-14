#!/usr/bin/env bash
#
# selftest.sh -- tests for the verification suite's own detection logic.
#
# Builds a known-good copy of the example tree in a temp dir, then makes
# targeted single-file mutations (an undefined ${VAR}, a wrong proxy_pass port,
# a server_name that no longer matches /etc/hosts, a removed/moved config) and
# asserts that the relevant check FAILS -- while the clean tree PASSES.
#
# This is the regression net for the critical paths: if a future refactor makes
# a check stop catching one of these, this self-test goes red.
#
# Everything happens under a `mktemp -d` that is removed on exit, so runs are
# side-effect free and repeatable.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL_CHAPTER="$(cd "${SCRIPT_DIR}/.." && pwd)"

NO_COLOR="${NO_COLOR:-0}"
case "${1:-}" in --no-color) NO_COLOR=1 ;; esac
export NO_COLOR

# shellcheck source=lib/assert.sh
. "${SCRIPT_DIR}/lib/assert.sh"
. "${SCRIPT_DIR}/checks/check_layout.sh"
. "${SCRIPT_DIR}/checks/check_compose.sh"
. "${SCRIPT_DIR}/checks/check_reverse_proxy.sh"
. "${SCRIPT_DIR}/checks/check_host_script.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/ch11-selftest.XXXXXX")"
trap 'rm -rf "${TMP}"' EXIT

# --- self-test tally (kept separate from the assert.sh counters) -----------
ST_PASS=0
ST_FAIL=0
st_ok()   { ST_PASS=$((ST_PASS + 1)); printf '  %s[ ok ]%s %s\n' "${C_GREEN}" "${C_RESET}" "$1"; }
st_bad()  { ST_FAIL=$((ST_FAIL + 1)); printf '  %s[FAIL]%s %s\n' "${C_RED}" "${C_RESET}" "$1"; }

# Returns success (0) when running the check produced at least one failure.
# Counters are reset inside the subshell so the outer state is untouched.
_had_failure() {
  ! ( CHECKS_PASS=0; CHECKS_FAIL=0; CHECKS_SKIP=0; "$@" >/dev/null 2>&1; [ "${CHECKS_FAIL}" -eq 0 ]; )
}

st_expect_pass() { # name fn args...
  local name=$1; shift
  if _had_failure "$@"; then
    st_bad "${name} (expected all checks to pass, but at least one failed)"
  else
    st_ok "${name}"
  fi
}

st_expect_fail() { # name fn args...
  local name=$1; shift
  if _had_failure "$@"; then
    st_ok "${name}"
  else
    st_bad "${name} (expected a failure, but everything passed)"
  fi
}

# --- build the known-good fixture -----------------------------------------
good="${TMP}/good"
mkdir -p "${good}"
cp    "${REAL_CHAPTER}/setup-host-server.sh" "${good}/"
cp -r "${REAL_CHAPTER}/scripts"              "${good}/"
cp -r "${REAL_CHAPTER}/containers"           "${good}/"

clone_good() { # name -> echoes path to a fresh copy of the good tree
  local d="${TMP}/$1"
  cp -r "${good}" "${d}"
  printf '%s' "${d}"
}

section "Self-test: clean example tree should pass every check"
st_expect_pass "layout passes on a clean tree"        check_layout        "${good}"
st_expect_pass "compose passes on a clean tree"       check_compose       "${good}"
st_expect_pass "reverse_proxy passes on a clean tree" check_reverse_proxy "${good}"
st_expect_pass "host_script passes on a clean tree"   check_host_script   "${good}"

section "Self-test: each planted defect should be caught"

# 1) compose references a variable that is not in the env template.
badvar="$(clone_good badvar)"
sed -i 's/\${APP_LOGS}/\${FOO_UNDEFINED}/' "${badvar}/containers/core-app/compose.yaml"
st_expect_fail "compose flags an undefined \${VAR}" check_compose "${badvar}"
out="$( check_compose "${badvar}" 2>&1 )"
if printf '%s' "${out}" | grep -q 'FOO_UNDEFINED'; then
  st_ok "compose names the offending variable (FOO_UNDEFINED)"
else
  st_bad "compose should name the offending variable in its message"
fi

# 2) proxy_pass points at the wrong port.
badport="$(clone_good badport)"
sed -i -E 's#(proxy_pass[^;]*:)[0-9]+#\119999#' \
  "${badport}/containers/web-servers/nginx-base-configs/video-collector.nginx"
st_expect_fail "reverse_proxy flags a proxy_pass port mismatch" check_reverse_proxy "${badport}"

# 3) server_name no longer matches the /etc/hosts test domain.
badname="$(clone_good badname)"
sed -i -E 's/^([[:space:]]*server_name[[:space:]]+)[^;]*;/\1totally-different.example;/' \
  "${badname}/containers/web-servers/nginx-base-configs/video-collector.nginx"
st_expect_fail "reverse_proxy flags a server_name vs /etc/hosts mismatch" check_reverse_proxy "${badname}"

# 4) the reverse-proxy site config was moved/removed.
moved="$(clone_good moved)"
rm -f "${moved}/containers/web-servers/nginx-base-configs/video-collector.nginx"
st_expect_fail "layout flags the removed site config"       check_layout      "${moved}"
st_expect_fail "host_script flags the missing cp source"    check_host_script "${moved}"

# 5) a build context directory was renamed.
badbuild="$(clone_good badbuild)"
mv "${badbuild}/containers/core-app/video-collector-docker" \
   "${badbuild}/containers/core-app/video-collector-docker-RENAMED"
st_expect_fail "compose flags a moved build context" check_compose "${badbuild}"

# --- result ---------------------------------------------------------------
printf '\n%s---------------------------------------------%s\n' "${C_DIM}" "${C_RESET}"
printf 'Self-test: %s%d ok%s, %s%d failed%s\n' \
  "${C_GREEN}" "${ST_PASS}" "${C_RESET}" "${C_RED}" "${ST_FAIL}" "${C_RESET}"
[ "${ST_FAIL}" -eq 0 ]

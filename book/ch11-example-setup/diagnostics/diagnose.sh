#!/usr/bin/env bash
# diagnose.sh — "doctor" for the ch11 example setup. Inspects the host for
# residue / contamination from a prior (possibly failed) setup run and attributes
# what it finds to specific initialization paths (see init-paths.sh).
#
# The same code runs on a real host and in the test sandbox; only the locations
# it reads are redirected via the env vars below (defaults = real paths). This
# means the tests exercise the production code path, not a parallel copy.
#
# Usage:
#   diagnose.sh [--quiet] [--json] [--context core-app|web-servers]
# Exit codes: 0 clean/re-entrant-ok, 10 dirty-latent, 20 dirty-blocking.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./init-paths.sh
source "$DIR/init-paths.sh"

# --- Overridable inputs (defaults are the real host paths) -------------------
CLUSTER_SRC="${CLUSTER_SRC:-/cluster-src}"
CLUSTER_DATA="${CLUSTER_DATA:-/cluster-data}"
ETC_HOSTS="${ETC_HOSTS:-/etc/hosts}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
CH11_DIR="${CH11_DIR:-$(cd "$DIR/.." && pwd)}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
GITCONFIG="${GITCONFIG:-${HOME:-/root}/.gitconfig}"
ZSHRC="${ZSHRC:-${HOME:-/root}/.zshrc}"
OHMYZSH_DIR="${OHMYZSH_DIR:-${HOME:-/root}/.oh-my-zsh}"
EXPECTED_SUBNET="174.44.0.0/16"

# --- Args --------------------------------------------------------------------
MODE="human"; CONTEXTS="core-app web-servers"
while [ $# -gt 0 ]; do
  case "$1" in
    --quiet|-q) MODE="quiet" ;;
    --json) MODE="json" ;;
    --context) CONTEXTS="${2:?}"; shift ;;
    --context=*) CONTEXTS="${1#--context=}" ;;
    -h|--help)
      grep -E '^# ' "$0" | sed 's/^# //'; exit 0 ;;
    *) echo "diagnose.sh: unknown arg '$1'" >&2; exit 2 ;;
  esac
  shift
done

# --- Result accumulation -----------------------------------------------------
R_ID=(); R_LEVEL=(); R_MSG=()
record() { R_ID+=("$1"); R_LEVEL+=("$2"); R_MSG+=("$3"); }

count_lines() {  # safe `grep -c` that yields 0 on missing file / no match
  local pat="$1" file="$2" n
  [ -f "$file" ] || { echo 0; return; }
  n="$(grep -c "$pat" "$file" 2>/dev/null)" || true
  [ -z "$n" ] && n=0
  echo "$n"
}

# --- Checks (called in IP_IDS order for stable output) -----------------------
DAEMON_UP=1

check_docker_daemon() {
  if docker info >/dev/null 2>&1; then
    record docker-daemon "$LEVEL_OK" "reachable"
  else
    record docker-daemon "$LEVEL_BLOCKING" "Docker daemon not reachable (start it before setup)"
    DAEMON_UP=0
  fi
}

check_docker_network() {
  if [ "$DAEMON_UP" = "0" ]; then
    record docker-network "$LEVEL_OK" "skipped (docker daemon unreachable)"; return
  fi
  local subnet
  if subnet="$(docker network inspect cluster-network --format '{{ (index .IPAM.Config 0).Subnet }}' 2>/dev/null)"; then
    if [ "$subnet" = "$EXPECTED_SUBNET" ]; then
      record docker-network "$LEVEL_BENIGN" "present with correct subnet ($subnet); re-create would no-op-error harmlessly"
    else
      record docker-network "$LEVEL_LATENT" "present with WRONG subnet '${subnet:-<none>}' (expected $EXPECTED_SUBNET) — static IP routing will misbehave"
    fi
  else
    # Absence is "not created yet", not residue. A missing network at *deploy*
    # time surfaces as a failure log and is attributed by classify-failure.sh.
    record docker-network "$LEVEL_OK" "absent (created during setup; if deploy fails see classify-failure.sh)"
  fi
}

check_docker_images() {
  record docker-images "$LEVEL_OK" "not inspected on host (pull/build failures are mapped by classify-failure.sh)"
}

check_docker_containers() {
  if [ "$DAEMON_UP" = "0" ]; then
    record docker-containers "$LEVEL_OK" "skipped (docker daemon unreachable)"; return
  fi
  local names n
  names="$(docker ps -a --format '{{.Names}}' 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
  n="$(printf '%s' "$names" | wc -w | tr -d ' ')"
  if [ "${n:-0}" -gt 0 ]; then
    record docker-containers "$LEVEL_BENIGN" "$n leftover container(s): $names"
  else
    record docker-containers "$LEVEL_OK" "none"
  fi
}

check_systemd_services() {
  local found=() name
  for name in core-app web-servers; do
    [ -f "$SYSTEMD_DIR/$name.service" ] && found+=("$name")
  done
  if [ "${#found[@]}" -gt 0 ]; then
    record systemd-services "$LEVEL_LATENT" "unit residue from prior run: ${found[*]} (incomplete rollback)"
  else
    record systemd-services "$LEVEL_OK" "none"
  fi
}

check_git_src() {
  if [ -d "$CLUSTER_SRC" ] && [ -n "$(ls -A "$CLUSTER_SRC" 2>/dev/null)" ]; then
    record git-src "$LEVEL_BLOCKING" "$CLUSTER_SRC present and non-empty — git clone will refuse"
  else
    record git-src "$LEVEL_OK" "absent or empty (clone will succeed)"
  fi
}

check_git_config() {
  if [ ! -f "$GITCONFIG" ]; then
    record git-config "$LEVEL_OK" "no global git config"; return
  fi
  local helpers placeholder=0 issues=""
  helpers="$(count_lines '^[[:space:]]*helper[[:space:]]*=' "$GITCONFIG")"
  grep -qE 'YOUR_EMAIL|YOUR_NAME' "$GITCONFIG" 2>/dev/null && placeholder=1
  [ "$helpers" -gt 1 ] && issues="duplicate credential.helper (x$helpers)"
  [ "$placeholder" = 1 ] && issues="${issues:+$issues; }placeholder user.name/email"
  if [ -n "$issues" ]; then
    record git-config "$LEVEL_LATENT" "$issues"
  else
    record git-config "$LEVEL_OK" "ok"
  fi
}

check_env_files() {
  local ctx compose env v required missing issues=""
  for ctx in $CONTEXTS; do
    compose="$CH11_DIR/containers/$ctx/compose.yaml"
    env="$CH11_DIR/containers/$ctx/.env"
    [ -f "$compose" ] || continue
    [ -f "$env" ] || continue   # absent .env is "not done yet", not residue
    required="$(grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' "$compose" | tr -d '${}' | sort -u)"
    missing=""
    for v in $required; do
      grep -qE "^[[:space:]]*$v=" "$env" || missing="${missing:+$missing,}$v"
    done
    [ -n "$missing" ] && issues="${issues:+$issues; }$ctx/.env missing: $missing"
  done
  if [ -n "$issues" ]; then
    record env-files "$LEVEL_BLOCKING" "$issues (likely a .env copied from another dir)"
  else
    record env-files "$LEVEL_OK" "present .env files satisfy required vars (or not yet created)"
  fi
}

check_data_dirs() {
  if [ -d "$CLUSTER_DATA/nginx/static/video-collector/static" ]; then
    record data-dirs "$LEVEL_LATENT" "static double-nested: nginx/static/video-collector/static — /static will 404"
  else
    record data-dirs "$LEVEL_OK" "no static double-nest"
  fi
}

check_etc_hosts() {
  local n; n="$(count_lines 'video-collector-test.com' "$ETC_HOSTS")"
  if [ "$n" -gt 1 ]; then
    record etc-hosts "$LEVEL_LATENT" "$n duplicate 'video-collector-test.com' entries"
  else
    record etc-hosts "$LEVEL_OK" "$n entry"
  fi
}

check_apt_docker_repo() {
  if [ -f "$APT_SOURCES_DIR/docker.list" ]; then
    record apt-docker-repo "$LEVEL_BENIGN" "docker.list present (safe; rewrite is idempotent)"
  else
    record apt-docker-repo "$LEVEL_OK" "none"
  fi
}

check_zshrc_aliases() {
  if [ ! -f "$ZSHRC" ]; then
    record zshrc-aliases "$LEVEL_OK" "no ~/.zshrc"; return
  fi
  local dups
  dups="$(grep -oE '^alias [A-Za-z_]+=' "$ZSHRC" 2>/dev/null | sort | uniq -d | grep -c . || true)"
  [ -z "$dups" ] && dups=0
  if [ "$dups" -gt 0 ]; then
    record zshrc-aliases "$LEVEL_BENIGN" "$dups duplicated alias name(s) appended"
  else
    record zshrc-aliases "$LEVEL_OK" "no duplicate aliases"
  fi
}

check_ohmyzsh() {
  if [ -d "$OHMYZSH_DIR" ]; then
    record ohmyzsh "$LEVEL_BENIGN" "oh-my-zsh present at ~/.oh-my-zsh (re-running the installer would refuse)"
  else
    record ohmyzsh "$LEVEL_OK" "absent"
  fi
}

check_uv_tool() {
  if command -v uv >/dev/null 2>&1 && uv tool list 2>/dev/null | grep -qx pls; then
    record uv-tool "$LEVEL_BENIGN" "'pls' already installed (re-install needs --force)"
  else
    record uv-tool "$LEVEL_OK" "not installed"
  fi
}

check_proxy_tls() {
  if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${http_proxy:-}${https_proxy:-}" ]; then
    record proxy-tls "$LEVEL_BENIGN" "proxy env set — watch for TLS/cert/DNS failures during pulls"
  else
    record proxy-tls "$LEVEL_OK" "no proxy env"
  fi
}

run_all_checks() {
  check_docker_daemon
  check_docker_network
  check_docker_images
  check_docker_containers
  check_systemd_services
  check_git_src
  check_git_config
  check_env_files
  check_data_dirs
  check_etc_hosts
  check_apt_docker_repo
  check_zshrc_aliases
  check_ohmyzsh
  check_uv_tool
  check_proxy_tls
}

# --- Output ------------------------------------------------------------------
level_tag() {
  case "$1" in
    "$LEVEL_OK") printf 'OK' ;;
    "$LEVEL_BENIGN") printf 'INFO' ;;
    "$LEVEL_LATENT") printf 'WARN' ;;
    "$LEVEL_BLOCKING") printf 'FAIL' ;;
  esac
}

main() {
  run_all_checks

  local i b=0 l=0 ben=0
  for i in "${!R_ID[@]}"; do
    case "${R_LEVEL[$i]}" in
      "$LEVEL_BLOCKING") b=$((b + 1)) ;;
      "$LEVEL_LATENT") l=$((l + 1)) ;;
      "$LEVEL_BENIGN") ben=$((ben + 1)) ;;
    esac
  done
  local verdict code
  verdict="$(ip_verdict_from_counts "$b" "$l" "$ben")"
  code="$(ip_exit_for_verdict "$verdict")"

  case "$MODE" in
    quiet)
      for i in "${!R_ID[@]}"; do
        [ "${R_LEVEL[$i]}" = "$LEVEL_OK" ] && continue
        printf '%s\t%s\n' "${R_ID[$i]}" "${R_LEVEL[$i]}"
      done
      printf 'verdict\t%s\n' "$verdict"
      ;;
    json)
      printf '{\n  "verdict": "%s",\n  "exit_code": %s,\n  "findings": [\n' "$verdict" "$code"
      local first=1
      for i in "${!R_ID[@]}"; do
        [ "$first" = 1 ] && first=0 || printf ',\n'
        printf '    {"id": "%s", "level": "%s", "message": "%s"}' \
          "${R_ID[$i]}" "${R_LEVEL[$i]}" "$(printf '%s' "${R_MSG[$i]}" | sed 's/"/\\"/g')"
      done
      printf '\n  ]\n}\n'
      ;;
    *)
      echo "ch11 setup diagnosis"
      echo "===================="
      for i in "${!R_ID[@]}"; do
        printf '%-5s %-18s %s\n' "$(level_tag "${R_LEVEL[$i]}")" "[${R_ID[$i]}]" "${R_MSG[$i]}"
      done
      echo
      printf 'Verdict: %s  (%d blocking, %d latent, %d benign residue)\n' "$verdict" "$b" "$l" "$ben"
      if [ "$b" -gt 0 ]; then
        echo
        echo "Re-running setup will FAIL at:"
        for i in "${!R_ID[@]}"; do
          [ "${R_LEVEL[$i]}" = "$LEVEL_BLOCKING" ] || continue
          printf '  - %-18s %s\n' "${R_ID[$i]}" "$(ip_hint "${R_ID[$i]}")"
        done
      fi
      if [ "$l" -gt 0 ]; then
        echo
        echo "Dirty but will still run (fix to avoid silent breakage):"
        for i in "${!R_ID[@]}"; do
          [ "${R_LEVEL[$i]}" = "$LEVEL_LATENT" ] || continue
          printf '  - %-18s %s\n' "${R_ID[$i]}" "$(ip_hint "${R_ID[$i]}")"
        done
      fi
      ;;
  esac

  exit "$code"
}

main

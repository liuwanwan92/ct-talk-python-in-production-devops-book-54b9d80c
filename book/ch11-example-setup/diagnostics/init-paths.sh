#!/usr/bin/env bash
# init-paths.sh — canonical taxonomy of initialization paths / residual steps
# for the ch11 example setup. Single source of truth, sourced by diagnose.sh,
# classify-failure.sh, lint-idempotency.sh and the tests.
#
# This is a *library*: it must be safe to source. It does not enable `set -e`
# (that would leak into callers) and it guards against double-sourcing.

# The LEVEL_* (and other) readonly constants below are consumed by the scripts
# that source this library; shellcheck cannot see that cross-file use, so the
# "appears unused" (SC2034) check is silenced for this constants module.
# shellcheck disable=SC2034
[ -n "${INIT_PATHS_SH_LOADED:-}" ] && return 0
INIT_PATHS_SH_LOADED=1

# --- Per-check severity levels (what a single diagnostic check reports) -------
# OK       : nothing present for this path
# BENIGN   : residue present but safe to re-run over (drives "re-entrant-ok")
# LATENT   : environment is dirty but a re-run superficially continues
#            (the "dirty-but-still-runs" case the user must NOT miss)
# BLOCKING : a re-run will hard-fail at this step
readonly LEVEL_OK="OK"
readonly LEVEL_BENIGN="BENIGN"
readonly LEVEL_LATENT="LATENT"
readonly LEVEL_BLOCKING="BLOCKING"

# --- Overall verdicts (aggregate over all checks) ----------------------------
readonly VERDICT_CLEAN="clean"
readonly VERDICT_REENTRANT="re-entrant-ok"
readonly VERDICT_LATENT="dirty-latent"
readonly VERDICT_BLOCKING="dirty-blocking"
readonly VERDICT_UNATTRIBUTED="unattributed"

# --- Process exit codes ------------------------------------------------------
readonly EXIT_CLEAN=0          # clean OR re-entrant-ok (safe to proceed)
readonly EXIT_LATENT=10        # dirty-latent (will run but environment polluted)
readonly EXIT_BLOCKING=20      # dirty-blocking (re-run will fail)
readonly EXIT_UNATTRIBUTED=30  # a failure we could not attribute to a path

# --- The taxonomy ------------------------------------------------------------
# Ordered list so reports are stable.
IP_IDS=(
  docker-daemon
  docker-network
  docker-images
  docker-containers
  systemd-services
  git-src
  git-config
  env-files
  data-dirs
  etc-hosts
  apt-docker-repo
  zshrc-aliases
  ohmyzsh
  uv-tool
  proxy-tls
)

declare -A IP_DESC=(
  [docker-daemon]="Docker daemon reachability"
  [docker-network]="External 'cluster-network' (174.44.0.0/16) presence and subnet"
  [docker-images]="Base images (linux/python-example-base) and pull access"
  [docker-containers]="Leftover/exited/orphaned containers (e.g. hello-world, stale images)"
  [systemd-services]="core-app / web-servers systemd unit residue and naming"
  [git-src]="/cluster-src and htmx-python-course clones (clone is non-idempotent)"
  [git-config]="git global config (duplicate credential.helper, placeholder user.name/email)"
  [env-files]="Per-compose .env files present and not cross-contaminated"
  [data-dirs]="/cluster-data tree and the nginx static double-nest"
  [etc-hosts]="/etc/hosts video-collector-test.com entry (missing or duplicated)"
  [apt-docker-repo]="Docker apt source list / keyring residue"
  [zshrc-aliases]="Duplicate alias lines appended to ~/.zshrc"
  [ohmyzsh]="oh-my-zsh present at ~/.oh-my-zsh (installer refuses to re-run)"
  [uv-tool]="uv tool 'pls' already installed (needs --force)"
  [proxy-tls]="Proxy / TLS / certificate / DNS failure during pulls or clones"
)

declare -A IP_HINT=(
  [docker-daemon]="Start Docker: systemctl start docker; verify with 'docker info'."
  [docker-network]="docker network rm cluster-network && docker network create -d bridge cluster-network --subnet=174.44.0.0/16"
  [docker-images]="Rebuild base images: cd containers/base-images && docker compose build"
  [docker-containers]="docker rm -f <name> (e.g. hello-world); docker compose down --remove-orphans"
  [systemd-services]="systemctl disable --now <name>; rm /etc/systemd/system/<name>.service; systemctl daemon-reload"
  [git-src]="Back up then remove the existing clone before re-running (e.g. mv /cluster-src /cluster-src.bak)"
  [git-config]="Deduplicate: git config --global --unset-all credential.helper; set a single helper; fill real user.name/email"
  [env-files]="Create the correct .env from this dir's dot-env-template.sh (do not reuse another dir's .env)"
  [data-dirs]="Fix static nesting: rm -rf /cluster-data/nginx/static/video-collector then copy '<static>/*' into it"
  [etc-hosts]="Remove duplicate lines so '127.0.0.1 video-collector-test.com' appears exactly once"
  [apt-docker-repo]="Remove /etc/apt/sources.list.d/docker.list and the stale keyring, then re-add once"
  [zshrc-aliases]="Remove duplicate alias lines from ~/.zshrc (keep one copy)"
  [ohmyzsh]="Remove ~/.oh-my-zsh before re-running the installer, or skip that step"
  [uv-tool]="Re-run with: uv tool install pls --force"
  [proxy-tls]="Check http(s)_proxy, custom CA certs, and DNS; retry the pull/clone once connectivity is fixed"
)

# ip_is_id <id>  -> 0 if a known id, 1 otherwise
ip_is_id() {
  local id="$1" known
  for known in "${IP_IDS[@]}"; do
    [ "$known" = "$id" ] && return 0
  done
  return 1
}

# ip_desc <id> / ip_hint <id>  -> print description / cleanup hint
ip_desc() { printf '%s' "${IP_DESC[$1]:-unknown init-path: $1}"; }
ip_hint() { printf '%s' "${IP_HINT[$1]:-}"; }

# ip_verdict_from_counts <blocking> <latent> <benign> -> echo verdict
ip_verdict_from_counts() {
  local blocking="$1" latent="$2" benign="$3"
  if [ "$blocking" -gt 0 ]; then
    printf '%s' "$VERDICT_BLOCKING"
  elif [ "$latent" -gt 0 ]; then
    printf '%s' "$VERDICT_LATENT"
  elif [ "$benign" -gt 0 ]; then
    printf '%s' "$VERDICT_REENTRANT"
  else
    printf '%s' "$VERDICT_CLEAN"
  fi
}

# ip_exit_for_verdict <verdict> -> echo exit code
ip_exit_for_verdict() {
  case "$1" in
    "$VERDICT_BLOCKING") printf '%s' "$EXIT_BLOCKING" ;;
    "$VERDICT_LATENT") printf '%s' "$EXIT_LATENT" ;;
    "$VERDICT_UNATTRIBUTED") printf '%s' "$EXIT_UNATTRIBUTED" ;;
    *) printf '%s' "$EXIT_CLEAN" ;;  # clean / re-entrant-ok
  esac
}

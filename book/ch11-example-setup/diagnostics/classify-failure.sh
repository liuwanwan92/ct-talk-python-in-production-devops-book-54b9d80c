#!/usr/bin/env bash
# classify-failure.sh — attribute a failed setup/deploy run to a specific
# initialization path (see init-paths.sh) by matching signatures in its log.
#
# It reads a failure log (from file arguments, or stdin) and prints the
# init-path ID(s) it recognises, each with the evidence line that matched and a
# cleanup hint. This turns "the script failed" into "it failed at git-src,
# because: <line>".
#
# The signatures are deliberately the *authentic* error strings emitted by the
# real tools (and reproduced by the sandbox shims), so the same table classifies
# both real-host logs and the fixtures under tests/fixtures/logs/.
#
# Usage:
#   classify-failure.sh [--quiet] LOGFILE...
#   some-command 2>&1 | classify-failure.sh
# Exit codes: 0 matched at least one path, 30 unattributed (no signature hit).

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./init-paths.sh
source "$DIR/init-paths.sh"

# --- Args --------------------------------------------------------------------
MODE="human"
FILES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --quiet|-q) MODE="quiet" ;;
    -h|--help)
      grep -E '^# ' "$0" | sed 's/^# //'; exit 0 ;;
    --) shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done; break ;;
    -*) echo "classify-failure.sh: unknown arg '$1'" >&2; exit 2 ;;
    *) FILES+=("$1") ;;
  esac
  shift
done

# --- Read the log ------------------------------------------------------------
if [ "${#FILES[@]}" -gt 0 ]; then
  INPUT="$(cat "${FILES[@]}" 2>/dev/null)"
else
  INPUT="$(cat)"
fi

# --- Signature table (ordered; first column regex, second column init-path) ---
# Multiple signatures may map to the same id; matches are de-duplicated by id
# while preserving this order, so the report is stable.
SIG_RE=(); SIG_ID=()
sig() { SIG_RE+=("$1"); SIG_ID+=("$2"); }

sig 'already exists and is not an empty directory'      git-src
sig 'not a git repository'                              git-src
sig 'network with name .* already exists'              docker-network
sig 'declared as external, but could not be found'      docker-network
sig 'Pool overlaps with other one'                     docker-network
sig 'variable is not set'                               env-files
sig 'Defaulting to a blank string'                      env-files
sig 'invalid mount config for type .bind'              env-files
sig 'Unit .*\.service already exists'                  systemd-services
sig 'Failed to (start|enable) .*\.service'            systemd-services
sig 'Cannot connect to the Docker daemon'              docker-daemon
sig 'certificate verify failed|x509|self.signed certificate|unable to get local issuer|tls: ' proxy-tls
sig 'Could not resolve host|Temporary failure in name resolution|proxyconnect' proxy-tls
sig 'pull access denied|manifest unknown|repository does not exist' docker-images
sig 'ZSH folder already exists|\.oh-my-zsh|Oh My Zsh.*already' ohmyzsh
sig "tool '.*' is already installed"                   uv-tool

# --- Match -------------------------------------------------------------------
# Parallel arrays of de-duplicated hits, in first-seen order.
HIT_ID=(); HIT_EVIDENCE=()

already_hit() {  # id -> 0 if id already recorded
  local id="$1" seen
  for seen in "${HIT_ID[@]:-}"; do
    [ "$seen" = "$id" ] && return 0
  done
  return 1
}

i=0
while [ "$i" -lt "${#SIG_RE[@]}" ]; do
  re="${SIG_RE[$i]}"; id="${SIG_ID[$i]}"
  i=$((i + 1))
  already_hit "$id" && continue
  evidence="$(printf '%s\n' "$INPUT" | grep -m1 -E "$re" 2>/dev/null)" || true
  [ -n "$evidence" ] || continue
  HIT_ID+=("$id"); HIT_EVIDENCE+=("$evidence")
done

# --- Output ------------------------------------------------------------------
if [ "${#HIT_ID[@]}" -eq 0 ]; then
  if [ "$MODE" = "human" ]; then
    echo "classify-failure: no known signature matched (unattributed)."
    echo "Add a signature to diagnostics/classify-failure.sh for this failure mode."
  fi
  exit "$EXIT_UNATTRIBUTED"
fi

case "$MODE" in
  quiet)
    for id in "${HIT_ID[@]}"; do printf '%s\n' "$id"; done
    ;;
  *)
    printf 'classify-failure: matched %d init-path(s)\n' "${#HIT_ID[@]}"
    j=0
    while [ "$j" -lt "${#HIT_ID[@]}" ]; do
      id="${HIT_ID[$j]}"
      printf '\n[%s] %s\n' "$id" "$(ip_desc "$id")"
      printf '  evidence: %s\n' "${HIT_EVIDENCE[$j]}"
      printf '  fix: %s\n' "$(ip_hint "$id")"
      j=$((j + 1))
    done
    ;;
esac

exit 0

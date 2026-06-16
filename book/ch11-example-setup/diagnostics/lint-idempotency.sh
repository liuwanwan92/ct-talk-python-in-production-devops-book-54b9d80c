#!/usr/bin/env bash
# lint-idempotency.sh — static, advisory scan of a shell script for residual /
# non-idempotent operations, each mapped to an init-path ID (see init-paths.sh).
#
# This does NOT modify the scanned scripts. The ch11 example scripts are
# intentionally non-idempotent teaching artifacts; this tool simply *reports*
# where a second run would leave residue or hard-fail, so CI can surface the
# risk surface without failing the build. It is the static companion to the
# runtime diagnose.sh and the log-based classify-failure.sh.
#
# Usage:
#   lint-idempotency.sh [--quiet] SCRIPT...
# Output (human): per finding -> line number, init-path ID, why it is risky.
# Output (--quiet): one "PATH:LINE<TAB>ID" per finding (machine readable).
# Exit code: always 0 (advisory; never gates CI).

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
    -*) echo "lint-idempotency.sh: unknown arg '$1'" >&2; exit 2 ;;
    *) FILES+=("$1") ;;
  esac
  shift
done

if [ "${#FILES[@]}" -eq 0 ]; then
  echo "lint-idempotency.sh: no script given" >&2; exit 2
fi

# --- Residual-risk signatures (regex -> init-path id -> why) ------------------
# Each maps a textual anti-pattern to the init-path whose residue it produces.
SIG_RE=(); SIG_ID=(); SIG_WHY=()
sig() { SIG_RE+=("$1"); SIG_ID+=("$2"); SIG_WHY+=("$3"); }

sig 'git clone' \
    git-src \
    "git clone is non-idempotent: refuses if the destination exists and is non-empty"
sig 'docker network create' \
    docker-network \
    "network create fails if cluster-network already exists; verify the subnet first"
sig 'docker run hello-world' \
    docker-containers \
    "leaves an exited hello-world container behind on every run"
sig 'git config --global credential\.helper' \
    git-config \
    "credential.helper set unconditionally (set twice here) -> duplicate entries"
sig 'YOUR_EMAIL|YOUR_NAME' \
    git-config \
    "placeholder git identity; commits would be mislabelled until filled in"
sig 'uv tool install' \
    uv-tool \
    "uv tool install without --force fails if the tool is already installed"
sig '^[[:space:]]*alias ' \
    zshrc-aliases \
    "alias destined for ~/.zshrc; re-running stacks duplicate alias lines"
sig 'download\.docker\.com|sources\.list\.d/docker\.list|/etc/apt/keyrings/docker' \
    apt-docker-repo \
    "docker apt repo/keyring written unconditionally; re-run rewrites the residue"
sig 'oh-my-zsh' \
    ohmyzsh \
    "oh-my-zsh installer refuses to run if ~/.oh-my-zsh already exists"
sig 'cp -r .*/static ' \
    data-dirs \
    "cp -r of the static *directory* (not its contents) double-nests static/ on re-run; use 'static/*'"
sig '127\.0\.0\.1 video-collector-test\.com' \
    etc-hosts \
    "hosts entry added unconditionally; re-run duplicates it (a bare line also runs as a command)"

# --- Scan --------------------------------------------------------------------
total=0
for file in "${FILES[@]}"; do
  if [ ! -f "$file" ]; then
    echo "lint-idempotency.sh: no such file: $file" >&2
    continue
  fi

  # Collect findings as "LINENO|ID|WHY" so we can sort by line number.
  raw=""
  i=0
  while [ "$i" -lt "${#SIG_RE[@]}" ]; do
    re="${SIG_RE[$i]}"; id="${SIG_ID[$i]}"; why="${SIG_WHY[$i]}"
    i=$((i + 1))
    while IFS= read -r m; do
      [ -n "$m" ] || continue
      lineno="${m%%:*}"
      raw="${raw}${lineno}|${id}|${why}"$'\n'
    done < <(grep -nE "$re" "$file" 2>/dev/null || true)
  done

  raw="$(printf '%s' "$raw" | sed '/^$/d' | sort -t'|' -k1,1n)"
  local_count="$(printf '%s' "$raw" | grep -c . || true)"
  [ -z "$local_count" ] && local_count=0
  total=$((total + local_count))

  if [ "$MODE" = "quiet" ]; then
    while IFS='|' read -r lineno id why; do
      [ -n "$lineno" ] || continue
      printf '%s:%s\t%s\n' "$file" "$lineno" "$id"
    done <<< "$raw"
  else
    printf '%s  (%s residual-risk finding(s))\n' "$file" "$local_count"
    if [ "$local_count" -gt 0 ]; then
      while IFS='|' read -r lineno id why; do
        [ -n "$lineno" ] || continue
        printf '  L%-4s %-17s %s\n' "$lineno" "[$id]" "$why"
      done <<< "$raw"
    fi
    echo
  fi
done

if [ "$MODE" = "human" ]; then
  printf 'lint-idempotency: %d residual-risk finding(s) across %d file(s) (advisory)\n' \
    "$total" "${#FILES[@]}"
fi

exit 0

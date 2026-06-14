# shellcheck shell=bash
# check_compose <chapter_dir>
#
# For each compose.yaml under containers/:
#   1. every ${VAR} placeholder is defined in the sibling dot-env-template.sh
#      (readers copy that template to .env, so an unlisted key = empty mount);
#   2. paths written *literally* in the compose file (build contexts and ./
#      bind-mount sources) actually exist in the repo;
#   3. the shared cluster-network is joined as `external: true`.
#
# NOTE: ${VAR}-valued volume sources are intentionally NOT resolved as paths --
# their values (./cluster-data/..., /cluster-data/...) are environment-specific
# and created at runtime by setup-host-server.sh, so requiring them offline
# would produce false failures. Their *definition* is still checked in step 1.

# Echo the unique ${VAR} names referenced in a compose file (sorted).
_compose_used_vars() {
  grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' "$1" 2>/dev/null \
    | sed -E 's/^\$\{//; s/\}$//' \
    | LC_ALL=C sort -u
}

# Echo the unique variable names assigned in an env template (sorted).
_env_defined_vars() {
  grep -oE '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=' "$1" 2>/dev/null \
    | sed -E 's/[[:space:]]//g; s/=$//' \
    | LC_ALL=C sort -u
}

_compose_check_vars() {
  local compose=$1 env=$2
  local used; used=$(_compose_used_vars "$compose")

  if [ -z "$used" ]; then
    pass "no \${VAR} placeholders to resolve in ${compose}"
    return 0
  fi

  local v
  if [ -z "$env" ] || [ ! -f "$env" ]; then
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      fail "compose uses \${$v} but has no dot-env-template.sh beside it" \
        "a sibling dot-env-template.sh defining ${v}" "no template found next to the compose file" "$compose" \
        "Readers copy the template to .env; a variable with no template entry expands to empty at runtime."
    done <<<"$used"
    return 0
  fi

  local defined; defined=$(_env_defined_vars "$env")
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    if printf '%s\n' "$defined" | grep -qxF "$v"; then
      pass "\${$v} is defined in $(basename "$env")"
    else
      fail "\${$v} used by compose is missing from the env template" \
        "${v}= in ${env}" "key not present in the template" "$env" \
        "Readers copy the template to .env; a missing key leaves the bind-mount source empty and the container starts misconfigured."
    fi
  done <<<"$used"
}

_compose_check_literal_paths() {
  local compose=$1
  local cdir; cdir=$(dirname "$compose")
  local val

  # build: <context> directories
  while IFS= read -r val; do
    [ -n "$val" ] || continue
    val=${val%\"}; val=${val#\"}
    if [ -d "${cdir}/${val}" ]; then
      pass "build context exists: ${val} (${compose})"
    else
      fail "build context not found: ${val}" \
        "a directory at ${cdir}/${val}" "no such directory" "$compose" \
        "docker compose build resolves the context relative to the compose file; a moved context fails the build."
    fi
  done < <(grep -oE '^[[:space:]]*build:[[:space:]]*[^[:space:]#]+' "$compose" 2>/dev/null \
             | sed -E 's/^[[:space:]]*build:[[:space:]]*//')

  # literal "./..." or "../..." bind-mount sources
  while IFS= read -r val; do
    [ -n "$val" ] || continue
    if [ -e "${cdir}/${val}" ]; then
      pass "bind-mount source exists: ${val} (${compose})"
    else
      fail "bind-mount source not found: ${val}" \
        "a file or directory at ${cdir}/${val}" "no such path" "$compose" \
        "The container mounts this path; if it is missing the service starts with no config/content."
    fi
  done < <(grep -oE '"\.\.?/[^":]+:' "$compose" 2>/dev/null | sed -E 's/^"//; s/:$//')
}

_compose_check_external_net() {
  local compose=$1
  if grep -qE '^[[:space:]]*external:[[:space:]]*true[[:space:]]*$' "$compose" 2>/dev/null; then
    pass "cluster-network joined as external: true (${compose})"
  else
    fail "cluster-network is not marked external: true" \
      "external: true under the cluster-network definition" "not found" "$compose" \
      "The network is created once by setup-host-server.sh; without external:true compose recreates it and the app's fixed IP / proxy routing breaks."
  fi
}

check_compose() {
  local base=$1
  section "Compose: env templates and in-repo paths line up"

  # base-images: no env vars and no external network declared in this file.
  _compose_check_vars          "${base}/containers/base-images/compose.yaml" ""
  _compose_check_literal_paths "${base}/containers/base-images/compose.yaml"

  # core-app
  _compose_check_vars          "${base}/containers/core-app/compose.yaml" "${base}/containers/core-app/dot-env-template.sh"
  _compose_check_literal_paths "${base}/containers/core-app/compose.yaml"
  _compose_check_external_net  "${base}/containers/core-app/compose.yaml"

  # web-servers
  _compose_check_vars          "${base}/containers/web-servers/compose.yaml" "${base}/containers/web-servers/dot-env-template.sh"
  _compose_check_literal_paths "${base}/containers/web-servers/compose.yaml"
  _compose_check_external_net  "${base}/containers/web-servers/compose.yaml"
}

# Optional: docker's own validation. Only runs when --with-docker is passed
# AND docker exists; otherwise it is skipped cleanly so default runs stay
# fully offline and deterministic.
check_compose_docker() {
  local base=$1
  section "Compose (optional): docker compose config"
  if ! have_cmd docker; then
    skip "docker compose config" "docker not installed"
    return 0
  fi
  local c f
  for c in base-images core-app web-servers; do
    f="${base}/containers/${c}/compose.yaml"
    if ( cd "${base}/containers/${c}" && docker compose -f compose.yaml config -q ) >/dev/null 2>&1; then
      pass "docker compose config OK: ${c}"
    else
      fail "docker compose config reported an error: ${c}" \
        "a file docker accepts" "docker compose config exited non-zero" "$f" \
        "This is docker's own parser; a failure here means the file will not run unchanged."
    fi
  done
}

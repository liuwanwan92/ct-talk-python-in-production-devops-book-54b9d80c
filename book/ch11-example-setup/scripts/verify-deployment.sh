# #############################################################################
# verify-deployment.sh — acceptance check for the ch11 nginx -> app chain.
#
# WHY THIS EXISTS
#   `deploy.sh` / `build_containers.sh` exit 0 and `docker ps` shows every
#   container "Up" even when the proxy -> app chain is silently broken after a
#   partial-cleanup re-run. This script is the missing assertion: it proves an
#   external request actually reaches the application, and when it does not, it
#   names the layer that broke so you don't have to dig through logs.
#
#   It is READ-ONLY: it never starts, stops, rebuilds, or "fixes" anything.
#   Auto-fixing would mask the very bug we are trying to surface. Run it AFTER
#   a deploy.
#
# WHAT "CONSISTENT" MEANS HERE
#   An external GET / on :80 carrying `Host: video-collector-test.com` returns
#   the APP's response  <=>  the app is genuinely listening at nginx's
#   proxy_pass target on the cluster network AND nginx is serving the
#   video-collector server block (not its built-in default/welcome page).
#   We assert this by triangulating three independent probes and requiring the
#   external and internal responses to MATCH (body equality, not just a 200).
#
# EXIT CODES
#   0   PASS
#   2   usage error
#   3   cannot verify — docker missing/unresponsive, or nginx/app not running
#       (there is no claimed-successful deployment to check; never a false PASS)
#   10  FAIL network / upstream identity (proxy_pass IP != running app IP, or a
#       stale/orphan container holds the target IP so the named app moved)
#   11  FAIL application layer (app container Up but not actually serving: 5xx,
#       or unreachable on the cluster network)
#   12  FAIL nginx / proxy config (video-collector block not loaded; nginx is
#       answering with conf.d/default.conf -> the "200 welcome page" trap)
#   13  FAIL external/internal divergence not localizable to the above
#   (77 is reserved for tests/idempotency-rerun.sh SKIP; this script never uses it)
# #############################################################################

set -euo pipefail

# ---- environment preamble (matches deploy.sh / build_containers.sh) ----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELATIVE_PATH="${SCRIPT_DIR}/../../.."
REPO_PATH="$(realpath "$RELATIVE_PATH")"
CH11="${REPO_PATH}/book/ch11-example-setup"

# ---- configuration (all overridable by flag or environment) ------------------
HOST="${HOST:-video-collector-test.com}"        # Host header the server block matches
EXT_URL="${EXT_URL:-http://localhost:80/}"       # external entry point (port 80, path /)
APP_CN="${APP_CN:-video-collector}"              # app container name
NGINX_CN="${NGINX_CN:-nginx}"                    # nginx container name
NET="${NET:-cluster-network}"                    # the external docker network
CURL_IMG="${CURL_IMG:-curlimages/curl:latest}"   # throwaway image for the in-network probe
RETRIES="${RETRIES:-10}"                          # bounded poll (healthcheck is commented out,
INTERVAL="${INTERVAL:-2}"                         #   so the app may still be booting)
HOST_PROBE_URL="${HOST_PROBE_URL:-http://127.0.0.1:15000/}"  # tie-breaker only (app binds 0.0.0.0)
NGINX_CONF_FALLBACK="${NGINX_CONF_FALLBACK:-${CH11}/containers/web-servers/nginx-base-configs/video-collector.nginx}"

# ---- command seam: every external call funnels through these two wrappers -----
# Tests point $DOCKER / $CURL at fakes; nothing else in this file calls the real
# binaries, so the whole chain stays interceptable and deterministic under test.
DOCKER="${DOCKER:-docker}"
CURL="${CURL:-curl}"
dk()  { "$DOCKER" "$@"; }
crl() { "$CURL" "$@"; }

# scratch files for response bodies (mktemp; cleaned on exit)
EXT_BODY=""
INT_BODY=""
cleanup() { [ -n "$EXT_BODY" ] && rm -f "$EXT_BODY" 2>/dev/null || true
            [ -n "$INT_BODY" ] && rm -f "$INT_BODY" 2>/dev/null || true; }
trap cleanup EXIT
trap 'rc=$?; echo "[verify] unexpected internal error (exit $rc)" >&2; exit 1' ERR

# -----------------------------------------------------------------------------
usage() {
  cat <<EOF
Usage: bash verify-deployment.sh [options]

Read-only acceptance check for the ch11 nginx -> app chain. Run after a deploy.

Options:
  --host NAME            Host header to send         (default: $HOST)
  --url URL             external URL to probe        (default: $EXT_URL)
  --app-container NAME   app container name          (default: $APP_CN)
  --nginx-container NAME nginx container name        (default: $NGINX_CN)
  --network NAME         docker network name         (default: $NET)
  --curl-image REF       image for in-network probe  (default: $CURL_IMG)
  --retries N            poll attempts for readiness (default: $RETRIES)
  --interval SECS        seconds between attempts     (default: $INTERVAL)
  -h, --help             show this help

Exit codes: 0 pass · 2 usage · 3 cannot-verify · 10 network/identity ·
            11 app · 12 nginx/config · 13 divergence.
EOF
}

die_usage() { echo "[verify] usage error: $*" >&2; echo >&2; usage >&2; exit 2; }

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --host)            [ "$#" -ge 2 ] || die_usage "$1 needs a value"; HOST="$2"; shift 2 ;;
      --url)             [ "$#" -ge 2 ] || die_usage "$1 needs a value"; EXT_URL="$2"; shift 2 ;;
      --app-container)   [ "$#" -ge 2 ] || die_usage "$1 needs a value"; APP_CN="$2"; shift 2 ;;
      --nginx-container) [ "$#" -ge 2 ] || die_usage "$1 needs a value"; NGINX_CN="$2"; shift 2 ;;
      --network)         [ "$#" -ge 2 ] || die_usage "$1 needs a value"; NET="$2"; shift 2 ;;
      --curl-image)      [ "$#" -ge 2 ] || die_usage "$1 needs a value"; CURL_IMG="$2"; shift 2 ;;
      --retries)         [ "$#" -ge 2 ] || die_usage "$1 needs a value"; RETRIES="$2"; shift 2 ;;
      --interval)        [ "$#" -ge 2 ] || die_usage "$1 needs a value"; INTERVAL="$2"; shift 2 ;;
      -h|--help)         usage; exit 0 ;;
      *)                 die_usage "unknown option: $1" ;;
    esac
  done
}

# ---- diagnostics -------------------------------------------------------------
info() { echo "[verify] $*"; }

# emit_fail CODE LAYER REASON [evidence ...]  -> prints a locating report, exits CODE
emit_fail() {
  local code="$1" layer="$2" reason="$3"; shift 3
  {
    echo "[verify] FAIL (exit ${code}): ${layer}"
    echo "  reason: ${reason}"
    if [ "$#" -gt 0 ]; then
      echo "  evidence:"
      local e; for e in "$@"; do echo "    - ${e}"; done
    fi
  } >&2
  exit "$code"
}
fail_network()    { emit_fail 10 "network / upstream identity" "$@"; }
fail_app()        { emit_fail 11 "application layer (app container Up but not serving)" "$@"; }
fail_config()     { emit_fail 12 "nginx / proxy configuration" "$@"; }
fail_divergence() { emit_fail 13 "external/internal divergence" "$@"; }
cannot_verify()   { emit_fail 3  "cannot verify (no successful deployment to check)" "$@"; }

# ---- docker / nginx introspection (all guarded; never trip set -e) -----------
have_docker() {
  command -v "$DOCKER" >/dev/null 2>&1 || return 1
  dk info >/dev/null 2>&1
}

container_up() {  # $1 = container name
  local s
  s="$(dk inspect -f '{{.State.Status}}' "$1" 2>/dev/null || true)"
  [ "$s" = "running" ]
}

app_ip()    { dk inspect -f "{{index .NetworkSettings.Networks \"${NET}\" \"IPAddress\"}}" "$APP_CN" 2>/dev/null | tr -d '\r\n' || true; }
app_image() { dk inspect -f '{{.Config.Image}}' "$APP_CN" 2>/dev/null | tr -d '\r\n' || true; }

# Full config nginx actually loaded (`nginx -T`); empty string if unavailable.
nginx_dump() { dk exec "$NGINX_CN" nginx -T 2>/dev/null || true; }

# Parse the proxy_pass upstream as "IP PORT". Prefer the LOADED config; fall
# back to the repo's server block so we still know the *intended* target even
# when nginx loaded nothing for this site (that case is caught as a config FAIL).
parse_proxy_target() {  # $1 = nginx dump
  local line hp
  line="$(printf '%s\n' "$1" | grep -Eo 'proxy_pass[[:space:]]+https?://[0-9.]+:[0-9]+' | head -n1 || true)"
  if [ -z "$line" ]; then
    line="$(grep -Eo 'proxy_pass[[:space:]]+https?://[0-9.]+:[0-9]+' "$NGINX_CONF_FALLBACK" 2>/dev/null | head -n1 || true)"
  fi
  hp="$(printf '%s' "$line" | grep -Eo '[0-9.]+:[0-9]+' | head -n1 || true)"
  [ -n "$hp" ] && printf '%s %s' "${hp%:*}" "${hp##*:}"
}

# Is the video-collector server block actually in the LOADED config? (No
# fallback: an empty/mis-mounted sites-enabled must read as "not loaded".)
sites_loaded() { printf '%s\n' "$1" | grep -qF "$HOST"; }

# ---- HTTP probes -------------------------------------------------------------
# Each probe writes the response body to $1 and echoes the status code (000 =
# unreachable). Output shape mirrors `curl -o - -w '\n%{http_code}'` exactly.
_split_status() {  # stdin: body + "\n" + status ; $1 = body outfile ; echoes status
  local out status
  out="$(cat)"
  status="$(printf '%s' "$out" | tail -n1)"
  printf '%s' "$out" | sed '$d' > "$1" 2>/dev/null || true
  [ -n "$status" ] || status="000"
  printf '%s' "$status"
}

probe_external() {  # $1 = body outfile
  crl -s -m 5 -H "Host: ${HOST}" -o - -w $'\n%{http_code}' "$EXT_URL" 2>/dev/null \
    | _split_status "$1" || printf '000'
}

probe_internal_net() {  # $1 = ip  $2 = port  $3 = body outfile
  dk run --rm --network "$NET" "$CURL_IMG" \
     curl -s -m 5 -H "Host: ${HOST}" -o - -w $'\n%{http_code}' "http://$1:$2/" 2>/dev/null \
    | _split_status "$3" || printf '000'
}

probe_host_status() {  # tie-breaker: app reachable on the published host port?
  crl -s -m 5 -o /dev/null -w '%{http_code}' "$HOST_PROBE_URL" 2>/dev/null || printf '000'
}

# Retry a body-probe until it is reachable (status != 000), bounded by RETRIES.
# A definitive answer (incl. 5xx) returns immediately — we do not loop on 502.
retry_body_probe() {  # $@ = probe fn + its args ; echoes final status
  local i=1 status="000"
  while [ "$i" -le "$RETRIES" ]; do
    status="$("$@")"
    [ "$status" != "000" ] && break
    [ "$i" -lt "$RETRIES" ] && { sleep "$INTERVAL" 2>/dev/null || true; }
    i=$((i + 1))
  done
  printf '%s' "$status"
}

# ---- body comparison ---------------------------------------------------------
is_5xx()        { case "$1" in 5??) return 0 ;; *) return 1 ;; esac; }
is_welcome()    { grep -qi 'Welcome to nginx' "$1" 2>/dev/null; }   # $1 = body file
body_sig()      { tr -d '\r' < "$1" 2>/dev/null | sed -e 's/[[:space:]]*$//' | cksum | awk '{print $1}' || echo 0; }
bodies_match()  { [ "$(body_sig "$1")" = "$(body_sig "$2")" ]; }

# -----------------------------------------------------------------------------
main() {
  parse_args "$@"
  EXT_BODY="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/verify-ext.$$")"
  INT_BODY="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/verify-int.$$")"

  # --- gate: is there a deployment to check at all? -> cannot verify (3) ------
  have_docker || cannot_verify "\`${DOCKER} info\` failed — docker is missing or not responding"
  container_up "$NGINX_CN" || cannot_verify "container '${NGINX_CN}' is not running (nothing proxying yet)"
  container_up "$APP_CN"   || cannot_verify "container '${APP_CN}' is not running (no app to reach)"

  # --- resolve the intended upstream target ----------------------------------
  local DUMP target PIP PPORT
  DUMP="$(nginx_dump)"
  target="$(parse_proxy_target "$DUMP")"
  PIP="${target%% *}"; PPORT="${target##* }"
  [ -n "$target" ] || fail_config \
    "could not find a proxy_pass upstream in the loaded nginx config or ${NGINX_CONF_FALLBACK}" \
    "nginx may be running with no site config (sites-enabled empty / mis-mounted)"

  # --- layer C-1: upstream identity (catches stale/orphan after re-create) ----
  # An orphan holding the target IP surfaces here too: the freshly-built app
  # then gets a different IP, so app_ip != target IP.
  local AIP IMG
  AIP="$(app_ip)"
  IMG="$(app_image)"
  [ -n "$AIP" ] || fail_network \
    "app '${APP_CN}' has no IP on network '${NET}'" \
    "the container is not attached to the cluster network nginx routes over"
  if [ "$AIP" != "$PIP" ]; then
    fail_network \
      "nginx proxy_pass target is ${PIP}:${PPORT} but the running '${APP_CN}' holds ${AIP}" \
      "a stale/orphan container likely holds ${PIP}; the rebuilt app moved to ${AIP}" \
      "fix: \`docker compose down --remove-orphans\` in core-app then redeploy"
  fi
  case "$IMG" in
    *video-collector*) : ;;
    *) info "note: '${APP_CN}' image is '${IMG}', expected something matching 'video-collector'" ;;
  esac

  # --- layer I: is the app actually serving on the path nginx uses? -----------
  local INT_STATUS
  INT_STATUS="$(retry_body_probe probe_internal_net "$PIP" "$PPORT" "$INT_BODY")"
  if [ "$INT_STATUS" = "000" ]; then
    local HS; HS="$(probe_host_status)"
    if [ "$HS" != "000" ]; then
      fail_app \
        "app answers on the host port (${HOST_PROBE_URL} -> ${HS}) but is unreachable at ${PIP}:${PPORT} on '${NET}'" \
        "the app is up but not on the cluster network nginx proxies to (wrong/changed IP)"
    fi
    fail_app \
      "app unreachable at ${PIP}:${PPORT} on '${NET}' and on ${HOST_PROBE_URL} after ${RETRIES} attempts" \
      "container is Up but the server inside is not accepting connections (still booting or crashed)"
  fi
  if is_5xx "$INT_STATUS"; then
    fail_app \
      "app returned ${INT_STATUS} at ${PIP}:${PPORT} (Up but erroring)" \
      "check: docker compose logs -n 100 ${APP_CN}"
  fi

  # --- layer C-2: is nginx serving OUR block, or its default welcome page? ----
  local EXT_STATUS
  EXT_STATUS="$(retry_body_probe probe_external "$EXT_BODY")"
  if ! sites_loaded "$DUMP"; then
    fail_config \
      "the video-collector server block (server_name ${HOST}) is NOT in the loaded nginx config" \
      "nginx is falling back to conf.d/default.conf -> the '200 welcome page' trap" \
      "external GET / -> ${EXT_STATUS} (sig $(body_sig "$EXT_BODY")) vs internal app (sig $(body_sig "$INT_BODY")) -> they DIVERGE" \
      "likely cause: \${NGINX_SITES_ENABLED} points at an empty/stale dir after a partial cleanup; check \`docker exec ${NGINX_CN} nginx -T\`"
  fi
  if is_welcome "$EXT_BODY"; then
    fail_config \
      "external GET / (Host ${HOST}) returned nginx's default welcome page, not the app" \
      "the request is not being routed to ${PIP}:${PPORT}; verify the sites-enabled mount and server_name"
  fi

  # --- final: external response must MATCH the internal app response ----------
  if ! bodies_match "$EXT_BODY" "$INT_BODY"; then
    fail_divergence \
      "external / (status ${EXT_STATUS}, sig $(body_sig "$EXT_BODY")) differs from the internal app response (status ${INT_STATUS}, sig $(body_sig "$INT_BODY"))" \
      "nginx is reachable and configured, yet what it returns is not what the app serves (stale cache / split routing)"
  fi
  if is_5xx "$EXT_STATUS"; then
    fail_divergence \
      "app is healthy internally (${INT_STATUS}) but external returned ${EXT_STATUS}" \
      "the nginx -> app hop is broken even though both ends are up"
  fi

  info "PASS: external ${EXT_URL} (Host ${HOST}) reaches the app at ${PIP}:${PPORT};"
  info "      external and internal responses match (sig $(body_sig "$INT_BODY")); nginx is serving the video-collector block."
  exit 0
}

main "$@"

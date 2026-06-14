# shellcheck shell=bash
# check_reverse_proxy <chapter_dir>
#
# The reverse proxy only works if a handful of values agree across four files.
# This module verifies those couplings statically (no nginx/docker needed):
#
#   * site proxy_pass host:port  == core-app ipv4_address : container port
#   * site server_name           == the domain added to /etc/hosts by the host script
#   * site static `alias`        sits under the ${NGINX_STATIC} mount, and its
#                                  last path segment matches where the scripts copy static files
#   * site certbot `root`        == the ${CERTBOT_WWW} mount target
#   * main nginx.conf includes sites-enabled/*, and the env template points
#     NGINX_SITES_ENABLED at the committed ./nginx-base-configs dir
#   * both nginx files have balanced braces and the directives that matter
#
# A mismatch here is exactly the kind of bug that "looks fine" until a request
# 502s or static assets 404 in production.

_brace_balance() {
  local file=$1 label=$2
  [ -f "$file" ] || { fail "cannot lint braces, file missing: ${label}" "" "" "$file" "The reverse proxy config is required."; return; }
  local opens closes
  opens=$(tr -cd '{' < "$file" | wc -c | tr -d ' ')
  closes=$(tr -cd '}' < "$file" | wc -c | tr -d ' ')
  if [ "$opens" = "$closes" ]; then
    pass "balanced braces in ${label} (${opens} pairs)"
  else
    fail "unbalanced braces in ${label}" "equal { and }" "${opens} '{' vs ${closes} '}'" "$file" \
      "nginx refuses to start on a brace mismatch, usually from a truncated or hand-edited block."
  fi
}

check_reverse_proxy() {
  local base=$1
  section "Reverse proxy: nginx config agrees with the app and host script"

  local site="${base}/containers/web-servers/nginx-base-configs/video-collector.nginx"
  local main="${base}/containers/web-servers/local-nginx.conf"
  local web="${base}/containers/web-servers/compose.yaml"
  local webenv="${base}/containers/web-servers/dot-env-template.sh"
  local core="${base}/containers/core-app/compose.yaml"
  local setup="${base}/setup-host-server.sh"
  local update="${base}/scripts/update-source.sh"

  if [ ! -f "$site" ]; then
    fail "reverse-proxy site config not found" "a file at this path" "no such file" "$site" \
      "Everything below depends on the site config; nothing else can be checked without it."
    return
  fi

  # --- proxy_pass target vs app container -----------------------------------
  local pp pp_host pp_port app_ip app_port pmap
  pp=$(grep -E 'proxy_pass[[:space:]]' "$site" | head -n1 \
        | sed -E 's#.*proxy_pass[[:space:]]+https?://([^;[:space:]/]+).*#\1#')
  pp=${pp%%/*}
  pp_host=${pp%%:*}
  if [ "$pp" != "$pp_host" ]; then pp_port=${pp##*:}; else pp_port=80; fi

  app_ip=$(grep -E 'ipv4_address:' "$core" 2>/dev/null | head -n1 \
            | sed -E 's/.*ipv4_address:[[:space:]]*([0-9.]+).*/\1/')
  pmap=$(grep -E '^[[:space:]]*-[[:space:]]*"[0-9.:]+"' "$core" 2>/dev/null | head -n1 \
          | sed -E 's/.*"([0-9.:]+)".*/\1/')
  app_port=${pmap##*:}

  if [ -z "$pp_host" ] || [ -z "$app_ip" ]; then
    fail "could not parse proxy_pass host and/or app ipv4_address" \
      "proxy_pass http://IP:PORT in the site and ipv4_address in core-app" \
      "proxy_pass='${pp:-?}', app_ip='${app_ip:-?}'" "$site / $core" \
      "Without both values the proxy target cannot be verified."
  else
    if [ "$pp_host" = "$app_ip" ]; then
      pass "proxy_pass host matches app container IP (${pp_host})"
    else
      fail "proxy_pass host does not match the app container IP" \
        "proxy_pass host == ${app_ip} (core-app ipv4_address)" "proxy_pass host = ${pp_host}" "$site" \
        "nginx forwards requests to this IP; if it differs from the app's fixed IP every request 502s."
    fi
    if [ -n "$pp_port" ] && [ -n "$app_port" ] && [ "$pp_port" = "$app_port" ]; then
      pass "proxy_pass port matches app published port (${pp_port})"
    else
      fail "proxy_pass port does not match the app container port" \
        "proxy_pass port == ${app_port:-?} (core-app ports mapping)" "proxy_pass port = ${pp_port:-?}" "$site" \
        "The app listens on its container port; a wrong proxy port means the upstream is unreachable."
    fi
  fi

  # --- server_name vs /etc/hosts entry --------------------------------------
  local sn hostdom
  sn=$(grep -E '^[[:space:]]*server_name[[:space:]]' "$site" | head -n1 \
        | sed -E 's/.*server_name[[:space:]]+([^;]+);.*/\1/')
  hostdom=$(grep -E '^[[:space:]]*127\.0\.0\.1[[:space:]]+[A-Za-z0-9.-]+' "$setup" 2>/dev/null | head -n1 \
             | awk '{print $2}')
  if [ -z "$sn" ] || [ -z "$hostdom" ]; then
    fail "could not parse server_name and/or the /etc/hosts domain" \
      "server_name in the site and a '127.0.0.1 <domain>' line in setup-host-server.sh" \
      "server_name='${sn:-?}', hosts domain='${hostdom:-?}'" "$site / $setup" \
      "These must match so local testing against the domain reaches the proxy."
  elif printf '%s\n' "$sn" | tr ' ' '\n' | grep -qxF "$hostdom"; then
    pass "server_name includes the /etc/hosts test domain (${hostdom})"
  else
    fail "server_name does not match the /etc/hosts test domain" \
      "server_name to include ${hostdom}" "server_name = ${sn}" "$site" \
      "The host script maps ${hostdom} to 127.0.0.1 for testing; if the server_name differs nginx serves the default and the test fails."
  fi

  # --- static alias under the NGINX_STATIC mount + copy target --------------
  local alias_path sm sm_norm alias_base
  alias_path=$(grep -E '^[[:space:]]*alias[[:space:]]' "$site" | head -n1 \
               | sed -E 's/.*alias[[:space:]]+([^;]+);.*/\1/')
  sm=$(grep -E '\$\{NGINX_STATIC\}' "$web" 2>/dev/null | head -n1 | sed -E 's/.*:([^"]+)".*/\1/')
  sm_norm=${sm%/}
  if [ -z "$alias_path" ] || [ -z "$sm_norm" ]; then
    fail "could not parse the static alias and/or the NGINX_STATIC mount target" \
      "an 'alias' in the site and a \${NGINX_STATIC}:<target> mount in compose" \
      "alias='${alias_path:-?}', mount target='${sm:-?}'" "$site / $web" \
      "Static files are served from the alias path inside the mounted static volume."
  else
    case "$alias_path" in
      "${sm_norm}"|"${sm_norm}/"*)
        pass "static alias ${alias_path} is under the mounted ${sm_norm}/ volume" ;;
      *)
        fail "static alias is not under the NGINX_STATIC mount" \
          "alias under ${sm_norm}/" "alias = ${alias_path}" "$site" \
          "Only the mounted volume is visible in the container; an alias outside it serves nothing (404s)." ;;
    esac
    alias_base=${alias_path##*/}
    if grep -qE "/static/${alias_base}([/\"' ]|\$)" "$setup" "$update" 2>/dev/null; then
      pass "static copy target matches the alias subdirectory (${alias_base})"
    else
      fail "no script copies static files into the alias subdirectory" \
        "a copy into .../static/${alias_base} in setup-host-server.sh or update-source.sh" \
        "no matching copy target found" "$setup / $update" \
        "If the deploy scripts populate a different subdirectory than the alias points to, static assets 404."
    fi
  fi

  # --- certbot webroot ------------------------------------------------------
  local cb cm
  cb=$(grep -E '^[[:space:]]*root[[:space:]]+/var/www/certbot' "$site" | head -n1 \
        | sed -E 's/.*root[[:space:]]+([^;]+);.*/\1/')
  cm=$(grep -E '\$\{CERTBOT_WWW\}' "$web" 2>/dev/null | head -n1 | sed -E 's/.*:([^"]+)".*/\1/')
  if [ -n "$cb" ] && [ -n "$cm" ] && [ "${cb%/}" = "${cm%/}" ]; then
    pass "certbot webroot matches the CERTBOT_WWW mount (${cb%/})"
  else
    fail "certbot webroot does not match the CERTBOT_WWW mount target" \
      "site 'root' == compose \${CERTBOT_WWW} target" "site root='${cb:-?}', mount='${cm:-?}'" "$site / $web" \
      "Let's Encrypt's HTTP-01 challenge is written by certbot and served by nginx from the same path; a mismatch fails issuance."
  fi

  # --- include chain: main nginx.conf -> sites-enabled -> committed dir ------
  if grep -qE 'include[[:space:]]+/etc/nginx/sites-enabled/\*' "$main" 2>/dev/null; then
    pass "main nginx.conf includes sites-enabled/*"
  else
    fail "main nginx.conf does not include sites-enabled/*" \
      "an 'include /etc/nginx/sites-enabled/*;' line in local-nginx.conf" "not found" "$main" \
      "Without this include the site/server block is never loaded and the proxy does nothing."
  fi
  if grep -qE 'NGINX_SITES_ENABLED=\./nginx-base-configs' "$webenv" 2>/dev/null; then
    pass "NGINX_SITES_ENABLED points at the committed ./nginx-base-configs dir"
  else
    fail "NGINX_SITES_ENABLED does not point at ./nginx-base-configs" \
      "NGINX_SITES_ENABLED=./nginx-base-configs in the env template" "not found" "$webenv" \
      "That committed directory holds the site config; the template must mount it as sites-enabled."
  fi

  # --- structural sanity ----------------------------------------------------
  _brace_balance "$main" "local-nginx.conf"
  _brace_balance "$site" "video-collector.nginx"
  if grep -qE '^[[:space:]]*server[[:space:]]*\{' "$site" 2>/dev/null \
     && grep -qE 'location[[:space:]]+/' "$site" 2>/dev/null \
     && grep -qE 'proxy_pass' "$site" 2>/dev/null; then
    pass "site config has server{}, a location, and a proxy_pass"
  else
    fail "site config is missing a core directive" \
      "server{}, at least one location, and proxy_pass" "one or more not found" "$site" \
      "These are the minimum for a working reverse-proxy server block."
  fi
}

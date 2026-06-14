# shellcheck shell=bash
# check_host_script <chapter_dir>
#
# "Dry-runs" setup-host-server.sh and deploy.sh without executing anything:
#
#   * the safety guard that stops the script from being run all at once is intact
#   * every in-repo path the host script references (cp sources, cd targets,
#     bash <script>) still resolves -- paths inside the external htmx clone or
#     the not-yet-cloned src/ dir are reported as SKIP, since they are absent
#     in an offline checkout by design
#   * the scripts deploy.sh chains together still exist
#
# This is what catches "someone moved an example folder" before a reader hits
# a cryptic cp/cd failure on a live server.

check_host_script() {
  local base=$1
  section "Host script: setup-host-server.sh / deploy.sh dry-run"

  local setup="${base}/setup-host-server.sh"
  local deploy="${base}/scripts/deploy.sh"

  if [ ! -f "$setup" ]; then
    fail "host setup script not found" "a file at this path" "no such file" "$setup" \
      "It is the entry point of the whole walkthrough."
    return
  fi

  # 1) Direct-run guard still present.
  if grep -q 'not meant to be run directly' "$setup" \
     && head -n 30 "$setup" | grep -qE '^[[:space:]]*exit 0'; then
    pass "direct-run guard present (warns + early 'exit 0')"
  else
    fail "direct-run guard is missing or moved" \
      "an early 'exit 0' plus a 'not meant to be run directly' warning" "guard not found near the top" "$setup" \
      "The script is a guided, copy-paste walkthrough; the guard stops a reader from running the whole thing and breaking their machine."
  fi

  # 2) In-repo paths referenced by the host script resolve.
  local rel target
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    case "$rel" in
      *'*'*)
        skip "host-script path: ${rel}" "glob pattern, not checked literally" ;;
      *htmx-python-course*|*video-collector-docker/src|*video-collector-docker/src/*)
        skip "host-script path: ${rel}" "external clone, absent in an offline checkout" ;;
      *)
        target="${base}/${rel}"
        if [ -e "$target" ]; then
          pass "host-script path resolves: ${rel}"
        else
          fail "host-script references a path that does not exist: ${rel}" \
            "a file/dir at ${target}" "no such path" "$setup" \
            "The host script will cp/cd/bash this path on a live server; a moved example folder makes it fail there."
        fi ;;
    esac
  done < <(grep -oE 'ch11-example-setup/[^[:space:]"'"'"']+' "$setup" \
             | sed -E 's#^ch11-example-setup/##' \
             | LC_ALL=C sort -u)

  # 3) deploy.sh's chained scripts exist.
  if [ ! -f "$deploy" ]; then
    fail "deploy.sh not found" "a file at this path" "no such file" "$deploy" \
      "deploy.sh is the documented one-command update pipeline."
    return
  fi
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    target="${base}/${rel}"
    if [ -f "$target" ]; then
      pass "deploy.sh step exists: ${rel}"
    else
      fail "deploy.sh chains a script that is missing: ${rel}" \
        "a file at ${target}" "no such file" "$deploy" \
        "deploy.sh runs these by path; if one is renamed or moved, deploy breaks mid-run."
    fi
  done < <(grep -oE 'scripts/[A-Za-z0-9_-]+\.sh' "$deploy" | LC_ALL=C sort -u)
}

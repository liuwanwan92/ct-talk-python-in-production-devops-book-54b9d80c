#!/usr/bin/env bash
# =============================================================================
# test_script_consistency.sh - Validates deploy script structure, path
# resolution, and cross-references between scripts.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="script-consistency"
begin_tests "Script Consistency"

CH11_SCRIPTS="book/ch11-example-setup/scripts"

# ---- Path resolution boilerplate -------------------------------------------

for script_name in deploy.sh build_containers.sh update-source.sh update-images.sh; do
    assert_file_contains "${CH11_SCRIPTS}/${script_name}" \
        'SCRIPT_DIR=.*BASH_SOURCE' \
        "${script_name} uses BASH_SOURCE for path resolution" \
        "All deploy scripts should resolve their location via BASH_SOURCE[0] for portability."
done

# ---- deploy.sh calls all three sub-scripts ----------------------------------

assert_file_contains "${CH11_SCRIPTS}/deploy.sh" \
    "update-images\\.sh" \
    "deploy.sh calls update-images.sh" \
    "The deploy orchestrator must call update-images.sh first."

assert_file_contains "${CH11_SCRIPTS}/deploy.sh" \
    "update-source\\.sh" \
    "deploy.sh calls update-source.sh" \
    "The deploy orchestrator must call update-source.sh."

assert_file_contains "${CH11_SCRIPTS}/deploy.sh" \
    "build_containers\\.sh" \
    "deploy.sh calls build_containers.sh" \
    "The deploy orchestrator must call build_containers.sh last."

# ---- deploy.sh call order: update-images < update-source < build_containers -

if [ -f "${REPO_ROOT}/${CH11_SCRIPTS}/deploy.sh" ]; then
    line_imgs=$(_grep_n "update-images" "${REPO_ROOT}/${CH11_SCRIPTS}/deploy.sh" | head -1 | cut -d: -f1) || line_imgs=0
    line_src=$(_grep_n "update-source" "${REPO_ROOT}/${CH11_SCRIPTS}/deploy.sh" | head -1 | cut -d: -f1) || line_src=0
    line_build=$(_grep_n "build_containers" "${REPO_ROOT}/${CH11_SCRIPTS}/deploy.sh" | head -1 | cut -d: -f1) || line_build=0

    if [ "$line_imgs" -gt 0 ] && [ "$line_src" -gt 0 ] && [ "$line_build" -gt 0 ]; then
        if [ "$line_imgs" -lt "$line_src" ] && [ "$line_src" -lt "$line_build" ]; then
            pass "deploy.sh: correct call order (images < source < build)"
        else
            fail "deploy.sh: incorrect call order" \
                "Expected update-images(line ${line_imgs}) < update-source(line ${line_src}) < build_containers(line ${line_build}). Images must be pulled before source is updated, and source before containers are built."
        fi
    else
        fail "deploy.sh: cannot determine call order" \
            "Could not find all three sub-script references in deploy.sh."
    fi
else
    fail "deploy.sh: file missing" "The deploy orchestrator is missing."
fi

# ---- build_containers.sh cd paths exist in repo -----------------------------

BUILD_SCRIPT="${CH11_SCRIPTS}/build_containers.sh"
if [ -f "${REPO_ROOT}/${BUILD_SCRIPT}" ]; then
    # Extract paths from cd ${REPO_PATH}/... lines
    cd_paths=$(sed 's/\r$//' "${REPO_ROOT}/${BUILD_SCRIPT}" | \
        grep -oE 'cd \$\{REPO_PATH\}/[^ ]+' | \
        sed 's|cd \${REPO_PATH}/||' | sort -u) || cd_paths=""

    if [ -n "$cd_paths" ]; then
        ALL_EXIST=true
        while IFS= read -r subpath; do
            if [ ! -d "${REPO_ROOT}/${subpath}" ]; then
                fail "build_containers.sh cd path missing: ${subpath}" \
                    "The script references 'cd \${REPO_PATH}/${subpath}' but this directory does not exist. The directory may have been moved or renamed."
                ALL_EXIST=false
            fi
        done <<< "$cd_paths"
        if [ "$ALL_EXIST" = true ]; then
            pass "build_containers.sh: all cd paths exist in repo"
        fi
    else
        skip "build_containers.sh cd paths" "No cd \${REPO_PATH}/... patterns found."
    fi
else
    fail "build_containers.sh: file missing" "Cannot check cd paths."
fi

# ---- setup-host-server.sh has exit 0 guard ---------------------------------

SETUP_SCRIPT="book/ch11-example-setup/setup-host-server.sh"
if [ -f "${REPO_ROOT}/${SETUP_SCRIPT}" ]; then
    # Check if exit 0 appears in the first 20 lines
    exit_line=$(sed 's/\r$//' "${REPO_ROOT}/${SETUP_SCRIPT}" | head -20 | grep -n "exit 0" | head -1 | cut -d: -f1) || exit_line=0
    if [ "$exit_line" -gt 0 ]; then
        pass "setup-host-server.sh has exit 0 guard near top (line ${exit_line})"
    else
        fail "setup-host-server.sh missing exit 0 guard" \
            "The setup guide should have 'exit 0' near the top to prevent direct execution. Readers should run it block by block."
    fi
else
    fail "setup-host-server.sh: file missing" "The host setup guide is missing."
fi

# ---- Summary ----------------------------------------------------------------

finish_tests

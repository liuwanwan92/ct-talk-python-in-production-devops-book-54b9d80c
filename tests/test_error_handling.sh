#!/usr/bin/env bash
# =============================================================================
# test_error_handling.sh - Audits shell script quality: strict mode, path
# resolution, and safe practices.
#
# Some failures here are EXPECTED (known issues). They serve as documentation
# and will start passing once the underlying scripts are fixed.
# =============================================================================
set -eu pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib.sh"

TEST_MODULE="error-handling"
begin_tests "Error Handling Audit"

CH11_SCRIPTS="book/ch11-example-setup/scripts"

# ---- set -eu pipefail -------------------------------------------------------

# These should PASS (scripts known to have strict mode):
for script_name in deploy.sh build_containers.sh update-source.sh; do
    assert_file_contains "${CH11_SCRIPTS}/${script_name}" \
        "set -eu pipefail" \
        "${script_name} has 'set -eu pipefail'" \
        "All scripts should enable strict mode to fail fast on errors."
done

# These are KNOWN ISSUES (scripts missing strict mode):
for script_name in update-images.sh create-docker-compose-service.sh; do
    assert_file_contains "${CH11_SCRIPTS}/${script_name}" \
        "set -eu pipefail" \
        "${script_name} has 'set -eu pipefail' (known issue if FAIL)" \
        "This script is missing strict mode. Without 'set -eu pipefail', errors are silently ignored and subsequent commands may run with stale state. Fix: add 'set -eu pipefail' at the top."
done

# ---- BASH_SOURCE usage ------------------------------------------------------

for script_name in deploy.sh build_containers.sh update-source.sh update-images.sh; do
    assert_file_contains "${CH11_SCRIPTS}/${script_name}" \
        'BASH_SOURCE' \
        "${script_name} uses BASH_SOURCE for path resolution" \
        "Scripts should use BASH_SOURCE[0] to resolve their own location rather than relying on \$0 or \$PWD."
done

# ---- setup-host-server.sh guard --------------------------------------------

assert_file_contains "book/ch11-example-setup/setup-host-server.sh" \
    "exit 0" \
    "setup-host-server.sh has exit 0 guard" \
    "The setup guide should exit early to prevent accidental direct execution."

# ---- No #!/bin/sh shebang ---------------------------------------------------

SH_SHEBANG_FOUND=false
for sh_file in "${REPO_ROOT}/${CH11_SCRIPTS}"/*.sh; do
    [ -f "$sh_file" ] || continue
    first_line=$(head -1 "$sh_file" | sed 's/\r$//')
    if echo "$first_line" | grep -qE '^#!/bin/sh$'; then
        fail "$(basename "$sh_file") uses #!/bin/sh shebang" \
            "Scripts using bash features should use #!/usr/bin/env bash, not #!/bin/sh."
        SH_SHEBANG_FOUND=true
    fi
done
if [ "$SH_SHEBANG_FOUND" = false ]; then
    pass "No scripts use #!/bin/sh shebang"
fi

# ---- Summary ----------------------------------------------------------------

finish_tests

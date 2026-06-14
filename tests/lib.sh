#!/usr/bin/env bash
# =============================================================================
# lib.sh - Shared test library for the Talk Python in Production validation
#          suite.  Every test_*.sh file sources this before running assertions.
#
# Features:
#   - Cross-platform (Linux, macOS, Windows Git Bash)
#   - CRLF-safe grep patterns (all .sh files in this repo use CRLF)
#   - Colored output via printf (respects NO_COLOR and non-tty)
#   - Failure accumulation (fail never exits; finish_tests reports all)
# =============================================================================

# ---- Platform detection -----------------------------------------------------

_detect_os() {
    case "$(uname -s 2>/dev/null || echo unknown)" in
        Linux*)   echo "linux"   ;;
        Darwin*)  echo "macos"   ;;
        MINGW*|MSYS*|CYGWIN*) echo "windows" ;;
        *)        echo "unknown" ;;
    esac
}
TEST_OS="$(_detect_os)"

# ---- Portable realpath ------------------------------------------------------

if command -v realpath >/dev/null 2>&1; then
    _realpath() { realpath "$1" 2>/dev/null || echo "$1"; }
else
    _realpath() {
        local target="$1"
        if [ -d "$target" ]; then
            (cd "$target" && pwd)
        elif [ -f "$target" ]; then
            local dir
            dir="$(cd "$(dirname "$target")" && pwd)"
            echo "${dir}/$(basename "$target")"
        else
            echo "$target"
        fi
    }
fi

# ---- Repo root resolution ---------------------------------------------------

_resolve_repo_root() {
    local lib_dir
    lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    _realpath "${lib_dir}/.."
}
REPO_ROOT="$(_resolve_repo_root)"

# ---- Color output -----------------------------------------------------------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    _C_RED='\033[0;31m'
    _C_GREEN='\033[0;32m'
    _C_YELLOW='\033[0;33m'
    _C_CYAN='\033[0;36m'
    _C_BOLD='\033[1m'
    _C_RESET='\033[0m'
else
    _C_RED=''
    _C_GREEN=''
    _C_YELLOW=''
    _C_CYAN=''
    _C_BOLD=''
    _C_RESET=''
fi

# ---- Counters ---------------------------------------------------------------

_TEST_PASS=0
_TEST_FAIL=0
_TEST_SKIP=0
_TEST_FAILURES=""
TEST_MODULE="${TEST_MODULE:-unknown}"

# ---- Core functions ---------------------------------------------------------

begin_tests() {
    local module_name="$1"
    printf "\n${_C_BOLD}--- %s --${_C_RESET}\n" "$module_name"
}

pass() {
    _TEST_PASS=$((_TEST_PASS + 1))
    printf "  ${_C_GREEN}PASS${_C_RESET} %s\n" "$1"
}

fail() {
    _TEST_FAIL=$((_TEST_FAIL + 1))
    local name="$1"
    local detail="$2"
    printf "  ${_C_RED}FAIL${_C_RESET} %s\n" "$name"
    printf "       ${_C_RED}+-- %s${_C_RESET}\n" "$detail"
    _TEST_FAILURES="${_TEST_FAILURES}
  [${TEST_MODULE}] ${name}
       +-- ${detail}"
}

skip() {
    _TEST_SKIP=$((_TEST_SKIP + 1))
    printf "  ${_C_YELLOW}SKIP${_C_RESET} %s - %s\n" "$1" "$2"
}

finish_tests() {
    local total=$((_TEST_PASS + _TEST_FAIL + _TEST_SKIP))
    printf "\n  Results: %d passed, %d failed, %d skipped (of %d total)\n" \
        "$_TEST_PASS" "$_TEST_FAIL" "$_TEST_SKIP" "$total"
    if [ "$_TEST_FAIL" -gt 0 ]; then
        printf "\n${_C_RED}Failures:${_C_RESET}%s\n" "$_TEST_FAILURES"
        return 1
    fi
    return 0
}

# ---- CRLF-safe grep helper --------------------------------------------------
#
# Strips trailing \r from each line before matching.  This is essential because
# every .sh file in this repo uses CRLF line endings.

_grep_q() {
    # Usage: _grep_q PATTERN FILE
    # Returns 0 if pattern matches, 1 otherwise.
    # The '--' after grep prevents patterns starting with '-' from being
    # interpreted as options (e.g. '--subnet=...').
    sed 's/\r$//' "$2" | grep -qE -- "$1"
}

_grep_o() {
    # Usage: _grep_o PATTERN FILE
    # Outputs matching parts, CRLF-stripped.
    sed 's/\r$//' "$2" | grep -oE -- "$1"
}

_grep_n() {
    # Usage: _grep_n PATTERN FILE
    # Outputs line-number:match, CRLF-stripped.
    sed 's/\r$//' "$2" | grep -nE -- "$1"
}

# ---- Assertion helpers ------------------------------------------------------

assert_file_exists() {
    local file="$1" name="$2" hint="$3"
    if [ -f "${REPO_ROOT}/${file}" ]; then
        pass "$name"
    else
        fail "$name" "File not found: ${file}. ${hint}"
    fi
}

assert_dir_exists() {
    local dir="$1" name="$2" hint="$3"
    if [ -d "${REPO_ROOT}/${dir}" ]; then
        pass "$name"
    else
        fail "$name" "Directory not found: ${dir}. ${hint}"
    fi
}

assert_file_contains() {
    local file="$1" pattern="$2" name="$3" hint="$4"
    if [ ! -f "${REPO_ROOT}/${file}" ]; then
        fail "$name" "Cannot check - file missing: ${file}"
        return
    fi
    if _grep_q "$pattern" "${REPO_ROOT}/${file}"; then
        pass "$name"
    else
        fail "$name" "Pattern not found in ${file}. ${hint}"
    fi
}

assert_file_not_contains() {
    local file="$1" pattern="$2" name="$3" hint="$4"
    if [ ! -f "${REPO_ROOT}/${file}" ]; then
        fail "$name" "Cannot check - file missing: ${file}"
        return
    fi
    if _grep_q "$pattern" "${REPO_ROOT}/${file}"; then
        fail "$name" "Unexpected pattern found in ${file}. ${hint}"
    else
        pass "$name"
    fi
}

assert_dockerfile_from() {
    local dockerfile="$1" expected_image="$2" name="$3" hint="$4"
    if [ ! -f "${REPO_ROOT}/${dockerfile}" ]; then
        fail "$name" "Dockerfile missing: ${dockerfile}"
        return
    fi
    local from_line
    from_line=$(_grep_o "^FROM [^ ]+" "${REPO_ROOT}/${dockerfile}" | head -1)
    if echo "$from_line" | grep -qE "^FROM ${expected_image}(:| )"; then
        pass "$name"
    else
        fail "$name" \
            "${dockerfile} has '${from_line}', expected FROM ${expected_image}. ${hint}"
    fi
}

# ---- Value extraction helpers -----------------------------------------------

extract_value_after() {
    # Extracts the value after a key pattern in a file (first match).
    # Usage: extract_value_after "ipv4_address:" FILE
    local pattern="$1" file="$2"
    _grep_o "${pattern} *[^\r\n ]+" "${REPO_ROOT}/${file}" | head -1 | sed "s/${pattern} *//"
}

extract_first_match() {
    # Returns the first regex match group from a file.
    # Usage: extract_first_match "proxy_pass http://[0-9.]+" FILE
    local pattern="$1" file="$2"
    _grep_o "$pattern" "${REPO_ROOT}/${file}" | head -1
}

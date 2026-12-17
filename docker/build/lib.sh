#!/bin/bash
#
# Shared functions for the image build scripts. Source this file first.
#
# Build log format
#
#   OK    <step> (<seconds>s)       a step succeeded; its output is hidden
#   INFO  <message>                 build information
#   WARN  <message>                 a problem that does not stop the build
#   BUILD_INFO <json>               versions in the finished image (last line)
#
# A failed build ends with exactly one error section:
#
#   ===== BUILD ERROR BEGIN =====
#   step: <step>
#   exit_code: <number>
#   category: <category>
#   summary: <line>                 one or more lines
#   command: <command>
#   ----- output (last <n> lines) -----
#   <output of the failed step>
#   ===== BUILD ERROR END =====
#
# Categories: github-rate-limit, github-auth, repository-not-found,
# package-version, unknown.
#
# BUILD_LOG_TAIL sets the number of output lines in the error section
# (default 150).

set -Eeuo pipefail

BUILD_ERROR_REPORTED=0

info() {
    printf 'INFO  %s\n' "$*"
}

warn() {
    printf 'WARN  %s\n' "$*"
}

# Sets CATEGORY and SUMMARY (array) from the output of a failed step.
classify_failure() {
    local log="$1"
    local re_rate='API rate limit exceeded|API limit \([0-9]+ calls/hr\)|rate limit (exceeded|exhausted|reached)|create a GitHub OAuth token'
    local re_auth='Bad credentials|Could not authenticate against github\.com|HTTP/[0-9.]+ 401|401 Unauthorized'
    local re_repo='Repository not found|could not be downloaded \(HTTP/[0-9.]+ 404|failed to open stream: HTTP request failed!.*404'
    local re_package='does not match the constraint|could not be found in any version|could not be found matching|Could not parse version constraint|could not be resolved to an installable set of packages|requires .* -> (found|no matching)'

    SUMMARY=()

    if grep -qiE "${re_rate}" "${log}"; then
        CATEGORY=github-rate-limit
        mapfile -t SUMMARY < <(grep -iE "${re_rate}" "${log}" | sort -u | head -n 3)
    elif grep -qiE "${re_auth}" "${log}"; then
        CATEGORY=github-auth
        mapfile -t SUMMARY < <(grep -iE "${re_auth}" "${log}" | sort -u | head -n 3)
    elif grep -qiE "${re_repo}" "${log}"; then
        CATEGORY=repository-not-found
        mapfile -t SUMMARY < <(grep -iE "${re_repo}" "${log}" | sort -u | head -n 3)
    elif grep -qiE "${re_package}" "${log}"; then
        CATEGORY=package-version
        # Composer lists each unresolvable requirement as "  - ..." under "Problem N"
        mapfile -t SUMMARY < <(grep -E '^[[:space:]]+- ' "${log}" | sed -E 's/^[[:space:]]+- //' | head -n 10)
        if [ "${#SUMMARY[@]}" -eq 0 ]; then
            mapfile -t SUMMARY < <(grep -iE "${re_package}" "${log}" | sort -u | head -n 3)
        fi
    else
        CATEGORY=unknown
        mapfile -t SUMMARY < <(grep -vE '^[[:space:]]*$' "${log}" | tail -n 1)
    fi
}

# Prints the error section.
# Usage: report_failure <step> <exit code> <output file|-> <command...>
report_failure() (
    trap - ERR
    set +eu +o pipefail

    local name="$1" status="$2" log="$3"
    shift 3

    local tail_lines="${BUILD_LOG_TAIL:-150}"
    local line

    if [ "${log}" = "-" ] || [ ! -s "${log}" ]; then
        CATEGORY=unknown
        SUMMARY=("Command failed: $*")
    else
        classify_failure "${log}"
    fi

    echo "===== BUILD ERROR BEGIN ====="
    echo "step: ${name}"
    echo "exit_code: ${status}"
    echo "category: ${CATEGORY}"
    for line in "${SUMMARY[@]}"; do
        # Trim leading whitespace and limit the length of a summary line
        line="${line#"${line%%[![:space:]]*}"}"
        printf 'summary: %.500s\n' "${line}"
    done
    printf 'command:'
    printf ' %q' "$@"
    printf '\n'
    if [ "${log}" != "-" ] && [ -s "${log}" ]; then
        echo "----- output (last ${tail_lines} lines) -----"
        tail -n "${tail_lines}" "${log}"
    fi
    echo "===== BUILD ERROR END ====="
)

# Stops the build with an error section of a known category.
# Usage: fail <step> <category> <summary> [details]
fail() {
    local name="$1" category="$2" summary="$3" details="${4:-}"

    echo "===== BUILD ERROR BEGIN ====="
    echo "step: ${name}"
    echo "exit_code: 1"
    echo "category: ${category}"
    printf 'summary: %.500s\n' "${summary}"
    echo "command: ${name}"
    if [ -n "${details}" ]; then
        echo "----- output -----"
        printf '%s\n' "${details}"
    fi
    echo "===== BUILD ERROR END ====="

    BUILD_ERROR_REPORTED=1
    exit 1
}

# Runs a build step with its output hidden.
# Usage: step [-w] <name> <command> [args...]
#   -w  also show warning lines of a successful step
step() {
    local show_warnings=false
    if [ "$1" = "-w" ]; then
        show_warnings=true
        shift
    fi

    local name="$1"
    shift

    local log status start="${SECONDS}"
    log="$(mktemp)"

    # The ERR trap fires for any failing command, also with errexit off,
    # so it is removed while the step runs and restored afterwards.
    set +e
    trap - ERR
    (
        set -e
        "$@"
    ) > "${log}" 2>&1
    status=$?
    trap "${ERR_TRAP}" ERR
    set -e

    if [ "${status}" -eq 0 ]; then
        printf 'OK    %s (%ss)\n' "${name}" "$((SECONDS - start))"
        if ${show_warnings}; then
            grep -iE 'warning|deprecat|abandoned' "${log}" \
                | sed -E 's/^[[:space:]]+//' \
                | sort -u \
                | head -n 20 \
                | sed 's/^/      /' \
                || true
        fi
        rm -f "${log}"
        return 0
    fi

    report_failure "${name}" "${status}" "${log}" "$@"
    rm -f "${log}"
    BUILD_ERROR_REPORTED=1
    return "${status}"
}

# Reports a command that failed outside a step.
on_error() {
    local status="$1" command="$2" location="$3"

    if [ "${BUILD_ERROR_REPORTED}" -eq 0 ]; then
        BUILD_ERROR_REPORTED=1
        report_failure "${location}" "${status}" - "${command}"
    fi
}

ERR_TRAP='on_error $? "${BASH_COMMAND}" "$(basename "${BASH_SOURCE[0]:-build}"):${LINENO}"'
trap "${ERR_TRAP}" ERR

# Fails when a PHP extension does not load.
check_php_extensions() {
    local err
    err="$(php -r 'exit(0);' 2>&1)"
    if [ -n "${err}" ]; then
        echo "${err}"
        return 1
    fi
}

#!/bin/bash
#
# Removes packages that only builds need from the final image: the S2I base
# image contains Git, Node.js, compilers and development files.
#
# A package that something required depends on is never removed: dnf refuses to
# remove REQUIRED_PACKAGES. The group is then left in the image with a warning,
# because the image still works. The build fails if a required command or a PHP
# extension is missing after the removal.

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

# Names may contain wildcards. Packages that depend on these are also removed,
# as well as their dependencies that nothing else needs.
BUILD_TOOLS=(
    gcc gcc-c++ gcc-plugin-annobin annobin cpp binutils binutils-gold
    make autoconf automake m4 patch ed dwz gdb 'gdb-*' cmake-filesystem
    'pkgconf*' redhat-rpm-config '*-srpm-macros' 'llvm-*'
    '*-devel' kernel-headers glibc-headers
)
GIT=(git 'git-*' perl-Git openssh openssh-clients)
NODEJS=(nodejs 'nodejs-*' npm)
PERL=(perl 'perl-*')
SUBSCRIPTION_MANAGER=(
    'subscription-manager*' libdnf-plugin-subscription-manager
    python3-cloud-what python3-subscription-manager-rhsm
)
MANUALS=(environment-modules scl-utils tcl man-db groff-base)
SYSTEM_TOOLS=(vim-minimal lsof rsync wget unzip zip epel-release)

# Used by the site, WP-CLI, the scripts of this repository, the S2I run script
# (gettext: envsubst, python3: cgroup-limits) and "oc cp" (tar)
REQUIRED_PACKAGES=(
    bash ca-certificates coreutils-single curl-minimal dnf findutils gawk
    gettext glibc-gconv-extra glibc-langpack-en grep gzip hostname jq less
    procps-ng python3 rpm sed tar which
    httpd mod_ssl msmtp mysql php php-cli php-fpm
)
REQUIRED_COMMANDS=(
    awk base64 bash cgroup-limits curl envsubst find grep gzip head hostname
    httpd jq less msmtp mysql mysqldump php php-fpm ps sed tar tr which wp
)

# Usage: remove_group <name> <package>...
remove_group() {
    local name="$1" log
    local -a installed
    shift

    mapfile -t installed < <(rpm -qa --qf '%{NAME}\n' "$@" | sort -u)
    if [ "${#installed[@]}" -eq 0 ]; then
        info "packages: no ${name} to remove"
        return 0
    fi

    log="$(mktemp)"
    if dnf remove -y --setopt=protected_packages="${protected}" "${installed[@]}" > "${log}" 2>&1; then
        printf 'OK    packages: remove %s\n' "${name}"
    else
        warn "Packages not removed: ${name}"
        grep -A 5 -E '^(Error|[[:space:]]*Problem)' "${log}" | head -n 6 | sed 's/^/      /' || true
    fi
    rm -f "${log}"
}

check_commands() {
    local name missing=0

    for name in "${REQUIRED_COMMANDS[@]}"; do
        if ! command -v "${name}" > /dev/null; then
            echo "Missing command: ${name}"
            missing=1
        fi
    done
    return "${missing}"
}

check_php_extensions() {
    local missing

    missing="$(comm -23 <(sort <<< "${php_extensions}") <(php -m | sort))"
    if [ -n "${missing}" ]; then
        printf 'Missing PHP extension: %s\n' ${missing}
        return 1
    fi
}

# All PHP extension packages of the base image are kept
mapfile -t php_packages < <(rpm -qa --qf '%{NAME}\n' 'php-*' | sort -u)
protected="$(IFS=,; echo "${REQUIRED_PACKAGES[*]},${php_packages[*]}")"

php_extensions="$(php -m)"
package_count="$(rpm -qa | wc -l)"

remove_group "Git" "${GIT[@]}"
remove_group "Node.js" "${NODEJS[@]}"
remove_group "build tools" "${BUILD_TOOLS[@]}"
remove_group "Perl" "${PERL[@]}"
remove_group "subscription manager" "${SUBSCRIPTION_MANAGER[@]}"
remove_group "manuals and environment modules" "${MANUALS[@]}"
remove_group "system tools" "${SYSTEM_TOOLS[@]}"
step "packages: clean cache" dnf clean all

step "packages: check required commands" check_commands
step "packages: check PHP extensions" check_php_extensions
step "packages: check WP-CLI" wp --info --allow-root

info "Packages: $(rpm -qa | wc -l) installed, ${package_count} before the removal"

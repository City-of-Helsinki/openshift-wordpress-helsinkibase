#!/bin/bash
#
# Installs the packages and tools of the running site ("base" build stage).

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

# The S2I run script changes the owner and permissions of the php-fpm
# directories, which the runtime user (arbitrary UID) is not allowed to do.
skip_runtime_permission_changes() {
    local script=/usr/libexec/s2i/run

    sed -i '/mkdir -p ${PHP_FPM_RUN_DIR}/,/chown -R 1001:0 ${PHP_FPM_LOG_PATH}/d' "${script}"

    # The base image may change: do not build an image that fails when it starts
    if grep -q 'chown' "${script}"; then
        echo "Permission changes were not removed from ${script}"
        return 1
    fi
    bash -n "${script}"
}

step "packages: install mysql and jq" dnf install -y mysql jq
step "packages: enable EPEL" dnf install -y https://dl.fedoraproject.org/pub/epel/epel-release-latest-9.noarch.rpm
step "packages: install msmtp" dnf install -y msmtp
step "packages: clean cache" dnf clean all

step "wp-cli: download" curl -fsSL "${WP_CLI_URL}" -o /usr/bin/wp
chmod 755 /usr/bin/wp
step "wp-cli: check" wp --info --allow-root

step "s2i: skip permission changes at start" skip_runtime_permission_changes

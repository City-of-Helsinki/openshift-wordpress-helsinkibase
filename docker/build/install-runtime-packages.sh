#!/bin/bash
#
# Installs the runtime packages and removes the build tools of the base
# image ("runtime" build stage): compilers, PHP sources and headers, PECL.
# Extensions cannot be compiled in the final image. Shared libraries used
# by the PHP extensions stay, as php-base marks them as manually installed.

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

read -r -a build_packages <<< "${PHPIZE_DEPS}"

step "apt: update package lists" apt-get update
step "apt: install runtime packages" \
    env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        jq \
        msmtp
step "apt: remove build tools" \
    apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false \
        "${build_packages[@]}" \
        curl \
        xz-utils
rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb

rm -rf \
    /usr/src/php.tar.xz* \
    /usr/local/include/php \
    /usr/local/lib/php/build \
    /usr/local/bin/docker-php-ext-configure \
    /usr/local/bin/docker-php-ext-enable \
    /usr/local/bin/docker-php-ext-install \
    /usr/local/bin/docker-php-source \
    /usr/local/bin/pear \
    /usr/local/bin/peardev \
    /usr/local/bin/pecl \
    /usr/local/bin/php-config \
    /usr/local/bin/phpize

step "php: check extensions" check_php_extensions
step "php: check imagick" php -r 'exit(extension_loaded("imagick") ? 0 : 1);'

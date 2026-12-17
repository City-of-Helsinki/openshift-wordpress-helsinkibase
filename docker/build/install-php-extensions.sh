#!/bin/bash
#
# Installs the PHP extensions ("php-base" build stage). Build dependencies
# are removed afterwards; only the shared libraries the compiled
# extensions link against are kept.

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

saved_apt_mark="$(apt-mark showmanual)"

step "apt: update package lists" apt-get update
step "apt: install build dependencies" \
    apt-get install -y --no-install-recommends \
        libavif-dev \
        libfreetype-dev \
        libicu-dev \
        libjpeg62-turbo-dev \
        libmagickwand-dev \
        libpng-dev \
        libwebp-dev \
        libzip-dev

step "php: configure gd" \
    docker-php-ext-configure gd --with-avif --with-freetype --with-jpeg --with-webp
# Parallel compiler jobs. nproc reports the CPUs of the node, not the
# build pod's CPU limit; too many jobs exhaust the build pod's memory.
step "php: compile extensions (${BUILD_JOBS:-2} jobs)" \
    docker-php-ext-install -j "${BUILD_JOBS:-2}" \
        bcmath \
        calendar \
        exif \
        gd \
        intl \
        mysqli \
        pdo_mysql \
        sockets \
        zip

# OPcache is built into PHP 8.5 and later; older versions need the extension.
if ! php -r 'exit(extension_loaded("Zend OPcache") ? 0 : 1);'; then
    step "php: compile opcache" docker-php-ext-install opcache
fi

step "pecl: install imagick" pecl install imagick-3.8.1
step "php: enable imagick" docker-php-ext-enable imagick
rm -rf /tmp/pear

# Marks the packages that provide the extensions' shared libraries as
# manually installed, so removing the build dependencies keeps them.
keep_runtime_libraries() {
    local ext_dir
    set +o pipefail

    apt-mark auto '.*' > /dev/null
    # shellcheck disable=SC2086 # one package name per word
    apt-mark manual ${saved_apt_mark} > /dev/null

    ext_dir="$(php -r 'echo ini_get("extension_dir");')"
    ldd "${ext_dir}"/*.so \
        | awk '/=>/ { so = $(NF-1); if (index(so, "/usr/local/") == 1) { next }; gsub("^/(usr/)?", "", so); printf "*%s\n", so }' \
        | sort -u \
        | xargs -r dpkg-query --search \
        | cut -d: -f1 \
        | sort -u \
        | xargs -r apt-mark manual
}

step "apt: keep runtime libraries" keep_runtime_libraries
step "apt: remove build dependencies" \
    apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false
rm -rf /var/lib/apt/lists/*

step "php: check extensions" check_php_extensions

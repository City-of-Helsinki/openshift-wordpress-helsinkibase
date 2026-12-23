#!/bin/bash
#
# Finalizes the site image: permissions, configuration tests and build
# information. Removes the build scripts.

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

build_dir="$(cd "$(dirname "$0")" && pwd)"

# Directories the runtime user (arbitrary UID, group 0) writes to
mkdir -p "${PHP_FPM_RUN_DIR}" "${PHP_FPM_LOG_PATH}"
chmod -R a+rwx "${PHP_FPM_RUN_DIR}" "${PHP_FPM_LOG_PATH}"
chown -R 1001:0 "${PHP_FPM_RUN_DIR}" "${PHP_FPM_LOG_PATH}"
chmod a+rwx "${PHP_SYSCONF_PATH}/php.ini" "${PHP_SYSCONF_PATH}/php.d/10-opcache.ini"
chmod 777 /run/httpd

step "apache: configuration test" httpd -t -c "Include ${APP_DATA}/httpd-cfg/*.conf"
step "php-fpm: configuration test" php-fpm -t

rm -rf "${build_dir}"

# Last line of a successful build
php -r '
    include getenv("APP_DATA") . "/wp-includes/version.php";
    $extensions = get_loaded_extensions();
    sort($extensions, SORT_STRING | SORT_FLAG_CASE);
    echo "BUILD_INFO ", json_encode([
        "image" => "site",
        "php" => PHP_VERSION,
        "wordpress" => $wp_version,
        "extensions" => $extensions,
    ], JSON_UNESCAPED_SLASHES), PHP_EOL;
'

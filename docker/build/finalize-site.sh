#!/bin/bash
#
# Finalizes the site image: uploads directory, configuration test and build
# information. Removes the build scripts.

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

build_dir="$(cd "$(dirname "$0")" && pwd)"

install -d -o 1001 -g 0 -m 2775 /opt/app-root/src/wp-content/uploads

mkdir -p "${APACHE_RUN_DIR}" "${APACHE_LOCK_DIR}"
step "apache: configuration test" apache2ctl -t
rm -rf /tmp/apache2

rm -rf "${build_dir}"

php -r '
    include "/opt/app-root/src/wp-includes/version.php";
    $extensions = get_loaded_extensions();
    sort($extensions, SORT_STRING | SORT_FLAG_CASE);
    echo "BUILD_INFO ", json_encode([
        "image" => "site",
        "php" => PHP_VERSION,
        "wordpress" => $wp_version,
        "extensions" => $extensions,
    ], JSON_UNESCAPED_SLASHES), PHP_EOL;
'

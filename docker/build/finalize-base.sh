#!/bin/bash
#
# Finalizes the runtime base image: application directory, permissions and
# configuration test. Removes the build scripts.

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

build_dir="$(cd "$(dirname "$0")" && pwd)"

# Application directory (filled by the site image); uploads is the PVC
# mount point and the only writable directory.
install -d -o 0 -g 0 -m 755 /opt/app-root/src /opt/app-root/src/wp-content
install -d -o 1001 -g 0 -m 2775 /opt/app-root/src/wp-content/uploads
rm -rf /var/www/html

# Only /tmp and wp-content/uploads stay writable for the runtime user
# (any UID in group 0): remove write access for others and for group 0
# everywhere else, e.g. the base image's Apache directories.
# Mount points of the build (e.g. a build volume, /etc/hosts) are not part
# of the image and are skipped.
restrict_write_access() {
    local mount_points=() path

    while read -r _ _ _ _ path _; do
        [ "${path}" = "/" ] || mount_points+=(-o -path "${path}")
    done < /proc/self/mountinfo

    find / -xdev \( -path /tmp -o -path /opt/app-root/src/wp-content/uploads "${mount_points[@]}" \) -prune \
        -o ! -type l \( -perm -0002 -o \( -perm -0020 -group 0 \) \) \
        -exec chmod go-w {} +
}

step "image: restrict write access" restrict_write_access

mkdir -p "${APACHE_RUN_DIR}" "${APACHE_LOCK_DIR}"
step "apache: configuration test" apache2ctl -t
rm -rf /tmp/apache2

rm -rf "${build_dir}"

php -r '
    $extensions = get_loaded_extensions();
    sort($extensions, SORT_STRING | SORT_FLAG_CASE);
    echo "BUILD_INFO ", json_encode([
        "image" => "runtime",
        "php" => PHP_VERSION,
        "extensions" => $extensions,
    ], JSON_UNESCAPED_SLASHES), PHP_EOL;
'

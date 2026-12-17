#!/bin/bash
#
# Assembles the WordPress application into /opt/app-root/src.
# Runs in the "app" build stage.
#
# Build arguments (environment):
#   WORDPRESS_VERSION      WordPress version to install (default: latest)
#   COMPOSER_AUTH          Composer auth JSON
#   COMPOSER_REPOSITORIES  Extra repositories: "name type url | name type url"
#   COMPOSER_PACKAGES      Extra packages: "vendor/package:version ..."
#   MOUNT_SECRET           "true" copies /mnt/secrets/* (e.g. auth.json from an
#                          OpenShift build volume) to COMPOSER_HOME

set -euo pipefail

APP_DIR=/opt/app-root/src
SRC_DIR=/tmp/src

echo -e "\n===== COMPOSER AUTHENTICATION =====\n"

mkdir -p "${COMPOSER_HOME}"

# Clone GitHub repositories over HTTPS (the image has no SSH client)
composer config --global github-protocols https

if [ "${MOUNT_SECRET,,}" = "true" ]; then
    echo "# Copy Composer credentials from build secret"
    cp /mnt/secrets/* "${COMPOSER_HOME}/"
else
    echo "# No build secret mounted"
fi

echo -e "\n===== INSTALL WORDPRESS CORE =====\n"

mkdir -p "${APP_DIR}"

echo "# Download WordPress core"
if [ -n "${WORDPRESS_VERSION:-}" ]; then
    wp core download \
        --version="${WORDPRESS_VERSION}" \
        --path="${APP_DIR}" \
        --skip-content \
        --allow-root
else
    wp core download \
        --path="${APP_DIR}" \
        --skip-content \
        --allow-root
fi

WORDPRESS_VERSION="$(wp core version --path="${APP_DIR}" --allow-root)"
echo "# WordPress version: ${WORDPRESS_VERSION}"

echo -e "\n# Verify WordPress core checksums"
wp core verify-checksums \
    --version="${WORDPRESS_VERSION}" \
    --path="${APP_DIR}" \
    --allow-root

echo -e "\n# Remove files that reveal the WordPress version"
rm -f "${APP_DIR}/readme.html" "${APP_DIR}/license.txt" "${APP_DIR}/wp-config-sample.php"

echo -e "\n# Download WordPress languages"
mkdir -p "${APP_DIR}/wp-content/languages"

for locale in fi sv_SE; do
    if curl -fsSL \
        "https://downloads.wordpress.org/translation/core/${WORDPRESS_VERSION}/${locale}.zip" \
        -o "/tmp/${locale}.zip"
    then
        unzip -oq "/tmp/${locale}.zip" -d "${APP_DIR}/wp-content/languages"
        echo "Success: Downloaded WordPress language pack: ${locale}"
    else
        echo "Warning: Failed to download WordPress language pack: ${locale}"
    fi

    rm -f "/tmp/${locale}.zip"
done

echo -e "\n===== COPY APPLICATION FILES =====\n"

cp -a "${SRC_DIR}/." "${APP_DIR}/"

echo -e "\n===== COMPOSER =====\n"

cd "${APP_DIR}"

# composer.json is completed first (repository defaults, then the site's
# repositories and packages) and all packages are resolved and installed
# in a single run.

if [ -n "${COMPOSER_REPOSITORIES}" ]; then
    echo "# Add Composer repositories"

    readarray -td "|" REPOSITORIES_LIST <<< "${COMPOSER_REPOSITORIES}"

    for REPO_NAME_TYPE_URL in "${REPOSITORIES_LIST[@]}"; do
        REPO_NAME_TYPE_URL="$(echo "${REPO_NAME_TYPE_URL}" | xargs)"
        [ -n "${REPO_NAME_TYPE_URL}" ] || continue

        echo "# Repository: ${REPO_NAME_TYPE_URL}"

        # shellcheck disable=SC2086 # word splitting into name, type and url is intended
        if ! composer config repositories.${REPO_NAME_TYPE_URL}; then
            echo "# Failed to add repository to Composer config:"
            echo "${REPO_NAME_TYPE_URL}"
            exit 1
        fi
    done
else
    echo "# No additional Composer repositories"
fi

if [ -n "${COMPOSER_PACKAGES}" ]; then
    echo "# Add Composer packages"

    read -r -a PACKAGE_LIST <<< "${COMPOSER_PACKAGES}"

    PACKAGES=()
    for PACKAGE in "${PACKAGE_LIST[@]}"; do
        # Packages without a version constraint accept any version; the
        # newest stable version is installed (prefer-stable).
        [[ ${PACKAGE} == *:* ]] || PACKAGE="${PACKAGE}:*"
        echo "# Package: ${PACKAGE}"
        PACKAGES+=("${PACKAGE}")
    done

    if ! composer require --no-update --no-interaction "${PACKAGES[@]}"; then
        echo "# Failed to add Composer packages:"
        printf '%s\n' "${PACKAGES[@]}"
        exit 1
    fi
else
    echo "# No additional Composer packages"
fi

echo -e "\n# Install Composer packages"
composer update --no-interaction --no-progress --optimize-autoloader --prefer-dist

echo -e "\n===== FILE AND DIRECTORY PERMISSIONS =====\n"

# The runtime user (arbitrary UID, group 0) gets read access only.
# wp-content/uploads is created writable in the runtime stage.
find "${APP_DIR}" -type d -exec chmod 755 {} +
find "${APP_DIR}" -type f -exec chmod 644 {} +

echo -e "\n===== BUILD READY =====\n"

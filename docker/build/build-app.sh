#!/bin/bash
#
# Assembles the WordPress application into /opt/app-root/src ("app" build
# stage).
#
# Build arguments (environment):
#   WORDPRESS_VERSION      WordPress version to install (default: latest)
#   COMPOSER_AUTH          Composer auth JSON
#   COMPOSER_REPOSITORIES  Extra repositories: "name type url | name type url"
#   COMPOSER_PACKAGES      Extra packages: "vendor/package:version ..."
#   MOUNT_SECRET           "true" copies /mnt/secrets/* (e.g. auth.json from an
#                          OpenShift build volume) to COMPOSER_HOME

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

APP_DIR=/opt/app-root/src
SRC_DIR=/tmp/src

# --- Composer and GitHub access ---------------------------------------------

mkdir -p "${COMPOSER_HOME}" "${APP_DIR}"

# Clone GitHub repositories over HTTPS (the image has no SSH client)
step "composer: configure" composer config --global github-protocols https

if [ "${MOUNT_SECRET,,}" = "true" ]; then
    cp /mnt/secrets/* "${COMPOSER_HOME}/"
    info "Composer credentials copied from the build secret"
fi

# Prints the GitHub token from COMPOSER_AUTH or COMPOSER_HOME/auth.json.
github_token() {
    php -r '
        $sources = [getenv("COMPOSER_AUTH") ?: "", @file_get_contents(getenv("COMPOSER_HOME") . "/auth.json") ?: ""];
        foreach ($sources as $json) {
            $data = json_decode($json, true);
            if (!empty($data["github-oauth"]["github.com"])) {
                echo $data["github-oauth"]["github.com"];
                break;
            }
        }
    '
}

# Checks the GitHub API quota before Composer starts. The rate_limit
# endpoint does not count against the quota.
check_github_api() {
    local token response http_code body quota
    local name="github: check API access"
    local curl_args=(-sS -m 20 -w '\n%{http_code}' -H 'Accept: application/vnd.github+json')

    token="$(github_token)"
    if [ -n "${token}" ]; then
        curl_args+=(-H "Authorization: Bearer ${token}")
    else
        warn "No GitHub token (COMPOSER_AUTH or build secret): the GitHub API allows only 60 requests per hour"
    fi

    if ! response="$(curl "${curl_args[@]}" https://api.github.com/rate_limit 2>&1)"; then
        warn "GitHub API check failed, continuing: ${response}"
        return 0
    fi

    http_code="${response##*$'\n'}"
    body="${response%$'\n'*}"

    case "${http_code}" in
        200)
            quota="$(php -r '
                $core = json_decode(stream_get_contents(STDIN), true)["resources"]["core"] ?? null;
                if ($core) {
                    printf("%d %d %s", $core["remaining"], $core["limit"], gmdate("H:i", $core["reset"]));
                }
            ' <<< "${body}")"

            if [ -z "${quota}" ]; then
                warn "GitHub API check returned an unexpected response, continuing"
                return 0
            fi

            read -r remaining limit reset <<< "${quota}"
            info "GitHub API: ${remaining}/${limit} requests remaining, resets ${reset} UTC"

            if [ "${remaining}" -eq 0 ]; then
                fail "${name}" github-rate-limit \
                    "GitHub API rate limit exhausted (${limit} requests per hour), resets ${reset} UTC"
            fi
            ;;
        401)
            fail "${name}" github-auth \
                "GitHub rejected the token (HTTP 401 Bad credentials): the token is invalid or expired" \
                "${body}"
            ;;
        *)
            warn "GitHub API check returned HTTP ${http_code}, continuing"
            ;;
    esac
}

check_github_api

# --- WordPress core ---------------------------------------------------------

core_download_args=(--path="${APP_DIR}" --skip-content --allow-root)
if [ -n "${WORDPRESS_VERSION:-}" ]; then
    core_download_args+=(--version="${WORDPRESS_VERSION}")
fi

step "wordpress: download core ${WORDPRESS_VERSION:-latest}" wp core download "${core_download_args[@]}"

WORDPRESS_VERSION="$(wp core version --path="${APP_DIR}" --allow-root)"

step "wordpress: verify checksums ${WORDPRESS_VERSION}" \
    wp core verify-checksums --version="${WORDPRESS_VERSION}" --path="${APP_DIR}" --allow-root

# Files that reveal the WordPress version
rm -f "${APP_DIR}/readme.html" "${APP_DIR}/license.txt" "${APP_DIR}/wp-config-sample.php"

mkdir -p "${APP_DIR}/wp-content/languages"

for locale in fi sv_SE; do
    if curl -fsSL \
        "https://downloads.wordpress.org/translation/core/${WORDPRESS_VERSION}/${locale}.zip" \
        -o "/tmp/${locale}.zip" 2> /dev/null \
        && unzip -oq "/tmp/${locale}.zip" -d "${APP_DIR}/wp-content/languages"
    then
        echo "OK    wordpress: language pack ${locale}"
    else
        warn "WordPress language pack ${locale} is not available for ${WORDPRESS_VERSION}"
    fi

    rm -f "/tmp/${locale}.zip"
done

# --- Application files and Composer packages --------------------------------

cp -a "${SRC_DIR}/." "${APP_DIR}/"
cd "${APP_DIR}"

# composer.json is completed first (repository defaults, then the site's
# repositories and packages) and all packages are resolved and installed
# in a single run.

repository_count=0
if [ -n "${COMPOSER_REPOSITORIES}" ]; then
    readarray -td "|" REPOSITORIES_LIST <<< "${COMPOSER_REPOSITORIES}"

    for repository in "${REPOSITORIES_LIST[@]}"; do
        read -r -a REPOSITORY <<< "${repository}"
        [ "${#REPOSITORY[@]}" -gt 0 ] || continue

        step "composer: add repository ${REPOSITORY[0]}" \
            composer config "repositories.${REPOSITORY[0]}" "${REPOSITORY[@]:1}"
        repository_count=$((repository_count + 1))
    done
fi

package_count=0
if [ -n "${COMPOSER_PACKAGES}" ]; then
    read -r -a PACKAGE_LIST <<< "${COMPOSER_PACKAGES}"

    PACKAGES=()
    for package in "${PACKAGE_LIST[@]}"; do
        # Packages without a version constraint accept any version; the
        # newest stable version is installed (prefer-stable).
        [[ ${package} == *:* ]] || package="${package}:*"
        PACKAGES+=("${package}")
    done

    step "composer: add packages" composer require --no-update --no-interaction "${PACKAGES[@]}"
    package_count="${#PACKAGES[@]}"
fi

info "Composer: ${repository_count} additional repositories, ${package_count} additional packages"

step -w "composer: install packages" \
    composer update --no-interaction --no-progress --optimize-autoloader --prefer-dist

# --- Permissions ------------------------------------------------------------

# The runtime user (arbitrary UID, group 0) gets read access only.
# wp-content/uploads is created writable in the runtime stage.
find "${APP_DIR}" -type d -exec chmod 755 {} +
find "${APP_DIR}" -type f -exec chmod 644 {} +

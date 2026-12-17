# Helsinki WordPress base image
#
# Built on the official PHP image (Apache + mod_php, Debian). A new PHP
# release is picked up by rebuilding the image; make sure the BuildConfig
# has forcePull: true so the latest base image is used.
#
# Stages:
#   php-base  PHP extensions and WP-CLI, shared by the other stages
#   app       WordPress core, Composer packages (build only, not shipped)
#   runtime   Apache, msmtp and the read-only application code
#
# The build scripts in docker/build/ hide the output of successful steps
# and end a failed build with an error section; see docker/build/lib.sh
# and the README for the log format. They are removed from the final image.

ARG PHP_VERSION=8.5
ARG DEBIAN_RELEASE=trixie

# ---------------------------------------------------------------------------
# php-base
# ---------------------------------------------------------------------------
# Images are referenced with fully qualified names, so the build never
# resolves a short name against other registries.
FROM docker.io/library/php:${PHP_VERSION}-apache-${DEBIAN_RELEASE} AS php-base

# Parallel compiler jobs: match the build's CPU limit (OpenShift BuildConfig
# resources). Each job of the intl extension needs several hundred MB of memory.
ARG BUILD_JOBS=2

COPY docker/build/lib.sh docker/build/install-php-extensions.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/install-php-extensions.sh

# WP-CLI
ARG WP_CLI_URL="https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli-nightly.phar"

RUN bash -c '. /usr/local/lib/helsinki-build/lib.sh; \
    step "wp-cli: download" curl -fsSL "$WP_CLI_URL" -o /usr/local/bin/wp; \
    chmod 755 /usr/local/bin/wp; \
    step "wp-cli: check" wp --info --allow-root'

# ---------------------------------------------------------------------------
# app: WordPress core and Composer packages
# ---------------------------------------------------------------------------
FROM php-base AS app

ARG COMPOSER_AUTH="{}"
ARG COMPOSER_REPOSITORIES=""
ARG COMPOSER_PACKAGES=""
ARG MOUNT_SECRET="false"
ARG WORDPRESS_VERSION=""

ENV COMPOSER_ALLOW_SUPERUSER=1 \
    COMPOSER_NO_DEV=1 \
    COMPOSER_HOME=/tmp/composer

RUN bash -c '. /usr/local/lib/helsinki-build/lib.sh; \
    step "apt: update package lists" apt-get update; \
    step "apt: install git and unzip" apt-get install -y --no-install-recommends git unzip; \
    rm -rf /var/lib/apt/lists/*'

COPY --from=docker.io/library/composer:2 /usr/bin/composer /usr/local/bin/composer

# Application files. config/custom.php is included when the repository has it.
COPY .htaccess wp-config.php wp-cli.yml composer.json /tmp/src/
COPY config/ /tmp/src/config/
COPY wp-content/ /tmp/src/wp-content/
COPY docker/build/build-app.sh /usr/local/lib/helsinki-build/

RUN bash /usr/local/lib/helsinki-build/build-app.sh

# ---------------------------------------------------------------------------
# runtime
# ---------------------------------------------------------------------------
FROM php-base AS runtime

COPY docker/build/install-runtime-packages.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/install-runtime-packages.sh

# Runtime configuration. Runtime files (Apache PID and lock files, PHP
# temporary uploads, WP-CLI cache, generated redirects) are kept in /tmp,
# so the image also works with readOnlyRootFilesystem when /tmp is an
# emptyDir volume. Logs go to the container output only.
#
# Apache worker defaults are sized for a 1Gi memory limit.
ENV APACHE_SERVER_NAME=https://localhost \
    APACHE_RUN_DIR=/tmp/apache2/run \
    APACHE_LOCK_DIR=/tmp/apache2/lock \
    APACHE_PID_FILE=/tmp/apache2/run/apache2.pid \
    APACHE_START_SERVERS=3 \
    APACHE_MIN_SPARE_SERVERS=2 \
    APACHE_MAX_SPARE_SERVERS=5 \
    APACHE_MAX_REQUEST_WORKERS=10 \
    APACHE_MAX_CONNECTIONS_PER_CHILD=1000 \
    OPCACHE_MEMORY_CONSUMPTION=128 \
    OPCACHE_MAX_FILES=4000 \
    OPCACHE_REVALIDATE_FREQ=2 \
    SMTP_HOST=relay.hel.fi \
    SMTP_PORT=25 \
    SMTP_FROM=noreply@hel.fi \
    SMTP_TLS=off \
    WP_CLI_CACHE_DIR=/tmp/wp-cli/cache

COPY docker/php/ /usr/local/etc/php/conf.d/
COPY docker/apache/wordpress.conf /etc/apache2/conf-available/zz-wordpress.conf
COPY docker/apache/security.conf docker/apache/remoteip.conf docker/apache/redirects.conf /etc/apache2/helsinki/
COPY docker/bin/docker-entrypoint.sh utils/generate_redirects.sh /usr/local/bin/
COPY docker/build/configure-runtime.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/configure-runtime.sh

# Application code is owned by root and read-only for the runtime user.
# wp-content/uploads is the only writable directory (PVC mount point).
COPY --from=app --chown=0:0 /opt/app-root/src /opt/app-root/src

COPY docker/build/finalize.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/finalize.sh

WORKDIR /opt/app-root/src
USER 1001
EXPOSE 8080

ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["apache2-foreground"]

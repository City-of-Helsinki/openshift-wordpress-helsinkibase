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

ARG PHP_VERSION=8.5
ARG DEBIAN_RELEASE=trixie

# ---------------------------------------------------------------------------
# php-base
# ---------------------------------------------------------------------------
FROM php:${PHP_VERSION}-apache-${DEBIAN_RELEASE} AS php-base

# PHP extensions. Build dependencies are removed afterwards; only the
# shared libraries the compiled extensions link against are kept.
RUN set -eux; \
    savedAptMark="$(apt-mark showmanual)"; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        libavif-dev \
        libfreetype-dev \
        libicu-dev \
        libjpeg62-turbo-dev \
        libmagickwand-dev \
        libpng-dev \
        libwebp-dev \
        libzip-dev \
    ; \
    docker-php-ext-configure gd --with-avif --with-freetype --with-jpeg --with-webp; \
    docker-php-ext-install -j "$(nproc)" \
        bcmath \
        calendar \
        exif \
        gd \
        intl \
        mysqli \
        pdo_mysql \
        sockets \
        zip \
    ; \
    # OPcache is built into PHP 8.5 and later; older versions need the extension.
    if ! php -m | grep -qi '^zend opcache$'; then docker-php-ext-install opcache; fi; \
    pecl install imagick-3.8.1; \
    docker-php-ext-enable imagick; \
    rm -rf /tmp/pear; \
    \
    apt-mark auto '.*' > /dev/null; \
    apt-mark manual $savedAptMark; \
    extDir="$(php -r 'echo ini_get("extension_dir");')"; \
    ldd "$extDir"/*.so \
        | awk '/=>/ { so = $(NF-1); if (index(so, "/usr/local/") == 1) { next }; gsub("^/(usr/)?", "", so); printf "*%s\n", so }' \
        | sort -u \
        | xargs -r dpkg-query --search \
        | cut -d: -f1 \
        | sort -u \
        | xargs -rt apt-mark manual; \
    apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false; \
    rm -rf /var/lib/apt/lists/*; \
    \
    # Fail the build if any extension fails to load.
    err="$(php -r 'exit(0);' 2>&1)"; \
    [ -z "$err" ]

# WP-CLI
ARG WP_CLI_URL="https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli-nightly.phar"

RUN set -eux; \
    curl -fsSL "$WP_CLI_URL" -o /usr/local/bin/wp; \
    chmod 755 /usr/local/bin/wp; \
    wp --info --allow-root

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

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends git unzip; \
    rm -rf /var/lib/apt/lists/*

COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer

# Application files. config/custom.php is included when the repository has it.
COPY .htaccess wp-config.php wp-cli.yml composer.json /tmp/src/
COPY config/ /tmp/src/config/
COPY wp-content/ /tmp/src/wp-content/
COPY docker/bin/build-app.sh /usr/local/bin/build-app.sh

RUN bash /usr/local/bin/build-app.sh

# ---------------------------------------------------------------------------
# runtime
# ---------------------------------------------------------------------------
FROM php-base AS runtime

# Runtime packages. The build tools of the base image (compilers, PHP
# sources and headers, PECL) are removed: extensions cannot be compiled
# in the final image. Shared libraries used by the PHP extensions stay,
# as php-base marks them as manually installed.
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        jq \
        msmtp \
    ; \
    apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false \
        $PHPIZE_DEPS \
        curl \
        xz-utils \
    ; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb; \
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
        /usr/local/bin/phpize \
    ; \
    # Fail the build if any extension no longer loads.
    err="$(php -r 'exit(0);' 2>&1)"; \
    [ -z "$err" ]; \
    php -r 'exit(extension_loaded("imagick") ? 0 : 1);'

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

RUN set -eux; \
    cp /usr/local/etc/php/php.ini-production /usr/local/etc/php/php.ini; \
    echo 'Listen 8080' > /etc/apache2/ports.conf; \
    a2enmod deflate expires headers proxy proxy_http remoteip rewrite ssl; \
    a2dismod -f autoindex status; \
    a2dissite 000-default; \
    a2disconf other-vhosts-access-log; \
    a2enconf zz-wordpress; \
    chmod 755 /usr/local/bin/docker-entrypoint.sh /usr/local/bin/generate_redirects.sh

# Application code is owned by root and read-only for the runtime user.
# wp-content/uploads is the only writable directory (PVC mount point).
COPY --from=app --chown=0:0 /opt/app-root/src /opt/app-root/src

RUN set -eux; \
    install -d -o 1001 -g 0 -m 2775 /opt/app-root/src/wp-content/uploads; \
    # Only /tmp and wp-content/uploads stay writable for the runtime user
    # (any UID in group 0): remove write access for others and for group 0
    # everywhere else, e.g. the base image's Apache and /var/www directories.
    rm -rf /var/www/html; \
    find / -xdev \( -path /tmp -o -path /opt/app-root/src/wp-content/uploads \) -prune \
        -o ! -type l \( -perm -0002 -o \( -perm -0020 -group 0 \) \) -print \
        -exec chmod go-w {} +; \
    mkdir -p "$APACHE_RUN_DIR" "$APACHE_LOCK_DIR"; \
    apache2ctl -t; \
    rm -rf /tmp/apache2; \
    php -v; \
    php -m; \
    php -r 'echo "sendmail_path: ", ini_get("sendmail_path"), PHP_EOL;'

WORKDIR /opt/app-root/src
USER 1001
EXPOSE 8080

ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["apache2-foreground"]

# ========================================
# Base: runtime packages and configuration, no application source and no
# build secrets.
# ========================================
FROM registry.access.redhat.com/ubi9/php-83:latest AS base

ENV COMPOSER_ALLOW_SUPERUSER=1
ENV COMPOSER_NO_DEV=1

ENV PATH='/opt/app-root/src/bin:/opt/app-root/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/app-root/src/vendor/bin'
ENV DISPLAY_ERRORS=OFF

# Set user ID
USER 0

# Install required packages
RUN dnf install -y mysql jq && \
    dnf install -y https://dl.fedoraproject.org/pub/epel/epel-release-latest-9.noarch.rpm && \
    dnf install -y msmtp && \
    dnf clean all

# PHP and php-fpm settings
COPY config/wp-helfi.ini /etc/php.d/wp-helfi.ini
COPY config/php-fpm-helfi.conf /etc/php-fpm.d/zz-helfi.conf

# WP CLI
ARG WP_CLI_URL="https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli-nightly.phar"

RUN wget $WP_CLI_URL -O /usr/bin/wp && \
    chmod +x /usr/bin/wp

# Remove part which runs file permission operations
RUN sed -i '/mkdir -p ${PHP_FPM_RUN_DIR}/,/chown -R 1001:0 ${PHP_FPM_LOG_PATH}/d' /usr/libexec/s2i/run

# ========================================
# Builder: installs WordPress and Composer packages. The only stage that
# can read the build secret. Nothing from this stage is in the final image
# except the paths copied below.
# ========================================
FROM base AS builder

# Git for Composer: GitHub repositories are cloned instead of read through
# the GitHub API (composer.json: use-github-api false) to avoid API rate limits
RUN dnf install -y git && \
    dnf clean all

# Composer config
ARG COMPOSER_REPOSITORIES=""
ARG COMPOSER_PACKAGES=""

# WordPress
ARG WORDPRESS_VERSION=""
ENV WORDPRESS_VERSION=${WORDPRESS_VERSION}

# Setup source
ADD . /tmp/src/

# Install the dependencies.
#
# Build secret contract: Composer auth JSON in .build-secrets/auth.json in
# the build context (OpenShift build input secret with destinationDir
# .build-secrets). It is read into COMPOSER_AUTH for this command only and
# removed before the source is moved into the application directory.
# COMPOSER_AUTH from the environment is used only when the file is missing.
RUN if [ -f /tmp/src/.build-secrets/auth.json ]; then \
        export COMPOSER_AUTH="$(cat /tmp/src/.build-secrets/auth.json)"; \
    fi && \
    rm -rf /tmp/src/.build-secrets && \
    chmod +x /tmp/src/.s2i/bin/assemble-wrapped /tmp/src/.s2i/bin/run-wrapped && \
    /tmp/src/.s2i/bin/assemble-wrapped

# ========================================
# Final image
# ========================================
FROM base

ARG WORDPRESS_VERSION=""
ENV WORDPRESS_VERSION=${WORDPRESS_VERSION}

# Build output only
COPY --from=builder /opt/app-root /opt/app-root
COPY --from=builder /usr/bin/composer /usr/bin/composer

# Set proper permissions
RUN mkdir -p ${PHP_FPM_RUN_DIR} && \
    chmod -R a+rwx ${PHP_FPM_RUN_DIR} && \
    chown -R 1001:0 ${PHP_FPM_RUN_DIR} && \
    mkdir -p ${PHP_FPM_LOG_PATH} && \
    chmod -R a+rwx ${PHP_FPM_LOG_PATH} && \
    chown -R 1001:0 ${PHP_FPM_LOG_PATH} && \
    chmod -R a+rwx ${PHP_SYSCONF_PATH}/php.ini && \
    chmod -R a+rwx ${PHP_SYSCONF_PATH}/php.d/10-opcache.ini && \
    chmod 777 /run/httpd && \
    chmod 777 ~/.msmtprc && \
    touch /var/log/msmtp.log && chmod 777 /var/log/msmtp.log && \
    chmod -R 777 /opt/app-root/src/.cache

# Set the default command for the resulting image
CMD /opt/app-root/src/.s2i/bin/run-wrapped

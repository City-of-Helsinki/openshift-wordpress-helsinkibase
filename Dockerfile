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

# Packages and WP CLI. The build scripts hide the output of successful steps
# and end a failed build with an error section, see build/lib.sh and README.
ARG WP_CLI_URL="https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli-nightly.phar"
ENV WP_CLI_CACHE_DIR=/tmp/wp-cli/cache

# Runtime files, see utils/prepare_runtime.sh
ENV APP_RUNTIME_DIR=/tmp/runtime

COPY build/lib.sh build/install-runtime.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/install-runtime.sh

# PHP and php-fpm settings
COPY config/wp-helfi.ini /etc/php.d/wp-helfi.ini
COPY config/php-fpm-helfi.conf /etc/php-fpm.d/zz-helfi.conf

# ========================================
# Builder: installs WordPress and Composer packages. The only stage that
# can read the build secret. Nothing from this stage is in the final image
# except the paths copied below.
# ========================================
FROM base AS builder

# Git for Composer: GitHub repositories are cloned instead of read through
# the GitHub API (composer.json: use-github-api false) to avoid API rate limits
RUN bash -c '. /usr/local/lib/helsinki-build/lib.sh; \
    step "packages: install git" dnf install -y git'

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
    bash /tmp/src/.s2i/bin/assemble-wrapped

# ========================================
# Final image
# ========================================
FROM base

ARG WORDPRESS_VERSION=""
ENV WORDPRESS_VERSION=${WORDPRESS_VERSION}

# Build output only
COPY --from=builder /opt/app-root /opt/app-root

# Removal of packages that only builds need, runtime directories,
# configuration tests and build information
COPY build/lib.sh build/remove-packages.sh build/finalize.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/remove-packages.sh && \
    bash /usr/local/lib/helsinki-build/finalize.sh

# Set the default command for the resulting image
CMD /opt/app-root/src/.s2i/bin/run-wrapped

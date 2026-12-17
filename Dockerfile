# Helsinki WordPress site image
#
# Adds WordPress core, the site's Composer packages and the repository's
# WordPress files to the runtime base image (Dockerfile.base). Nothing is
# compiled here.
#
# Build args:
#   BASE_IMAGE             Runtime base image, fully qualified (required), e.g.
#                          container-registry.example.com/project/wp-runtime:8.5
#   WORDPRESS_VERSION      WordPress version to install (default: latest)
#   COMPOSER_AUTH          Composer auth JSON
#   COMPOSER_REPOSITORIES  Extra repositories: "name type url | name type url"
#   COMPOSER_PACKAGES      Extra packages: "vendor/package:version ..."
#   MOUNT_SECRET           "true" copies /mnt/secrets/* (e.g. auth.json from an
#                          OpenShift build volume) to the Composer home
#
# Stages:
#   app      WordPress core and Composer packages (build only, not shipped)
#   (final)  the runtime base image with the read-only application code

ARG BASE_IMAGE

# ---------------------------------------------------------------------------
# app: WordPress core and Composer packages
# ---------------------------------------------------------------------------
FROM ${BASE_IMAGE} AS app

USER 0

ARG COMPOSER_AUTH="{}"
ARG COMPOSER_REPOSITORIES=""
ARG COMPOSER_PACKAGES=""
ARG MOUNT_SECRET="false"
ARG WORDPRESS_VERSION=""

ENV COMPOSER_ALLOW_SUPERUSER=1 \
    COMPOSER_NO_DEV=1 \
    COMPOSER_HOME=/tmp/composer

COPY docker/build/lib.sh /usr/local/lib/helsinki-build/
RUN bash -c '. /usr/local/lib/helsinki-build/lib.sh; \
    step "apt: update package lists" apt-get update; \
    step "apt: install build tools" apt-get install -y --no-install-recommends curl git unzip; \
    rm -rf /var/lib/apt/lists/*'

COPY --from=docker.io/library/composer:2 /usr/bin/composer /usr/local/bin/composer

# Application files. config/custom.php is included when the repository has it.
COPY .htaccess wp-config.php wp-cli.yml composer.json /tmp/src/
COPY config/ /tmp/src/config/
COPY wp-content/ /tmp/src/wp-content/
COPY docker/build/build-app.sh /usr/local/lib/helsinki-build/

RUN bash /usr/local/lib/helsinki-build/build-app.sh

# ---------------------------------------------------------------------------
# Site image
# ---------------------------------------------------------------------------
FROM ${BASE_IMAGE}

USER 0

# Application code is owned by root and read-only for the runtime user.
# wp-content/uploads is the only writable directory (PVC mount point).
COPY --from=app --chown=0:0 /opt/app-root/src /opt/app-root/src

COPY docker/build/lib.sh docker/build/finalize-site.sh /usr/local/lib/helsinki-build/
RUN bash /usr/local/lib/helsinki-build/finalize-site.sh

USER 1001

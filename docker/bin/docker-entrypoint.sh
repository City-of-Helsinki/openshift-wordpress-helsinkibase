#!/bin/bash
#
# Container entrypoint: installs the WordPress database tables when they
# are missing, generates Apache redirects and starts the given command.
# Writes only to /tmp and the database.

cd /opt/app-root/src || exit 1

echo -e "\n===== WORDPRESS DATABASE =====\n"

if ! wp core is-installed; then
    echo "# Setup default database tables"

    wp core install \
        --url="${WORDPRESS_TEMP_URL}" \
        --title="${WORDPRESS_SITE_TITLE}" \
        --admin_user="${WORDPRESS_ADMIN_EMAIL}" \
        --admin_email="${WORDPRESS_ADMIN_EMAIL}" \
        --admin_password="${WORDPRESS_ADMIN_TEMP_PASSWORD}" \
        --locale="${WORDPRESS_LOCALE}" \
        --skip-email

    wp user reset-password "${WORDPRESS_ADMIN_EMAIL}" --skip-email
else
    echo "# Database tables available"
fi

echo -e "\n===== APACHE REDIRECTS =====\n"

mkdir -p /tmp/apache2
generate_redirects.sh /tmp/apache2/generated-redirects.conf

echo -e "\n===== START =====\n"

exec "$@"

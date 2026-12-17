#!/bin/bash
#
# Configures PHP and Apache ("runtime" build stage).

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

cp /usr/local/etc/php/php.ini-production /usr/local/etc/php/php.ini
echo 'Listen 8080' > /etc/apache2/ports.conf

step "apache: enable modules" a2enmod deflate expires headers proxy proxy_http remoteip rewrite ssl
step "apache: disable modules" a2dismod -f autoindex status
step "apache: disable default site" a2dissite 000-default
step "apache: disable default configuration" a2disconf other-vhosts-access-log
step "apache: enable configuration" a2enconf zz-wordpress

chmod 755 /usr/local/bin/docker-entrypoint.sh /usr/local/bin/generate_redirects.sh

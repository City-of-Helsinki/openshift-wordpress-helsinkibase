#!/bin/bash
#
# Creates empty runtime directories in APP_RUNTIME_DIR. The image has links
# to them in the places where the S2I run script, Apache and php-fpm write
# (build/finalize.sh), so the container needs only a writable /tmp.
#
# A volume in /tmp outlives the container when the container restarts in the
# same pod: files of the previous run, e.g. PID files, are removed first.

rm -rf "${APP_RUNTIME_DIR:?}"
mkdir -p \
    "${APP_RUNTIME_DIR}/etc" \
    "${APP_RUNTIME_DIR}/httpd-conf.d" \
    "${APP_RUNTIME_DIR}/run/httpd" \
    "${APP_RUNTIME_DIR}/run/php-fpm" \
    "${APP_RUNTIME_DIR}/log/php-fpm" \
    /tmp/sessions

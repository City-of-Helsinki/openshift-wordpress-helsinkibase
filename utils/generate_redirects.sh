#!/bin/bash
#
# Generates Apache rewrite rules from the WORDPRESS_REDIRECTS environment
# variable:
#
#   {"redirects": [{"from": "https://old.example.com/", "to": "https://new.example.com/", "type": "301"}]}
#
#   from  Source. A domain root (https://old.example.com/) redirects every
#         request of that domain. A URL or path with a path component
#         (https://old.example.com/page, /page) redirects only that path.
#   to    Target URL (http or https).
#         - Domain root source and target without a path: the request path
#           and query string are kept (old.example.com/a -> new.example.com/a).
#         - Otherwise every matching request goes to the target as such.
#   type  301 or 302 (default 302).
#
# Invalid entries are skipped and reported in the container log; they never
# end up in the Apache configuration.
#
# Usage: generate_redirects.sh <output file>
#
# RewriteEngine and SSLProxyEngine are enabled in the main Apache
# configuration, which includes the output file before the static rules
# in docker/apache/redirects.conf.

output="${1:?Usage: generate_redirects.sh <output file>}"

# Start from an empty file, so stale redirects never remain
echo "# --- Generated Redirects ---" > "${output}"

if [ -z "${WORDPRESS_REDIRECTS:-}" ]; then
    echo "No WORDPRESS_REDIRECTS found"
    exit 0
fi

# One tab-separated line per redirect. @tsv escapes tabs, newlines and
# backslashes, so a value can never span several lines.
if ! entries="$(jq -r '.redirects[] | [(.from // "" | tostring), (.to // "" | tostring), (.type // "" | tostring)] | @tsv' <<< "${WORDPRESS_REDIRECTS}")"; then
    echo "Invalid WORDPRESS_REDIRECTS JSON, no redirects generated"
    exit 0
fi

# Allowed values
re_source='^(https?://([^/]+))?(/.*)?$'
re_host='^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$'
re_path="^/[A-Za-z0-9._~!&'()*+,;=:@%/-]*$"
re_target='^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~!$&'"'"'()*+,;=:@%/?#-]*)?$'

# Escape regular expression metacharacters
regex_escape() {
    sed 's/[][\.^$*+?(){}|]/\\&/g' <<< "$1"
}

# Escape characters Apache interprets in a substitution ($N and %N references)
substitution_escape() {
    sed 's/[$%]/\\&/g' <<< "$1"
}

skip() {
    printf 'Skipping redirect (%s): from=%q to=%q\n' "$1" "$2" "$3"
}

count=0

while IFS=$'\t' read -r from to type; do
    [ -n "${from}${to}" ] || continue

    if ! [[ ${from} =~ ${re_source} ]]; then
        skip "invalid source" "${from}" "${to}"
        continue
    fi

    host="${BASH_REMATCH[2]}"
    path="${BASH_REMATCH[3]}"

    if [ -n "${host}" ] && ! [[ ${host} =~ ${re_host} ]]; then
        skip "invalid source domain" "${from}" "${to}"
        continue
    fi

    if [ -n "${path}" ] && ! [[ ${path} =~ ${re_path} ]]; then
        skip "invalid source path" "${from}" "${to}"
        continue
    fi

    if [ -z "${host}" ] && [ "${path:-/}" = "/" ]; then
        skip "source must contain a domain or a path" "${from}" "${to}"
        continue
    fi

    if ! [[ ${to} =~ ${re_target} ]]; then
        skip "invalid target" "${from}" "${to}"
        continue
    fi

    case "${type}" in
        301|302) ;;
        *) type=302 ;;
    esac

    target_path="${to#*://*/}"
    [ "${target_path}" = "${to}" ] && target_path=""

    {
        echo ""
        echo "# ${from} -> ${to} (${type})"

        if [ -n "${host}" ]; then
            echo "RewriteCond %{HTTP_HOST} ^$(regex_escape "${host%:*}")(:[0-9]+)?\$ [NC]"
        fi

        # NE keeps percent-encoding and fragments in a literal target as they
        # are (%20 would otherwise become %2520 and # would become %23).
        # The domain root rule has no NE: its target contains only a host, and
        # Apache must escape the decoded request path in $1.
        if [ "${path:-/}" = "/" ] && [ -z "${target_path}" ]; then
            # Whole domain to a domain root: keep the path and query string
            echo "RewriteRule ^/(.*)\$ $(substitution_escape "${to%/}")/\$1 [R=${type},L]"
        elif [ "${path:-/}" = "/" ]; then
            # Whole domain to a page: every path to the target
            echo "RewriteRule ^/ $(substitution_escape "${to}") [R=${type},L,QSD,NE]"
        else
            # Single path
            echo "RewriteRule ^$(regex_escape "${path%/}")/?\$ $(substitution_escape "${to}") [R=${type},L,QSD,NE]"
        fi
    } >> "${output}"

    count=$((count + 1))
done <<< "${entries}"

echo "Generated ${count} redirect(s) to ${output}"

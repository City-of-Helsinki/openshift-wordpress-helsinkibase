# Basic Helsinki WP site

A basic template for creating a WordPress site in a container. Can be used in a Kubernetes environment, e.g. OpenShift, or with Docker.

Uses [Source-To-Image (S2I)](https://github.com/openshift/source-to-image/) to build the container and [Composer](https://getcomposer.org/) to install WordPress and its components.

Uses [msmtp](https://marlam.de/msmtp/msmtp.html) as the SMTP client.

## Configuration

### Composer

Basic Composer configuration is defined in `composer.json`. Provide additional WordPress components, i.e. themes and plugins, to S2I with `COMPOSER_REPOSITORIES` and `COMPOSER_PACKAGES` environment variables.

- Repository format: repo_name type url (separated with "|" pipe character)
- Package format: vendor-name/package-name:version (separated by space, version optional)

Additional repositories and packages are added to `composer.json` before the build runs Composer, so dependencies are resolved only once. GitHub repositories are cloned with Git instead of read through the GitHub API (`use-github-api: false`), which keeps GitHub API usage low.

#### Build secret contract

A GitHub token is required for private repositories and package downloads. The build reads it only from a file:

- Path: `.build-secrets/auth.json` in the build context.
- Content: Composer auth JSON, see [1](https://getcomposer.org/doc/03-cli.md#composer-auth) and [2](https://getcomposer.org/doc/articles/authentication-for-private-packages.md#github-oauth), e.g. `{"github-oauth": {"github.com": "ghp_..."}}`.
- OpenShift: build input secret in the BuildConfig, `spec.source.secrets[].destinationDir: .build-secrets`, with the key `auth.json`.

The Dockerfile reads the file only in the `builder` stage, in the same command that runs Composer, and deletes it before the source is installed. The final image copies only the build output from the builder stage, so the token is not in the image environment, metadata, history or layers. Do not pass the token as a build argument or build environment variable: those end up in the image.

For the transition period, `COMPOSER_AUTH` from the build environment is still used when the file is missing. That leaves the token in the image.

See Docker section for examples.

### WordPress

WordPress is installed using `wp core download`. If `WORDPRESS_VERSION` build arg or environment variable is available, it will be used to download specified WordPress version. Otherwise the latest version is downloaded. `fi` and `sv_SE` locales are downloaded automatically for the WordPress core.

WordPress setup is handled in `wp-config.php`, which loads the default configuration from `/config/default.php`.

Should you require per project configuration, create a `config/custom.php` file containing the necessary constant definitions.

The default configuration is only applied to the selected WordPress constants, which have not been defined in the custom configuration file.

### Mail

PHP sends mail with msmtp, see `sendmail_path` in `config/wp-helfi.ini`. The delivery log goes to the container log.

|ENV|Default|Description|
|-|-|-|
| SMTP_HOST | relay.hel.fi | SMTP server |
| SMTP_PORT | 25 | SMTP port |
| SMTP_FROM | noreply@hel.fi | Envelope sender |
| SMTP_TLS | on | STARTTLS with a valid server certificate is required. `off` sends mail unencrypted |

A default is used only when the variable is not set. An empty value is not replaced.

### Audit logging

You can setup audit logging for the WordPress site by requiring [WP Resilient Logger](https://github.com/City-of-Helsinki/wp-resilient-logger) and [WP Activity Log](https://wordpress.org/plugins/wp-security-audit-log/). These will be installed as must-use plugins.

WP Resilient Logger expects to receive source and target configuration via `RESILIENT_LOGGER_SETTINGS` constant. If this is not defined in `config/custom.php`, then the constant defined in `config/default.php` will be used. When using the default constant, you can use the following `env` variables to configure the default Elastic Search log target.

|ENV|Type|Description|
|-|-|-|
| AUDIT_LOG_ES_URL | string | Elastic Search url |
| AUDIT_LOG_ES_USERNAME | string | Elastic Search username |
| AUDIT_LOG_ES_PASSWORD | string | Elastic Search password |
| AUDIT_LOG_ES_INDEX | string | Elastic Search index name |
| AUDIT_LOG_ORIGIN | string | Log entry origin |
| AUDIT_LOG_STORE_OLD_ENTRIES_DAYS | int | How long log entries are stored locally |
| AUDIT_LOG_BATCH_LIMIT | int | Batch size when submitting log entries |
| AUDIT_LOG_CHUNK_SIZE | int | Chunk size when submitting log entries |
| AUDIT_LOG_SUBMIT_UNSENT_ENTRIES | bool | Should log entries be submitted or not |
| AUDIT_LOG_CLEAR_SENT_ENTRIES | bool | Should log entries be cleared or not |

Additional `env` variables to modify `config/default.php` setup of WP Resilient Logger.

|ENV|Type|Description|
|-|-|-|
| AUDIT_LOG_ENABLED | bool | Flag for setting Resilient Logger related constants. Defaults to `false` which implies that WP Resilient Logger is not installed. |
| AUDIT_LOG_WSAL_ENABLED | bool | Flag for setting WSAL related constants. Defaults to `false` which implies that Activity Log is not installed. |
| AUDIT_LOG_WSAL_DISABLE_EVENTS_VIEW | bool | Sets `RESILIENT_LOGGER_WSAL_DISABLE_EVENTS_VIEW` constant and disables "WSAL Enable / Disable Events" view. |
| AUDIT_LOG_WSAL_DISALLOW_EDIT_SETTINGS | bool | Sets `RESILIENT_LOGGER_WSAL_DISALLOW_EDIT_SETTINGS` constant and disables WSAL settings view and editing |
| AUDIT_LOG_USE_WP_CRON | bool | Sets `RESILIENT_LOGGER_USE_WP_CRON` constant and enables WP cron schedule for submitting and clearing log entries. |

## Read-only root filesystem

The container writes only to `/tmp` and to `wp-content/uploads`, so it can be run with `readOnlyRootFilesystem: true`. Mount an `emptyDir` volume at `/tmp` and the persistent volume at `/opt/app-root/src/wp-content/uploads`.

`build/finalize.sh` links the places where the S2I run script, Apache and php-fpm write to `/tmp/runtime`, and `utils/prepare_runtime.sh` creates the directories when the container starts. The S2I run script itself works as before.

Commands that do not run the S2I run script, such as the CronJob, have no generated `php.ini`. PHP settings they need must be in `config/wp-helfi.ini`.

Local test:

    docker run --rm --read-only --tmpfs /tmp:rw,mode=1777 --user 1001810000:0 -p 8080:8080 --env-file .env wp-helsinki-base

With Podman, add `--read-only-tmpfs=false`. Otherwise Podman mounts an empty `/run`, which hides the links.

## Packages in the final image

The S2I base image contains Git, Node.js, compilers and development files. `build/remove-packages.sh` removes them and other tools that the site does not need from the final image. Composer is available only during the build.

Packages needed by WordPress, WP-CLI, the scripts of this repository, the S2I run script and `oc cp` are listed in the script. The build fails if a required command or a PHP extension is missing after the removal. If a required package depends on a package to be removed, that group stays in the image and the build log has a `WARN  Packages not removed` line.

The removed files are still in the layers of the base image, so the image size does not decrease.

## Logging

Apache access and error logs, PHP and WordPress errors and the msmtp log go to the container log. No log files are written.

## Build log

The build scripts hide the output of successful steps. Each step prints one line; warnings are shown where they matter (e.g. abandoned Composer packages).

```
OK    packages: install msmtp (6s)
INFO  Composer: 2 additional repositories, 5 additional packages
WARN  WordPress language pack sv_SE is not available for 7.2
BUILD_INFO {"image":"site","php":"8.3.30","wordpress":"7.2","extensions":["bcmath","calendar","..."]}
```

`BUILD_INFO` is the last line of the build scripts, and it is printed only when they succeed. A failed build ends with one error section:

```
===== BUILD ERROR BEGIN =====
step: composer: install packages (S2I assemble)
exit_code: 2
category: package-version
summary: Root composer.json requires vendor/package 9.9, found vendor/package[1.0.0, ..., 1.4.2] but it does not match the constraint.
command: /usr/libexec/s2i/assemble
----- output (last 150 lines) -----
...
===== BUILD ERROR END =====
```

| category | Cause |
|----------|-------|
| `github-rate-limit` | GitHub rate limit exhausted |
| `github-auth` | GitHub token missing, invalid or expired |
| `repository-not-found` | Composer repository not found or not accessible |
| `package-version` | Package or version not found, or an invalid version constraint |
| `unknown` | Any other failure |

Failures outside the build scripts (e.g. pulling the base image, out of memory, timeout) produce no error section; the OpenShift Build object's `status.reason` and `status.message` describe them.

## Docker

### Build example

Put the token in the build context; `.build-secrets/` is in `.gitignore`.

    mkdir -p .build-secrets
    printf '%s' '{"github-oauth": {"github.com": "ghp_your_github_pat"}}' > .build-secrets/auth.json
    docker build -t wp-helsinki-base .
    rm -rf .build-secrets

### Build example, repositories and packages provided as build args
    docker build \
    --build-arg COMPOSER_REPOSITORIES="wordpress-helfi-helsinkiteema vcs https://github.com/City-of-Helsinki/wordpress-helfi-helsinkiteema | wordpress-helfi-site-core vcs https://github.com/City-of-Helsinki/wordpress-helfi-site-core" \
    --build-arg COMPOSER_PACKAGES="city-of-helsinki/wordpress-helfi-helsinkiteema city-of-helsinki/wordpress-helfi-site-core" \
    -t wp-helsinki-base .

### Verify that the token is not in the image
    docker image inspect wp-helsinki-base --format '{{json .Config.Env}}' | grep -c github-oauth   # expect 0
    docker history --no-trunc wp-helsinki-base | grep -c -e COMPOSER_AUTH -e github-oauth        # expect 0
    docker save wp-helsinki-base | grep -a -c ghp_your_github_pat                                    # layers, expect 0
    docker run --rm --entrypoint sh wp-helsinki-base -c 'env | grep -c COMPOSER_AUTH; ls -a /opt/app-root/src/.build-secrets'   # expect 0 and missing

## Web access

`httpd-cfg/protect.conf` denies web access to `vendor/`, `config/`, `pipelines/`, `utils/`, `httpd-cfg/`, `.s2i/`, `composer.json`, `composer.lock`, `README.md` and direct requests to `wp-config.php`, and does not execute PHP files in `wp-content/uploads` over HTTP. PHP files in uploads can still be included from disk.

It also disables directory browsing and denies hidden files and sensitive file types, e.g. `.env`, `.sql` and `.bak`. Compression and expires headers are in `httpd-cfg/performance.conf`. `.htaccess` has only the WordPress rules: `xmlrpc.php`, user enumeration and permalinks.

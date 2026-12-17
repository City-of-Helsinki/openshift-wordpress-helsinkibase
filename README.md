# Basic Helsinki WP site

A basic template for creating a WordPress site in a container. Can be used in a Kubernetes environment, e.g. OpenShift, or with Docker.

Built on the official [PHP image](https://hub.docker.com/_/php) (Apache with mod_php, Debian). WordPress core is installed with [WP-CLI](https://wp-cli.org/) and themes and plugins with [Composer](https://getcomposer.org/) during the build.

Uses [msmtp](https://marlam.de/msmtp/msmtp.html) as the SMTP client.

## Images

The build is split into two images, so PHP extensions are compiled once for all sites:

| Image | Dockerfile | Contents | Rebuild when |
|-------|------------|----------|--------------|
| Runtime base | `Dockerfile.base` | PHP and extensions, WP-CLI, Apache, msmtp, PHP and Apache configuration, entrypoint | PHP or Debian is updated, or the shared configuration changes |
| Site | `Dockerfile` | WordPress core, Composer packages, the repository's WordPress files (`wp-config.php`, `config/`, `.htaccess`, `wp-content/`) | the site changes, and after every runtime base update |

### OpenShift

- **Runtime base:** one BuildConfig per environment, e.g. in a shared project. `dockerfilePath: Dockerfile.base`, `forcePull: true`, output to the container registry, e.g. `<registry>/<organization>/wp-runtime:8.5`. Set `BUILD_JOBS` to the build's CPU limit.
- **Sites:** one BuildConfig per site, as before. `dockerfilePath: Dockerfile`, `forcePull: true`, build arg `BASE_IMAGE` with the fully qualified runtime base image, and a `pullSecret` that can read it.
- After a runtime base update, rebuild the sites to take it into use.

### Local build

```
docker build --pull -f Dockerfile.base -t wp-runtime:local --build-arg BUILD_JOBS=8 .
docker build -t wp-site:local \
  --build-arg BASE_IMAGE=wp-runtime:local \
  --build-arg COMPOSER_AUTH='{"github-oauth": {"github.com": "ghp_your_github_pat"}}' .
```

The site build has no `--pull` locally, because the runtime base image exists only on the local machine.

## Runtime

- Apache listens on port 8080 and runs as a non-root user (any UID in group 0).
- The application in `/opt/app-root/src` is read-only. `wp-content/uploads` is the only writable directory and is expected to be a persistent volume.
- Runtime files (Apache PID and lock files, PHP temporary uploads, WP-CLI cache, generated redirects) are written to `/tmp`. With `readOnlyRootFilesystem`, mount an `emptyDir` volume at `/tmp`.
- PHP is updated by rebuilding the image. The build must pull the latest base image (`forcePull: true` in the OpenShift BuildConfig).
- The Apache worker defaults are sized for a 1Gi memory limit. Adjust `APACHE_MAX_REQUEST_WORKERS` when the limit changes.

### Logging

All logs go to the container output; no log files are written to the image or to the persistent volume.

- Apache access log to stdout, Apache and PHP errors to stderr.
- WordPress debug log (`WORDPRESS_DEBUG_LOG=true`) to stderr.
- msmtp delivery log to stdout.

| ENV                              | Default         | Description                                         |
|----------------------------------|-----------------|-----------------------------------------------------|
| SMTP_HOST                        | relay.hel.fi    | SMTP server                                         |
| SMTP_PORT                        | 25              | SMTP port                                           |
| SMTP_FROM                        | noreply@hel.fi  | Envelope sender                                     |
| SMTP_TLS                         | off             | `on` enables STARTTLS                               |
| OPCACHE_MEMORY_CONSUMPTION       | 128             | OPcache memory (MB)                                 |
| OPCACHE_MAX_FILES                | 4000            | OPcache maximum number of files                     |
| OPCACHE_REVALIDATE_FREQ          | 2               | OPcache revalidation interval (s)                   |
| APACHE_SERVER_NAME               | https://localhost | Scheme for Apache's own redirects; `http://localhost` for local testing without TLS |
| APACHE_MAX_REQUEST_WORKERS       | 10              | Maximum Apache worker processes                     |
| APACHE_START_SERVERS             | 3               | Worker processes at start                           |
| APACHE_MIN_SPARE_SERVERS         | 2               | Minimum idle worker processes                       |
| APACHE_MAX_SPARE_SERVERS         | 5               | Maximum idle worker processes                       |
| APACHE_MAX_CONNECTIONS_PER_CHILD | 1000            | Requests before a worker process is replaced        |

### Build log

The build scripts (`docker/build/`) hide the output of successful steps. Each step prints one line; warnings are shown where they matter (e.g. abandoned Composer packages).

```
OK    php: compile extensions (148s)
INFO  GitHub API: 4870/5000 requests remaining, resets 14:05 UTC
WARN  WordPress language pack sv_SE is not available for 7.2
BUILD_INFO {"image":"site","php":"8.5.13","wordpress":"7.2","extensions":["bcmath","calendar","..."]}
```

`BUILD_INFO` is the last line of a successful build. The runtime base image prints `"image":"runtime"` without the WordPress version.

A failed build ends with one error section:

```
===== BUILD ERROR BEGIN =====
step: composer: install packages
exit_code: 2
category: package-version
summary: Root composer.json requires vendor/package 9.9, found vendor/package[1.0.0, ..., 1.4.2] but it does not match the constraint.
command: composer update --no-interaction --no-progress --optimize-autoloader --prefer-dist
----- output (last 150 lines) -----
...
===== BUILD ERROR END =====
```

- `summary` may appear on several lines, e.g. one per unresolvable Composer requirement.
- `BUILD_LOG_TAIL` (build arg or environment) sets the number of output lines (default 150).
- `BUILD_JOBS` (build arg, default 2) sets the number of parallel compiler jobs for the PHP extensions. Keep it at or below the build's CPU limit; each job may use several hundred MB of memory. For local builds, e.g. `--build-arg BUILD_JOBS=8`.

| category | Cause |
|----------|-------|
| `github-rate-limit` | GitHub API rate limit exhausted (checked before Composer runs) |
| `github-auth` | GitHub token missing, invalid or expired |
| `repository-not-found` | Composer repository not found or not accessible |
| `package-version` | Package or version not found, or an invalid version constraint |
| `unknown` | Any other failure |

Failures outside the build scripts (e.g. pulling the base image, out of memory, timeout) produce no error section; the OpenShift Build object's `status.reason` and `status.message` describe them.

## Configuration

### Composer

Basic Composer configuration is defined in `composer.json`. Provide additional WordPress components, i.e. themes and plugins, to the build with `COMPOSER_REPOSITORIES` and `COMPOSER_PACKAGES` build args.

- Repository format: repo_name type url (separated with "|" pipe character)
- Package format: vendor-name/package-name:version (separated by space, version optional)

When installing packages from [github.com](https://github.com/), provide personal access token with `COMPOSER_AUTH` - see [1](https://getcomposer.org/doc/03-cli.md#composer-auth) and [2](https://getcomposer.org/doc/articles/authentication-for-private-packages.md#github-oauth). The token is required for higher rate limits and accessing private repositories.

In OpenShift, provide the token as a build volume instead of a build arg, so it is not stored in the image: mount a secret containing `auth.json` at `/mnt/secrets` and set `MOUNT_SECRET=true`.

See Docker section for examples.

### WordPress

WordPress is installed using `wp core download`. If `WORDPRESS_VERSION` build arg or environment variable is available, it will be used to download specified WordPress version. Otherwise the latest version is downloaded. `fi` and `sv_SE` locales are downloaded automatically for the WordPress core.

WordPress setup is handled in `wp-config.php`, which loads the default configuration from `/config/default.php`.

Should you require per project configuration, create a `config/custom.php` file containing the necessary constant definitions.

The default configuration is only applied to the selected WordPress constants, which have not been defined in the custom configuration file.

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

## Docker

Build the runtime base image first (see [Local build](#local-build)).

### Build example
    docker build --build-arg BASE_IMAGE=wp-runtime:local --build-arg COMPOSER_AUTH='{"github-oauth": {"github.com": "ghp_your_github_pat"}}' -t wp-site:local .

### Build example, repositories and packages provided as build args
    docker build \
    --build-arg BASE_IMAGE=wp-runtime:local \
    --build-arg COMPOSER_AUTH='{"github-oauth": {"github.com": "ghp_your_github_pat"}}' \
    --build-arg COMPOSER_REPOSITORIES="wordpress-helfi-helsinkiteema vcs https://github.com/City-of-Helsinki/wordpress-helfi-helsinkiteema | wordpress-helfi-site-core vcs https://github.com/City-of-Helsinki/wordpress-helfi-site-core" \
    --build-arg COMPOSER_PACKAGES="city-of-helsinki/wordpress-helfi-helsinkiteema city-of-helsinki/wordpress-helfi-site-core" \
    -t wp-site:local .

# Firebird 2.5.9 SuperClassic

A Linux `amd64` and `arm64` Docker image designed as a drop-in replacement for [`jacobalberty/firebird:v2.5.9-sc`](https://hub.docker.com/r/jacobalberty/firebird/tags?name=v2.5.9-sc). It builds Firebird 2.5.9.27139 from source and uses ICU 52.2 to match the upstream image’s Unicode collations. Docker selects the native architecture when you pull the multi-architecture tag.

> **Legacy software:** Firebird 2.5 is end-of-life. Keep TCP port `3050` off the public internet and use this image only for workloads that still require 2.5.

## Quick start

```sh
docker run -d --name firebird25 \
  -p 127.0.0.1:3050:3050 \
  -v firebird25:/firebird \
  -e FIREBIRD_DATABASE=app.fdb \
  ghcr.io/fadlee/firebird25:v2.5.9-sc
```

Connect as `SYSDBA` using the database string `localhost:/firebird/data/app.fdb`. On first startup, the image generates the password unless you supply `ISC_PASSWORD` or `ISC_PASSWORD_FILE`. To read it, run `docker exec firebird25 cat /firebird/etc/SYSDBA.password` in a private terminal. Firebird 2.5 uses only the first eight bytes of a password.

If the GHCR package is private, authenticate to `ghcr.io` with an account that has read access before pulling.

## Replace the upstream image

1. Make a `gbak` backup, stop the old container, and take a copy of the stopped `/firebird` volume. Test the replacement on the copy before switching production, especially when moving from AMD64 to ARM64.
2. Change only the `image:` line in your Compose service. Keep the same volume, environment, networking, and port mappings.

   ```yaml
   image: ghcr.io/fadlee/firebird25:v2.5.9-sc
   ```

3. Verify application login, a read and write, and any database aliases. Keep the original volume untouched until the cutover is accepted; use it with the old image if you need to roll back. If the volume is incompatible, restore the `gbak` backup into a fresh volume.

Existing databases, `security2.fdb`, and configuration are reused. Setting `ISC_PASSWORD` does **not** reset an existing `SYSDBA` password. The server runs as `firebird` (UID/GID `84`); startup adjusts root-owned data files for compatibility with the old image. The workflow tests a volume created by the upstream AMD64 image on both target architectures.

## Configuration

| Variable | Purpose |
| --- | --- |
| `ISC_PASSWORD` | Sets the `SYSDBA` password on first initialization. |
| `FIREBIRD_DATABASE` | Creates a UTF-8 database with this filename under `/firebird/data` if it does not exist. |
| `FIREBIRD_USER` | Application user that owns the newly created database. |
| `FIREBIRD_PASSWORD` | Password for the application user. If generated, it is stored in `/firebird/etc/<UPPERCASE_USER>.password`. |
| `TZ` | Container timezone, e.g. `Asia/Jakarta`. |

The first four variables accept a `_FILE` suffix instead of an inline value, e.g. `ISC_PASSWORD_FILE=/run/secrets/firebird_sysdba`. Do not set both forms of a variable.

Persist `/firebird` as a named volume or bind mount. It contains `data/` (databases), `etc/` (configuration and aliases), `system/` (security database), and `log/` (server log). The default healthcheck probes TCP port `3050`. To check a database instead, set `HC_USER`, `HC_PASS`, and `HC_DB` (an alias or container-side path) as `KEY=value` entries in `/firebird/etc/docker-healthcheck.conf`. Keep this file private because it contains credentials.

## Build and release

Build and test on a native Linux AMD64 or ARM64 Docker host:

```sh
platform="linux/$(docker version --format '{{.Server.Arch}}')"
docker buildx build --platform "$platform" --load -t firebird25:local .
./smoke-test.sh firebird25:local "$platform"
```

The [GitHub Actions workflow](.github/workflows/firebird.yml) builds and tests both architectures natively. Successful runs on `main` publish `ghcr.io/fadlee/firebird25:2.5.9` and `ghcr.io/fadlee/firebird25:v2.5.9-sc`. Both tags point to the same multi-architecture image; pin a digest if you need an immutable deployment.

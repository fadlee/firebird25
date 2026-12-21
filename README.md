# Firebird 2.5.9

Drop-in replacements for the SuperClassic and SuperServer variants of [`jacobalberty/firebird`](https://hub.docker.com/r/jacobalberty/firebird). Both build Firebird 2.5.9.27139 from source with ICU 52.2 for upstream collation compatibility. Docker selects `linux/amd64` or `linux/arm64` automatically.

| Upstream image | Replacement image | Server |
| --- | --- | --- |
| `jacobalberty/firebird:v2.5.9-sc` | `ghcr.io/fadlee/firebird25:v2.5.9-sc` | SuperClassic |
| `jacobalberty/firebird:v2.5.9-ss` | `ghcr.io/fadlee/firebird25:v2.5.9-ss` | SuperServer |

SuperServer is the default. `ghcr.io/fadlee/firebird25`, `:latest`, and `:2.5.9` resolve to the same image as `:v2.5.9-ss`. If you previously used `:2.5.9` and want to stay on SuperClassic, switch to `:v2.5.9-sc` before pulling again.

> **Legacy software:** Firebird 2.5 is end-of-life. Keep TCP port `3050` off the public internet and use this image only for workloads that still require 2.5.

## SuperClassic (SC) vs. SuperServer (SS)

Both use one multithreaded server process. In Firebird 2.5, the key differences are how connections cache database pages and how local tools access the database:

| | SuperClassic (`sc`) | SuperServer (`ss`) |
| --- | --- | --- |
| Server binary | `fb_smp_server` | `fbserver` |
| Page cache | Separate for each connection; memory use can grow as more clients connect. | Shared by connections to the same database, which can reduce memory use when many clients open it. |
| Local access on Linux | Supports TCP and direct file access through `libfbembed`, subject to filesystem permissions. | Clients, including local tools, connect through the server (use `localhost:`). The server holds an exclusive lock on each open database file. |

For a drop-in replacement, keep the variant you already use. Choose SC if existing scripts need embedded access; consider SS if all clients use TCP and per-connection cache memory is a concern. Never run both containers against the same live volume. See the [Firebird 2.5 architecture guide](https://www.firebirdsql.org/manual/qsg25-appx-architectures.html).

## Quick start

```sh
docker run -d --name firebird25 \
  -p 127.0.0.1:3050:3050 \
  -v firebird25:/firebird \
  -e FIREBIRD_DATABASE=app.fdb \
  ghcr.io/fadlee/firebird25:v2.5.9-ss
```

Connect as `SYSDBA` using the database string `localhost:/firebird/data/app.fdb`. On first startup, the image generates the password unless you supply `ISC_PASSWORD` or `ISC_PASSWORD_FILE`. To read it, run `docker exec firebird25 cat /firebird/etc/SYSDBA.password` in a private terminal. Firebird 2.5 uses only the first eight bytes of a password.

If the GHCR package is private, authenticate to `ghcr.io` with an account that has read access before pulling.

## Replace the upstream image

1. Make a `gbak` backup, stop the old container, and take a copy of the stopped `/firebird` volume. Test the replacement on the copy before switching production, especially when moving from AMD64 to ARM64.
2. Change only the `image:` line in your Compose service, using the matching variant from the table above. Keep the same volume, environment, networking, and port mappings.

   ```yaml
   image: ghcr.io/fadlee/firebird25:v2.5.9-sc
   ```

3. Verify application login, a read and write, and any database aliases. Keep the original volume untouched until the cutover is accepted; use it with the old image if you need to roll back. If the volume is incompatible, restore the `gbak` backup into a fresh volume.

Existing databases, `security2.fdb`, and configuration are reused. Setting `ISC_PASSWORD` does **not** reset an existing `SYSDBA` password. The server runs as `firebird` (UID/GID `84`); startup adjusts root-owned data files for compatibility with the old image. The workflow tests a volume created by the matching upstream AMD64 variant on both target architectures.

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
docker buildx build --platform "$platform" --load -t firebird25:ss-local .
./smoke-test.sh firebird25:ss-local "$platform"
```

To build SuperClassic, pass `--build-arg FIREBIRD_VARIANT=sc` and use a separate tag.

The [GitHub Actions workflow](.github/workflows/firebird.yml) builds and tests both variants natively on each architecture. Successful runs on `main` publish the multi-architecture tags above. Pin a digest if you need an immutable deployment.

# Support and lifecycle

Image: [`lotuswebagency/deploy`](https://hub.docker.com/r/lotuswebagency/deploy).
Platforms: `linux/amd64`, `linux/arm64`. Usage and configuration are in [README.md](README.md).

## Tags

The version is the docker-cli version, as with `docker:cli`.

| Tag | Contents |
|---|---|
| `latest` | The newest build. Moves on every merge to `main` and on the weekly rebuild. |
| `29` | The newest build on docker-cli 29. |
| `29.10.2` | That exact docker-cli version (example), republished in place, with a new digest and the same tag, while it is current. |

There are no minor tags. Tags come from `version-tag-levels: major` in `ci.yml`: `latest`, `<major>` and
the exact `<version>`. They are read out of the built image (`docker --version`) after the tests and
the Trivy gate, so they name the docker-cli the image ran. When Wolfi moves to a new docker-cli major
(30), that major gets its own tag, and the `29` tag stays pullable but stops moving.

There are no `-v3` tags: nothing in this image is compiled.

## What "supported" means

A tag is supported while it is being rebuilt. `latest`, the major tag and the version tags of the
docker-cli release currently in Wolfi are rebuilt weekly (Mondays, about 05:10 UTC) and on every merge
to `main`. Once Wolfi's `docker-cli` moves to a newer version, the exact version tags of the old one stop moving, and the old major tag stops moving once a new major starts.
They stay pullable but get no further rebuilds or CVE fixes. There is no long-term support line.

## Floating packages

docker-cli, buildx, compose, OpenSSH, rsync, curl, jq, yq, crane, git and bash are unversioned Wolfi
packages, and the Wolfi base digest moves whenever a release pass refreshes it. A rebuild takes
whatever Wolfi currently ships, so a tag can change a tool's minor or patch version without a change in
this repository. Nothing publishes unless `tests.sh` and the Trivy gates pass first, but that is a check
on the new build, not a promise of compatibility with your pipeline.

To stay on one docker-cli major, pin the `<major>` tag or an exact version. To get the exact bytes you tested, pin
the digest:

```dockerfile
FROM lotuswebagency/deploy:29.10.2@sha256:...
```

## Platforms

`linux/amd64` and `linux/arm64` are built from the same Dockerfile and published under the same tags.
The CI gate (`tests.sh`, Trivy) runs against the amd64 build. `linux/arm64` runs the `TESTS=smoke`
subset of `tests.sh` under QEMU emulation, which covers the tools and plugins but not an ssh
connection: QEMU cannot run sshd's seccomp sandbox. The sidecar on arm64 hardware is not tested.

## Patch cadence

| Trigger | What happens |
|---|---|
| Pull request | Build, `tests.sh`, ELF audit, Trivy gate. Nothing is published. |
| Merge to `main` | The same, then publish, SBOM, provenance, Cosign signature, and the Docker Hub description sync. |
| Weekly rebuild | The same pipeline with no source change, to pick up new Wolfi packages. |
| Fixable CRITICAL or HIGH finding | The build fails and nothing is published until it is fixed or accepted with a reason in `.trivyignore`. |

## What is tested

`tests.sh` gates every pull request. The groups of checks are in the [README](README.md#tests).

Not covered by automated tests, and so not claimed as verified:

- Builds, pushes and compose runs against a real Docker daemon.
- The ssh and rsync sidecar on `linux/arm64`.
- Other CI systems than the runner patterns in the README (`sh -c`, entrypoint override, script on
  stdin, a `-t` container used with `docker exec`).

## Breaking changes

These are public interface: the sidecar environment variables (`SSH_AUTHORIZED_KEYS`, `RSYNC_USER`,
`RSYNC_UID`, `RSYNC_GID`, `SSH_PORT`), the `sshd` command, port 22, the `/etc/ssh/keys` volume, the
root user and the `sh` default command. Changes to them are called out in the pull request and covered
by `tests.sh`.

## Getting help

Open an issue at
[github.com/LotusWebAgency/docker-images-deploy/issues](https://github.com/LotusWebAgency/docker-images-deploy/issues).
Security reports go through [SECURITY.md](SECURITY.md) instead.

## Related images

The Lotus Web Agency image family on Docker Hub:

| Image | What it does |
|---|---|
| [`lotuswebagency/php`](https://hub.docker.com/r/lotuswebagency/php) — [source](https://github.com/LotusWebAgency/docker-images-php) | PHP 7.0 to 8.5 compiled from source on Wolfi, hardened and signed |
| [`lotuswebagency/mysql-percona`](https://hub.docker.com/r/lotuswebagency/mysql-percona) — [source](https://github.com/LotusWebAgency/docker-images-mysql-percona) | Percona Server for MySQL 8.4 and 9.7 LTS with XtraBackup, compiled from source with PGO and hardened |
| [`lotuswebagency/nginx-nodejs`](https://hub.docker.com/r/lotuswebagency/nginx-nodejs) — [source](https://github.com/LotusWebAgency/docker-images-nginx-nodejs) | Rootless Node.js runtime behind Nginx, with sanitized logs and optional Loki delivery |
| [`lotuswebagency/angie`](https://hub.docker.com/r/lotuswebagency/angie) — [source](https://github.com/LotusWebAgency/docker-images-angie) | Public-facing reverse proxy and TLS terminator: Angie, the nginx fork, with brotli, zstd and cache-purge |
| [`lotuswebagency/nginx`](https://hub.docker.com/r/lotuswebagency/nginx) — [source](https://github.com/LotusWebAgency/docker-images-nginx) | nginx mainline for static sites and SPAs behind that proxy |
| [`lotuswebagency/adminer`](https://hub.docker.com/r/lotuswebagency/adminer) — [source](https://github.com/LotusWebAgency/docker-images-adminer) | Adminer 6 with ten database drivers and native dumps and restores, for reaching the databases above |
| [`lotuswebagency/deploy`](https://hub.docker.com/r/lotuswebagency/deploy) — [source](https://github.com/LotusWebAgency/docker-images-deploy) | Docker CLI, buildx, compose, ssh, rsync and friends for CI and deploy jobs, with an sshd sidecar mode |
| [`lotuswebagency/postgres`](https://hub.docker.com/r/lotuswebagency/postgres) — [source](https://github.com/LotusWebAgency/docker-images-postgres) | Percona Server for PostgreSQL 19 compiled from source on Wolfi, with pgvector, pg_cron and pg_tde, a drop-in for the official image |

Built by [Lotus Web Agency](https://lotuswebagency.com) and [Vasilii Dementev](https://vasiliidementev.com).

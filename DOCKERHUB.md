# lotuswebagency/deploy

**A CI deploy toolbox on Wolfi: docker, buildx, compose, ssh, rsync, curl, jq, yq, crane and git in one
image, plus an SSH/rsync sidecar mode.**

Deploy jobs end up installing the same handful of tools on every run, and the images that ship them
differ in base, user and shell. This one runs as root with `sh` as the default command, like
`docker:cli`, so a CI runner starts it the way it starts any job image. `deploy sshd` runs the same
image as a key-only SSH/rsync server next to your application, with files owned by the UID you choose.
It replaces `dementev/ssh-rsync`.

- **One image for the deploy step.** `docker` with `buildx` and `compose`, OpenSSH, `rsync`, `curl`,
  `jq`, `yq`, `crane`, `git`, `bash`, tzdata and CA certificates, all Wolfi packages.
- **Drop-in for GitLab CI.** The `ssh-keyscan` and `rsync -avP --delete` pattern works as it did on
  `dementev/ssh-rsync`; `sh -c`, entrypoint overrides, stdin scripts and `docker exec` are tested.
- **Works in GitHub Actions jobs.** `libstdc++` is included, so JavaScript actions such as
  `actions/checkout` run inside the container.
- **A sidecar when you need one.** `deploy sshd` keeps `ssh-rsync`'s environment contract
  (`SSH_AUTHORIZED_KEYS`, `RSYNC_USER`, `RSYNC_UID`, `RSYNC_GID`, `SSH_PORT`) and its host-key volume.
- **Hardened.** No setuid bits, key-only sshd, no host keys baked in. The client mode is tested with
  `--read-only --cap-drop ALL`, the sidecar with a six-capability list.
- **Verifiable.** Trivy-gated (no fixable HIGH or CRITICAL findings), Cosign-signed, with an SBOM and
  SLSA provenance. Rebuilt weekly on a digest-pinned Wolfi base.

[GitHub](https://github.com/LotusWebAgency/docker-images-deploy) ·
[Full documentation](https://github.com/LotusWebAgency/docker-images-deploy#readme) ·
[Lotus Web Agency](https://lotuswebagency.com/)

## Quick start

A deploy job in GitLab CI:

```yaml
deploy:
  image: lotuswebagency/deploy:29
  script:
    - mkdir -p ~/.ssh && chmod 700 ~/.ssh
    - echo -e "$SSH_PRIVATE_KEY" | tr -d '\r' > ~/.ssh/id_rsa && chmod 600 ~/.ssh/id_rsa
    - echo -e "$SSH_KNOWN_HOSTS" | tr -d '\r' > ~/.ssh/known_hosts && chmod 644 ~/.ssh/known_hosts
    - rsync -avP --delete ./dist/ user@$HOST:/var/www/site/
```

`SSH_KNOWN_HOSTS` holds the server's host key line, taken once with `ssh-keyscan` from a trusted
machine and checked against the server. In GitHub Actions container jobs `HOME` is `/github/home` while
ssh reads `/root/.ssh`: use
[the Actions example](https://github.com/LotusWebAgency/docker-images-deploy#github-actions).

The sidecar, next to an application volume:

```sh
docker run -d -p 2222:22 \
  -e SSH_AUTHORIZED_KEYS="ssh-ed25519 AAAA... user@host" \
  -e RSYNC_UID=1000 -e RSYNC_GID=1000 \
  -v app-data:/data \
  lotuswebagency/deploy sshd
```

```sh
rsync -avz -e "ssh -p 2222" ./local-files/ rsync@localhost:/data/
```

## Tags

The version is the docker-cli version, as with `docker:cli`.

| Tag | Contents |
|---|---|
| `latest` | The newest build. |
| `29` | The newest build on docker-cli 29. |
| `29.10.2` | That exact docker-cli version (example). |

Platforms: `linux/amd64` and `linux/arm64`. Version tags are read out of the built image after the
tests. Pin a version tag or a digest for a fixed toolchain: every tool floats with the Wolfi
packages.

## Sidecar environment

| Variable | Default | Description |
|---|---|---|
| `SSH_AUTHORIZED_KEYS` | *(required)* | SSH public keys, one per line |
| `RSYNC_USER` | `rsync` | Username for SSH connections |
| `RSYNC_UID` | `1000` | UID of the created user |
| `RSYNC_GID` | `1000` | GID of the created user |
| `SSH_PORT` | `22` | Port sshd listens on inside the container |

Mount a volume at `/etc/ssh/keys` to keep the host keys across container restarts and recreation.
The data directory must already be writable by `RSYNC_UID`. Logins are checked against
`SSH_AUTHORIZED_KEYS` only; `~/.ssh/authorized_keys` is not read. An `RSYNC_USER` that already exists in
the image needs matching `RSYNC_UID` and `RSYNC_GID`.

## Coming from dementev/ssh-rsync

Change the image name; CI scripts stay as they are. A sidecar needs `command: sshd` (or `deploy sshd`
on the command line), because the default command is now a shell. The environment and port 22 are
unchanged. The image is Wolfi with glibc instead of Alpine. `pigz`, `lz4`, `zstd`, `nano` and `tree` are
not included, busybox `wget`, `nc`, `telnet` and `netstat` are removed (use `curl`, or `apk add` what you
need), and `tar` and `gzip` are busybox applets, not GNU. `dementev/ssh-rsync` stays available as it is. The [README](https://github.com/LotusWebAgency/docker-images-deploy#coming-from-dementevssh-rsync)
has the full table.

## Verify the image

```sh
cosign verify lotuswebagency/deploy:latest \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/LotusWebAgency/docker-images-workflows/\.github/workflows/build-image\.yml@' \
  --certificate-github-workflow-repository LotusWebAgency/docker-images-deploy \
  --certificate-github-workflow-ref refs/heads/main
```

Issues and pull requests: [GitHub](https://github.com/LotusWebAgency/docker-images-deploy). Security reports:
[SECURITY.md](https://github.com/LotusWebAgency/docker-images-deploy/blob/main/SECURITY.md). Packaging is MIT
licensed; Docker, OpenSSH, rsync and the other bundled tools keep their own licenses.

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

# Security policy

## Reporting a vulnerability

Report privately, not in a public issue, to `security@lotuswebagency.com`.

Useful in a report: the tag or digest, the CVE or a reproduction, and what an attacker gets.
If you have a fix, a pull request is welcome, but send the report first.

No response-time guarantee is made. A fix ships as a rebuild of the current tags, so
`docker pull` is the upgrade path. Tag lifecycle and rebuild cadence: [SUPPORT.md](SUPPORT.md).

## What is automated

Every build (pull request, merge to `main`, weekly rebuild) runs the shared pipeline in
[LotusWebAgency/docker-images-workflows](https://github.com/LotusWebAgency/docker-images-workflows):

- `tests.sh` runs against the built image. Publishing waits for it.
- An ELF audit of the image fails on setuid or setgid files. Every ELF file in the image belongs to
  a Wolfi package, so the audit reports their hardening findings (several Go binaries, such as
  `docker`, `crane` and `yq`, are not PIE) but does not fail on them.
- A Trivy scan fails the build on any fixable CRITICAL or HIGH finding before an image can be
  published. Two further gates fail on any finding in CISA's Known Exploited Vulnerabilities catalog,
  fixable or not, and on AGPL-licensed packages. Findings accepted rather than fixed are recorded in
  a root `.trivyignore` with a reason and an expiry date; none are accepted today.
- Before the build, a `verify-base` job checks the Cosign signature of the pinned Wolfi base digest
  against Chainguard's release workflow identity.
- Pull requests build, test and scan without publishing. Only a merge to `main` publishes.
- Published digests carry an SBOM, max-mode SLSA provenance and a keyless Cosign signature.

Verify what you pulled:

```sh
# The signing identity is the shared build workflow; the last two flags tie it to this repo's main.
cosign verify \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/LotusWebAgency/docker-images-workflows/\.github/workflows/build-image\.yml@' \
  --certificate-github-workflow-repository LotusWebAgency/docker-images-deploy \
  --certificate-github-workflow-ref refs/heads/main \
  lotuswebagency/deploy:latest
```

The Wolfi base is pinned by digest and refreshed by hand in release passes. The weekly rebuild runs
`apk upgrade` and picks up new Wolfi packages. Every tool floats with the Wolfi packages, so a rebuild
can bring a new docker-cli, rsync or OpenSSH version. Pin an exact version tag or a digest if you need
a fixed one.

## Controls in the image

- No setuid or setgid files; the tests check for them. The image has no host keys of its own: sshd's
  are generated when a sidecar starts, so two containers never share one.
- `sshd` is key-only. Password and keyboard-interactive authentication and root login are off,
  `MaxAuthTries` is 3, and all forwarding (TCP, Unix socket, X11, agent, tunnel) is disabled. The
  tests read the effective configuration with `sshd -T` and try to forward a Unix socket.
- Authorized keys are installed in a root-owned directory outside the session user's home, and root
  changes nothing inside that home. Host key symlinks that leave `/etc/ssh/keys` stop the start.
- The sidecar runs with `--cap-drop ALL` plus `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID`
  and `SYS_CHROOT`, and `no-new-privileges`. The client mode runs with `--read-only --cap-drop ALL`.
  [README](README.md#hardened-run) has the flags.
- Busybox applets for login, networking and namespaces (`nc`, `telnet`, `chroot`, `mount`, `unshare`,
  `nsenter`, `passwd`, `login` and similar) are removed. `ping`, `su` and `setpriv` stay. The tools
  that remain (`curl`, `ssh`, `git`) can open sockets themselves, so this is defense in depth, not a
  boundary.

## Known limits

- **Root and the Docker CLI.** The image runs as root and ships the Docker CLI. A mounted
  `/var/run/docker.sock` is root on the host, and a `DOCKER_HOST` daemon gives the job whatever that
  daemon allows. That is the same trade as `docker:cli`; grant it deliberately.
- **Not covered by automated tests:** builds and compose runs against a real daemon (the tests check
  the CLI, the plugins and `docker compose config`), and the ssh and rsync round trip on
  `linux/arm64`. QEMU cannot run sshd's seccomp sandbox, so the arm64 sidecar is checked only up to
  listening. Treat the arm64 sidecar as unproven until you have run it on arm64 hardware.

## Scope

In scope: anything shipped from this repository and anything in a published
`lotuswebagency/deploy` image.

Out of scope:

- Vulnerabilities in upstream projects that are only packaged here (Docker, OpenSSH, rsync, curl, jq,
  yq, crane, git, bash, Wolfi packages). Report those upstream, and tell us so we can pin or patch
  around them.
- Findings that need an already-compromised host or Docker daemon.
- Your own CI configuration, keys and deploy scripts.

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

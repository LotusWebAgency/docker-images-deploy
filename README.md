# deploy

A CI deploy toolbox on Wolfi: the Docker CLI with buildx and compose, ssh and rsync, curl, jq, yq,
crane, git and bash in one image. It runs as root with a shell as the default command, like
`docker:cli`, so it drops into GitLab CI and GitHub Actions jobs. `deploy sshd` turns the same
image into an SSH/rsync sidecar that gives other containers' volumes key-only SSH access. The session user
gets a shell, so treat a sidecar key as shell access, not just rsync and sftp.
It replaces [`dementev/ssh-rsync`](https://github.com/vdementev/docker-alpine-ssh-rsync).

Docker Hub: [`lotuswebagency/deploy`](https://hub.docker.com/r/lotuswebagency/deploy).
Source: [github.com/LotusWebAgency/docker-images-deploy](https://github.com/LotusWebAgency/docker-images-deploy).
Built on Wolfi, like [`lotuswebagency/php`](https://hub.docker.com/r/lotuswebagency/php).

```yaml
deploy:
  image: lotuswebagency/deploy:29
  script:
    - mkdir -p ~/.ssh && chmod 700 ~/.ssh
    - echo -e "$SSH_PRIVATE_KEY" | tr -d '\r' > ~/.ssh/id_rsa && chmod 600 ~/.ssh/id_rsa
    - echo -e "$SSH_KNOWN_HOSTS" | tr -d '\r' > ~/.ssh/known_hosts && chmod 644 ~/.ssh/known_hosts
    - rsync -avP --delete ./dist/ user@$HOST:/var/www/site/
```

That is GitLab CI. A GitHub Actions container job needs other paths: see [GitHub Actions](#github-actions).
For `SSH_KNOWN_HOSTS`, see [the server's host key](#the-servers-host-key).

## Tags

The version is the docker-cli version, as with `docker:cli`.

| Tag | Contents |
|---|---|
| `latest` | The newest build. Moves on every merge to `main` and on the weekly rebuild. |
| `29` | The newest build on docker-cli 29. |
| `29.10.2` | That exact docker-cli version (example), republished in place while it is current. |

Version tags are read out of the built image (`docker --version`) after the tests, so they name
the docker-cli version that image ran. There are no `-v3` tags: nothing here is compiled.
Platforms: `linux/amd64` and `linux/arm64`.

## What is inside

Every tool is a Wolfi package. Nothing is compiled in this repository.

| Tool | Notes |
|---|---|
| `docker` | The CLI only, no daemon. Point it at a daemon with `DOCKER_HOST` or a mounted socket. A mounted `/var/run/docker.sock` is root on the host. |
| `docker buildx`, `docker compose` | CLI plugins in `/usr/libexec/docker/cli-plugins`. |
| `ssh`, `scp`, `sftp`, `ssh-keyscan`, `ssh-keygen`, `sshd` | OpenSSH client and server. |
| `rsync` | Over ssh, and local copies. |
| `curl`, `jq`, `yq`, `crane`, `git`, `bash` | `yq` is the Go one (mikefarah). `crane` copies and inspects registry images without a daemon. |
| `tzdata`, `ca-certificates` | `TZ=Asia/Bangkok` works; HTTPS verifies. |
| `tini` | PID 1 of `deploy sshd`. |
| `libstdc++` | For the Node.js that the GitHub Actions runner mounts into job containers, so JavaScript actions such as `actions/checkout` run. |
| busybox | `sh`, `su`, `setpriv`, `ping`, `adduser`, `tar`, `find` and the other everyday applets. |

The base is the family's digest-pinned Wolfi image, so the shell is busybox `ash`. Add what you
need with `apk add` in a derived image.

## Use in CI

The image runs as root with `sh` as the default command and `docker-entrypoint.sh` passes any command
through, so every way a CI runner starts a job container works: `sh -c`, `--entrypoint sh`, a script on
stdin, a long-running `-t` container used with `docker exec`. `tests.sh` runs each of them.

### rsync deploy over ssh

`tests.sh` runs the example at the top against a sidecar of this image: the key and the known hosts come
from CI variables, newlines written as they are or as `\n`, and `rsync --delete` mirrors the tree.

### The server's host key

Store the server's host key in the CI variable `SSH_KNOWN_HOSTS`. Get the line once, from a trusted
machine, with `ssh-keyscan -t ed25519 your.host` (add `-p` for another port, and use the name the job
connects to), and compare its fingerprint (`ssh-keygen -lf -`) with the one the server itself reports.
Running `ssh-keyscan` in every job also works, but trusts whatever answers at that moment.

### GitHub Actions

In a container job `HOME` is `/github/home`, but ssh reads the home directory of the user, `/root/.ssh`.
Write the files there by absolute path:

```yaml
jobs:
  deploy:
    runs-on: ubuntu-latest
    container: lotuswebagency/deploy:29
    steps:
      - uses: actions/checkout@v7
      - name: rsync
        env:
          SSH_PRIVATE_KEY: ${{ secrets.SSH_PRIVATE_KEY }}
          SSH_KNOWN_HOSTS: ${{ vars.SSH_KNOWN_HOSTS }}
          HOST: ${{ vars.HOST }}
        run: |
          mkdir -p /root/.ssh && chmod 700 /root/.ssh
          printf '%s\n' "$SSH_PRIVATE_KEY" | tr -d '\r' > /root/.ssh/id_ed25519 && chmod 600 /root/.ssh/id_ed25519
          printf '%s\n' "$SSH_KNOWN_HOSTS" > /root/.ssh/known_hosts
          rsync -avP --delete ./dist/ "user@$HOST:/var/www/site/"
```

### Docker builds

With a Docker-in-Docker service, as with `docker:cli`:

```yaml
build:
  image: lotuswebagency/deploy:29
  services:
    - docker:29-dind
  variables:
    DOCKER_HOST: tcp://docker:2375
    DOCKER_TLS_CERTDIR: ""
  script:
    - docker buildx build --push -t "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA" .
    - docker compose -f compose.prod.yml config --quiet
    - crane digest "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA"
```

`tests.sh` checks that `docker`, `buildx` and `compose` run and that `docker compose config` parses a
file without a daemon. It does not run builds against a daemon.

## SSH/rsync sidecar

`deploy sshd` runs a hardened `sshd` next to your application so that one key pair can rsync into the
application's volume. The user is created at start with the UID and GID you give it, so files written
over rsync belong to the application's user.

```sh
docker run -d \
  -p 2222:22 \
  -e SSH_AUTHORIZED_KEYS="ssh-ed25519 AAAA... user@host" \
  -v app-data:/data \
  lotuswebagency/deploy sshd
```

```sh
rsync -avz -e "ssh -p 2222" ./local-files/ rsync@localhost:/data/
```

| Variable | Default | Description |
|---|---|---|
| `SSH_AUTHORIZED_KEYS` | *(required)* | SSH public keys, one per line |
| `RSYNC_USER` | `rsync` | Username for SSH connections |
| `RSYNC_UID` | `1000` | UID of the created user |
| `RSYNC_GID` | `1000` | GID of the created user |
| `SSH_PORT` | `22` | Port sshd listens on inside the container |

The volume's directory must already be writable by `RSYNC_UID`. The sidecar does not chown it. On every
start it chowns the directory `/home/<RSYNC_USER>` itself, not what is inside it.

Logins are checked against `SSH_AUTHORIZED_KEYS` only, installed in the root-owned
`/etc/ssh/authorized_keys.d`. `~/.ssh/authorized_keys` is not read.

`RSYNC_GID` may name a group that already exists in the image: the user then gets that group as its
primary group. `RSYNC_UID` must be unused; a taken UID stops the start. An `RSYNC_USER` that already
exists in the image needs `RSYNC_UID` and `RSYNC_GID` equal to its own, or the start stops.

The session user has `/bin/sh` and the image's tools (`docker`, `curl`, `git`, `rsync`), inherited from
`ssh-rsync`. `AllowUsers`, key-only auth and disabled forwarding limit who gets in, not what a key can do
once in. Treat every key in `SSH_AUTHORIZED_KEYS` as shell access to the container and its volumes.

### Compose

```yaml
services:
  app:
    image: your-app:latest
    volumes:
      - app-data:/data

  ssh-sidecar:
    image: lotuswebagency/deploy:29
    command: sshd
    ports:
      - "2222:22"
    environment:
      SSH_AUTHORIZED_KEYS: |
        ssh-ed25519 AAAA...key1... user1@host
        ssh-ed25519 AAAA...key2... user2@host
      RSYNC_UID: "1000"
      RSYNC_GID: "1000"
    volumes:
      - app-data:/data
      - ssh-host-keys:/etc/ssh/keys

volumes:
  app-data:
  ssh-host-keys:
```

### Persistent host keys

Host keys are generated on first start (ED25519, RSA 4096 and ECDSA 521). Without persistence, a
recreated container generates new ones and clients see a host key mismatch.

- **Volume at `/etc/ssh/keys`** (above). The entrypoint generates the missing keys there and links
  them into `/etc/ssh`. Keys survive restarts and recreating the container; `tests.sh` checks both.
- **Key files in `/etc/ssh`.** Key files already present in `/etc/ssh` (a bind mount of
  `ssh_host_ed25519_key` and its `.pub`, for instance) are used as they are; only the missing types are
  generated. Combined with a volume at `/etc/ssh/keys`, a type that has a key file in `/etc/ssh` is
  neither generated nor linked into the volume; the other types are.

Keep `/etc/ssh/keys` writable by root only: whoever can write it controls the host keys. A key file
there that is a symlink out of the directory stops the start.

### Hardened run

The sidecar writes `/etc/passwd`, `/etc/ssh` and the user's home at start, so its root file system stays
writable. It runs with all capabilities dropped except the ones it needs:

```sh
docker run -d --cap-drop ALL \
  --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER \
  --cap-add SETUID --cap-add SETGID --cap-add SYS_CHROOT \
  --security-opt no-new-privileges \
  -e SSH_AUTHORIZED_KEYS="..." -v app-data:/data lotuswebagency/deploy sshd
```

`CHOWN` and `FOWNER` set up the user's home, `DAC_OVERRIDE` lets root edit `/etc/shadow` (mode 000) and
write into a key directory that another user owns, and `SETUID`, `SETGID` and `SYS_CHROOT` are sshd's
privilege separation. `tests.sh` runs its sidecars this way.
Docker's default `net.ipv4.ip_unprivileged_port_start=0` is what lets sshd bind port 22 without
`NET_BIND_SERVICE`; set it, or use `SSH_PORT` above 1023, on a daemon that changes it.

The client mode (every other command) needs no capabilities and runs with `--read-only --cap-drop ALL`
plus tmpfs for `/tmp` and `/root`; `tests.sh` runs an rsync over ssh that way.

## Security

- Key-only ssh: password and keyboard-interactive authentication are off, root login is off,
  `MaxAuthTries` is 3, `AllowUsers` lists only the session user, and all forwarding (TCP, Unix socket,
  X11, agent, tunnel) is disabled. sftp is `internal-sftp`. `tests.sh` reads the effective configuration
  with `sshd -T` and tries to forward a Unix socket.
- Root writes the authorized keys outside the session user's home, so nothing the user puts there can
  redirect a write.
- No host keys are baked into the image, so containers never share one.
- No setuid or setgid files. The login, network and namespace busybox applets (`nc`, `telnet`,
  `chroot`, `mount`, `unshare`, `nsenter`, `passwd`, `login` and similar) are removed. `ping` stays
  for CI jobs that call it, and `su` and `setpriv` stay for dropping to another UID.
- The root user and the Docker CLI make this a powerful image: a mounted `/var/run/docker.sock` is root
  on the host. Mount it only where you would give the job root there.

Provenance, signatures and what the pipeline checks: [SECURITY.md](SECURITY.md).

## Coming from dementev/ssh-rsync

`dementev/ssh-rsync` stays available as it is; new work happens in `lotuswebagency/deploy`.

**Used as a CI client** (the "Legacy Use" section of the old README, and every GitLab job calling
`ssh`, `ssh-keyscan`, `rsync` or `ping`): change the image name. The script stays, apart from the tools listed below.

```diff
-  image: dementev/ssh-rsync:latest
+  image: lotuswebagency/deploy:29
```

**Used as a sidecar:** the environment and the ports are the same. Add the command, because the
default command is now a shell:

```diff
-  image: dementev/ssh-rsync:latest
+  image: lotuswebagency/deploy:29
+  command: sshd
```

An existing `command: /entrypoint.sh` keeps working: the image entrypoint runs it under `tini` like
`sshd`.

| | `dementev/ssh-rsync` | `lotuswebagency/deploy` |
|---|---|---|
| Base | Alpine, musl | Wolfi, glibc |
| Default command | the sidecar | `sh` |
| Sidecar | default | `deploy sshd` (same `SSH_AUTHORIZED_KEYS`, `RSYNC_USER`, `RSYNC_UID`, `RSYNC_GID`, `SSH_PORT`; port 22) |
| User | root | root; the sidecar's session user is created from `RSYNC_*` as before |
| Tags | `latest` | `latest`, `<docker-cli major>`, `<version>` |
| Host-key volume | documented at `/etc/ssh/keys`, but the entrypoint wrote the keys to `/etc/ssh`, so the volume stayed empty | `/etc/ssh/keys` holds the keys |
| Added | | `docker` with `buildx` and `compose`, `jq`, `yq`, `crane`, `git`, `bash` |
| Not included | | `pigz`, `lz4`, `zstd`, `nano`, `tree` and Alpine's `coreutils` and `findutils` (busybox applets stand in; `apk add` the rest) |
| Network tools | busybox `wget`, `nc`, `telnet` and `netstat` | removed on purpose; use `curl` (it replaces `wget`), or `apk add` the one you need |
| Archives | `tar` and `gzip` | busybox `tar` and `gzip` applets, not GNU; `apk add tar gzip` for GNU |
| Hardening | | no setuid bits, login and network applets removed, tested with `--read-only --cap-drop ALL` and a capability list for the sidecar |

The sidecar entrypoint is the old one with two portability changes: it reads `/etc/passwd` and
`/etc/group` with `grep` because Wolfi's busybox has no `getent`, and it disables the new account's
password with `sed` on `/etc/shadow` because `usermod` is not installed. It also adds the
`/etc/ssh/keys` handling, an `AllowUsers` line for the session user, a warning when
`SSH_AUTHORIZED_KEYS` holds no usable key, and reuse of an existing group for `RSYNC_GID`. It installs
the keys outside the user's home and refuses an existing `RSYNC_USER` with other IDs.

## Tests

`tests.sh` runs against a built image: `IMAGE=<ref> ./tests.sh`. Sidecars are reached by client
containers that share their network namespace, so no Docker network is created.

| Group | Checks |
|---|---|
| Tools | Each tool's version and a working call; `docker buildx version`, `docker compose version`, `docker compose config`; tzdata and CA bundle; `libstdc++`; the version-command output. |
| Image | Root, default `sh`, exposed port and env defaults, the kit-ref label, no setuid files, no baked host keys, hardened applets. |
| Client mode | Tools, jq, yq, git and a local rsync under `--read-only --cap-drop ALL`. |
| CI usage | `sh -c`, `--entrypoint sh`, a script on stdin, a `-t` container with `docker exec`, `ping`. |
| Sidecar | Starts with `--cap-drop ALL` plus the capability list; an `ssh-keyscan` job syncs a tree; the GitLab CI and GitHub Actions recipes above, the latter with `HOME=/github/home`; Unix-socket forwarding is refused; contents, modes, symlink and empty directory match; every file is owned by `RSYNC_UID:RSYNC_GID`; `--delete`; an untrusted key is rejected; `sshd -T`; sftp; the same sync from a read-only, cap-dropped client; custom user, UID, GID and port; restart; missing keys. |
| Host keys | Generation, a restart, recreating the container with the volume, a new container without it, a key file placed in `/etc/ssh`, symlinks inside and out of the volume. |
| Root writes | Symlinks planted in the user's home are not followed; `~/.ssh` is not read or chowned; an existing user with other IDs stops the start. |
| ELF audit | Runs in CI (`elf-audit: true`), not in `tests.sh`: no setuid or setgid files; the ELF files all belong to Wolfi packages, which the audit reports. |

`TESTS=smoke` is the subset CI runs for `linux/arm64` under QEMU: the tools, image, client-mode, CI
usage and sidecar groups, without the entrypoint-behavior, host-key, root-write and ELF groups. QEMU's user-mode
emulation cannot install sshd's seccomp sandbox, so when the image's architecture differs from the
Docker host's, the sidecar is only checked up to listening and `sshd -T`; no ssh connection is tried.
The ssh and rsync round trip runs on amd64 only.

## Build locally

```sh
docker buildx build --load --network host --build-arg KIT_REF=$(cat kit/KIT_REF) -t deploy:dev .
IMAGE=deploy:dev ./tests.sh
```

A repeat build reuses cached package layers. Add `--no-cache` to pull fresh Wolfi packages.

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

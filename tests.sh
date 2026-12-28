#!/usr/bin/env bash
# Behavior tests for an already-built image; CI runs them before Trivy and publish.
#
#   IMAGE=<ref> ./tests.sh                run everything
#   IMAGE=<ref> TESTS=smoke ./tests.sh    the subset CI runs for linux/arm64 under QEMU
#
# Every container runs with --network none. The sshd sidecar is reached by a client container
# that joins the sidecar's network namespace (--network container:<name>), so no Docker network
# is created and the two talk over the shared loopback. Volumes and containers carry a
# per-run label and are removed on exit.
# The ssh private key is passed as a literal-\n string, as GitLab CI variables carry it, so
# the single-quoted scripts below are expanded inside the container, not here.
# shellcheck disable=SC2016
set -euo pipefail

IMAGE="${IMAGE:?set IMAGE to the image under test}"
TESTS="${TESTS:-all}"
case "$TESTS" in all | smoke) ;; *) echo "TESTS must be all or smoke" >&2; exit 2 ;; esac
LABEL="deploy.tests=$$"
RSYNC_TEST_UID=1234
pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok   - $1"; }
not_ok() { fail=$((fail + 1)); echo "FAIL - $1" >&2; }
check() {
    local name="$1" out
    shift
    if out="$("$@" 2>&1)"; then ok "$name"; else not_ok "$name"; printf '%s\n' "$out" | tail -n 15 | sed 's/^/       /' >&2; fi
}
finish() {
    echo "$pass passed, $fail failed"
    [ "$fail" -eq 0 ]
}
cleanup() {
    docker ps -aq --filter "label=$LABEL" | xargs -r docker rm -f >/dev/null 2>&1 || true
    docker volume ls -q --filter "label=$LABEL" | xargs -r docker volume rm >/dev/null 2>&1 || true
}
trap cleanup EXIT

# run [docker-run-options...] -- command...   (image defaults to $IMAGE; the entrypoint passes commands through)
run() { docker run --rm --init --network none --label "$LABEL" "$@"; }
tool() { run "$IMAGE" "$@"; }
volume() { docker volume create --label "$LABEL" >/dev/null "$1"; }

# --- image contract -------------------------------------------------------------------------

version_command() {
    docker run --rm --network none --entrypoint docker "$IMAGE" --version | sed -E 's/^Docker version ([0-9.]+).*/\1/'
}
docker_version="$(version_command)"

check "version-command prints the docker-cli version ($docker_version)" \
    bash -c '[[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]' _ "$docker_version"

check "docker client" tool sh -c "docker --version | grep -F 'Docker version $docker_version'"
check "docker buildx plugin" tool docker buildx version
check "docker compose plugin" tool docker compose version
check "docker compose parses a file without a daemon" \
    tool sh -c 'printf "name: t\nservices:\n  web:\n    image: nginx:1\n" | docker compose -f - config | grep -F "image: nginx:1"'
check "ssh client, sshd, ssh-keyscan and ssh-keygen" \
    tool sh -c 'ssh -V && command -v sshd ssh-keyscan ssh-keygen scp sftp'
check "rsync" tool sh -c 'rsync --version | head -n 1 | grep -F "rsync  version"'
check "curl" tool sh -c 'curl --version | head -n 1 | grep -F "curl "'
check "jq filters JSON" tool sh -c 'test "$(echo "{\"a\":[1,2]}" | jq -c ".a")" = "[1,2]"'
check "yq filters YAML" tool sh -c 'test "$(printf "a:\n  b: 3\n" | yq ".a.b")" = 3'
check "crane" tool crane version
check "git" tool sh -c 'git --version | grep -F "git version"'
check "bash" tool bash -c 'echo "${BASH_VERSION:?}"'
check "tzdata resolves Asia/Bangkok" tool sh -c 'test "$(TZ=Asia/Bangkok date +%z)" = +0700'
check "ca-certificates bundle is installed" tool sh -c 'test -s /etc/ssl/certs/ca-certificates.crt'
check "tini" tool tini --version
# The GitHub Actions runner mounts its own node into a job container to run JavaScript actions
# (actions/checkout and the rest); that binary loads both libraries.
check "libstdc++ and libgcc_s for the runner's node (JavaScript actions)" \
    tool sh -c 'test -e /usr/lib/libstdc++.so.6 && test -e /usr/lib/libgcc_s.so.1'

check "runs as root with a shell as the default command" bash -c '
    test "$(docker inspect --format "{{json .Config.Cmd}}" "$1")" = "[\"sh\"]" &&
    case "$(docker inspect --format "{{.Config.User}}" "$1")" in "" | 0 | root) ;; *) exit 1 ;; esac &&
    docker run --rm --init --network none "$1" sh -c "test \"\$(id -u)\" = 0"' _ "$IMAGE"
check "exposes port 22 and carries the sidecar env defaults" bash -c '
    docker inspect --format "{{json .Config.ExposedPorts}} {{json .Config.Env}}" "$1" |
    grep -F "22/tcp" | grep -F "RSYNC_UID=1000" | grep -F "RSYNC_USER=rsync" | grep -F "SSH_PORT=22"' _ "$IMAGE"
if [ -f kit/KIT_REF ]; then
    check "kit-ref label matches kit/KIT_REF" bash -c '
        test "$(docker inspect --format "{{index .Config.Labels \"com.lotuswebagency.kit-ref\"}}" "$1")" = "$(cat kit/KIT_REF)"' _ "$IMAGE"
fi
check "no setuid or setgid files" tool sh -c 'test -z "$(find / -xdev -type f -perm /6000)"'
check "no host keys baked into the image" tool sh -c 'test -z "$(ls /etc/ssh/ssh_host_* 2>/dev/null)"'
check "/tmp is empty" tool sh -c 'test -z "$(ls -A /tmp)"'
check "login, network and namespace applets are gone, ping, su, setpriv and adduser stay" tool sh -c '
    for a in nc wget telnet passwd login chroot mount unshare nsenter; do ! command -v "$a" || exit 1; done
    command -v ping su setpriv adduser addgroup'

# --- client mode: read-only root, no capabilities -------------------------------------------

RO_OPTS=(--read-only --cap-drop ALL --security-opt no-new-privileges --tmpfs /tmp --tmpfs /root:mode=700 --tmpfs /work)
check "client mode with --read-only --cap-drop ALL: tools, jq, yq, git and local rsync" \
    run "${RO_OPTS[@]}" "$IMAGE" sh -c '
        set -e
        docker --version && docker buildx version && docker compose version && ssh -V && rsync --version >/dev/null
        mkdir -p /work/src/sub /work/dst && echo data > /work/src/sub/file
        rsync -a /work/src/ /work/dst/ && test "$(cat /work/dst/sub/file)" = data
        echo "{\"k\":\"v\"}" | jq -e ".k == \"v\"" && printf "k: v\n" | yq -e ".k == \"v\""
        cd /work && git init -q repo && cd repo && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init'
check "writes outside tmpfs fail on a read-only root" \
    bash -c '! docker run --rm --init --network none --label "$2" --read-only "$1" sh -c "touch /usr/x"' _ "$IMAGE" "$LABEL"

# --- CI usage: shell entrypoint and sh -c ---------------------------------------------------

check "docker run IMAGE sh -c works" tool sh -c 'echo ok | grep -x ok'
check "--entrypoint sh -c works (runner entrypoint override)" \
    run --entrypoint sh "$IMAGE" -c 'echo ok | grep -x ok'
check "a script on stdin is run by the default shell (runner attach mode)" \
    bash -c 'echo "echo from-stdin; whoami; pwd" | docker run --rm -i --init --network none --label "$2" "$1" | grep -x from-stdin' _ "$IMAGE" "$LABEL"
check "a -t container stays up for docker exec (runner exec mode)" bash -c '
    c="$(docker run -dt --init --network none --label "$2" "$1")" &&
    sleep 1 && docker exec "$c" sh -c "whoami" | grep -x root &&
    docker exec "$c" sh -c "ping -c 1 127.0.0.1 >/dev/null" &&
    docker rm -f "$c" >/dev/null' _ "$IMAGE" "$LABEL"
check "ping, which the CI jobs call, reaches loopback" tool ping -c 1 127.0.0.1

# --- the sshd sidecar -----------------------------------------------------------------------

new_volume() { volume "$1-$$"; echo "$1-$$"; }
KEYS="$(new_volume keys)"
HOSTKEYS="$(new_volume hostkeys)"
DATA="$(new_volume data)"

# Client key pair, plus a key that no sidecar trusts. Host keys are small and pre-made here so
# that the sidecars start quickly; the host-key section below lets the entrypoint make its own.
run -v "$KEYS:/keys" "$IMAGE" sh -c '
    ssh-keygen -q -t ed25519 -N "" -f /keys/id && ssh-keygen -q -t ed25519 -N "" -f /keys/other'
run -v "$HOSTKEYS:/keys" "$IMAGE" sh -c '
    ssh-keygen -q -t ed25519 -N "" -f /keys/ssh_host_ed25519_key &&
    ssh-keygen -q -t rsa -b 2048 -N "" -f /keys/ssh_host_rsa_key &&
    ssh-keygen -q -t ecdsa -b 256 -N "" -f /keys/ssh_host_ecdsa_key'
run -v "$DATA:/data" --entrypoint chown "$IMAGE" "$RSYNC_TEST_UID:$RSYNC_TEST_UID" /data
PUBKEY="$(run -v "$KEYS:/keys:ro" "$IMAGE" cat /keys/id.pub)"
PRIVKEY="$(run -v "$KEYS:/keys:ro" "$IMAGE" cat /keys/id | awk '{printf "%s\\n", $0}')"

# Capabilities the sidecar needs, nothing else: chown and chmod of the user's home (CHOWN, FOWNER),
# editing the mode-000 /etc/shadow and writing a key directory another user owns (DAC_OVERRIDE), the
# privilege-separated session (SETUID, SETGID, SYS_CHROOT).
SIDECAR_OPTS=(--cap-drop ALL --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add SETUID --cap-add SETGID --cap-add SYS_CHROOT --security-opt no-new-privileges)

# wait_listening <container> [n]: waits until sshd has logged its listener n times (default 1)
# on 0.0.0.0, which is once per start; docker restart keeps the logs.
wait_listening() {
    local want="${2:-1}"
    for _ in $(seq 1 240); do
        [ "$(docker logs "$1" 2>&1 | grep -cF 'Server listening on 0.0.0.0')" -ge "$want" ] && return 0
        [ "$(docker inspect --format '{{.State.Running}}' "$1")" = true ] || break
        sleep 1
    done
    docker logs "$1" 2>&1 | tail -n 20 >&2
    return 1
}
# sidecar <name> [docker-run-options...]: starts `deploy sshd` (or $SIDECAR_CMD) and waits until it listens.
sidecar() {
    local name="$1"
    shift
    docker run -d --label "$LABEL" --network none --name "$name" "${SIDECAR_OPTS[@]}" \
        -e SSH_AUTHORIZED_KEYS="$PUBKEY" -e RSYNC_UID="$RSYNC_TEST_UID" -e RSYNC_GID="$RSYNC_TEST_UID" \
        "$@" "$IMAGE" "${SIDECAR_CMD:-sshd}" >/dev/null
    wait_listening "$name"
}
# client <sidecar> [docker-run-options...] <image> <command...>: runs in a client container that
# shares the sidecar's network namespace and carries the private key as a CI variable.
client() {
    local srv="$1"
    shift
    docker run --rm --init --label "$LABEL" --network "container:$srv" -e SSH_PRIVATE_KEY="$PRIVKEY" \
        -v "$KEYS:/keys:ro" "$@"
}
# Shell that trusts the sidecar's host key and picks the test key up as the default identity.
LOGIN='mkdir -p ~/.ssh && cp /keys/id ~/.ssh/id_rsa && ssh-keyscan -t ed25519 -p "${PORT:-22}" 127.0.0.1 >> ~/.ssh/known_hosts 2>/dev/null'

# The README's GitLab CI pattern. $PORT is the sidecar's port.
read -r -d '' CI_SCRIPT <<'SCRIPT' || true
set -e
mkdir -p ~/.ssh && chmod 700 ~/.ssh
echo -e "$SSH_PRIVATE_KEY" | tr -d '\r' > ~/.ssh/id_rsa && chmod 600 ~/.ssh/id_rsa
ssh-keyscan -t rsa -p "$PORT" 127.0.0.1 >> ~/.ssh/known_hosts && chmod 644 ~/.ssh/known_hosts
whoami && pwd
mkdir -p /work/app/assets/css /work/app/empty
i=0; while [ "$i" -lt 25 ]; do echo "file $i" > "/work/app/assets/f$i.txt"; i=$((i + 1)); done
echo "body{}" > /work/app/assets/css/main.css
printf '#!/bin/sh\necho hi\n' > /work/app/run.sh && chmod 750 /work/app/run.sh
ln -s assets/css/main.css /work/app/link
head -c 300000 /dev/zero | tr '\0' 'x' > /work/app/big.bin
rsync -avP --delete -e "ssh -p $PORT" /work/app/ "rsync@127.0.0.1:/data/"
echo ==MANIFEST==
cd /work/app && find . -type f -exec sha256sum {} + | sort -k2
find . -exec stat -c '%a %F %n' {} + | sort
SCRIPT
SERVER_MANIFEST='cd /data && find . -type f -exec sha256sum {} + | sort -k2; find . -exec stat -c "%a %F %n" {} + | sort'

# The README's recipes with the host key pinned in a variable instead of scanned on every job.
read -r -d '' PINNED_GITLAB_SCRIPT <<'SCRIPT' || true
set -e
mkdir -p ~/.ssh && chmod 700 ~/.ssh
echo -e "$SSH_PRIVATE_KEY" | tr -d '\r' > ~/.ssh/id_rsa && chmod 600 ~/.ssh/id_rsa
echo -e "$SSH_KNOWN_HOSTS" | tr -d '\r' > ~/.ssh/known_hosts && chmod 644 ~/.ssh/known_hosts
mkdir -p dist && echo gitlab > dist/index.html
rsync -avP --delete ./dist/ "rsync@$HOST:/data/gitlab/"
SCRIPT
# A GitHub Actions container job: HOME is /github/home, ssh reads the passwd home (/root), secrets
# keep their real newlines and `run:` steps use `sh -e`.
read -r -d '' ACTIONS_SCRIPT <<'SCRIPT' || true
mkdir -p /root/.ssh && chmod 700 /root/.ssh
printf '%s\n' "$SSH_PRIVATE_KEY" | tr -d '\r' > /root/.ssh/id_ed25519 && chmod 600 /root/.ssh/id_ed25519
printf '%s\n' "$SSH_KNOWN_HOSTS" > /root/.ssh/known_hosts
mkdir -p dist && echo actions > dist/index.html
rsync -avP --delete ./dist/ "rsync@$HOST:/data/actions/"
SCRIPT
# known_hosts_line <sidecar>: what `ssh-keyscan` run once from a trusted machine would store.
known_hosts_line() { docker exec "$1" cat /etc/ssh/ssh_host_ed25519_key.pub | awk '{print "127.0.0.1 " $1 " " $2}'; }
t_pinned_gitlab() {
    client dsrv-$$ -e HOST=127.0.0.1 -e SSH_KNOWN_HOSTS="$(known_hosts_line dsrv-$$)" -w /tmp "$IMAGE" sh -c "$PINNED_GITLAB_SCRIPT" &&
        [ "$(docker exec dsrv-$$ cat /data/gitlab/index.html)" = gitlab ]
}
t_actions() {
    client dsrv-$$ -e HOST=127.0.0.1 -e HOME=/github/home -e SSH_KNOWN_HOSTS="$(known_hosts_line dsrv-$$)" \
        -e SSH_PRIVATE_KEY="$(run -v "$KEYS:/keys:ro" "$IMAGE" cat /keys/id)" -w /tmp "$IMAGE" sh -e -c "$ACTIONS_SCRIPT" &&
        [ "$(docker exec dsrv-$$ cat /data/actions/index.html)" = actions ]
}
# check runs these functions inside an `if`, where errexit is off: chain every step with &&.
# Real Unix-socket forwarding attempts in both directions. An agent in the sidecar stands in for any
# socket that the session user can reach.
t_no_unix_forwarding() {
    docker exec -d -u rsync dsrv-$$ ssh-agent -D -a /tmp/agent.sock &&
        sleep 1 &&
        grep -F 'no identities' <<<"$(docker exec -u rsync -e SSH_AUTH_SOCK=/tmp/agent.sock dsrv-$$ ssh-add -l 2>&1)" &&
        client dsrv-$$ "$IMAGE" sh -c "$LOGIN"'
        set -e
        ssh -f -N -E /tmp/ssh.log -o BatchMode=yes -o ExitOnForwardFailure=yes -L /tmp/l.sock:/tmp/agent.sock rsync@127.0.0.1
        out="$(SSH_AUTH_SOCK=/tmp/l.sock ssh-add -l 2>&1)" || true
        echo "local forward answered: $out"
        case "$out" in *"no identities"*) exit 1 ;; esac
        sleep 1
        grep -F "open failed" /tmp/ssh.log
        rc=0
        out="$(ssh -o BatchMode=yes -o ExitOnForwardFailure=yes -R /tmp/r.sock:/tmp/l.sock rsync@127.0.0.1 true 2>&1)" || rc=$?
        echo "remote forward exit $rc: $out"
        test "$rc" != 0 && echo "$out" | grep -F "remote port forwarding failed"'
}
t_server_user() { [ "$(docker exec dsrv-$$ id -u rsync):$(docker exec dsrv-$$ id -g rsync)" = "$RSYNC_TEST_UID:$RSYNC_TEST_UID" ]; }
t_session_uid() { [ "$(client dsrv-$$ "$IMAGE" sh -c "$LOGIN"'; ssh -o BatchMode=yes rsync@127.0.0.1 id -u')" = "$RSYNC_TEST_UID" ]; }
t_owner() { [ "$(docker exec dsrv-$$ sh -c 'find /data -exec stat -c "%u:%g" {} + | sort -u')" = "$RSYNC_TEST_UID:$RSYNC_TEST_UID" ]; }
t_manifest() {
    local want got
    want="$(printf '%s\n' "$client_manifest" | sed '1{/^$/d}')"
    got="$(docker exec dsrv-$$ sh -c "$SERVER_MANIFEST")"
    [ -n "$got" ] && [ "$want" = "$got" ]
}
t_delete() {
    docker exec dsrv-$$ sh -c 'echo stale > /data/stale.txt'
    docker exec dsrv-$$ test -e /data/stale.txt
    client dsrv-$$ "$IMAGE" sh -c "$LOGIN"'; mkdir -p /work/app; rsync -a --delete /work/app/ rsync@127.0.0.1:/data/'
    ! docker exec dsrv-$$ test -e /data/stale.txt
}
# t_untrusted_key [sidecar]
t_untrusted_key() {
    local out
    if out="$(client "${1:-dsrv-$$}" "$IMAGE" sh -c 'mkdir -p ~/.ssh && cp /keys/other ~/.ssh/id_rsa && ssh-keyscan -t ed25519 127.0.0.1 >> ~/.ssh/known_hosts 2>/dev/null
        ssh -o BatchMode=yes -o IdentitiesOnly=yes rsync@127.0.0.1 true' 2>&1)"; then
        return 1
    fi
    grep -qF 'Permission denied (publickey)' <<<"$out"
}
t_sshd_config() {
    local cfg
    cfg="$(docker exec dsrv-$$ sshd -T)"
    grep -qix 'passwordauthentication no' <<<"$cfg" && grep -qix 'kbdinteractiveauthentication no' <<<"$cfg" &&
        grep -qix 'permitrootlogin no' <<<"$cfg" && grep -qix 'allowtcpforwarding no' <<<"$cfg" &&
        grep -qix 'x11forwarding no' <<<"$cfg" && grep -qix 'disableforwarding yes' <<<"$cfg" &&
        grep -qix 'allowusers rsync' <<<"$cfg" && grep -qix 'maxauthtries 3' <<<"$cfg"
}
t_sftp() {
    client dsrv-$$ "$IMAGE" sh -c "$LOGIN"'; echo sftp-ok > /tmp/up.txt
        printf "put /tmp/up.txt /data/up.txt\nls /data\n" | sftp -b - rsync@127.0.0.1 | grep -F up.txt'
    [ "$(docker exec dsrv-$$ cat /data/up.txt)" = sftp-ok ]
}
t_readonly_client() {
    client dsrv-$$ -e PORT=22 --read-only --cap-drop ALL --security-opt no-new-privileges \
        --tmpfs /tmp --tmpfs /root:mode=700 --tmpfs /work "$IMAGE" sh -c "$CI_SCRIPT"
}

if ! sidecar dsrv-$$ -v "$HOSTKEYS:/etc/ssh/keys" -v "$DATA:/data"; then
    not_ok "sidecar starts with cap-drop ALL plus the documented capabilities"
    finish
    exit
fi
ok "sidecar starts with cap-drop ALL plus the documented capabilities"

check "the sidecar user has the requested UID and GID" t_server_user
check "sshd is key-only: no passwords, no root login, no forwarding" t_sshd_config
# QEMU user-mode emulation cannot install the seccomp filter of sshd's privilege-separated
# sandbox (prctl(PR_SET_SECCOMP) fails), so no connection completes on an emulated image.
if [ "$(docker image inspect --format '{{.Architecture}}' "$IMAGE")" != "$(docker version --format '{{.Server.Arch}}')" ]; then
    echo "skip - ssh connections: the image does not match the Docker host architecture (QEMU cannot run sshd's seccomp sandbox)"
    finish
    exit
fi
if ci_out="$(client dsrv-$$ -e PORT=22 "$IMAGE" sh -c "$CI_SCRIPT" 2>&1)"; then
    ok "GitLab CI pattern: key from a variable, ssh-keyscan, rsync -avP --delete"
else
    not_ok "GitLab CI pattern: key from a variable, ssh-keyscan, rsync -avP --delete"
    printf '%s\n' "$ci_out" | tail -n 20 >&2
fi
client_manifest="${ci_out#*==MANIFEST==}"
check "the synced tree matches: contents, modes, symlink and empty directory" t_manifest
check "every synced file is owned by the sidecar UID:GID" t_owner
check "the session runs as the sidecar UID" t_session_uid
check "rsync --delete removes files that left the source" t_delete
check "an untrusted key is rejected" t_untrusted_key
check "sftp works over internal-sftp" t_sftp
check "client mode with --read-only --cap-drop ALL syncs to the sidecar" t_readonly_client
check "GitLab CI recipe with a pinned known_hosts variable" t_pinned_gitlab
check "GitHub Actions recipe under HOME=/github/home" t_actions
check "Unix-socket forwarding is refused, local and remote" t_no_unix_forwarding

if [ "$TESTS" = smoke ]; then
    finish
    exit
fi

# --- entrypoint behavior --------------------------------------------------------------------

t_no_keys() {
    local out
    ! out="$(run "$IMAGE" sshd 2>&1)" && grep -F 'SSH_AUTHORIZED_KEYS environment variable is required' <<<"$out"
}
t_custom_user() {
    [ "$(client dsrv2-$$ -e PORT=2222 "$IMAGE" sh -c "$LOGIN"'; ssh -p 2222 -o BatchMode=yes deployer@127.0.0.1 "id -u; id -g"')" = "2000
2001" ]
}
check "a missing SSH_AUTHORIZED_KEYS stops the sidecar with an error" t_no_keys
if sidecar dsrv2-$$ -e RSYNC_USER=deployer -e RSYNC_UID=2000 -e RSYNC_GID=2001 -e SSH_PORT=2222 -v "$HOSTKEYS:/etc/ssh/keys"; then
    check "RSYNC_USER, RSYNC_UID, RSYNC_GID and SSH_PORT are honored" t_custom_user
    docker restart dsrv2-$$ >/dev/null
    check "the sidecar restarts with its user already created" wait_listening dsrv2-$$ 2
    check "login still works after a restart" t_custom_user
else
    not_ok "RSYNC_USER, RSYNC_UID, RSYNC_GID and SSH_PORT are honored"
fi

# The pre-lotuswebagency way to start the sidecar.
t_legacy_command() { [ "$(client dleg-$$ -e PORT=22 "$IMAGE" sh -c "$LOGIN"'; ssh -o BatchMode=yes rsync@127.0.0.1 id -u')" = "$RSYNC_TEST_UID" ]; }
if SIDECAR_CMD=/entrypoint.sh sidecar dleg-$$ -v "$HOSTKEYS:/etc/ssh/keys"; then
    check "command: /entrypoint.sh still starts the sidecar and accepts a login" t_legacy_command
else
    not_ok "command: /entrypoint.sh still starts the sidecar and accepts a login"
fi

# No RSYNC_UID or RSYNC_GID given: the image defaults (1000) apply.
t_default_ids() {
    [ "$(docker exec ddef-$$ sh -c 'id -u rsync; id -g rsync')" = "1000
1000" ] &&
        [ "$(client ddef-$$ -e PORT=22 "$IMAGE" sh -c "$LOGIN"'; ssh -o BatchMode=yes rsync@127.0.0.1 id -u')" = 1000 ]
}
if docker run -d --label "$LABEL" --network none --name ddef-$$ "${SIDECAR_OPTS[@]}" \
    -e SSH_AUTHORIZED_KEYS="$PUBKEY" -v "$HOSTKEYS:/etc/ssh/keys" "$IMAGE" sshd >/dev/null && wait_listening ddef-$$; then
    check "a sidecar with the default RSYNC_UID and RSYNC_GID (1000) starts and accepts a login" t_default_ids
else
    not_ok "a sidecar with the default RSYNC_UID and RSYNC_GID (1000) starts and accepts a login"
fi

# RSYNC_GID that a group in the image already holds is reused, not a startup failure.
BASE_GID="$(run "$IMAGE" sh -c 'grep -v ":0:" /etc/group | head -n 1 | cut -d: -f3')"
BASE_GROUP="$(run "$IMAGE" sh -c "grep \":${BASE_GID}:\" /etc/group | head -n 1 | cut -d: -f1")"
t_existing_gid() {
    [ "$(docker exec dgid-$$ id -g rsync)" = "$BASE_GID" ] && [ "$(docker exec dgid-$$ id -gn rsync)" = "$BASE_GROUP" ]
}
if [ -n "$BASE_GID" ] && sidecar dgid-$$ -e RSYNC_GID="$BASE_GID" -v "$HOSTKEYS:/etc/ssh/keys"; then
    check "an RSYNC_GID that already exists in the image (${BASE_GID}, ${BASE_GROUP}) is reused" t_existing_gid
else
    not_ok "an RSYNC_GID that already exists in the image (${BASE_GID}, ${BASE_GROUP}) is reused"
fi

# --- host keys ------------------------------------------------------------------------------

# fingerprints <container>: the SHA256 fingerprints of the three host keys sshd serves.
fingerprints() {
    docker exec "$1" sh -c 'for t in ed25519 rsa ecdsa; do ssh-keygen -lf /etc/ssh/ssh_host_${t}_key.pub; done' | awk '{print $2}'
}
t_three_keys() { [ "$(printf '%s\n' "$fp1" | grep -c '^SHA256:')" = 3 ]; }
t_same_keys() { [ "$(fingerprints "$1")" = "$fp1" ]; }
t_other_keys() { [ "$(fingerprints "$1")" != "$fp1" ]; }
t_placed_key() {
    local want
    want="$(run -v "$HOSTKEYS:/keys:ro" "$IMAGE" ssh-keygen -lf /keys/ssh_host_ed25519_key.pub | awk '{print $2}')"
    [ "$(docker exec dpre-$$ ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')" = "$want" ]
}

HK="$(new_volume hk)"
if sidecar dhk-$$ -v "$HK:/etc/ssh/keys"; then
    fp1="$(fingerprints dhk-$$)"
    check "the entrypoint generates all three host key types into the volume" t_three_keys
    docker restart dhk-$$ >/dev/null
    wait_listening dhk-$$ 2 || true
    check "host keys survive a restart" t_same_keys dhk-$$
    docker rm -f dhk-$$ >/dev/null
    if sidecar dhk-$$ -v "$HK:/etc/ssh/keys"; then
        check "host keys survive recreating the container with the same volume" t_same_keys dhk-$$
    else
        not_ok "host keys survive recreating the container with the same volume"
    fi
    docker rm -f dhk-$$ >/dev/null
    if sidecar dhk2-$$; then
        check "without the volume a new container gets new host keys" t_other_keys dhk2-$$
    else
        not_ok "without the volume a new container gets new host keys"
    fi
else
    not_ok "the entrypoint generates all three host key types into the volume"
fi

# A key file already in /etc/ssh (what bind-mounting a key file there does) is kept.
if docker create --label "$LABEL" --network none --name dpre-$$ "${SIDECAR_OPTS[@]}" -e SSH_AUTHORIZED_KEYS="$PUBKEY" "$IMAGE" sshd >/dev/null &&
    run -v "$HOSTKEYS:/keys:ro" --entrypoint tar "$IMAGE" -C /keys -cf - ssh_host_ed25519_key ssh_host_ed25519_key.pub | docker cp - dpre-$$:/etc/ssh/ &&
    docker start dpre-$$ >/dev/null && wait_listening dpre-$$; then
    check "a host key placed in /etc/ssh is used as it is" t_placed_key
else
    not_ok "a host key placed in /etc/ssh is used as it is"
fi

# A key file in /etc/ssh together with a volume at /etc/ssh/keys: the placed type is used as it is
# and left out of the volume; the other types are generated into the volume and linked.
HK3="$(new_volume hk3)"
t_placed_with_volume() {
    local want
    want="$(run -v "$HOSTKEYS:/keys:ro" "$IMAGE" ssh-keygen -lf /keys/ssh_host_ed25519_key.pub | awk '{print $2}')"
    [ "$(docker exec dmix-$$ ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')" = "$want" ] &&
        docker exec dmix-$$ sh -c '! test -L /etc/ssh/ssh_host_ed25519_key && ! test -e /etc/ssh/keys/ssh_host_ed25519_key &&
            test -L /etc/ssh/ssh_host_rsa_key && test -f /etc/ssh/keys/ssh_host_rsa_key && test -f /etc/ssh/keys/ssh_host_ecdsa_key'
}
if docker create --label "$LABEL" --network none --name dmix-$$ "${SIDECAR_OPTS[@]}" -v "$HK3:/etc/ssh/keys" \
    -e SSH_AUTHORIZED_KEYS="$PUBKEY" "$IMAGE" sshd >/dev/null &&
    run -v "$HOSTKEYS:/keys:ro" --entrypoint tar "$IMAGE" -C /keys -cf - ssh_host_ed25519_key ssh_host_ed25519_key.pub | docker cp - dmix-$$:/etc/ssh/ &&
    docker start dmix-$$ >/dev/null && wait_listening dmix-$$; then
    check "a host key placed in /etc/ssh next to a /etc/ssh/keys volume is used and the sidecar keeps running" t_placed_with_volume
else
    not_ok "a host key placed in /etc/ssh next to a /etc/ssh/keys volume is used and the sidecar keeps running"
fi

# --- root writes and the session user -------------------------------------------------------

as_user() { docker exec -u "$RSYNC_TEST_UID:$RSYNC_TEST_UID" "$@"; }
# start_canaries <sidecar>: a sidecar with a root-owned file and directory that must stay as they are.
start_canaries() {
    sidecar "$1" -v "$HOSTKEYS:/etc/ssh/keys" &&
        docker exec "$1" sh -c 'echo untouched > /etc/canary && chmod 640 /etc/canary && mkdir -m 755 /etc/canary.d'
}
# restart_keeps_canaries <sidecar>: after a restart the canaries are unchanged and the key still logs in.
restart_keeps_canaries() {
    local got
    docker restart "$1" >/dev/null &&
        wait_listening "$1" 2 &&
        got="$(docker exec "$1" sh -c 'cat /etc/canary; stat -c "%u %a" /etc/canary /etc/canary.d; ls -A /etc/canary.d')" &&
        printf '%s\n' "$got" &&
        [ "$got" = "untouched
0 640
0 755" ] &&
        [ "$(client "$1" "$IMAGE" sh -c "$LOGIN"'; ssh -o BatchMode=yes rsync@127.0.0.1 id -u')" = "$RSYNC_TEST_UID" ]
}
t_link_file() {
    as_user dlnf-$$ sh -c 'mkdir -p /home/rsync/.ssh && ln -sfn /etc/canary /home/rsync/.ssh/authorized_keys' &&
        restart_keeps_canaries dlnf-$$
}
t_link_dir() {
    as_user dlnd-$$ sh -c 'rm -rf /home/rsync/.ssh && ln -s /etc/canary.d /home/rsync/.ssh' &&
        restart_keeps_canaries dlnd-$$
}
t_home_keys_ignored() {
    run -v "$KEYS:/keys:ro" "$IMAGE" cat /keys/other.pub |
        as_user -i down-$$ sh -c 'mkdir -p /home/rsync/.ssh && cat >> /home/rsync/.ssh/authorized_keys' &&
        t_untrusted_key down-$$
}
# Root owns the home directory only, not what is inside it.
t_home_contents_not_chowned() {
    docker exec down-$$ sh -c 'touch /home/rsync/rootfile' &&
        docker restart down-$$ >/dev/null &&
        wait_listening down-$$ 2 &&
        [ "$(docker exec down-$$ stat -c %u /home/rsync/rootfile /home/rsync | tr '\n' ' ')" = "0 $RSYNC_TEST_UID " ]
}
if start_canaries dlnf-$$; then
    check "a symlinked ~/.ssh/authorized_keys is not written through on restart" t_link_file
else
    not_ok "a symlinked ~/.ssh/authorized_keys is not written through on restart"
fi
if start_canaries dlnd-$$; then
    check "a symlinked ~/.ssh directory is not written or chmodded through on restart" t_link_dir
else
    not_ok "a symlinked ~/.ssh directory is not written or chmodded through on restart"
fi
if sidecar down-$$ -v "$HOSTKEYS:/etc/ssh/keys"; then
    check "the session user cannot add keys through ~/.ssh/authorized_keys" t_home_keys_ignored
    check "a restart does not chown the contents of the home directory" t_home_contents_not_chowned
else
    not_ok "the session user cannot add keys through ~/.ssh/authorized_keys"
fi

# A read-only ~/.ssh of one's own is left alone; SSH_AUTHORIZED_KEYS still decides who logs in.
SSHDIR="$(new_volume sshdir)"
run -v "$KEYS:/keys:ro" -v "$SSHDIR:/ssh" "$IMAGE" cp /keys/other.pub /ssh/authorized_keys
t_mounted_ssh_dir() {
    [ "$(client dmnt-$$ "$IMAGE" sh -c "$LOGIN"'; ssh -o BatchMode=yes rsync@127.0.0.1 id -u')" = "$RSYNC_TEST_UID" ] &&
        t_untrusted_key dmnt-$$ &&
        [ "$(docker exec dmnt-$$ stat -c %u /home/rsync/.ssh/authorized_keys)" = 0 ]
}
if sidecar dmnt-$$ -v "$HOSTKEYS:/etc/ssh/keys" -v "$SSHDIR:/home/rsync/.ssh:ro"; then
    check "a read-only ~/.ssh mount does not stop the sidecar and is not used for login" t_mounted_ssh_dir
else
    not_ok "a read-only ~/.ssh mount does not stop the sidecar and is not used for login"
fi

# start_fails <name> <message> [docker-run-options...]: the sidecar exits non-zero and says why.
start_fails() {
    local name="$1" message="$2"
    shift 2
    docker run -d --label "$LABEL" --network none --name "$name" "${SIDECAR_OPTS[@]}" \
        -e SSH_AUTHORIZED_KEYS="$PUBKEY" "$@" "$IMAGE" sshd >/dev/null
    for _ in $(seq 1 60); do
        [ "$(docker inspect --format '{{.State.Running}}' "$name")" = true ] || break
        sleep 1
    done
    docker logs "$name" 2>&1 | tail -n 20
    case "$(docker inspect --format '{{.State.Running}} {{.State.ExitCode}}' "$name")" in "false 0" | true*) return 1 ;; esac
    grep -qF "$message" <<<"$(docker logs "$name" 2>&1)"
}
check "an existing RSYNC_USER with another UID fails with a clear message" \
    start_fails duid-$$ "user 'nonroot' already exists with UID 65532 and GID 65532" -e RSYNC_USER=nonroot
check "an existing RSYNC_USER with another GID fails with a clear message" \
    start_fails dgidm-$$ "user 'nonroot' already exists with UID 65532 and GID 65532" \
    -e RSYNC_USER=nonroot -e RSYNC_UID=65532 -e RSYNC_GID=1000
t_existing_user() { [ "$(client dnon-$$ "$IMAGE" sh -c "$LOGIN"'; ssh -o BatchMode=yes nonroot@127.0.0.1 id -u')" = 65532 ]; }
if sidecar dnon-$$ -e RSYNC_USER=nonroot -e RSYNC_UID=65532 -e RSYNC_GID=65532 -v "$HOSTKEYS:/etc/ssh/keys"; then
    check "an existing RSYNC_USER with matching UID and GID is used" t_existing_user
else
    not_ok "an existing RSYNC_USER with matching UID and GID is used"
fi

# A key directory that the session user can write: a planted symlink must not turn root's
# ssh-keygen or chmod into a write elsewhere.
HKPUB="$(new_volume hkpub)"
HKPRIV="$(new_volume hkpriv)"
run -v "$HKPUB:/keys" "$IMAGE" ln -s /etc/passwd /keys/ssh_host_ed25519_key.pub
run -v "$HKPRIV:/keys" "$IMAGE" ln -s /etc/planted /keys/ssh_host_ed25519_key
t_hostkey_pub_link() {
    start_fails dhkpub-$$ "is a symlink that leaves /etc/ssh/keys" -v "$HKPUB:/etc/ssh/keys" &&
        docker cp dhkpub-$$:/etc/passwd - | tar -xO | grep '^root:' >/dev/null
}
t_hostkey_priv_link() {
    start_fails dhkpriv-$$ "is a symlink that leaves /etc/ssh/keys" -v "$HKPRIV:/etc/ssh/keys" &&
        ! docker cp dhkpriv-$$:/etc/planted - >/dev/null 2>&1
}
check "a host .pub key symlink that leaves /etc/ssh/keys stops the start" t_hostkey_pub_link
check "a host key symlink that leaves /etc/ssh/keys stops the start" t_hostkey_priv_link

# Links that stay inside the directory are how a Kubernetes secret mount looks.
HKK8S="$(new_volume hkk8s)"
run -v "$HOSTKEYS:/src:ro" -v "$HKK8S:/keys" "$IMAGE" sh -c '
    mkdir /keys/..data && cp -p /src/ssh_host_* /keys/..data/ &&
    for f in /src/ssh_host_*; do ln -s "..data/${f##*/}" "/keys/${f##*/}"; done'
t_k8s_links() {
    local want
    want="$(run -v "$HOSTKEYS:/keys:ro" "$IMAGE" ssh-keygen -lf /keys/ssh_host_ed25519_key.pub | awk '{print $2}')"
    [ "$(docker exec dk8s-$$ ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')" = "$want" ]
}
if sidecar dk8s-$$ -v "$HKK8S:/etc/ssh/keys"; then
    check "host key symlinks inside /etc/ssh/keys are used" t_k8s_links
else
    not_ok "host key symlinks inside /etc/ssh/keys are used"
fi

finish

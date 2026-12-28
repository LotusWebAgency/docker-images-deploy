#!/bin/sh
set -e

# ============================================================
# SSH-Rsync Sidecar Container Entrypoint
# ============================================================

RSYNC_USER="${RSYNC_USER:-rsync}"
RSYNC_UID="${RSYNC_UID:-1000}"
RSYNC_GID="${RSYNC_GID:-1000}"
SSH_PORT="${SSH_PORT:-22}"

# --- Validate required environment ---
if [ -z "${SSH_AUTHORIZED_KEYS}" ]; then
    echo "ERROR: SSH_AUTHORIZED_KEYS environment variable is required."
    echo "Provide one or more SSH public keys (one per line)."
    exit 1
fi

# --- Create group and user ---
# (no getent here: Wolfi's busybox has none, so /etc/group and /etc/passwd are read directly)
# A GID that another group already holds (nonroot, users, ...) is reused as the primary group.
# A UID already taken by another user is not: RSYNC_UID must be free.
# A user that is already there (from the image, or from an earlier start of this container) is not
# created again, so it must have the requested IDs.
if grep -q "^${RSYNC_USER}:" /etc/passwd; then
    user_uid="$(id -u "${RSYNC_USER}")"
    user_gid="$(id -g "${RSYNC_USER}")"
    if ! [ "${user_uid}" -eq "${RSYNC_UID}" ] || ! [ "${user_gid}" -eq "${RSYNC_GID}" ]; then
        echo "ERROR: user '${RSYNC_USER}' already exists with UID ${user_uid} and GID ${user_gid}, not RSYNC_UID=${RSYNC_UID} and RSYNC_GID=${RSYNC_GID}." >&2
        echo "Set RSYNC_UID and RSYNC_GID to match it, or choose another RSYNC_USER." >&2
        exit 1
    fi
fi

RSYNC_GROUP="${RSYNC_USER}"
if ! grep -q "^${RSYNC_USER}:" /etc/group; then
    existing_group="$(sed -n "s/^\([^:]*\):[^:]*:${RSYNC_GID}:.*/\1/p" /etc/group | head -n 1)"
    if [ -n "${existing_group}" ]; then
        echo "GID ${RSYNC_GID} already belongs to group '${existing_group}'; using it for '${RSYNC_USER}'."
        RSYNC_GROUP="${existing_group}"
    else
        echo "Creating group '${RSYNC_USER}' (GID ${RSYNC_GID})..."
        addgroup -g "${RSYNC_GID}" "${RSYNC_USER}"
    fi
fi

if ! grep -q "^${RSYNC_USER}:" /etc/passwd; then
    echo "Creating user '${RSYNC_USER}' (UID ${RSYNC_UID})..."
    adduser -D -u "${RSYNC_UID}" -G "${RSYNC_GROUP}" -h "/home/${RSYNC_USER}" -s /bin/sh "${RSYNC_USER}"
fi

# Set password to disabled (not locked — locked accounts are rejected by sshd)
# '*' means no valid password, but account is not locked (shadow's usermod is not installed)
sed -i "s/^\(${RSYNC_USER}\):[^:]*:/\1:*:/" /etc/shadow || true
if ! grep -q "^${RSYNC_USER}:\*:" /etc/shadow; then
    echo "WARNING: could not set a non-locked, passwordless shadow entry for '${RSYNC_USER}'; sshd may reject logins." >&2
fi

# --- Set up SSH authorized keys ---
# The session user controls everything under its home, so root writes, chowns and chmods nothing
# there: a symlink would redirect it. The home directory itself (it may be a fresh mount) sits in
# root-owned /home and is the one exception; the keys live where only root can write.
if [ -d "/home/${RSYNC_USER}" ]; then
    chown -h "${RSYNC_UID}:${RSYNC_GID}" "/home/${RSYNC_USER}"
fi

AUTH_DIR=/etc/ssh/authorized_keys.d
AUTH_KEYS="${AUTH_DIR}/${RSYNC_USER}"
mkdir -p "${AUTH_DIR}"
echo "${SSH_AUTHORIZED_KEYS}" | tr -d '\r' > "${AUTH_KEYS}"
chmod 755 "${AUTH_DIR}"
chmod 644 "${AUTH_KEYS}"

# ssh-keygen -l prints one line per parseable key (any key type, with or without options)
KEY_COUNT=$(ssh-keygen -l -f "${AUTH_KEYS}" 2>/dev/null | wc -l | tr -d ' ')
if [ "${KEY_COUNT}" -eq 0 ]; then
    echo "WARNING: SSH_AUTHORIZED_KEYS holds no usable public key; nobody will be able to log in." >&2
fi
echo "Installed ${KEY_COUNT} SSH public key(s) for user '${RSYNC_USER}'."

# --- Generate host keys if missing ---
# A volume mounted at /etc/ssh/keys keeps the host keys across containers; sshd reads them
# through symlinks in /etc/ssh. Without it, keys live in /etc/ssh itself. A key file that is
# already in /etc/ssh and is not one of those symlinks (a bind mount, say) is used as it is, and
# that type is neither generated nor linked.
KEY_DIR=/etc/ssh
if [ -d /etc/ssh/keys ]; then
    KEY_DIR=/etc/ssh/keys
fi

host_key() {
    type="$1"
    shift
    name="ssh_host_${type}_key"
    if [ "${KEY_DIR}" != /etc/ssh ] && [ -e "/etc/ssh/${name}" ] && [ ! -L "/etc/ssh/${name}" ]; then
        echo "Using the ${type} host key already in /etc/ssh."
        chmod 600 "/etc/ssh/${name}" 2>/dev/null || true
        return
    fi
    # Whoever can write the key directory could plant a symlink for root to write or chmod
    # through. Links that stay inside it (a Kubernetes secret mount) are fine.
    if [ "${KEY_DIR}" != /etc/ssh ]; then
        for file in "${KEY_DIR}/${name}" "${KEY_DIR}/${name}.pub"; do
            [ -L "${file}" ] || continue
            case "$(readlink -f "${file}")" in
                "$(readlink -f "${KEY_DIR}")"/*) ;;
                *)
                    echo "ERROR: ${file} is a symlink that leaves ${KEY_DIR}; remove it." >&2
                    exit 1
                    ;;
            esac
        done
    fi
    if [ ! -f "${KEY_DIR}/${name}" ]; then
        echo "Generating ${type} host key..."
        ssh-keygen -t "${type}" "$@" -f "${KEY_DIR}/${name}" -N ""
    fi
    # Fix permissions on host keys (in case they were mounted from a volume)
    chmod 600 "${KEY_DIR}/${name}" 2>/dev/null || true
    if [ "${KEY_DIR}" != /etc/ssh ]; then
        ln -sf "${KEY_DIR}/${name}" "/etc/ssh/${name}"
        ln -sf "${KEY_DIR}/${name}.pub" "/etc/ssh/${name}.pub"
    fi
}

host_key ed25519
host_key rsa -b 4096
host_key ecdsa -b 521

# --- Configure SSH port ---
if [ "${SSH_PORT}" != "22" ]; then
    echo "Configuring SSH to listen on port ${SSH_PORT}..."
    sed -i "s/^Port 22$/Port ${SSH_PORT}/" /etc/ssh/sshd_config
fi

# --- Allow only the session user ---
sed -i '/^AllowUsers /d' /etc/ssh/sshd_config
echo "AllowUsers ${RSYNC_USER}" >> /etc/ssh/sshd_config

# --- Ensure runtime directory exists ---
mkdir -p /var/run/sshd

# --- Start sshd ---
echo "Starting sshd on port ${SSH_PORT}..."
echo "User '${RSYNC_USER}' (UID=${RSYNC_UID}, GID=${RSYNC_GID}) is ready for SSH connections."

exec /usr/sbin/sshd -D -e

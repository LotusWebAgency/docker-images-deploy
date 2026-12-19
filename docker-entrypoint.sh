#!/bin/sh
# Image entrypoint. `sshd` starts the ssh-rsync sidecar (/entrypoint.sh) under tini;
# anything else runs as given, so CI runners and `docker run image cmd` work unchanged.
set -e

if [ "${1:-}" = sshd ]; then
    shift
    exec tini -s -- /entrypoint.sh "$@"
fi

[ "$#" -gt 0 ] || set -- sh
exec "$@"

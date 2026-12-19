#!/bin/sh
# Image entrypoint. `sshd` (or the legacy `/entrypoint.sh`) starts the ssh-rsync sidecar (/entrypoint.sh) under tini;
# anything else runs as given, so CI runners and `docker run image cmd` work unchanged.
set -e

if [ "${1:-}" = sshd ] || [ "${1:-}" = /entrypoint.sh ]; then
    shift
    exec tini -s -- /entrypoint.sh "$@"
fi

[ "$#" -gt 0 ] || set -- sh
exec "$@"

# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The Wolfi digest is the family one (kit/wolfi-base.digest), refreshed by hand in release passes;
# CI verifies its Chainguard signature before building on it. `apk upgrade` below still refreshes
# packages on every rebuild.
ARG WOLFI_IMAGE=cgr.dev/chainguard/wolfi-base:latest@sha256:0832f44406b8c9adac5783a829e2cae1daa7a7f32f56e61135f13151995385fc
FROM ${WOLFI_IMAGE}

# Every tool is a Wolfi package; nothing is compiled here. docker-cli-buildx and docker-compose
# install their CLI plugins under /usr/libexec/docker/cli-plugins. openssh-keyscan and
# openssh-keygen are separate Wolfi packages (ssh-keyscan is what the CI pattern needs). libstdc++
# is for the node that the GitHub Actions runner mounts into job containers to run JavaScript actions.
RUN apk upgrade --no-cache \
    && apk add --no-cache \
        bash \
        ca-certificates \
        crane \
        curl \
        docker-cli \
        docker-cli-buildx \
        docker-compose \
        git \
        jq \
        libstdc++ \
        openssh-client \
        openssh-keygen \
        openssh-keyscan \
        openssh-server \
        rsync \
        tini \
        tzdata \
        yq \
    && rm -f /etc/ssh/ssh_host_*

COPY sshd_config /etc/ssh/sshd_config
COPY --chmod=0755 entrypoint.sh /entrypoint.sh
COPY --chmod=0755 docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

# Last: a later apk add recreates the busybox applet links. Kept on purpose: ping (the CI jobs
# this image replaces call it), setpriv (UID drops; su stays by default).
COPY kit/harden.sh /tmp/harden.sh
RUN HARDEN_KEEP_APPLETS="ping ping6 setpriv" sh /tmp/harden.sh

ENV RSYNC_USER=rsync \
    RSYNC_UID=1000 \
    RSYNC_GID=1000 \
    SSH_PORT=22

ARG KIT_REF
LABEL com.lotuswebagency.kit-ref=$KIT_REF

EXPOSE 22
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["sh"]

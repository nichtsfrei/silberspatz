# Allow build scripts to be referenced without being copied into the final image
ARG FEDORA_VERSION=45
ARG VARIANT="latest"

FROM scratch AS ctx
COPY build_files /

FROM quay.io/fedora-ostree-desktops/base-atomic:${FEDORA_VERSION}

COPY system_files/ /
COPY system_files_headless/ /

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    dnf5 install -y NetworkManager-tui policycoreutils-python-utils && \
    dnf5 remove -y firefox nano toolbox flatpak && \
    systemctl enable sshd && \
    semanage fcontext -a -t container_file_t '/etc/traefik(/.*)?' && \
    semanage fcontext -a -t container_file_t '/var/lib/ausgabenzettel(/.*)?' && \
    semanage fcontext -a -t container_file_t '/var/lib/traefik(/.*)?' && \
    semanage fcontext -a -t container_file_t '/var/lib/vaultwarden(/.*)?' && \
    /ctx/finalize
    
RUN bootc container lint

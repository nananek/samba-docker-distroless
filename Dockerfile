# syntax=docker/dockerfile:1.7

# samba-docker-distroless
#
# Debian trixie の Samba から smbd の実行に必要なものだけを集め、
# gcr.io/distroless/base-debian13 に載せる。shell と package manager は含まない。
#
# smbd は 445 番の bind と、共有ユーザーへの setuid のため root で動く。
# イメージ自体は distroless の root variant を使う。

ARG DEBIAN_IMAGE=debian:trixie-slim
ARG DISTROLESS_IMAGE=gcr.io/distroless/base-debian13:latest

FROM ${DEBIAN_IMAGE} AS build

ENV DEBIAN_FRONTEND=noninteractive

# The Debian base image no longer ships /etc/ssl/certs. apt follows the
# deb.debian.org redirect to HTTPS, so seed the public CA bundle before the
# first apt-get. The ca-certificates package then replaces it.
COPY build/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt

RUN set -eux; \
    apt-get \
      -o Acquire::https::Verify-Peer=false \
      -o Acquire::https::Verify-Host=false \
      update; \
    apt-get \
      -o Acquire::https::Verify-Peer=false \
      -o Acquire::https::Verify-Host=false \
      install -y --no-install-recommends \
      ca-certificates \
      dpkg-dev \
      netbase \
      samba \
      samba-common-bin \
      smbclient \
      tini \
      tzdata; \
    rm -rf /var/lib/apt/lists/*

COPY scripts/rootfs.sh /build/rootfs.sh
RUN bash /build/rootfs.sh

FROM ${DISTROLESS_IMAGE}

ARG DEBIAN_IMAGE
ARG DISTROLESS_IMAGE

LABEL org.opencontainers.image.title="samba-distroless" \
      org.opencontainers.image.description="Samba smbd on gcr.io/distroless/base-debian13" \
      org.opencontainers.image.base.name="${DISTROLESS_IMAGE}" \
      org.opencontainers.image.source="https://github.com/nananek/samba-docker-distroless"

COPY --from=build /out/rootfs/ /
COPY rootfs/etc /etc

ENV PATH=/usr/sbin:/usr/bin:/sbin:/bin

STOPSIGNAL SIGTERM
EXPOSE 445
USER 0:0

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/sbin/smbd", "-F", "--no-process-group", "--debug-stdout"]

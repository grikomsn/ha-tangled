# Images are pinned by tag and multi-arch index digest, and the knot source by
# tag and commit; Renovate updates all of them (and `version` in config.yaml
# with the knot tag). Any change here needs a version bump and a CHANGELOG.md
# entry: see RELEASING.md.

FROM docker.io/cloudflare/cloudflared:2026.11.2@sha256:55c7e3e8d89d5e8d20b75a82f3602cbf98e06db406e73e282073cfdc5a9a3af6 AS cloudflared
FROM ghcr.io/jqlang/jq:1.8.2@sha256:b9c68867e5766576263a222e91db3de422d802069c7af70440e667a95344e486 AS jq

# Tangled publishes its knot image only to atcr.io, which refuses anonymous
# pulls, so the knot is built here from the tagged source, the same way as
# Tangled's own knot-docker image. Each architecture builds natively on its
# own runner (see the workflows), so this stage doesn't run under emulation.
FROM docker.io/library/rust:1.99.1-slim-trixie@sha256:f6c4a35d21dbb3c89d7a8d056c193e94fc09037f2b58dd858b09c39a47dd02d7 AS knot
# renovate: datasource=git-tags depName=tangled-core packageName=https://tangled.org/did:plc:j5hmlfdrwkvtxm7cjmu7j2is
ARG KNOT_VERSION=v1.20.1
ARG KNOT_COMMIT=af4f4d69adfc252b6a06cf3394e37ddf6eb4a4e2
ARG KNOT_REPO=https://tangled.org/did:plc:j5hmlfdrwkvtxm7cjmu7j2is
ARG TARGETARCH
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates git build-essential cmake perl pkg-config clang mold \
    && rm -rf /var/lib/apt/lists/*
ENV RUSTFLAGS="-C linker=clang -C link-arg=-fuse-ld=mold"
WORKDIR /src
# The tag must still point at the pinned commit: a moved tag fails the build.
# rust-toolchain.toml is removed so that the pinned Rust image's toolchain
# builds the knot, instead of rustup downloading another one (and the wasm
# target the knot doesn't use) at build time.
# The knot links jemalloc, which by default only runs on the page size of the
# machine it was built on. On arm64 it is built for pages up to 64 KiB, so it
# also runs on kernels with 16 KiB pages (such as some Raspberry Pi 5 ones).
RUN git clone --depth 1 --branch "$KNOT_VERSION" "$KNOT_REPO" . \
    && test "$(git rev-parse HEAD)" = "$KNOT_COMMIT" \
    && rm -f rust-toolchain.toml \
    && if [ "$TARGETARCH" = arm64 ]; then export JEMALLOC_SYS_WITH_LG_PAGE=16; fi \
    && cargo build --locked --release --package knot-server \
    && strip target/release/knot-server \
    && cp target/release/knot-server /knot-server \
    && rm -rf target

# Runtime: Debian slim, like Tangled's own knot image.
FROM docker.io/library/debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd -g 1000 knot \
    && useradd -u 1000 -g 1000 -d /data/knot -M -s /usr/sbin/nologin knot

COPY --from=knot /knot-server /usr/bin/knot-server
COPY --from=cloudflared /usr/local/bin/cloudflared /usr/local/bin/
COPY --from=jq /jq /usr/local/bin/jq
COPY rootfs/ /
RUN chmod 0755 /ha/*.sh

EXPOSE 5555 2222

# Turns the app options into the knot's KNOT_* environment variables, starts
# the optional Cloudflare Tunnel and the stdin command reader, then runs
# knot-server as the unprivileged `knot` user.
ENTRYPOINT ["/ha/run.sh"]

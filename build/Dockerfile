# Packs the runtime tree from upstream's own image into a Synology .spk.
# Build from the repository root; see the `spk` target in the Makefile.

# The Makefile passes both; the defaults only keep `docker build` checks quiet.
ARG UPSTREAM_IMAGE=crosspoint-sync-upstream
ARG NODE_IMAGE=node:26-bookworm-slim

# Built from upstream's unmodified Dockerfile. /app is the runtime tree.
FROM ${UPSTREAM_IMAGE} AS upstream

FROM ${NODE_IMAGE} AS pack
ARG UPSTREAM_COMMIT
ARG SOURCE_DATE_EPOCH
ARG SPK_REV
ARG SERVICE_PORT
ARG NODE_PKG
ARG OS_MIN_VER
ARG SPK_ARCH
ENV UPSTREAM_COMMIT=${UPSTREAM_COMMIT} \
    SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH} \
    SPK_REV=${SPK_REV} \
    SERVICE_PORT=${SERVICE_PORT} \
    NODE_PKG=${NODE_PKG} \
    OS_MIN_VER=${OS_MIN_VER} \
    SPK_ARCH=${SPK_ARCH}
WORKDIR /build
COPY --from=upstream /app /build/app
COPY .work/src/LICENSE /build/upstream/LICENSE
COPY .work/src/app/src-tauri/icons/64x64.png /build/upstream/icon_64.png
COPY [".work/src/app/src-tauri/icons/128x128@2x.png", "/build/upstream/icon_256.png"]
COPY spk /build/spk
COPY build/assemble.sh /build/assemble.sh
RUN sh /build/assemble.sh

FROM scratch AS out
COPY --from=pack /build/out/ /

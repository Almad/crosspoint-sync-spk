# Images for checking a built .spk. Build from the repository root; see the
# `lint`, `test` and `test-upstream` targets in the Makefile.
#
# NODE_IMAGE is the Node.js version the NAS runs (the Makefile passes the pin
# from versions.mk). Debian bookworm carries glibc 2.36, the same as DSM 7.2
# to 7.4.
ARG NODE_IMAGE=node:26-bookworm-slim

# Upstream's own test suite under that Node.js version.
FROM ${NODE_IMAGE} AS upstream-tests
COPY .work/src /src
WORKDIR /src
RUN npm ci --no-audit --no-fund && npm test

# The built .spk plus the lint and lifecycle test scripts.
FROM ${NODE_IMAGE} AS spk-test
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl iproute2 logrotate procps shellcheck \
    && rm -rf /var/lib/apt/lists/*
# Stands in for the user DSM creates for a "run-as: package" package.
RUN useradd --system --no-create-home --shell /usr/sbin/nologin crosspoint-sync
COPY build/lint-spk.sh tests/dsm-sim.sh .work/src/scripts/curl-smoke.sh /test/
COPY dist/ /test/dist/

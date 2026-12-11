# Builds the CrossPoint Sync .spk for Synology DSM 7.
# Needs git, make and Docker on the host; everything else runs in containers.
# Written for GNU Make 3.81 (the one macOS ships).

include versions.mk

DOCKER ?= docker
WORK := .work
SRC := $(WORK)/src
DIST := dist
UPSTREAM_IMAGE := crosspoint-sync-upstream
TEST_IMAGE := crosspoint-sync-spk-test

.PHONY: all spk fetch upstream-image test-image lint test test-upstream check clean distclean

all: spk

# Export the pinned upstream commit into $(SRC).
fetch:
	@sh build/fetch-upstream.sh "$(WORK)" "$(UPSTREAM_REPO)" "$(UPSTREAM_REF)" "$(UPSTREAM_DIR)"

# Upstream's own Dockerfile, unmodified. Its /app is the runtime tree.
upstream-image: fetch
	$(DOCKER) build -t $(UPSTREAM_IMAGE):$$(cat $(WORK)/src.commit) $(SRC)

spk: upstream-image
	rm -rf $(DIST)
	$(DOCKER) build -f build/Dockerfile \
		--build-arg UPSTREAM_IMAGE=$(UPSTREAM_IMAGE):$$(cat $(WORK)/src.commit) \
		--build-arg NODE_IMAGE=$(NODE_IMAGE) \
		--build-arg UPSTREAM_COMMIT=$$(cat $(WORK)/src.commit) \
		--build-arg SOURCE_DATE_EPOCH=$$(cat $(WORK)/src.epoch) \
		--build-arg SPK_REV=$(SPK_REV) \
		--build-arg SERVICE_PORT=$(SERVICE_PORT) \
		--build-arg NODE_PKG=$(NODE_PKG) \
		--build-arg OS_MIN_VER=$(OS_MIN_VER) \
		--build-arg SPK_ARCH=$(SPK_ARCH) \
		--target out --output type=local,dest=$(DIST) .
	@ls -l $(DIST)

# The test image carries the built .spk and the test scripts, so nothing is
# bind-mounted: this works with any Docker daemon, including ones that cannot
# see the host's files.
test-image: fetch
	@ls $(DIST)/*.spk >/dev/null 2>&1 || { echo "no .spk in $(DIST)/: run 'make spk' first" >&2; exit 1; }
	$(DOCKER) build -q -f tests/Dockerfile -t $(TEST_IMAGE) --build-arg NODE_IMAGE=$(NODE_IMAGE) .

# Structural checks on the built .spk, plus shellcheck on its scripts.
lint: test-image
	$(DOCKER) run --rm $(TEST_IMAGE) sh /test/lint-spk.sh /test/dist

# Install, run, upgrade and uninstall the built .spk in a DSM-like layout.
# NET_ADMIN lets the test add a Tailscale-range address to the container.
test: test-image
	$(DOCKER) run --rm --init --cap-add NET_ADMIN $(TEST_IMAGE) \
		bash /test/dsm-sim.sh /test/dist /test/curl-smoke.sh

# Upstream's own test suite under the Node.js version the NAS runs. Upstream
# CI only covers Node 24. Runs as an image build step, so an unchanged
# upstream commit and Node image reuse the cached result.
test-upstream: fetch
	$(DOCKER) build -f tests/Dockerfile --target upstream-tests --output type=cacheonly \
		--build-arg NODE_IMAGE=$(NODE_IMAGE) .

check: spk lint test

clean:
	rm -rf $(DIST)

distclean: clean
	rm -rf $(WORK)

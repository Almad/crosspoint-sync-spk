# Pins and build variables. Override any of them on the make command line,
# e.g. `make spk SPK_REV=2`. Keep comments on their own lines: make keeps
# trailing whitespace in values.

# Upstream source. A full commit SHA keeps builds repeatable; a tag or branch
# name also works but is re-fetched on every build.
UPSTREAM_REPO ?= https://github.com/crosspoint-reader/crosspoint-sync.git
# v0.5.1
UPSTREAM_REF ?= 0abac3eeb94f470b8b9cdeeaa2cb0266f95ff51b

# Optional local checkout to build instead of UPSTREAM_REF (its HEAD commit),
# e.g. `make spk UPSTREAM_DIR=../crosspoint-sync`.
UPSTREAM_DIR ?=

# Package build number, appended to the upstream version (0.5.1-1). Only ever
# increase it: DSM refuses to "upgrade" to a lower version.
SPK_REV ?= 1

# Port the service listens on. Baked into INFO, the firewall service entry and
# the DSM shortcut, so it is not a runtime setting.
SERVICE_PORT ?= 7979

# Synology package that provides Node.js on the NAS, and the matching image
# used here to pack and test.
NODE_PKG ?= Node.js_v26
NODE_IMAGE ?= node:26.13.1-bookworm-slim

# Minimum DSM version (major.minor-build). 7.4-90080 is DSM 7.4.1.
OS_MIN_VER ?= 7.4-90080

# DSM architecture family. x86_64 covers the DS918+ (apollolake) and the
# DS225+ (geminilakenk).
SPK_ARCH ?= x86_64

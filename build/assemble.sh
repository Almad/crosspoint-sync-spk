#!/bin/sh
# Assembles the .spk inside the pack stage of build/Dockerfile.
#
# Inputs under /build: app/ (upstream runtime tree), upstream/ (LICENSE and
# icons), spk/ (this repo's package sources). Output: /build/out/*.spk and
# SHA256SUMS.
set -eu
export LC_ALL=C

: "${UPSTREAM_COMMIT:?}" "${SOURCE_DATE_EPOCH:?}" "${SPK_REV:?}" "${SERVICE_PORT:?}"
: "${NODE_PKG:?}" "${OS_MIN_VER:?}" "${SPK_ARCH:?}"

PKG=crosspoint-sync
B=/build
PAYLOAD=$B/payload
ROOT=$B/spkroot
OUT=$B/out

die() {
    echo "assemble: $*" >&2
    exit 1
}

upstream_version=$(node -p 'require("/build/app/package.json").version')
version="${upstream_version}-${SPK_REV}"
echo "$version" | grep -Eq '^[0-9]+(\.[0-9]+)*-[0-9]+$' \
    || die "version '$version' is not <numbers.and.dots>-<build number>"
echo "$SERVICE_PORT" | grep -Eq '^[0-9]+$' || die "SERVICE_PORT '$SERVICE_PORT' is not a number"
echo "$OS_MIN_VER" | grep -Eq '^[0-9]+\.[0-9]+-[0-9]+$' || die "OS_MIN_VER '$OS_MIN_VER' is not X.Y-Z"

# Substitute the build constants into a template.
render() {
    sed -e "s|@VERSION@|${version}|g" \
        -e "s|@SERVICE_PORT@|${SERVICE_PORT}|g" \
        -e "s|@NODE_PKG@|${NODE_PKG}|g" \
        -e "s|@OS_MIN_VER@|${OS_MIN_VER}|g" \
        -e "s|@SPK_ARCH@|${SPK_ARCH}|g" \
        "$1" > "$2"
    if grep -q '@[A-Z_]*@' "$2"; then
        die "unresolved placeholder in $1: $(grep -o '@[A-Z_]*@' "$2" | sort -u | tr '\n' ' ')"
    fi
}

# Copy a source tree, rendering *.in files (and dropping the suffix).
copy_tree() {
    src=$1
    dst=$2
    (cd "$src" && find . -type d) | while read -r d; do
        mkdir -p "$dst/$d"
    done
    (cd "$src" && find . -type f) | while read -r f; do
        case "$f" in
            *.in) render "$src/$f" "$dst/${f%.in}" ;;
            *) cp "$src/$f" "$dst/$f" ;;
        esac
    done
}

# Same flags for both archives, so equal inputs give byte-identical output.
det_tar() {
    tar --sort=name --mtime="@${SOURCE_DATE_EPOCH}" --owner=0 --group=0 --numeric-owner \
        --format=gnu "$@"
}

rm -rf "$PAYLOAD" "$ROOT" "$OUT"
mkdir -p "$PAYLOAD" "$ROOT" "$OUT"

# --- payload: becomes /var/packages/crosspoint-sync/target on the NAS -------
cp -a "$B/app" "$PAYLOAD/app"
cp "$B/upstream/LICENSE" "$PAYLOAD/app/LICENSE"
copy_tree "$B/spk/target" "$PAYLOAD"
mkdir -p "$PAYLOAD/ui/images"
cp "$B/upstream/icon_256.png" "$PAYLOAD/ui/images/icon_256.png"
cat > "$PAYLOAD/BUILD_INFO" <<EOF
package=${PKG}
version=${version}
upstream_commit=${UPSTREAM_COMMIT}
node_package=${NODE_PKG}
service_port=${SERVICE_PORT}
os_min_ver=${OS_MIN_VER}
arch=${SPK_ARCH}
EOF
chmod -R u=rwX,go=rX "$PAYLOAD"

# Top-level names without a ./ prefix, as the reference packages ship them.
# shellcheck disable=SC2046  # names are fixed and contain no whitespace
det_tar -C "$PAYLOAD" -cf - $(cd "$PAYLOAD" && ls -A) | gzip -n -9 > "$ROOT/package.tgz"

# --- package root ----------------------------------------------------------
copy_tree "$B/spk/scripts" "$ROOT/scripts"
copy_tree "$B/spk/conf" "$ROOT/conf"
copy_tree "$B/spk/WIZARD_UIFILES" "$ROOT/WIZARD_UIFILES"
cp "$B/upstream/icon_64.png" "$ROOT/PACKAGE_ICON.PNG"
cp "$B/upstream/icon_256.png" "$ROOT/PACKAGE_ICON_256.PNG"

render "$B/spk/INFO.in" "$ROOT/INFO"
{
    echo "checksum=\"$(md5sum "$ROOT/package.tgz" | cut -d' ' -f1)\""
    echo "extractsize=\"$(du -sk "$PAYLOAD" | cut -f1)\""
} >> "$ROOT/INFO"

chmod -R u=rwX,go=rX "$ROOT"
chmod 755 "$ROOT"/scripts/*

spk="${PKG}-${version}-${SPK_ARCH}.spk"
# A .spk is a plain tar. INFO first, the rest in a fixed order.
det_tar -C "$ROOT" -cf "$OUT/$spk" \
    INFO package.tgz scripts conf WIZARD_UIFILES PACKAGE_ICON.PNG PACKAGE_ICON_256.PNG
(cd "$OUT" && sha256sum "$spk" > SHA256SUMS)

echo "assemble: built $spk"
cat "$ROOT/INFO"

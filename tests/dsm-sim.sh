#!/usr/bin/env bash
# Exercises a built .spk the way DSM 7 would, inside the test image.
#
# Usage: dsm-sim.sh <dist-dir> <path to upstream scripts/curl-smoke.sh>
#
# Runs as root to lay out /var/packages/<pkg> and /volume1/@app* like DSM
# does, then runs every package script as the unprivileged package user with
# only the environment DSM provides. Node.js is linked at the path of the
# Synology Node.js package named in INFO.
#
# What this cannot show: anything DSM itself does (Package Center, resource
# workers, the firewall, the wizard UI). See the README's on-NAS checklist.
set -euo pipefail

DIST=${1:?usage: dsm-sim.sh <dist-dir> <curl-smoke.sh>}
SMOKE=${2:?usage: dsm-sim.sh <dist-dir> <curl-smoke.sh>}

PKG=crosspoint-sync
VOL=/volume1
TARGET=$VOL/@appstore/$PKG
VAR=$VOL/@appdata/$PKG
TMPD=$VOL/@apptemp/$PKG
ROOT=/var/packages/$PKG
MSG=/tmp/synopkg-message
SPKX=/tmp/spk-extracted
TS_ADDR=100.64.0.10

log() { printf '\n== %s\n' "$*"; }
ok() { printf '   ok: %s\n' "$*"; }
fail() {
    printf '\nFAIL: %s\n' "$*" >&2
    if [[ -s $MSG ]]; then
        printf -- '--- message shown to the user:\n%s\n' "$(cat "$MSG")" >&2
    fi
    if [[ -f $VAR/log/$PKG.log ]]; then
        printf -- '--- last server log lines:\n%s\n' "$(tail -n 20 "$VAR/log/$PKG.log")" >&2
    fi
    exit 1
}

# --- the package under test -------------------------------------------------

spks=("$DIST"/*.spk)
[[ ${#spks[@]} -eq 1 && -f ${spks[0]} ]] || fail "expected exactly one .spk in $DIST (run 'make spk' first)"
rm -rf "$SPKX"
mkdir -p "$SPKX"
tar -xf "${spks[0]}" -C "$SPKX"
info() { sed -n "s/^$1=\"\(.*\)\"\$/\1/p" "$SPKX/INFO"; }
PORT=$(info adminport)
NODE_PATH=/var/packages/$(info install_dep_packages)/target/usr/local/bin/node
REAL_NODE=$(command -v node)
echo "package: ${spks[0]##*/}, port $PORT, node $("$REAL_NODE" --version) at $NODE_PATH"

link_node() {
    mkdir -p "$(dirname "$NODE_PATH")"
    rm -f "$NODE_PATH"
    ln -s "$REAL_NODE" "$NODE_PATH"
}
link_node

# A Tailscale-range address on this container, standing in for tailscale0 in
# TUN mode: a server bound to a wildcard answers on it, one bound to
# 127.0.0.1 does not.
if ip link add tailscale0 type dummy 2>/dev/null; then
    ip addr add "$TS_ADDR/32" dev tailscale0
    ip link set tailscale0 up
    echo "tailscale stand-in: $TS_ADDR on a dummy tailscale0 interface"
elif ip addr add "$TS_ADDR/32" dev eth0 2>/dev/null; then
    echo "tailscale stand-in: $TS_ADDR as an extra address on eth0"
else
    fail "cannot add the test address $TS_ADDR (run the container with --cap-add NET_ADMIN)"
fi
ETH_ADDR=$(ip -4 -o addr show dev eth0 | awk '{print $4}' | cut -d/ -f1 | grep -v "^$TS_ADDR\$" | head -n 1)

# --- what DSM does around the scripts ---------------------------------------

# Fresh volume and package directory, as before a first install.
setup_layout() {
    rm -rf "$VOL" "$ROOT"
    mkdir -p "$TARGET" "$VAR" "$TMPD" "$ROOT"
    chown "$PKG:$PKG" "$TARGET" "$VAR" "$TMPD"
    chmod 755 "$VAR"
    ln -s "$TARGET" "$ROOT/target"
    ln -s "$VAR" "$ROOT/var"
    ln -s "$TMPD" "$ROOT/tmp"
    cp -R "$SPKX/scripts" "$SPKX/conf" "$SPKX/WIZARD_UIFILES" "$SPKX/INFO" "$ROOT/"
}

# Unpack package.tgz into target, owned by the package user.
install_files() {
    rm -rf "${TARGET:?}"/*
    tar -xzf "$SPKX/package.tgz" -C "$TARGET"
    chown -R "$PKG:$PKG" "$TARGET"
}

SHELL_CMD=(sh)
PKGDEST_FORM=$TARGET
OLD_PKGVER=
EXTRA_ENV=()

# pkg_script <status> <script> [args]: run a package script as DSM would.
pkg_script() {
    local status=$1 script=$2
    shift 2
    : > "$MSG"
    chmod 666 "$MSG"
    runuser -u "$PKG" -- env -i \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        SYNOPKG_PKGNAME="$PKG" \
        SYNOPKG_PKGDEST="$PKGDEST_FORM" \
        SYNOPKG_PKGVAR="$ROOT/var" \
        SYNOPKG_PKGTMP="$ROOT/tmp" \
        SYNOPKG_PKG_STATUS="$status" \
        SYNOPKG_OLD_PKGVER="$OLD_PKGVER" \
        SYNOPKG_TEMP_LOGFILE="$MSG" \
        "${EXTRA_ENV[@]}" \
        "${SHELL_CMD[@]}" "$ROOT/scripts/$script" "$@"
}

# The same, with no SYNOPKG_* variables at all: the scripts must fall back to
# the /var/packages/<pkg> paths.
bare_script() {
    local script=$1
    shift
    runuser -u "$PKG" -- env -i PATH=/usr/local/bin:/usr/bin:/bin \
        "${SHELL_CMD[@]}" "$ROOT/scripts/$script" "$@"
}

expect_rc() {
    local want=$1 got=0
    shift
    "$@" || got=$?
    [[ $got -eq $want ]] || fail "expected exit $want but got $got from: $*"
}

# do_install [wizard answers as VAR=value]: preinst, unpack, postinst.
INSTALL_MSG=
do_install() {
    EXTRA_ENV=("$@")
    expect_rc 0 pkg_script INSTALL preinst
    install_files
    expect_rc 0 pkg_script INSTALL postinst
    INSTALL_MSG=$(cat "$MSG")
    EXTRA_ENV=()
}

svc() { pkg_script "${2:-}" start-stop-status "$1"; }

expect_healthy() {
    local body
    body=$(curl -sf -m 5 "$1/healthz") || fail "no answer from $1/healthz"
    [[ $body == *'"status":"ok"'* ]] || fail "unexpected healthz body from $1: $body"
    ok "healthz answers on $1"
}

expect_unreachable() {
    if curl -sf -m 3 "$1/healthz" > /dev/null 2>&1; then
        fail "$1 answered but must not be reachable"
    fi
    ok "no answer on $1, as intended"
}

BASE=http://127.0.0.1:$PORT
SIM_KEY=$(printf '%s' 'sim-password' | md5sum | cut -d' ' -f1)
register_sim_user() {
    curl -sf -m 5 -X POST "$BASE/users/create" -H 'content-type: application/json' \
        -d "{\"username\":\"sim-user\",\"password\":\"$SIM_KEY\"}" > /dev/null \
        || fail "could not register the test account"
}
sim_user_exists() {
    curl -sf -m 5 "$BASE/users/auth" -H 'x-auth-user: sim-user' -H "x-auth-key: $SIM_KEY" \
        | grep -q '"authorized":"OK"'
}

# --- cases ------------------------------------------------------------------

case_direct_mode() {
    log "install with the wizard defaults (direct mode), start, smoke test"
    setup_layout
    do_install wizard_listen_all=true wizard_listen_local=false wizard_gen_key=true

    grep -qx 'LISTEN_ADDRESS=0.0.0.0' "$VAR/config.env" || fail "config.env does not listen on 0.0.0.0"
    grep -qx 'TRUST_PROXY=false' "$VAR/config.env" || fail "config.env trusts a proxy in direct mode"
    grep -Eqx 'TOKEN_ENC_KEY=[0-9a-f]{64}' "$VAR/secret.env" || fail "secret.env has no 64-hex key"
    [[ $(stat -c '%a %U' "$VAR/secret.env") == "600 $PKG" ]] || fail "secret.env is not 0600 and owned by $PKG"
    [[ $(stat -c '%a' "$VAR/data") == 700 ]] || fail "data directory is not 0700"
    [[ $INSTALL_MSG == *"port $PORT"* && $INSTALL_MSG == *"100.64.0.0"* ]] \
        || fail "install message lacks the port or the Tailscale firewall hint: $INSTALL_MSG"
    ok "settings, key and install message"

    # Make the server log every request, so log rotation can be observed.
    echo 'SLOW_REQUEST_MS=0' >> "$VAR/config.env"

    expect_rc 3 svc status
    expect_rc 0 svc start START
    expect_rc 0 svc status
    expect_rc 0 bare_script start-stop-status status
    ok "start, then status 0 (also with no SYNOPKG_* variables)"

    local pid
    pid=$(cat "$VAR/$PKG.pid")
    [[ $(stat -c %U "/proc/$pid") == "$PKG" ]] || fail "the server does not run as $PKG"
    # Read as the package user: root in a container may not read another
    # user's process environment.
    runuser -u "$PKG" -- cat "/proc/$pid/environ" | tr '\0' '\n' > /tmp/server-env
    grep -qx "PORT=$PORT" /tmp/server-env || fail "server PORT is not $PORT"
    grep -qx "DATABASE_PATH=$ROOT/var/data/crosspoint.db" /tmp/server-env || fail "server DATABASE_PATH is wrong"
    grep -qx "WEB_APP_DIR=$PKGDEST_FORM/app/web" /tmp/server-env || fail "server WEB_APP_DIR is wrong"
    grep -qx "TMPDIR=$ROOT/tmp" /tmp/server-env || fail "server TMPDIR is wrong"
    grep -q 'crosspoint-sync listening' "$VAR/log/$PKG.log" || fail "no listening line in the log"
    grep -q '"connectors":"enabled"' "$VAR/log/$PKG.log" || fail "connectors are not enabled despite the key"
    [[ $(stat -c '%a %U' "$VAR/data/crosspoint.db") == "600 $PKG" ]] || fail "database is not 0600 and owned by $PKG"
    ok "runs as $PKG with the package's port and paths"

    expect_healthy "$BASE"
    expect_healthy "http://$ETH_ADDR:$PORT"
    expect_healthy "http://$TS_ADDR:$PORT"
    [[ $(curl -s -m 5 -o /dev/null -w '%{http_code}' "$BASE/app/") == 200 ]] || fail "the web app is not served at /app/"
    ok "web app served at /app/"

    if ! bash "$SMOKE" "$BASE" > /tmp/smoke.log 2>&1; then
        cat /tmp/smoke.log >&2
        fail "upstream's curl-smoke.sh failed"
    fi
    ok "upstream curl-smoke.sh passed"
    register_sim_user
}

case_logrotate() {
    log "log rotation with the shipped logrotate config, server running"
    local logf=$VAR/log/$PKG.log before after
    # DSM's syslog-config worker installs a root-owned copy of this file.
    install -m 644 -o root -g root "$TARGET/conf/logrotate.conf" /tmp/logrotate.conf
    rm -f /tmp/logrotate.state
    if ! logrotate -d -s /tmp/logrotate.state /tmp/logrotate.conf > /tmp/logrotate-debug.log 2>&1 \
        || grep -qi 'error' /tmp/logrotate-debug.log; then
        cat /tmp/logrotate-debug.log >&2
        fail "logrotate rejected the config"
    fi
    before=$(stat -c %s "$logf")
    [[ $before -gt 0 ]] || fail "the log is empty before rotation"
    logrotate -f -s /tmp/logrotate.state /tmp/logrotate.conf || fail "logrotate -f failed"
    [[ -f $logf.1.gz ]] || fail "no rotated copy $logf.1.gz"
    [[ $(stat -c '%a %U' "$logf.1.gz") == "600 $PKG" ]] || fail "rotated copy is not 0600 and owned by $PKG"
    # The server still holds the file open in append mode: a new line must
    # land at the start of the truncated file, not at the old offset.
    curl -sf -m 5 "$BASE/healthz" > /dev/null
    sleep 1
    after=$(stat -c %s "$logf")
    [[ $after -gt 0 && $after -lt $before ]] \
        || fail "server did not keep logging into the truncated log (size $after, was $before)"
    ok "rotated to .1.gz (owner and mode kept); server keeps logging"
}

case_stop_and_crash() {
    log "stop, and recovery after the server is killed"
    expect_rc 0 svc stop STOP
    expect_rc 3 svc status
    [[ ! -e $VAR/$PKG.pid ]] || fail "PID file left behind after stop"
    expect_unreachable "$BASE"
    [[ ! -e $VAR/data/crosspoint.db-wal ]] || fail "WAL file left behind: the database was not closed cleanly"
    ok "stop: status 3, PID file removed, database closed cleanly"

    expect_rc 0 svc start START
    kill -9 "$(cat "$VAR/$PKG.pid")"
    sleep 1
    expect_rc 3 svc status
    expect_rc 0 svc start START
    expect_rc 0 svc status
    sim_user_exists || fail "the test account is gone after a crash"
    ok "kill -9: status 3, start recovers, data intact"
}

case_startup_failure() {
    log "a server that cannot start is reported, not left as 'running'"
    expect_rc 0 svc stop STOP
    chmod 000 "$VAR/data"
    expect_rc 1 svc start START
    [[ $(cat "$MSG") == *"exited during startup"* ]] || fail "no startup-failure message: $(cat "$MSG")"
    [[ ! -e $VAR/$PKG.pid ]] || fail "PID file left behind after a failed start"
    expect_rc 3 svc status
    chmod 700 "$VAR/data"
    expect_rc 0 svc start START
    ok "start fails with a message and the log tail; next start works"
}

case_upgrade() {
    log "upgrade: DSM's script order, data kept, database backed up"
    local cfg sec
    cfg=$(md5sum < "$VAR/config.env")
    sec=$(md5sum < "$VAR/secret.env")

    OLD_PKGVER=0.0.1-1
    # An uninstall answer must have no effect while the status is UPGRADE.
    EXTRA_ENV=(wizard_delete_data=true)
    expect_rc 0 svc stop UPGRADE
    expect_rc 0 pkg_script UPGRADE preupgrade
    expect_rc 0 pkg_script UPGRADE preuninst
    expect_rc 0 pkg_script UPGRADE postuninst
    install_files
    expect_rc 0 pkg_script UPGRADE preinst
    expect_rc 0 pkg_script UPGRADE postinst
    [[ ! -s $MSG ]] || fail "postinst showed a message during an upgrade: $(cat "$MSG")"
    expect_rc 0 pkg_script UPGRADE postupgrade
    EXTRA_ENV=()
    expect_rc 0 svc start START

    [[ $(md5sum < "$VAR/config.env") == "$cfg" ]] || fail "config.env changed during the upgrade"
    [[ $(md5sum < "$VAR/secret.env") == "$sec" ]] || fail "secret.env changed during the upgrade"
    sim_user_exists || fail "the test account is gone after the upgrade"
    local backups=("$VAR"/backup/crosspoint-*-0.0.1-1.db)
    [[ -f ${backups[0]} ]] || fail "no database backup from the upgrade"
    [[ $(stat -c '%a %U' "${backups[0]}") == "600 $PKG" ]] || fail "backup is not 0600 and owned by $PKG"
    ok "settings, key and data unchanged; backup ${backups[0]##*/}"

    local v
    for v in 0.0.2-1 0.0.3-1 0.0.4-1; do
        OLD_PKGVER=$v
        expect_rc 0 pkg_script UPGRADE preupgrade
    done
    OLD_PKGVER=
    backups=("$VAR"/backup/crosspoint-*.db)
    [[ ${#backups[@]} -eq 3 ]] || fail "expected 3 backups after pruning, found ${#backups[@]}"
    [[ ! -e $(echo "$VAR"/backup/crosspoint-*-0.0.1-1.db) ]] || fail "the oldest backup was not pruned"
    ok "only the three newest backups are kept"
}

case_uninstall() {
    log "uninstall: data kept unless the wizard box is ticked"
    expect_rc 0 svc stop UNINSTALL

    EXTRA_ENV=(wizard_delete_data=false)
    expect_rc 0 pkg_script UNINSTALL preuninst
    expect_rc 0 pkg_script UNINSTALL postuninst
    [[ -f $VAR/data/crosspoint.db && -f $VAR/config.env && -f $VAR/secret.env ]] \
        || fail "uninstall deleted data although the box was not ticked"
    ok "box not ticked: data kept"

    EXTRA_ENV=(wizard_delete_data=true)
    expect_rc 0 pkg_script UPGRADE postuninst
    [[ -f $VAR/data/crosspoint.db ]] || fail "data deleted while the status was UPGRADE"
    ok "box ticked but status UPGRADE: data kept"

    expect_rc 0 pkg_script UNINSTALL postuninst
    [[ -d $VAR && -z $(ls -A "$VAR") ]] || fail "data not deleted although the box was ticked: $(ls -A "$VAR")"
    EXTRA_ENV=()
    ok "box ticked, status UNINSTALL: data directory emptied"
}

case_proxy_mode() {
    log "install in reverse-proxy mode, without a connector key"
    setup_layout
    do_install wizard_listen_all=false wizard_listen_local=true wizard_gen_key=false
    grep -qx 'LISTEN_ADDRESS=127.0.0.1' "$VAR/config.env" || fail "config.env does not listen on 127.0.0.1"
    grep -qx 'TRUST_PROXY=true' "$VAR/config.env" || fail "config.env does not trust the proxy"
    [[ ! -e $VAR/secret.env ]] || fail "a key was generated although the box was not ticked"
    [[ $INSTALL_MSG == *"127.0.0.1:$PORT"* ]] || fail "install message does not describe proxy mode: $INSTALL_MSG"
    expect_rc 0 svc start START
    expect_healthy "$BASE"
    expect_unreachable "http://$ETH_ADDR:$PORT"
    expect_unreachable "http://$TS_ADDR:$PORT"
    grep -q 'disabled (no TOKEN_ENC_KEY)' "$VAR/log/$PKG.log" || fail "connectors are not reported as disabled"
    expect_rc 0 svc stop STOP
    ok "listens on loopback only; connectors disabled"
}

case_no_wizard() {
    log "install with no wizard answers at all (command-line install)"
    setup_layout
    do_install
    grep -qx 'LISTEN_ADDRESS=0.0.0.0' "$VAR/config.env" || fail "default is not direct mode"
    grep -qx 'TRUST_PROXY=false' "$VAR/config.env" || fail "default trusts a proxy"
    grep -Eqx 'TOKEN_ENC_KEY=[0-9a-f]{64}' "$VAR/secret.env" || fail "no key generated by default"
    ok "defaults to direct mode with a key"
}

case_reinstall_over_kept_data() {
    log "reinstall over kept data: settings win over the wizard"
    setup_layout
    install -d -m 700 -o "$PKG" -g "$PKG" "$VAR/data"
    printf 'LISTEN_ADDRESS=127.0.0.1\nTRUST_PROXY=true\n# kept\n' > "$VAR/config.env"
    : > "$VAR/data/crosspoint.db"
    chown "$PKG:$PKG" "$VAR/config.env" "$VAR/data/crosspoint.db"
    do_install wizard_listen_all=true wizard_listen_local=false wizard_gen_key=true
    grep -qx '# kept' "$VAR/config.env" || fail "existing config.env was overwritten"
    grep -qx 'LISTEN_ADDRESS=127.0.0.1' "$VAR/config.env" || fail "existing listen address was changed"
    [[ $INSTALL_MSG == *"were kept"* ]] || fail "no notice that the settings were kept: $INSTALL_MSG"
    [[ ! -e $VAR/secret.env ]] || fail "a key was generated for an existing database"
    ok "config kept, notice shown, no new key for an existing database"
}

case_node_probe() {
    log "unusable or missing Node.js"
    setup_layout
    local code
    for code in 42 43; do
        rm -f "$NODE_PATH"
        printf '#!/bin/sh\nexit %s\n' "$code" > "$NODE_PATH"
        chmod 755 "$NODE_PATH"
        expect_rc 1 pkg_script INSTALL preinst
        case $code in
            42) [[ $(cat "$MSG") == *"22.13"* ]] || fail "no version message: $(cat "$MSG")" ;;
            43) [[ $(cat "$MSG") == *"SQLite"* ]] || fail "no SQLite message: $(cat "$MSG")" ;;
        esac
    done
    ok "preinst refuses a too-old Node.js and one without node:sqlite, with a message"

    rm -f "$NODE_PATH"
    expect_rc 0 pkg_script INSTALL preinst
    install_files
    expect_rc 0 pkg_script INSTALL postinst
    expect_rc 1 svc start START
    [[ $(cat "$MSG") == *"was not found"* ]] || fail "no missing-Node message: $(cat "$MSG")"
    expect_rc 3 svc status
    link_node
    ok "missing Node.js: install proceeds, start fails with a message"
}

run_all() {
    case_direct_mode
    case_logrotate
    case_stop_and_crash
    case_startup_failure
    case_upgrade
    case_uninstall
    case_proxy_mode
    case_no_wizard
    case_reinstall_over_kept_data
    case_node_probe
}

printf '\n######## scripts under dash, SYNOPKG_PKGDEST as the real path\n'
SHELL_CMD=(sh)
PKGDEST_FORM=$TARGET
run_all

printf '\n######## scripts under bash --posix, SYNOPKG_PKGDEST as the symlink\n'
SHELL_CMD=(bash --posix)
PKGDEST_FORM=$ROOT/target
run_all

printf '\nALL PACKAGE TESTS PASSED\n'

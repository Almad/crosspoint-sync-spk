#!/bin/sh
# Structural lint of a built .spk. Runs in the test image (needs node, tar,
# md5sum, shellcheck).
#
# Usage: lint-spk.sh <dist-dir>
#
# Catches the mistakes that would only show up as a failed install or a
# package that will not start on the NAS.
set -eu

dist=${1:?usage: lint-spk.sh <dist-dir>}

set -- "$dist"/*.spk
if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
    echo "lint: expected exactly one .spk in $dist (run 'make spk' first)" >&2
    exit 1
fi
spk=$1

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/spk" "$tmp/payload"

fail() {
    echo "lint: FAIL: $*" >&2
    exit 1
}

echo "lint: $spk"

# A .spk is a plain tar, not a compressed one.
magic=$(od -An -tx1 -N2 "$spk" | tr -d ' ')
[ "$magic" != "1f8b" ] || fail "the .spk is gzip-compressed; it must be a plain tar"

if tar -tf "$spk" | grep -Eq '^/|(^|/)\.\.(/|$)'; then
    fail "absolute or .. path in the .spk"
fi
tar -xf "$spk" -C "$tmp/spk"

[ "$(tar -tf "$spk" | head -n 1)" = "INFO" ] || fail "INFO is not the first member"

for member in INFO package.tgz PACKAGE_ICON.PNG PACKAGE_ICON_256.PNG \
    conf/privilege conf/resource \
    WIZARD_UIFILES/install_uifile WIZARD_UIFILES/uninstall_uifile \
    scripts/common scripts/preinst scripts/postinst scripts/preuninst scripts/postuninst \
    scripts/preupgrade scripts/postupgrade scripts/start-stop-status; do
    [ -f "$tmp/spk/$member" ] || fail "missing member: $member"
done

if tar -tzf "$tmp/spk/package.tgz" | grep -Eq '^/|(^|/)\.\.(/|$)'; then
    fail "absolute or .. path in package.tgz"
fi
tar -xzf "$tmp/spk/package.tgz" -C "$tmp/payload"

# INFO: every line is key="value", and the checksum matches the payload.
if grep -Evq '^[a-z_0-9]+="[^"]*"$' "$tmp/spk/INFO"; then
    fail "INFO has a line that is not key=\"value\": $(grep -Ev '^[a-z_0-9]+="[^"]*"$' "$tmp/spk/INFO" | head -n 1)"
fi
info() {
    sed -n "s/^$1=\"\(.*\)\"\$/\1/p" "$tmp/spk/INFO"
}
for key in package version os_min_ver description arch maintainer; do
    [ -n "$(info "$key")" ] || fail "INFO is missing required field: $key"
done
[ "$(info package)" = "crosspoint-sync" ] || fail "unexpected package name: $(info package)"
info version | grep -Eq '^[0-9]+(\.[0-9]+)*-[0-9]+$' || fail "bad version: $(info version)"
info os_min_ver | grep -Eq '^[0-9]+\.[0-9]+-[0-9]+$' || fail "bad os_min_ver: $(info os_min_ver)"
info adminport | grep -Eq '^[0-9]+$' || fail "bad adminport: $(info adminport)"
[ -n "$(info install_dep_packages)" ] || fail "INFO has no install_dep_packages (the Node.js dependency)"
[ "$(info checksum)" = "$(md5sum "$tmp/spk/package.tgz" | cut -d' ' -f1)" ] \
    || fail "INFO checksum does not match package.tgz"
case "$(basename "$spk")" in
    "crosspoint-sync-$(info version)-$(info arch).spk") ;;
    *) fail "file name does not match INFO version/arch" ;;
esac

# Lifecycle scripts: executable, POSIX sh, and clean under shellcheck.
for script in preinst postinst preuninst postuninst preupgrade postupgrade start-stop-status; do
    path="$tmp/spk/scripts/$script"
    [ -x "$path" ] || fail "scripts/$script is not executable"
    [ "$(head -n 1 "$path")" = "#!/bin/sh" ] || fail "scripts/$script does not start with #!/bin/sh"
    sh -n "$path" || fail "scripts/$script has a syntax error"
done
sh -n "$tmp/spk/scripts/common" || fail "scripts/common has a syntax error"
if grep -q '@[A-Z_]*@' "$tmp/spk/scripts/common"; then
    fail "scripts/common has an unrendered placeholder"
fi
(cd "$tmp/spk/scripts" && shellcheck -s sh -x \
    common preinst postinst preuninst postuninst preupgrade postupgrade start-stop-status) \
    || fail "shellcheck reported problems"

# Everything that is easier to check with a JSON parser and a file walker.
SPK_DIR="$tmp/spk" PAYLOAD_DIR="$tmp/payload" ADMINPORT="$(info adminport)" \
    DSMAPPNAME="$(info dsmappname)" DSMUIDIR="$(info dsmuidir)" NODE_DEP="$(info install_dep_packages)" \
    node - <<'EOF' || fail "structure checks failed"
const fs = require('node:fs');
const path = require('node:path');
const { SPK_DIR, PAYLOAD_DIR, ADMINPORT, DSMAPPNAME, DSMUIDIR, NODE_DEP } = process.env;

const problems = [];
const check = (ok, message) => { if (!ok) problems.push(message); };
const readJson = (file) => {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); }
  catch (e) { problems.push(`${file}: not valid JSON (${e.message})`); return null; }
};
const inPayload = (rel) => fs.existsSync(path.join(PAYLOAD_DIR, rel));

// conf/privilege: the package must run unprivileged.
const privilege = readJson(path.join(SPK_DIR, 'conf/privilege'));
check(privilege?.defaults?.['run-as'] === 'package', 'conf/privilege: defaults.run-as must be "package"');

// conf/resource: every file a worker references must be in the payload. A
// missing one makes DSM refuse to start the package.
const resource = readJson(path.join(SPK_DIR, 'conf/resource'));
const scFile = resource?.['port-config']?.['protocol-file'];
const rotateFile = resource?.['syslog-config']?.['logrotate-relpath'];
check(scFile && inPayload(scFile), `conf/resource: port-config protocol-file "${scFile}" is not in package.tgz`);
check(rotateFile && inPayload(rotateFile), `conf/resource: logrotate-relpath "${rotateFile}" is not in package.tgz`);

// The port must agree everywhere it is written down.
if (scFile && inPayload(scFile)) {
  const sc = fs.readFileSync(path.join(PAYLOAD_DIR, scFile), 'utf8');
  check(sc.includes(`dst.ports="${ADMINPORT}/tcp"`), `${scFile}: dst.ports does not match adminport ${ADMINPORT}`);
  check(/^\[crosspoint-sync\]$/m.test(sc), `${scFile}: missing [crosspoint-sync] section`);
}
const common = fs.readFileSync(path.join(SPK_DIR, 'scripts/common'), 'utf8');
check(common.includes(`PORT="${ADMINPORT}"`), `scripts/common: PORT does not match adminport ${ADMINPORT}`);
check(common.includes(`NODE_PKG_NAME="${NODE_DEP}"`), `scripts/common: Node package does not match install_dep_packages ${NODE_DEP}`);

if (rotateFile && inPayload(rotateFile)) {
  const rotate = fs.readFileSync(path.join(PAYLOAD_DIR, rotateFile), 'utf8');
  check(rotate.includes('/var/packages/crosspoint-sync/var/log/crosspoint-sync.log'), `${rotateFile}: does not name the server log`);
  check(/^\s*copytruncate\s*$/m.test(rotate), `${rotateFile}: copytruncate is required (the server keeps the log open)`);
}

// DSM shortcut.
const ui = readJson(path.join(PAYLOAD_DIR, DSMUIDIR, 'config'));
const shortcut = ui?.['.url']?.[DSMAPPNAME];
check(shortcut, `${DSMUIDIR}/config: no .url entry named after dsmappname "${DSMAPPNAME}"`);
if (shortcut) {
  check(String(shortcut.port) === ADMINPORT, `${DSMUIDIR}/config: port does not match adminport ${ADMINPORT}`);
  check(inPayload(path.join(DSMUIDIR, shortcut.icon)), `${DSMUIDIR}/config: icon "${shortcut.icon}" is not in package.tgz`);
}

// Wizards: classic step/items format, and the keys the scripts read.
const wizardKeys = (file) => {
  const steps = readJson(path.join(SPK_DIR, 'WIZARD_UIFILES', file));
  const keys = [];
  check(Array.isArray(steps) && steps.length > 0, `${file}: must be a non-empty array of steps`);
  for (const step of Array.isArray(steps) ? steps : []) {
    check(typeof step.step_title === 'string' && Array.isArray(step.items), `${file}: a step needs step_title and items`);
    for (const item of step.items ?? []) {
      check(typeof item.desc === 'string' || Array.isArray(item.subitems), `${file}: an item needs desc or subitems`);
      if (item.subitems) {
        check(['singleselect', 'multiselect', 'textfield', 'password', 'combobox'].includes(item.type), `${file}: unknown item type "${item.type}"`);
        for (const sub of item.subitems) keys.push(sub.key);
      }
    }
  }
  return keys;
};
const installKeys = wizardKeys('install_uifile');
const uninstallKeys = wizardKeys('uninstall_uifile');
for (const key of ['wizard_listen_all', 'wizard_listen_local', 'wizard_gen_key']) {
  check(installKeys.includes(key), `install_uifile: missing key ${key}`);
}
check(uninstallKeys.includes('wizard_delete_data'), 'uninstall_uifile: missing key wizard_delete_data');
const installText = fs.readFileSync(path.join(SPK_DIR, 'WIZARD_UIFILES/install_uifile'), 'utf8');
check(!/@[A-Z_]+@/.test(installText), 'install_uifile: unrendered placeholder');
check(installText.includes(ADMINPORT), `install_uifile: does not mention port ${ADMINPORT}`);

// Icons: DSM 7 wants 64x64 and 256x256 PNGs.
const pngSize = (file) => {
  const b = fs.readFileSync(file);
  if (b.readUInt32BE(0) !== 0x89504e47) return null;
  return `${b.readUInt32BE(16)}x${b.readUInt32BE(20)}`;
};
check(pngSize(path.join(SPK_DIR, 'PACKAGE_ICON.PNG')) === '64x64', 'PACKAGE_ICON.PNG must be a 64x64 PNG');
check(pngSize(path.join(SPK_DIR, 'PACKAGE_ICON_256.PNG')) === '256x256', 'PACKAGE_ICON_256.PNG must be a 256x256 PNG');

// The runtime tree the server needs next to dist/.
for (const rel of ['app/dist/index.js', 'app/package.json', 'app/node_modules/hono/package.json',
  'app/migrations', 'app/assets/fonts', 'app/extension/manifest.json', 'app/web/index.html',
  'app/LICENSE', 'share/config.env.default', 'BUILD_INFO']) {
  check(inPayload(rel), `package.tgz: missing ${rel}`);
}
const config = inPayload('share/config.env.default') ? fs.readFileSync(path.join(PAYLOAD_DIR, 'share/config.env.default'), 'utf8') : '';
check(/^LISTEN_ADDRESS=0\.0\.0\.0$/m.test(config), 'config.env.default: LISTEN_ADDRESS=0.0.0.0 line is required (postinst rewrites it)');
check(/^TRUST_PROXY=false$/m.test(config), 'config.env.default: TRUST_PROXY=false line is required (postinst rewrites it)');

// The payload must stay architecture-independent: it is built on whatever
// machine runs the build and runs on Synology's Node.js. A native addon or
// binary would silently break that.
const native = [];
const walk = (dir) => {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) { walk(full); continue; }
    if (!entry.isFile()) continue;
    if (entry.name.endsWith('.node')) { native.push(full); continue; }
    const fd = fs.openSync(full, 'r');
    const head = Buffer.alloc(4);
    const n = fs.readSync(fd, head, 0, 4, 0);
    fs.closeSync(fd);
    if (n === 4 && head.readUInt32BE(0) === 0x7f454c46) native.push(full);
  }
};
walk(PAYLOAD_DIR);
check(native.length === 0, `package.tgz contains native binaries: ${native.slice(0, 5).map((f) => path.relative(PAYLOAD_DIR, f)).join(', ')}`);

if (problems.length) {
  for (const p of problems) console.error(`lint: FAIL: ${p}`);
  process.exit(1);
}
EOF

echo "lint: OK ($(info package) $(info version), arch $(info arch), DSM >= $(info os_min_ver), port $(info adminport), needs $(info install_dep_packages))"

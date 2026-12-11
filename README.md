# Synology .spk package for running CrossPoint natively

Geared towards running on a tailscale machine withotu public access.

**WARNING: LLM-coded. Used by me, but you have been warned.**

Builds a Synology package (`.spk`) that runs
[CrossPoint Sync](https://github.com/crosspoint-reader/crosspoint-sync) natively on a NAS,
without Docker. CrossPoint Sync is a KOReader/KOSync-compatible reading sync server with
highlights, reading stats and a web app.

This repository only packages it: it builds a pinned upstream commit with upstream's own
`Dockerfile` and wraps the result for DSM. The upstream project is not modified.

| | |
|---|---|
| DSM | 7.4.1 (build 90080) or later |
| Models | x86_64. Built for the DS918+ and DS225+. |
| Runtime | Synology's **Node.js v26** package, installed as a dependency |
| Port | **7979** (HTTP) |
| Upstream version | v0.5.1 |

The package has been built and exercised in containers (see [Testing](#testing)). Things only
a real NAS can show are listed under [Checks on the NAS](#checks-on-the-nas); run through that
list on the first install.

## Build

You need git, make and Docker. Everything else runs in containers.

```sh
make spk            # -> dist/crosspoint-sync-0.5.1-1-x86_64.spk and SHA256SUMS
make lint           # structure checks on the built .spk, shellcheck on its scripts
make test           # install / start / upgrade / uninstall in a DSM-like container
make test-upstream  # upstream's own test suite on the Node.js version the NAS runs
```

`make spk` fetches the pinned upstream commit, builds it with upstream's unmodified
`Dockerfile`, and packs the `/app` tree of that image. The payload is plain JavaScript with no
native code, so it does not matter which CPU architecture runs the build.

Settings live in [`versions.mk`](versions.mk) and can be overridden on the command line:

| Variable | Default | Meaning |
|---|---|---|
| `UPSTREAM_REF` | v0.5.1's commit | Upstream commit to build |
| `UPSTREAM_DIR` | _(empty)_ | Build a local checkout's `HEAD` instead, e.g. `UPSTREAM_DIR=../crosspoint-sync`. Uncommitted changes are not included. |
| `SPK_REV` | `1` | Package build number, appended to the upstream version. Increase it for every rebuild you install. |
| `SERVICE_PORT` | `7979` | Port the service listens on |
| `NODE_PKG` | `Node.js_v26` | Synology package that provides Node.js |
| `NODE_IMAGE` | `node:26.13.1-bookworm-slim` | Matching image used to pack and test |
| `OS_MIN_VER` | `7.4-90080` | Minimum DSM version (7.4.1) |
| `SPK_ARCH` | `x86_64` | DSM architecture family |

The port is fixed at build time because DSM reads it from the package itself: the Package
Center link, the firewall service entry and the main-menu shortcut all carry it. To use
another port, rebuild with `SERVICE_PORT=...`.

## Install

1. **Check Node.js first.** Over SSH on the NAS:

   ```sh
   /var/packages/Node.js_v26/target/usr/local/bin/node -e "require('node:sqlite'); console.log(process.version, process.versions.sqlite)"
   ```

   It should print a version of 26 or later and an SQLite version. CrossPoint Sync uses the
   SQLite built into Node.js. If this fails, see
   [Node.js problems](#nodejs-problems).
2. In **Package Center → Manual Install**, upload the `.spk`. DSM warns that the package is
   from an unknown publisher; third-party packages cannot be signed. Confirm to continue.
3. Answer the wizard:
   - **Directly, over LAN and Tailscale** (default): listens on all interfaces, plain HTTP.
   - **Only through an HTTPS reverse proxy on this NAS**: listens on `127.0.0.1` and trusts the
     proxy's `X-Forwarded-Proto` header. See [HTTPS reverse proxy](#https-reverse-proxy).
   - **Generate the encryption key** (default on): needed for connectors. See
     [Connectors](#connectors).
4. Open `http://<NAS address>:7979/`, create your account, and point your e-reader's sync
   server setting at `http://<NAS address>:7979`.
5. Once your accounts exist, [close registration](#settings).

The package runs as its own unprivileged user, `crosspoint-sync`.

## Reaching it over LAN and Tailscale

In direct mode the server listens on `0.0.0.0:7979`, which is every IPv4 interface on the NAS.

- **LAN:** `http://<NAS LAN address>:7979`
- **Tailscale:** `http://<NAS 100.x address>:7979` or `http://<MagicDNS name>:7979`

This works in both Tailscale modes on Synology:

- In **TUN mode**, tailnet connections arrive on the `tailscale0` interface addressed to the
  NAS's 100.x address. A server bound to a wildcard address answers there.
- In **userspace mode**, Tailscale forwards tailnet connections to `127.0.0.1`, which the
  wildcard also covers. Tailscale falls back to this mode after each Tailscale package update
  until its `configure-host` task runs again; the port keeps working, but the server then sees
  every tailnet client as `127.0.0.1`.

If the port does not answer over Tailscale:

- **DSM firewall.** In TUN mode Tailscale traffic goes through DSM's firewall, and Tailscale
  does not open anything itself. If the firewall is enabled (Control Panel → Security →
  Firewall), add an allow rule under **All interfaces** for source IP `100.64.0.0` with subnet
  mask `255.192.0.0`. To limit it to this service, pick **CrossPoint Sync** from the built-in
  applications list as the port. LAN clients need a rule for the same application too.
- **Tailnet access rules.** If your tailnet has custom ACLs or grants, they must allow the
  client to reach the NAS on tcp/7979.
- **Reverse-proxy mode.** A server listening on `127.0.0.1` is not reachable on port 7979 from
  the tailnet in TUN mode. Use the proxy's address instead.
- **Subnet routes.** `--accept-routes` is not supported on Synology. Reach the NAS by its own
  Tailscale address, not through another device's subnet route.
- **Is it running?** On the NAS: `curl http://127.0.0.1:7979/healthz` should print
  `{"status":"ok",...}`.

MagicDNS hands out the NAS's IPv4 address, so the default covers it. To also accept IPv6
(for example the NAS's `fd7a:` Tailscale address typed literally), set `LISTEN_ADDRESS=::` in
the settings file. Only do this if IPv6 is enabled on the NAS; without it the server cannot
start.

## Settings

Settings are in `/var/packages/crosspoint-sync/var/config.env`, created at first install from
the wizard's answers and never overwritten afterwards. Edit it over SSH:

```sh
sudo vi /var/packages/crosspoint-sync/var/config.env
```

Then stop and start the package in Package Center.

| Setting | Meaning |
|---|---|
| `LISTEN_ADDRESS` | `0.0.0.0` (LAN and Tailscale), `127.0.0.1` (reverse proxy only) or `::` (also IPv6) |
| `TRUST_PROXY` | `true` only together with `LISTEN_ADDRESS=127.0.0.1`, behind an HTTPS proxy |
| `REGISTRATION_DISABLED` | Set `true` once your accounts exist, to stop new sign-ups |

Any other setting from
[upstream's configuration table](https://github.com/crosspoint-reader/crosspoint-sync#configuration)
can be added to the file. `PORT`, `DATABASE_PATH`, `WEB_APP_DIR` and `TMPDIR` are set by the
package and ignored there. If you set `BASE_PATH`, the Package Center link and the shortcut
still open `/`.

### Connectors

Connectors (Hardcover, Readwise and other linked services) need two things:

- **An encryption key.** The installer generates one into
  `/var/packages/crosspoint-sync/var/secret.env` unless you untick the box. Never change it:
  saved logins become unreadable. To add one later, put a line
  `TOKEN_ENC_KEY=<64 hex characters>` into that file (`openssl rand -hex 32` makes one),
  owned by `crosspoint-sync` with mode `600`, and restart the package. Everyone is signed out
  once when a key is first added.
- **HTTPS.** Upstream refuses to store connector credentials over plain HTTP. Syncing works on
  `http://<NAS>:7979`, but to link a service you need the reverse-proxy setup below.

### HTTPS reverse proxy

1. In `config.env` set `LISTEN_ADDRESS=127.0.0.1` and `TRUST_PROXY=true` (the wizard's second
   option does this), then restart the package.
2. In DSM, **Control Panel → Login Portal → Advanced → Reverse Proxy**, add a rule from an
   HTTPS hostname and port to `http://localhost:7979`.

Enable `TRUST_PROXY` only in this combination. With the server reachable directly, any client
could claim to be on HTTPS.

In this mode the Package Center link and the main-menu shortcut still point at
`http://<NAS>:7979`, which no longer answers from other machines. Use the proxy's address.
Also note that while Tailscale is in userspace mode, tailnet devices can still reach
`127.0.0.1:7979` directly and so bypass the proxy.

## Data, logs and backups

Everything the package keeps is under `/var/packages/crosspoint-sync/var/`
(`/volume1/@appdata/crosspoint-sync`):

| Path | Contents |
|---|---|
| `data/crosspoint.db` | The database (SQLite, with `-wal` and `-shm` files while running) |
| `config.env` | Settings |
| `secret.env` | Connector encryption key |
| `log/crosspoint-sync.log` | Server log, rotated by DSM at 5 MB, three compressed copies kept |
| `backup/` | Database copies taken before each upgrade (the last three) |

To back up, stop the package and copy `data/crosspoint.db`, `config.env` and `secret.env`
together. A database restored without its `secret.env` loses its saved connector logins.

Messages from installing, starting and stopping the package are in
`/var/log/packages/crosspoint-sync.log`.

## Upgrade and uninstall

- **Upgrade:** build with a higher `SPK_REV` (or a newer upstream version) and install the
  `.spk` over the old one. Settings, key and data are kept. The database is copied to
  `backup/` first, because the new version migrates it at its first start and migrations
  cannot be undone. No wizard is shown.
- **Uninstall:** data is **kept** by default and reused by a later install; a reinstall's
  wizard answers are then ignored in favour of the existing settings. To remove everything,
  tick **Also delete all data** in the uninstall wizard.

## Node.js problems

The package depends on Synology's `Node.js_v26` package and runs
`/var/packages/Node.js_v26/target/usr/local/bin/node`.

- **Install refused: "built without SQLite support"** or **"needs Node.js 22.13 or newer"**:
  the installer probed that Node.js and found it cannot run the server.
- **Package installs but will not start: "Node.js was not found"**: the binary is not at that
  path.

In either case, rebuild against another Synology Node.js package that passes the check from
[Install](#install) step 1, for example:

```sh
make spk NODE_PKG=Node.js_v22 NODE_IMAGE=node:22-bookworm-slim SPK_REV=2
```

## Testing

- `make lint` checks the built `.spk`: required members, `INFO` fields and checksum, valid
  JSON in the privilege, resource and wizard files, that every file DSM is told about is in
  the payload, that the port agrees everywhere, icon sizes, and that the payload contains no
  native binaries.
- `make test` lays the package out the way DSM does and runs its scripts as an unprivileged
  user, under both dash and bash: install in each wizard mode, start, upstream's end-to-end
  smoke test, reachability on a Tailscale-range address, log rotation with the shipped
  config, stop, crash recovery, a full upgrade, and uninstall with and without data deletion.
- `make test-upstream` runs upstream's test suite on the pinned Node.js image, because
  upstream's own CI only covers Node 24.

GitHub Actions runs all of these on pushes to `main`, pull requests and version tags, and
attaches the `.spk` as an artifact.

### Checks on the NAS

The container tests cannot show what DSM itself does. On the first install, on each unit:

1. The Node.js check from [Install](#install) step 1 passes.
2. Manual Install accepts the package (`arch="x86_64"`, DSM 7.4.1) and the wizard page renders.
   A DS918+ only reaches DSM 7.4.1 by manual update; if yours is older, rebuild with a lower
   `OS_MIN_VER`.
3. `cat /var/packages/crosspoint-sync/var/config.env` matches the wizard choice.
4. Package Center shows the package as running; stop and start work; it is running again after
   a reboot.
5. **Open** in Package Center and the main-menu shortcut reach `http://<NAS>:7979/`.
6. From another tailnet device: `curl http://<NAS 100.x address>:7979/healthz` and the same
   with the MagicDNS name.
7. With the firewall enabled, **CrossPoint Sync** appears in the built-in applications list
   when creating a rule.
8. `ls /usr/local/etc/logrotate.d/` shows a file for the package while it is running, and
   `sudo logrotate -d <that file>` reports no errors.
9. An upgrade keeps `/volume1/@appdata/crosspoint-sync` and adds a file to `backup/`; an
   uninstall keeps it unless the box is ticked.

A few details come from how other shipping packages (SynoCommunity, Tailscale, Homebridge) do
it rather than from Synology's documentation, so those are the likeliest to need a fix: the
wizard file format on DSM 7.4, the main-menu shortcut's `protocol` and `port` keys, and the
path of the Node.js binary inside Synology's v26 package.

## Release

1. Update `UPSTREAM_REF` and/or raise `SPK_REV` in `versions.mk`.
2. Tag the commit `v<package version>`, for example `v0.5.1-1`, and push the tag.
3. GitHub Actions builds, tests and publishes a release with the `.spk` and `SHA256SUMS`. The
   release job fails if the tag does not match the package version.

Repacking the same upstream build gives a byte-identical `.spk`.

## License

MIT, see [LICENSE](LICENSE). CrossPoint Sync itself is MIT-licensed by its authors; its
license is included in the package.

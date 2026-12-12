# Roughenough on Debian

The GitHub release assets include Debian 13 packages for amd64 and arm64.
Ubuntu compatibility is best effort. Use the architecture reported by
`dpkg --print-architecture`.

## Install and activate

Download the packages and matching `.deb.sha256` files from the same
[Roughenough release](https://github.com/int08h/roughenough/releases).
From a directory containing the server and client packages for your release
and architecture, verify the checksums and install both packages.

```sh
sha256sum --check roughenough-server_*.deb.sha256 roughenough-client_*.deb.sha256
sudo apt install ./roughenough-server_*.deb ./roughenough-client_*.deb
sudo systemctl enable --now roughenough-server.service
```

The service defaults to IPv4 loopback on UDP 5319. For remote clients, set
`ROUGHENOUGH_INTERFACE` to the desired local IPv4 or IPv6 address in
`/etc/roughenough/server.env` and restart the service. Allow inbound UDP on
the configured port for the intended clients in your firewall. The package
does not manage firewall rules.

```sh
sudo systemctl restart roughenough-server.service
sudo systemctl stop roughenough-server.service
sudo systemctl start roughenough-server.service
sudo journalctl -u roughenough-server.service -b
```

Look for `Long term public key: PUBK(...)` in the journal. Pass the hex
inside the parentheses to a client over a trusted channel.

```sh
roughenough-client 127.0.0.1 5319 -k "$SERVER_PUBLIC_KEY"
```

Roughenough signs the host's reported time. Keep the host synchronized with
NTP or an equivalent clock service.

## Identity and optional key backends

Installation generates a local seed at `/var/lib/roughenough/identity.seed`
with mode `0400`. It is plaintext on disk. Back it up to protected, encrypted
storage. To restore it, stop the service and install your backup at that path
with owner and group `_roughenough` and mode `0400`. Clients can keep using
the same public key after a restore.

Install `roughenough-keys` separately to use the cloud-backed approaches in
[PROTECTION.md](PROTECTION.md). Use paths readable by `_roughenough` outside
home directories. A deployment that requires network access at startup can
add `Wants=network-online.target` and `After=network-online.target` in a unit
drop-in. Supply cloud credentials through the provider's supported mechanism.
For SSH-agent use, set `SSH_AUTH_SOCK` to a socket accessible to the service
under a shared path such as `/run`.

For PKCS#11, set `ROUGHENOUGH_SEED_BACKEND=pkcs11` in `server.env`, remove
any seed path assignment in that file, and use `systemctl edit
roughenough-server.service` to add `UnsetEnvironment=ROUGHENOUGH_SEED_FILE`
under `[Service]`. Use a root-readable environment file for token credentials.
A directly attached token may require a drop-in with `PrivateDevices=no`,
appropriate device permissions, and a `DevicePolicy=closed` plus a
provider-specific `DeviceAllow=` rule.

To persist optional JSON metrics, add `LogsDirectory=roughenough` to a
service drop-in and set `ROUGHENOUGH_METRICS_OUTPUT=/var/log/roughenough`
in `server.env`. Restart after applying configuration changes.

## Upgrade, remove, and purge

Upgrade by installing the newer local packages with `apt install`. A running
service is restarted when local service policy permits. Package upgrades
preserve the seed and use dpkg's conffile handling for administrator edits.

`sudo apt remove roughenough-server` stops the service under the local service
policy and keeps the seed and configuration. Reinstallation reuses that
identity. `sudo apt purge roughenough-server` also removes the package conffile.
It keeps the seed and service account. If decommissioning the identity, verify
that backups and clients have been dealt with, then explicitly remove
`/var/lib/roughenough/identity.seed` as root. Remove any administrator-created
drop-ins, credentials, or external seed files separately.

## Assemble locally

Use Debian 13 on the package's target architecture with `binutils`,
`ca-certificates`, `debhelper`, `git`, `make`, and `python3` installed. From the
matching source checkout,
produce the archives with the repository's pinned cargo-dist version, or
download the matching release archives and their checksum sidecars. Use the
verified release tooling for the local dist build.

```sh
dist build --artifacts=local --target x86_64-unknown-linux-gnu
packaging/debian/build.sh target/distrib target/debian
```

Use `aarch64-unknown-linux-gnu` for arm64. The assembly script verifies the
archive checksums, ELF architecture, and upstream version before packaging.
It fetches dependency license texts from the locked crate archives and their
recorded source commits where needed. For a source tree without Git metadata,
set `SOURCE_DATE_EPOCH` to the release commit's Unix timestamp.

## Validate packages and service startup

Install `lintian` on Debian 13 and check the packages after assembly:

```sh
packaging/debian/tests/validate.sh target/debian
```

The release workflow also installs the packages in a Debian 13 container
to check dependencies. On each Ubuntu 24.04 runner it installs the same
packages and checks explicit service startup, an authenticated client query,
and purge. To run that check locally, use a disposable systemd host of the
package's architecture with no existing Roughenough state:

```sh
sudo packaging/debian/tests/smoke.sh target/debian
```

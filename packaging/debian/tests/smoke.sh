#!/bin/bash
set -euo pipefail

# Run as root on a disposable systemd host with no existing Roughenough state.
[[ $EUID = 0 && $(cat /proc/1/comm) = systemd ]]
cd -- "$1"
unit=roughenough-server.service
identity=/var/lib/roughenough/identity.seed
[[ ! -e /var/lib/roughenough && ! -e /etc/roughenough ]]

export DEBIAN_FRONTEND=noninteractive
apt-get -o Acquire::Retries=3 update
apt-get -y --no-install-recommends install ./*.deb
roughenough-client --version
roughenough-keys --version
[[ $(systemctl is-enabled "$unit") = disabled ]]
[[ $(systemctl is-active "$unit") = inactive ]]
[[ $(stat -c '%U:%G:%a' "$identity") = _roughenough:_roughenough:400 ]]

systemctl start "$unit"
key=
for _ in {1..15}; do
    key=$(journalctl -u "$unit" -b -o cat |
        sed -n 's/.*Long term public key: PUBK(\([0-9a-fA-F]\{64\}\)).*/\1/p' | tail -n 1)
    [[ $key =~ ^[[:xdigit:]]{64}$ ]] && break
    sleep 1
done
[[ $key =~ ^[[:xdigit:]]{64}$ ]]
pid=$(systemctl show -p MainPID --value "$unit")
[[ $(ps -p "$pid" -o euid= | xargs) = "$(id -u _roughenough)" ]]
for attempt in {1..5}; do
    roughenough-client 127.0.0.1 5319 -k "$key" --timeout 1 && break
    [[ $attempt -lt 5 ]] || exit 1
    sleep 1
done

apt-get -y purge roughenough-server roughenough-client roughenough-keys
if systemctl is-active --quiet "$unit"; then
    echo "Service still running after purge: $unit" >&2
    exit 1
fi
[[ -f $identity && ! -e /etc/roughenough/server.env ]]

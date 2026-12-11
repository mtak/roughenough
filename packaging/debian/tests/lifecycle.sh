#!/bin/bash
set -euo pipefail

# Run only as root in a disposable Debian guest with systemd as PID 1.
cd -- "$2"
export DEBIAN_FRONTEND=noninteractive
[[ $(cat /proc/1/comm) = systemd && $EUID = 0 ]]
unit=roughenough-server.service
identity=/var/lib/roughenough/identity.seed
config=/etc/roughenough/server.env
state=/var/tmp/roughenough-lifecycle
server=(./roughenough-server_*.deb)
client=(./roughenough-client_*.deb)
keys=(./roughenough-keys_*.deb)
[[ ${#server[@]} = 1 && ${#client[@]} = 1 && ${#keys[@]} = 1 ]]

install_packages() {
    apt-get -y --no-install-recommends install "$@"
}

query() {
    local host=$1 port=$2 key=$3
    for _ in {1..15}; do
        if roughenough-client "$host" "$port" -k "$key" --timeout 1; then
            return
        fi
        sleep 1
    done
    return 1
}

check_identity() {
    sha256sum --status -c "$state/seed.sha256"
    [[ $(stat -c '%U:%G:%a' "$identity") = _roughenough:_roughenough:400 ]]
}

check_inactive() {
    if systemctl is-active --quiet "$unit"; then
        echo "Unexpected active unit: $unit" >&2
        return 1
    fi
}

case "$1" in
    before-reboot)
        mkdir -m 0700 -- "$state"
        apt-get update
        install_packages "${client[0]}"
        roughenough-client --version
        install_packages "${keys[0]}"
        roughenough-keys --version
        apt-get -y purge roughenough-keys

        dpkg-deb --raw-extract "${server[0]}" "$state/old"
        version=$(dpkg-deb -f "${server[0]}" Version)
        sed -i "s/^Version: .*/Version: ${version}~test/" "$state/old/DEBIAN/control"
        dpkg-deb --root-owner-group -Zgzip -z6 --build "$state/old" "$state/old.deb"
        install_packages "$state/old.deb"
        check_inactive
        [[ $(systemctl is-enabled "$unit" || true) = disabled ]]
        [[ $(wc -c < "$identity") = 65 ]]
        LC_ALL=C grep -Eq '^[0-9a-f]{64}$' "$identity"
        sha256sum -- "$identity" > "$state/seed.sha256"
        check_identity
        [[ $(stat -c '%U:%G:%a' "$config") = root:root:644 ]]
        systemd-analyze verify "$unit"
        systemd-analyze security "$unit"

        systemctl enable --now "$unit"
        key=
        for _ in {1..20}; do
            key=$(journalctl -u "$unit" -b -o cat |
                sed -n 's/.*Long term public key: PUBK(\([0-9a-fA-F]\{64\}\)).*/\1/p')
            [[ $key =~ ^[[:xdigit:]]{64}$ ]] && break
            sleep 1
        done
        [[ $key =~ ^[[:xdigit:]]{64}$ ]]
        printf '%s\n' "$key" > "$state/public-key"
        query 127.0.0.1 5319 "$key"
        if roughenough-client 127.0.0.1 5319 -k "$(printf '%064d' 0)" --timeout 2; then
            echo 'Unexpected authentication with the wrong key' >&2
            exit 1
        fi
        pid=$(systemctl show -p MainPID --value "$unit")
        [[ $(ps -p "$pid" -o euid= | xargs) = "$(id -u _roughenough)" ]]

        printf '\nROUGHENOUGH_INTERFACE=::1\nROUGHENOUGH_PORT=15319\n' >> "$config"
        cp -- "$config" "$state/server.env"
        systemctl restart "$unit"
        query ::1 15319 "$key"
        check_identity

        pid=$(systemctl show -p MainPID --value "$unit")
        if [[ -e /usr/sbin/policy-rc.d ]]; then
            echo 'Expected a fresh guest without policy-rc.d' >&2
            exit 1
        fi
        trap 'rm -f -- /usr/sbin/policy-rc.d' EXIT
        printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
        chmod 0755 /usr/sbin/policy-rc.d
        install_packages "${server[0]}"
        [[ $(systemctl show -p MainPID --value "$unit") = "$pid" ]]
        query ::1 15319 "$key"
        rm -- /usr/sbin/policy-rc.d
        trap - EXIT

        apt-get -y --reinstall --no-install-recommends install "${server[0]}"
        [[ $(systemctl show -p MainPID --value "$unit") != "$pid" ]]
        query ::1 15319 "$key"
        check_identity
        cmp -- "$state/server.env" "$config"
        cat /proc/sys/kernel/random/boot_id > "$state/boot-id"
        ;;
    after-reboot)
        [[ $(cat /proc/sys/kernel/random/boot_id) != "$(cat "$state/boot-id")" ]]
        key=$(cat "$state/public-key")
        query ::1 15319 "$key"
        check_identity
        cmp -- "$state/server.env" "$config"
        apt-get -y remove roughenough-server
        check_inactive
        check_identity
        cmp -- "$state/server.env" "$config"
        install_packages "${server[0]}"
        check_inactive
        check_identity
        cmp -- "$state/server.env" "$config"
        systemctl start "$unit"
        query ::1 15319 "$key"
        apt-get -y purge roughenough-server
        check_inactive
        check_identity
        [[ ! -e $config ]]
        id _roughenough
        install_packages "${server[0]}"
        check_inactive
        check_identity
        systemctl start "$unit"
        query 127.0.0.1 5319 "$key"

        # Detect a leak without printing the secret even when the test fails.
        if journalctl -u "$unit" -o cat | grep -F -f "$identity" >/dev/null; then
            echo 'The server journal contains the private seed' >&2
            exit 1
        fi
        ;;
    *) exit 2 ;;
esac

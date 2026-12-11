#!/bin/bash
set -euo pipefail

if (( $# != 3 )); then
    echo "Usage: $0 <amd64|arm64> <dist archive directory> <output directory>" >&2
    exit 2
fi
arch=$1
archives=$(realpath -- "$2")
mkdir -p -- "$3"
output=$(realpath -- "$3")
metadata=$(cd -- "$(dirname -- "$0")/.." && pwd)
source_tree=$(cd -- "$metadata/../.." && pwd)
epoch=${SOURCE_DATE_EPOCH:-$(git -C "$source_tree" log -1 --format=%ct)}
work=$(mktemp -d)
port=${ROUGHENOUGH_VM_PORT:-2222}

cleanup() {
    local status=$?
    if (( status != 0 )) && [[ -f $work/serial.log ]]; then
        tail -n 100 "$work/serial.log" >&2
    fi
    if [[ -s $work/pid ]]; then
        kill "$(cat "$work/pid")" 2>/dev/null || true
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT

image_version=20261209-2687
case "$arch" in
    amd64)
        target=x86_64-unknown-linux-gnu
        image_hash=5edd7292735159fc16780bd3a4316e35a3efd1cfd0bf4f8696ebb59142c764d793a4b274bbae704c7cf63b8de8dc8bff03ac8ec2c4f6e1d5e7bd0d13607afb9b
        qemu="qemu-system-x86_64"
        machine=(-machine q35)
        cpu=max
        network_device=virtio-net-pci
        ;;
    arm64)
        target=aarch64-unknown-linux-gnu
        image_hash=ecb250c842fa90a6053f0c7c6967e114337b49cd293d5cca2bf2ae2944de706b18d7f2f32f7b8ed54fb73357c14609c8dea4314f5a0c79b5cf6835bcf72a4911
        qemu="qemu-system-aarch64"
        machine=(-machine virt -bios "${ROUGHENOUGH_VM_ARM64_FIRMWARE:-/usr/share/qemu-efi-aarch64/QEMU_EFI.fd}")
        cpu=cortex-a72
        network_device=virtio-net-device
        ;;
    *) echo "Unsupported guest architecture: $arch" >&2; exit 2 ;;
esac
image_name=debian-13-genericcloud-$arch-$image_version.qcow2
image=${ROUGHENOUGH_VM_IMAGE:-$work/$image_name}
if [[ ! -f $image ]]; then
    curl --proto '=https' --tlsv1.2 --retry 3 -fsSL \
        "https://cloud.debian.org/images/cloud/trixie/$image_version/$image_name" -o "$image"
fi
printf '%s  %s\n' "$image_hash" "$image" | sha512sum --strict -c -
qemu-img create -f qcow2 -F qcow2 -b "$(realpath -- "$image")" "$work/disk.qcow2" 8G
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
printf 'instance-id: roughenough-package-tests\n' > "$work/meta-data"
cat > "$work/user-data" <<CLOUD
#cloud-config
ssh_authorized_keys:
  - $(cat "$work/key.pub")
CLOUD
xorrisofs -quiet -output "$work/seed.iso" -volid cidata -joliet -rock \
    -graft-points "user-data=$work/user-data" "meta-data=$work/meta-data"

accel=tcg
if [[ -w /dev/kvm && $(uname -m)-unknown-linux-gnu = "$target" ]]; then
    accel=kvm
    cpu=host
fi
"$qemu" "${machine[@]}" -cpu "$cpu" -accel "$accel" -m 3072 -smp 2 \
    -drive "if=none,id=os,format=qcow2,file=$work/disk.qcow2" -device virtio-blk-pci,drive=os \
    -drive "if=none,id=seed,format=raw,readonly=on,file=$work/seed.iso" -device virtio-blk-pci,drive=seed \
    -netdev "user,id=net,hostfwd=tcp:127.0.0.1:$port-:22" -device "$network_device,netdev=net" \
    -display none -serial "file:$work/serial.log" -daemonize -pidfile "$work/pid"

ssh_options=(-o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new
             -o "UserKnownHostsFile=$work/known_hosts" -o IdentitiesOnly=yes -i "$work/key")
guest=debian@127.0.0.1
remote() {
    ssh "${ssh_options[@]}" -p "$port" "$guest" "$@"
}
wait_for_guest() {
    for _ in {1..120}; do
        if remote "$@" </dev/null >/dev/null 2>&1; then
            return
        fi
        sleep 3
    done
    echo "Timed out waiting for the Debian guest" >&2
    return 1
}

wait_for_guest true
remote sudo cloud-init status --wait
tar -C "$source_tree" -cf - \
    Cargo.toml Cargo.lock README.md CHANGELOG.md LICENSE-APACHE LICENSE-MIT \
    doc/DEBIAN.md doc/PROTECTION.md packaging/debian |
    remote 'mkdir source && tar -C source -xf -'
tar -C "$archives" -cf - -- roughenough-{server,client,keys}-"$target".tar.gz{,.sha256} |
    remote 'mkdir archives && tar -C archives -xf -'

remote sudo source/packaging/debian/tests/provision.sh
remote env "SOURCE_DATE_EPOCH=$epoch" source/packaging/debian/build.sh archives packages
remote env "SOURCE_DATE_EPOCH=$epoch" source/packaging/debian/build.sh archives rebuild
remote diff -r -- packages rebuild
remote source/packaging/debian/tests/validate.sh packages
remote sudo source/packaging/debian/tests/lifecycle.sh before-reboot packages
boot_id=$(remote cat /proc/sys/kernel/random/boot_id)
remote sudo systemctl --no-block reboot
wait_for_guest "test \"\$(cat /proc/sys/kernel/random/boot_id)\" != '$boot_id'"
remote sudo source/packaging/debian/tests/lifecycle.sh after-reboot packages
remote tar -C packages -cf - . | tar -C "$output" -xf -

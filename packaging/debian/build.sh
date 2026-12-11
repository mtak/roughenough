#!/bin/bash
set -euo pipefail

if (( $# != 2 )); then
    echo "Usage: $0 <dist archive directory> <output directory>" >&2
    exit 2
fi

export LC_ALL=C TZ=UTC
umask 022
metadata=$(cd -- "$(dirname -- "$0")" && pwd)
source_tree=$(cd -- "$metadata/../.." && pwd)
archives=$(realpath -- "$1")
mkdir -p -- "$2"
output=$(realpath -- "$2")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

arch=$(dpkg --print-architecture)
case "$arch" in
    amd64) target=x86_64-unknown-linux-gnu; machine='Advanced Micro Devices X86-64' ;;
    arm64) target=aarch64-unknown-linux-gnu; machine=AArch64 ;;
    *) echo "Unsupported packaging architecture: $arch" >&2; exit 1 ;;
esac

version=$(python3 - "$source_tree/Cargo.toml" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as manifest:
    print(tomllib.load(manifest)["workspace"]["package"]["version"])
PY
)
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]]; then
    echo "Unsupported upstream release version: $version" >&2
    exit 1
fi
deb_version="${version/-/~}-1"
dpkg --validate-version "$deb_version"

# The same commit and pinned tooling produce the same package bytes.
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$source_tree" log -1 --format=%ct)}"
export DEB_BUILD_OPTIONS=parallel=1
export DPKG_DEB_THREADS_MAX=1
unset DEB_BUILD_PROFILES
stage=$work/roughenough
mkdir -p "$stage/debian" "$stage/doc" "$stage/payload"
cp -- "$metadata"/{control,copyright,rules,server.env,roughenough-*} "$stage/debian/"
cp -- "$source_tree"/{README.md,CHANGELOG.md} "$stage/"
sed 's/^$/./; s/^/ /' "$source_tree/LICENSE-MIT" >> "$stage/debian/copyright"
cp -- "$source_tree"/doc/{DEBIAN.md,PROTECTION.md} "$stage/doc/"
cat > "$stage/debian/changelog" <<CHANGELOG
roughenough ($deb_version) trixie; urgency=medium

  * Package the upstream Roughenough $version release.

 -- Roughenough maintainers <stuart@int08h.com>  $(date -R -d "@$SOURCE_DATE_EPOCH")
CHANGELOG

for role in server client keys; do
    name=roughenough-$role
    archive=$name-$target.tar.gz
    read -r hash _ < "$archives/$archive.sha256"
    [[ $hash =~ ^[[:xdigit:]]{64}$ ]]
    (cd -- "$archives" && printf '%s  %s\n' "$hash" "$archive" | sha256sum --strict -c -)
    binary=$stage/payload/$name
    tar -xOzf "$archives/$archive" -- "$name-$target/roughenough_$role" > "$binary"
    chmod 0755 "$binary"
    elf_machine=$(readelf -h "$binary" | sed -n 's/^ *Machine: *//p')
    if [[ $elf_machine != "$machine" ]]; then
        echo "Unexpected ELF architecture in $archive: $elf_machine" >&2
        exit 1
    fi
    binary_version=$("$binary" --version)
    if [[ ${binary_version##* } != "$version" ]]; then
        echo "Version mismatch in $archive: $binary_version" >&2
        exit 1
    fi
done

python3 "$metadata/notices.py" "$source_tree/Cargo.lock" "$stage"

# OCI and guest build roots can carry timestamps older than the release epoch.
# Normalize all staged input times before the Debian tools copy them.
find "$stage" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
(
    cd -- "$stage"
    # Check the declared tools without requiring the implicit C/C++ toolchain.
    dpkg-checkbuilddeps -I
    dpkg-buildpackage --build=binary --no-sign --no-check-builddeps
)

for role in server client keys; do
    name=roughenough-$role
    package=${name}_${deb_version}_${arch}.deb
    [[ $(dpkg-deb -f "$work/$package" Package) = "$name" ]]
    [[ $(dpkg-deb -f "$work/$package" Version) = "$deb_version" ]]
    [[ $(dpkg-deb -f "$work/$package" Architecture) = "$arch" ]]
    dpkg-deb --fsys-tarfile "$work/$package" |
        tar -xO -- "./usr/bin/$name" |
        cmp -- "$stage/payload/$name" -
    install -m 0644 "$work/$package" "$output/$package"
    (cd -- "$output" && sha256sum -- "$package" > "$package.sha256")
done

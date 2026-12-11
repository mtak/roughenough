#!/bin/bash
set -euo pipefail

output=$(realpath -- "$1")
arch=$(dpkg --print-architecture)
cd -- "$output"
sha256sum --strict -c -- ./*.deb.sha256
shopt -s nullglob
packages=(*.deb)
[[ ${#packages[@]} = 3 ]]
for role in server client keys; do
    name=roughenough-$role
    matches=("${name}"_*_"$arch".deb)
    [[ ${#matches[@]} = 1 ]]
    package=${matches[0]}
    dpkg-deb --contents "$package" | awk '
        $2 != "root/root" { exit 1 }
        $6 ~ /^\.\/usr\/bin\/[^/]+$/ { count++; if ($1 != "-rwxr-xr-x") exit 1 }
        END { if (count != 1) exit 1 }'
    files=$(dpkg-deb --contents "$package")
    [[ $files = *"./usr/bin/$name"* ]]
    [[ $files = *"./usr/share/doc/$name/copyright"* ]]
    [[ $files = *"./usr/share/doc/$name/third-party-licenses.txt.gz"* ]]
    [[ $files = *"./usr/share/man/man1/$name.1.gz"* ]]
    depends=$(dpkg-deb --field "$package" Depends)
    [[ $depends = *libc6* && $depends = *libgcc-s1* ]]
done

# The byte-for-byte release ELF may retain its upstream debug sections.
lintian --fail-on error --suppress-tags unstripped-binary-or-object -- ./*.deb

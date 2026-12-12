#!/bin/bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get -o Acquire::Retries=3 update
apt-get -o Acquire::Retries=3 -y --no-install-recommends install ca-certificates

# Use the same signed snapshot for packaging tools on both architectures.
apt_config=$(mktemp -d)
trap 'rm -rf -- "$apt_config"' EXIT
cat > "$apt_config/debian.sources" <<'SOURCES'
Types: deb
URIs: https://snapshot.debian.org/archive/debian/20261210T000000Z/
Suites: trixie trixie-updates
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
Check-Valid-Until: no

Types: deb
URIs: https://snapshot.debian.org/archive/debian-security/20261210T000000Z/
Suites: trixie-security
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
Check-Valid-Until: no
SOURCES

snapshot=(-o "Dir::Etc::sourceparts=$apt_config" -o Dir::Etc::sourcelist=/dev/null
          -o APT::Get::List-Cleanup=false -o Acquire::Retries=3 -o Acquire::Languages=none)
apt-get "${snapshot[@]}" update
apt-get "${snapshot[@]}" -y --no-install-recommends install binutils debhelper lintian make python3

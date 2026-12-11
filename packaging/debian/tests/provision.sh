#!/bin/bash
set -euo pipefail

# Install build tooling from a signed snapshot so both assemblies use the same
# versions. Restore the normal sources for the runtime dependency checks.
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

export DEBIAN_FRONTEND=noninteractive
snapshot=(-o "Dir::Etc::sourceparts=$apt_config" -o Dir::Etc::sourcelist=/dev/null
          -o Acquire::Retries=3 -o Acquire::Languages=none)
apt-get "${snapshot[@]}" update
apt-get "${snapshot[@]}" -y --no-install-recommends install binutils debhelper lintian make python3

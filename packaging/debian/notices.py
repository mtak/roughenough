"""Bundle notices from the exact registry dependencies embedded by cargo-auditable."""

import concurrent.futures
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import time
import tomllib
import urllib.error
import urllib.parse
import urllib.request
import zlib

REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"
NOTICE_NAME = re.compile(r"(?:licen[cs]es?|notice|copyright)(?:[._ -].*)?", re.I)
NOTICE_FILES = ("LICENSE", "LICENSE-APACHE", "LICENSE-MIT", "NOTICE", "COPYRIGHT")


def linked_crates(binary, scratch):
    section = scratch / f"{binary.name}.dep-v0"
    subprocess.run(
        ["objcopy", "--dump-section", f".dep-v0={section}", binary, os.devnull],
        check=True,
    )
    packages = json.loads(zlib.decompress(section.read_bytes()))["packages"]
    crates = set()
    for package in packages:
        if package["source"] == "local" or package.get("kind") == "build":
            continue
        if package["source"] != "crates.io":
            raise ValueError(f"Unknown registry for {package['name']}")
        crates.add((package["name"], package["version"]))
    return crates


def download(url):
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=30) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            if error.code < 500 or attempt == 2:
                raise
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise
        time.sleep(2**attempt)


def crate_archive(name, version, checksum, cache):
    path = cache / f"{name}-{version}.crate"
    if path.exists():
        archive = path.read_bytes()
        if hashlib.sha256(archive).hexdigest() == checksum:
            return archive
    url = f"https://static.crates.io/crates/{name}/{name}-{version}.crate"
    archive = download(url)
    if archive is None or hashlib.sha256(archive).hexdigest() != checksum:
        raise ValueError(f"Cargo.lock checksum mismatch for {name} {version}")
    path.write_bytes(archive)
    return archive


def upstream_notices(package, prefix, manifest):
    # Some workspaces keep their license files above the published crate.
    repository = urllib.parse.urlparse(manifest["repository"])
    owner, project, *_ = repository.path.strip("/").split("/")
    vcs = json.load(package.extractfile(prefix + ".cargo_vcs_info.json"))
    commit = vcs["git"]["sha1"]
    if (
        repository.hostname != "github.com"
        or not re.fullmatch(r"[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+", f"{owner}/{project}")
        or not re.fullmatch(r"[a-f0-9]{40}", commit)
    ):
        raise ValueError(f"Unsupported license source for {prefix}")

    root = f"https://raw.githubusercontent.com/{owner}/{project}/{commit}"
    notices = []
    for filename in NOTICE_FILES:
        url = f"{root}/{filename}"
        contents = download(url)
        if contents:
            notices.append(url.encode() + b"\n" + contents)
    if not notices and "Apache-2.0" in manifest.get("license", "").replace("/", " ").split():
        # A few releases grant the standard Apache license in their README.
        readme = manifest.get("readme", "README.md")
        notice = package.extractfile(prefix + readme).read()
        if b"Apache" in notice:
            notices = [notice, Path("/usr/share/common-licenses/Apache-2.0").read_bytes()]
    return notices


def get_notices(crate, checksums, cache):
    name, version = crate
    archive = crate_archive(name, version, checksums[crate], cache)
    header = f"===== {name} {version} =====\n".encode()
    notices = []
    with tarfile.open(fileobj=io.BytesIO(archive), mode="r:gz") as package:
        prefix = f"{name}-{version}/"
        manifest = tomllib.loads(package.extractfile(prefix + "Cargo.toml").read().decode())["package"]
        license_file = manifest.get("license-file")
        for entry in sorted(package, key=lambda member: member.name):
            relative = entry.name.removeprefix(prefix)
            path = Path(relative)
            if entry.isfile() and (
                relative == license_file
                or NOTICE_NAME.fullmatch(path.name)
                or any(part.lower() == "licenses" for part in path.parts[:-1])
            ):
                notices.append(relative.encode() + b"\n" + package.extractfile(entry).read())
        if not notices:
            notices = upstream_notices(package, prefix, manifest)
    if not notices:
        raise ValueError(f"No redistributable license text found for {name} {version}")
    return header + b"\n\n".join(notices) + b"\n\n"


def main():
    lockfile, stage = map(Path, sys.argv[1:])
    cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "roughenough/crates"
    cache.mkdir(parents=True, exist_ok=True)
    with lockfile.open("rb") as lock:
        checksums = {
            (p["name"], p["version"]): p["checksum"]
            for p in tomllib.load(lock)["package"]
            if p.get("source") == REGISTRY
        }
    dependencies = {
        binary.name.removeprefix("roughenough-"): linked_crates(binary, stage.parent)
        for binary in sorted((stage / "payload").iterdir())
    }
    crates = sorted(set.union(*dependencies.values()))
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        notices = dict(zip(crates, pool.map(lambda crate: get_notices(crate, checksums, cache), crates)))
    for role, linked in dependencies.items():
        path = stage / "licenses" / role / "third-party-licenses.txt"
        path.parent.mkdir(parents=True)
        path.write_bytes(b"".join(notices[crate] for crate in sorted(linked)))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Downloads Debian packages of one snapshot with their dependencies and unpacks them.

    debian_sysroot.py OUTPUT [--suite=NAME] [--skip=A,B] PACKAGE...

Everything comes from snapshot.debian.org at a fixed time, so a rebuild gets the same files. The
package index is checked against the signed Release file of that snapshot, every package against
the index. The Debian keys come from the debian-archive-keyring package of an Ubuntu release, which
is verified the same way with the Ubuntu key of the build host. Nothing is used unverified.
"""
import hashlib
import lzma
import os
import re
import subprocess
import sys
import urllib.request

SNAPSHOT = "https://snapshot.debian.org/archive/debian/20261225T000000Z"
SUITE = "sid"
ARCH = "armhf"
UBUNTU = "http://archive.ubuntu.com/ubuntu"
UBUNTU_SUITE = "resolute"
UBUNTU_KEYRING = "/usr/share/keyrings/ubuntu-archive-keyring.gpg"


def fetch(url, path, sha256=None):
    def good():
        if not os.path.exists(path):
            return False
        with open(path, "rb") as f:
            return sha256 is None or hashlib.sha256(f.read()).hexdigest() == sha256

    if not (sha256 and good()):
        request = urllib.request.Request(url, headers={"User-Agent": "aera-ef60-build"})
        with urllib.request.urlopen(request, timeout=120) as r, open(path + ".part", "wb") as f:
            f.write(r.read())
        os.replace(path + ".part", path)
        if not good():
            raise SystemExit(f"checksum mismatch: {url}")


def signed_hash(url, release, keyring, wanted):
    """Returns the SHA-256 that the signed InRelease file at url lists for the file wanted."""
    fetch(url, release)
    subprocess.run(["gpgv", "-q", "--keyring", keyring, release], check=True)
    with open(release, encoding="utf-8") as f:
        listed = f.read().split("\nSHA256:\n", 1)[1]
    return re.search(rf"^ ([0-9a-f]{{64}})\s+\d+ {re.escape(wanted)}$", listed, re.M).group(1)


def debian_keyring(cache):
    wanted = "universe/binary-amd64/Packages.xz"
    sha256 = signed_hash(f"{UBUNTU}/dists/{UBUNTU_SUITE}/InRelease",
                         os.path.join(cache, "ubuntu-InRelease"), UBUNTU_KEYRING, wanted)
    packages = os.path.join(cache, "ubuntu-Packages.xz")
    fetch(f"{UBUNTU}/dists/{UBUNTU_SUITE}/{wanted}", packages, sha256)
    with lzma.open(packages, "rt", encoding="utf-8") as f:
        block = next(b for b in f.read().split("\n\n")
                     if b.startswith("Package: debian-archive-keyring\n"))
    fields = dict(re.findall(r"^([A-Za-z0-9-]+): (.*)$", block, re.M))
    deb = os.path.join(cache, os.path.basename(fields["Filename"]))
    fetch(f"{UBUNTU}/{fields['Filename']}", deb, fields["SHA256"])
    unpacked = os.path.join(cache, "keyring")
    subprocess.run(["dpkg-deb", "-x", deb, unpacked], check=True)
    return os.path.join(unpacked, "usr/share/keyrings/debian-archive-keyring.gpg")


def index(cache, suite):
    wanted = f"main/binary-{ARCH}/Packages.xz"
    sha256 = signed_hash(f"{SNAPSHOT}/dists/{suite}/InRelease",
                         os.path.join(cache, "InRelease"), debian_keyring(cache), wanted)
    packages = os.path.join(cache, "Packages.xz")
    fetch(f"{SNAPSHOT}/dists/{suite}/{wanted}", packages, sha256)
    table, provides = {}, {}
    for block in lzma.open(packages, "rt", encoding="utf-8").read().split("\n\n"):
        fields = dict(re.findall(r"^([A-Za-z0-9-]+): (.*)$", block, re.M))
        if "Package" not in fields:
            continue
        table[fields["Package"]] = fields
        for item in fields.get("Provides", "").split(","):
            name = item.split("(")[0].strip()
            if name:
                provides.setdefault(name, []).append(fields["Package"])
    return table, provides


def resolve(table, provides, roots, skip):
    chosen, queue = [], list(roots)
    seen = set(skip)
    while queue:
        name = queue.pop(0)
        if name in seen:
            continue
        seen.add(name)
        if name not in table:
            name = sorted(provides.get(name, [None]))[0]
            if name is None:
                raise SystemExit("unknown package")
            if name in seen:
                continue
            seen.add(name)
        chosen.append(name)
        fields = table[name]
        for field in ("Pre-Depends", "Depends"):
            for group in fields.get(field, "").split(","):
                options = [o.split("(")[0].split(":")[0].strip() for o in group.split("|")]
                options = [o for o in options if o]
                if not options or any(o in seen or o in skip for o in options):
                    continue
                real = [o for o in options if o in table or o in provides]
                if not real:
                    raise SystemExit(f"{name}: nothing satisfies {group.strip()}")
                queue.append(real[0])
    return chosen


def main():
    out, roots = sys.argv[1], sys.argv[2:]
    skip, suite = set(), SUITE
    while roots and roots[0].startswith("--"):
        key, _, value = roots.pop(0).partition("=")
        if key == "--skip":
            skip.update(value.split(","))
        elif key == "--suite":
            suite = value
        else:
            raise SystemExit("unknown option: " + key)
    cache = os.path.join(out, "cache")
    root = os.path.join(out, "root")
    os.makedirs(cache, exist_ok=True)
    os.makedirs(root, exist_ok=True)
    table, provides = index(cache, suite)
    chosen = resolve(table, provides, roots, skip)
    with open(os.path.join(out, "packages.txt"), "w") as listing:
        for name in sorted(chosen):
            fields = table[name]
            deb = os.path.join(cache, os.path.basename(fields["Filename"]))
            fetch(f"{SNAPSHOT}/{fields['Filename']}", deb, fields["SHA256"])
            subprocess.run(["dpkg-deb", "-x", deb, root], check=True)
            listing.write(f"{name} {fields['Version']} {fields['SHA256']}\n")
    print(f"{len(chosen)} packages in {root}")


if __name__ == "__main__":
    main()

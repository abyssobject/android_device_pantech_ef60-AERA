#!/usr/bin/env python3
"""Pack files into an AERA plugin runtime and a local .aerap package.

The runtime layout is the one AERA's extractor reads (features/browser/
runtime.cpp): an "AERAWEB1" stream, XZ compressed. The package is left
unsigned: AERA lists it as "Unofficial" and asks before installing it.
"""
import argparse
import hashlib
import json
import lzma
import os
import struct
import zipfile


def runtime_stream(members):
    out = bytearray(b"AERAWEB1" + struct.pack("<I", len(members)))
    for name, source, mode in sorted(members):
        if os.path.islink(source):
            # Mode 0 marks a symlink; its data is the target from the runtime root.
            target = os.path.normpath(os.path.join(os.path.dirname(name), os.readlink(source)))
            if target.startswith(("..", "/")):
                raise ValueError(f"escaping symlink: {name}")
            data, mode = target.encode(), 0
        else:
            with open(source, "rb") as handle:
                data = handle.read()
        encoded = name.encode()
        out += struct.pack("<HHQ", len(encoded), mode, len(data)) + encoded
        out += bytes(-len(out) % 4)
        out += data
    return bytes(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, help="static manifest fields (JSON)")
    parser.add_argument("--member", action="append", required=True,
                        metavar="PATH=SOURCE:MODE")
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    members = []
    for item in args.member:
        name, rest = item.split("=", 1)
        source, mode = rest.rsplit(":", 1)
        members.append((name, source, int(mode, 8)))

    stream = runtime_stream(members)
    # CRC32 and a 16 MiB window: within the limits of the recovery's XZ decoder.
    payload = lzma.compress(stream, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32,
                            filters=[{"id": lzma.FILTER_LZMA2,
                                      "preset": 9 | lzma.PRESET_EXTREME,
                                      "dict_size": 16 << 20}])
    with open(args.manifest, encoding="utf-8") as handle:
        manifest = json.load(handle)
    manifest.update(payload="runtime.xz",
                    payload_size=len(payload),
                    payload_sha256=hashlib.sha256(payload).hexdigest(),
                    expanded_size=len(stream),
                    expanded_sha256=hashlib.sha256(stream).hexdigest(),
                    member_count=len(members))
    text = json.dumps(manifest, indent=2) + "\n"

    os.makedirs(args.out, exist_ok=True)
    package = os.path.join(args.out, f"{manifest['id']}-{manifest['version']}-arm32.aerap")
    with zipfile.ZipFile(package, "w", zipfile.ZIP_STORED) as archive:
        for name, data in (("plugin.json", text.encode()), ("runtime.xz", payload)):
            archive.writestr(zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0)), data)
    with open(package, "rb") as handle:
        digest = hashlib.sha256(handle.read()).hexdigest()
    with open(package + ".sha256", "w", encoding="ascii") as handle:
        handle.write(f"{digest}  {os.path.basename(package)}\n")
    print(package, os.path.getsize(package), digest)


if __name__ == "__main__":
    main()

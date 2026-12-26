#!/usr/bin/env python3
"""Stage the ARMv7 AERA browser runtime from a Debian root, our Mesa and the worker.

    stage.py --root DEBIAN_ROOT --mesa MESA_INSTALL --worker BUILD_DIR --readelf LLVM_READELF OUTPUT

The file set follows the official runtime: the same GStreamer plugins (AAC by faad instead of
fdkaac, which Debian main does not ship), GIO TLS module, fonts, XKB data and certificates.
Shared libraries are added by following DT_NEEDED, so nothing else of the Debian root is taken.
"""
import argparse
import glob
import os
import shutil
import subprocess
import sys

MULTIARCH = "usr/lib/arm-linux-gnueabihf"

GSTREAMER = """app audioconvert audioparsers audioresample coreelements faad gio isomp4 matroska
openh264 opus playback typefindfunctions videoconvertscale videoparsersbad volume vpx""".split()

# Loaded by name at run time, so no DT_NEEDED entry names them.
DLOPEN = ["libEGL.so.1", "libGLESv2.so.2", "libnss_dns.so.2", "libnss_files.so.2", "libgcc_s.so.1"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("root", "mesa", "webkit", "worker", "readelf"):
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("output")
    args = parser.parse_args()
    root, mesa, webkit, out = map(os.path.realpath, (args.root, args.mesa, args.webkit, args.output))
    shutil.rmtree(out, ignore_errors=True)
    queue = []

    def inside(base, path):
        """Resolves symlinks as if base were the file system root."""
        current = os.path.join(base, path)
        for _ in range(16):
            if not os.path.islink(current):
                return current
            target = os.readlink(current)
            current = os.path.normpath(base + target if target.startswith("/")
                                       else os.path.join(os.path.dirname(current), target))
        raise SystemExit(f"symlink loop: {path}")

    def add(source, name, mode=None):
        target = os.path.join(out, name)
        if os.path.exists(target):
            return
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copyfile(source, target)
        with open(source, "rb") as handle:
            elf = handle.read(4) == b"\x7fELF"
        os.chmod(target, mode or (0o755 if elf else 0o644))
        if elf:
            queue.append(target)

    def debian(path, name=None):
        source = inside(root, path)
        if not os.path.isfile(source):
            raise SystemExit(f"missing in the Debian root: {path}")
        add(source, name or path)

    def library(soname):
        # Debian's own WebKit and Mesa libraries must never win over ours.
        for base in (mesa, webkit, root):
            source = inside(base, f"{MULTIARCH}/{soname}")
            if os.path.isfile(source):
                add(source, f"{MULTIARCH}/{soname}")
                return
        raise SystemExit(f"unresolved library: {soname}")

    for name in ("aera-browser-worker",):
        add(os.path.join(args.worker, name), f"usr/bin/{name}")
    add(os.path.join(args.worker, "libgstaeraaudio.so"), "usr/lib/gstreamer-1.0/libgstaeraaudio.so")
    for name in ("bwrap", "xdg-dbus-proxy"):
        debian(f"usr/bin/{name}")
    # WebKit looks for its processes at the path it was built with.
    for name in ("usr/libexec/wpe-webkit-2.0/WPEWebProcess",
                 "usr/libexec/wpe-webkit-2.0/WPENetworkProcess",
                 f"{MULTIARCH}/wpe-webkit-2.0/injected-bundle/libWPEInjectedBundle.so"):
        add(os.path.join(webkit, name), name)
    # The jail sets these three paths in the environment.
    for name in GSTREAMER:
        debian(f"{MULTIARCH}/gstreamer-1.0/libgst{name}.so", f"usr/lib/gstreamer-1.0/libgst{name}.so")
    debian(f"{MULTIARCH}/gstreamer1.0/gstreamer-1.0/gst-plugin-scanner",
           "usr/libexec/gstreamer-1.0/gst-plugin-scanner")
    debian(f"{MULTIARCH}/gio/modules/libgiognutls.so", "usr/lib/gio/modules/libgiognutls.so")

    for path in glob.glob(f"{mesa}/{MULTIARCH}/**/*.so*", recursive=True):
        name = os.path.relpath(path, mesa)
        real = inside(mesa, name)
        if name.startswith(f"{MULTIARCH}/dri/"):
            add(real, "usr/lib/dri/" + os.path.basename(name))
    library("libEGL_mesa.so.0")
    add(os.path.join(mesa, "usr/share/glvnd/egl_vendor.d/50_mesa.json"),
        "usr/share/glvnd/egl_vendor.d/50_mesa.json")
    add(inside(root, f"{MULTIARCH}/ld-linux-armhf.so.3"), "lib/ld-linux-armhf.so.3", 0o755)
    for soname in DLOPEN:
        library(soname)

    while queue:
        binary = queue.pop()
        dynamic = subprocess.run([args.readelf, "-d", binary], check=True,
                                 capture_output=True, text=True).stdout
        for line in dynamic.splitlines():
            if "(NEEDED)" in line:
                soname = line.split("[", 1)[1].split("]", 1)[0]
                if soname != "ld-linux-armhf.so.3":
                    library(soname)

    def tree(path):
        top = inside(root, path)
        for directory, _, files in os.walk(top, followlinks=False):
            for file in files:
                found = os.path.join(directory, file)
                source = inside(root, os.path.relpath(found, root))
                if os.path.isfile(source):
                    add(source, os.path.join(path, os.path.relpath(found, top)), 0o644)

    # fonts.conf includes conf.d links into conf.avail; resolved copies are taken.
    tree("etc/fonts")
    tree("usr/share/fontconfig/conf.avail")
    tree("usr/share/fonts/truetype/dejavu")
    tree("usr/share/X11/xkb")
    bundle = os.path.join(out, "etc/ssl/certs/ca-certificates.crt")
    os.makedirs(os.path.dirname(bundle), exist_ok=True)
    certificates = sorted(glob.glob(f"{root}/usr/share/ca-certificates/mozilla/*.crt"))
    if not certificates:
        raise SystemExit("no CA certificates")
    with open(bundle, "wb") as handle:
        for certificate in certificates:
            with open(certificate, "rb") as source:
                handle.write(source.read().rstrip(b"\n") + b"\n")
    os.chmod(bundle, 0o644)

    size = count = 0
    for directory, _, files in os.walk(out):
        for file in files:
            size += os.path.getsize(os.path.join(directory, file))
            count += 1
    print(f"{count} files, {size // (1 << 20)} MiB", file=sys.stderr)


if __name__ == "__main__":
    main()

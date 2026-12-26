#!/bin/bash
# Build Mesa for the browser runtime: freedreno only, without LLVM.
# Debian's Mesa links libLLVM (130 MB), which does not fit a RAM runtime on a 2 GB device.
# Usage: build-mesa.sh <Debian work directory> <AOSP clang bin directory>
set -euo pipefail
deb=$(cd "$1" && pwd)
llvm=$(cd "$2" && pwd)
root=$deb/root
version=26.3.3
sha256=36d5dd6f96244ceb3ab27e93cd20da63c8c57800151d032955d4d7adc81df025

tarball=$deb/mesa-$version.tar.xz
[ -f "$tarball" ] || curl -fsSL -o "$tarball" "https://archive.mesa3d.org/mesa-$version.tar.xz"
echo "$sha256  $tarball" | sha256sum -c --quiet
rm -rf "$deb/mesa-$version" "$deb/mesa-build" "$deb/mesa-install"
tar -C "$deb" -xf "$tarball"
# The browser jail has a render node but no /sys.
for patch in "$(dirname "$0")"/patches/mesa-*.patch; do
    patch -d "$deb/mesa-$version" -p1 -s <"$patch"
done

flags="'--target=armv7-linux-gnueabihf', '--sysroot=$root', '--gcc-toolchain=$root/usr', '-march=armv7-a', '-mfpu=neon', '-mfloat-abi=hard', '-D_FILE_OFFSET_BITS=64', '-D_TIME_BITS=64'"
cat >"$deb/pkg-config-armhf" <<EOF
#!/bin/sh
PKG_CONFIG_SYSROOT_DIR="$root" PKG_CONFIG_LIBDIR="$root/usr/lib/arm-linux-gnueabihf/pkgconfig:$root/usr/share/pkgconfig" exec pkg-config "\$@"
EOF
chmod 755 "$deb/pkg-config-armhf"
cat >"$deb/armhf.ini" <<EOF
[binaries]
c = ['$llvm/clang', $flags]
cpp = ['$llvm/clang++', $flags]
ar = '$llvm/llvm-ar'
strip = '$llvm/llvm-strip'
pkg-config = '$deb/pkg-config-armhf'

[built-in options]
c_link_args = ['-fuse-ld=lld', '--rtlib=libgcc', '--unwindlib=libgcc']
cpp_link_args = ['-fuse-ld=lld', '--rtlib=libgcc', '--unwindlib=libgcc']

[host_machine]
system = 'linux'
cpu_family = 'arm'
cpu = 'armv7'
endian = 'little'
EOF

PATH=$HOME/.local/bin:$PATH meson setup "$deb/mesa-build" "$deb/mesa-$version" \
    --cross-file "$deb/armhf.ini" --prefix=/usr --libdir=lib/arm-linux-gnueabihf --buildtype=release \
    -Dplatforms= -Dgallium-drivers=freedreno -Dvulkan-drivers= -Dllvm=disabled -Dglvnd=enabled \
    -Degl=enabled -Dgbm=enabled -Dgles2=enabled -Dglx=disabled -Dopengl=true -Dvideo-codecs= \
    -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled
PATH=$HOME/.local/bin:$PATH ninja -C "$deb/mesa-build" -j"${JOBS:-6}"
DESTDIR=$deb/mesa-install PATH=$HOME/.local/bin:$PATH meson install -C "$deb/mesa-build" --no-rebuild >/dev/null
find "$deb/mesa-install" -name '*.so*' -type f -exec "$llvm/llvm-strip" --strip-unneeded {} +
find "$deb/mesa-install" -name '*.so*' -o -name '*.json' | xargs ls -l

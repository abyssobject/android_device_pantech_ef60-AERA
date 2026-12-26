#!/bin/bash
# Build WPE WebKit for the browser runtime, as AERA does: the official release with the AERA
# jail patch. A distribution build cannot be used, it only knows the bubblewrap sandbox.
# Usage: build-webkit.sh <Debian work directory> <AOSP clang bin directory>
# Set CONFIGURE_ONLY=1 to stop after cmake.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
deb=$(cd "$1" && pwd)
llvm=$(cd "$2" && pwd)
root=$deb/root
version=2.52.6
sha256=b2bafef2751625b7fdf530f230ff0f542ff0eeba3590c3a989d931b2a55c858e
src=$deb/wpewebkit-$version
build=$deb/webkit-build

tarball=$deb/wpewebkit-$version.tar.xz
[ -f "$tarball" ] || curl -fsSL -o "$tarball" "https://wpewebkit.org/releases/wpewebkit-$version.tar.xz"
echo "$sha256  $tarball" | sha256sum -c --quiet
if [ ! -d "$build" ] || [ ! -f "$src/.aera-patched" ]; then
    rm -rf "$src" "$build"
    tar -C "$deb" -xf "$tarball"
    for p in "$here"/patches/0*-wpe-*.patch; do
        patch -d "$src" -p1 --forward --fuzz=0 <"$p"
    done
    touch "$src/.aera-patched"
fi

cat >"$deb/armhf.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR armv7-a)
set(CMAKE_SYSROOT $root)
set(CMAKE_C_COMPILER $llvm/clang)
set(CMAKE_CXX_COMPILER $llvm/clang++)
set(CMAKE_ASM_COMPILER $llvm/clang)
set(CMAKE_C_COMPILER_TARGET armv7-linux-gnueabihf)
set(CMAKE_CXX_COMPILER_TARGET armv7-linux-gnueabihf)
set(CMAKE_ASM_COMPILER_TARGET armv7-linux-gnueabihf)
set(CMAKE_C_COMPILER_EXTERNAL_TOOLCHAIN $root/usr)
set(CMAKE_CXX_COMPILER_EXTERNAL_TOOLCHAIN $root/usr)
set(CMAKE_AR $llvm/llvm-ar)
set(CMAKE_RANLIB $llvm/llvm-ranlib)
set(CMAKE_STRIP $llvm/llvm-strip)
set(CMAKE_C_FLAGS_INIT "-march=armv7-a -mfpu=neon -mfloat-abi=hard -mthumb -D_FILE_OFFSET_BITS=64 -D_TIME_BITS=64 -Wno-unknown-warning-option")
set(CMAKE_CXX_FLAGS_INIT "-march=armv7-a -mfpu=neon -mfloat-abi=hard -mthumb -D_FILE_OFFSET_BITS=64 -D_TIME_BITS=64 -Wno-unknown-warning-option")
set(CMAKE_ASM_FLAGS_INIT "-march=armv7-a -mfpu=neon -mfloat-abi=hard -mthumb")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld --rtlib=libgcc --unwindlib=libgcc -Wl,-z,relro,-z,now")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld --rtlib=libgcc --unwindlib=libgcc -Wl,-z,relro,-z,now")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld --rtlib=libgcc --unwindlib=libgcc -Wl,-z,relro,-z,now")
set(CMAKE_FIND_ROOT_PATH $root)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
export PKG_CONFIG_SYSROOT_DIR=$root
export PKG_CONFIG_LIBDIR=$root/usr/lib/arm-linux-gnueabihf/pkgconfig:$root/usr/share/pkgconfig

# WebRTC, WebGL, encrypted media and PDF.js are off in the official runtime too.
cmake -S "$src" -B "$build" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$deb/armhf.cmake" \
    -DCMAKE_BUILD_TYPE=Release -DPORT=WPE \
    -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib/arm-linux-gnueabihf \
    -DCMAKE_INSTALL_LIBEXECDIR=libexec \
    -DBWRAP_EXECUTABLE=/usr/bin/bwrap -DDBUS_PROXY_EXECUTABLE=/usr/bin/xdg-dbus-proxy \
    -DENABLE_WPE_PLATFORM=ON -DENABLE_WPE_PLATFORM_HEADLESS=ON -DENABLE_WPE_PLATFORM_DRM=OFF \
    -DENABLE_WPE_PLATFORM_WAYLAND=OFF -DENABLE_WPE_LEGACY_API=OFF \
    -DENABLE_DOCUMENTATION=OFF -DENABLE_INTROSPECTION=OFF -DENABLE_WEBDRIVER=OFF \
    -DENABLE_MINIBROWSER=OFF -DENABLE_API_TESTS=OFF -DENABLE_LAYOUT_TESTS=OFF \
    -DENABLE_WEBGL=OFF -DENABLE_WEB_RTC=OFF -DENABLE_MEDIA_STREAM=OFF \
    -DENABLE_ENCRYPTED_MEDIA=OFF -DENABLE_PDFJS=OFF -DENABLE_SPEECH_SYNTHESIS=OFF \
    -DENABLE_GAMEPAD=OFF -DENABLE_JOURNALD_LOG=OFF -DENABLE_WEBXR=OFF \
    -DUSE_ATK=OFF -DUSE_LIBHYPHEN=OFF -DUSE_FLITE=OFF -DUSE_LIBBACKTRACE=OFF \
    -DUSE_JPEGXL=OFF -DUSE_AVIF=OFF -DUSE_SYSPROF_CAPTURE=OFF -DUSE_SYSTEM_SYSPROF_CAPTURE=OFF
[ -z "${CONFIGURE_ONLY:-}" ] || exit 0
ninja -C "$build" -j"${JOBS:-8}"
rm -rf "$deb/webkit-install"
DESTDIR=$deb/webkit-install cmake --install "$build" >/dev/null
find "$deb/webkit-install" -type f \( -name '*.so*' -o -path '*libexec*' \) -exec "$llvm/llvm-strip" --strip-unneeded {} +
du -sh "$deb/webkit-install"

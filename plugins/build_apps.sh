#!/bin/bash
# Build the official AERA app runtimes (recorder, media, doom, retroarch) for ARMv7.
# Usage: AERA_TREE=<AERA source> AERA_SYSROOT=<Alpine armv7 root> \
#        build_apps.sh <work directory> <output directory>
# Each plugin's own source/build-runtime.sh is run unchanged except for the
# architecture names (aarch64 -> Alpine armv7).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
: "${AERA_TREE:?Set AERA_TREE to the AERA Android source checkout}"
: "${AERA_SYSROOT:?Set AERA_SYSROOT to an Alpine armv7 root with the GStreamer packages}"
S=$AERA_SYSROOT
work=$(mkdir -p "$1" && cd "$1" && pwd)
out=$(mkdir -p "$2" && cd "$2" && pwd)
clang=$AERA_TREE/prebuilts/clang/host/linux-x86/clang-r530567/bin
triple=armv7-alpine-linux-musleabihf

fetch() {  # directory url commit
    local dir=$work/$1
    if [ ! -d "$dir/.git" ]; then
        git init -q "$dir"
        git -C "$dir" remote add origin "$2"
    fi
    git -C "$dir" cat-file -e "$3^{commit}" 2>/dev/null ||
        git -C "$dir" fetch -q --depth 1 origin "$3"
    git -C "$dir" checkout -qf "$3"
    git -C "$dir" clean -qfdx
}

# Compiler wrappers: GCC runtime and libstdc++ come from the Alpine root.
for tool in clang clang++; do
    cat >"$work/$tool" <<EOF
#!/bin/sh
exec "$clang/$tool" --target=$triple --sysroot="$S" --gcc-toolchain="$S/usr" \\
    -march=armv7-a -mfpu=neon --rtlib=libgcc --unwindlib=libgcc -fuse-ld=lld -Wno-unused-command-line-argument "\$@"
EOF
    chmod 755 "$work/$tool"
done
cat >"$work/pkg-config" <<EOF
#!/bin/sh
PKG_CONFIG_SYSROOT_DIR="$S" PKG_CONFIG_LIBDIR="$S/usr/lib/pkgconfig:$S/usr/share/pkgconfig" exec pkg-config "\$@"
EOF
chmod 755 "$work/pkg-config"

build_runtime() {  # name
    sed -e "s/aarch64-alpine-linux-musl/$triple/g" \
        -e 's/ld-musl-aarch64\.so\.1/ld-musl-armhf.so.1/g' \
        -e 's/libc\.musl-aarch64\.so\.1/libc.musl-armv7.so.1/g' \
        "$work/$1/source/build-runtime.sh" >"$work/$1/source/build-runtime-armv7.sh"
    AERA_SYSROOT=$S AERA_BROWSER_SYSROOT=$S AERA_CXX="$work/clang++" AERA_CC="$work/clang" \
    AERA_PKG_CONFIG="$work/pkg-config" AERA_STRIP="$clang/llvm-strip" AERA_LLD="$clang/ld.lld" \
    AERA_ANDROID_CLANG="$clang" AERA_BROWSER_ROOT="$work/browser-root" \
    PUREDOOM_SOURCE="$work/puredoom" FREEDOOM_ARCHIVE="$work/freedoom-0.13.0.zip" \
    RETROARCH_SOURCE="$work/retroarch-src" CORE_2048_SOURCE="$work/core-2048" \
    GAMBATTE_SOURCE="$work/gambatte" RETROARCH_ASSETS_SOURCE="$work/retroarch-assets" \
    RETROARCH_OVERLAYS_SOURCE="$work/common-overlays" \
    TDLIB_SOURCE="$work/tdlib" TDLIB_BUILD="$work/tdlib-armv7" \
    AERA_TOOLCHAIN="$work/toolchain-armv7.cmake" AERA_TELEGRAM_BUILD="$work/telegram-build" \
        bash "$work/$1/source/build-runtime-armv7.sh" "$work/stage-$1"
}

# AERA Telegram links TDLib, which is built first. No API credentials are packaged.
telegram_runtime() {
    fetch telegram https://github.com/AERA-Plugins/telegram.git c96f787d7ca26148fd10aecb9e238e5e83b8d116
    local patch
    for patch in "$here/patches/telegram"/*.patch; do
        git -C "$work/telegram" apply "$patch"
    done
    AERA_SYSROOT=$S bash "$here/telegram/prepare.sh" "$work"
    rm -rf "$work/telegram-build"
    build_runtime telegram
}

package() {  # name
    local args=() file mode stage=$work/stage-$1
    while IFS= read -r file; do
        mode=644
        [ -x "$stage/$file" ] && mode=755
        args+=(--member "$file=$stage/$file:$mode")
    done < <(cd "$stage" && find . \( -type f -o -type l \) -printf '%P\n' | sort)
    python3 - "$work/$1/plugin.json" "$work/$1.manifest.json" <<'EOF'
import json, sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
manifest.pop("payload_url", None)  # this package carries its own ARM32 payload
json.dump(manifest, open(sys.argv[2], "w", encoding="utf-8"), ensure_ascii=False, indent=2)
EOF
    python3 "$here/pack_runtime.py" --manifest "$work/$1.manifest.json" --out "$out" "${args[@]}"
}

fetch recorder https://github.com/AERA-Plugins/recorder.git 46cba2651b6d73e1cd44aeb964634e2be3b112d0
fetch media https://github.com/AERA-Plugins/media.git 9310095d97c05c49b31c1ca72d069d15888b5d35
fetch doom https://github.com/AERA-Plugins/doom.git 39e440f65e28bfa6090e1daac5bc1ec756be16a8
fetch browser https://github.com/AERA-Plugins/browser.git 918b376e81bf9db49fa060331e5d81b504a64710
fetch puredoom https://github.com/Daivuk/PureDOOM.git 355cfbd16fac119718879239336ee2ea408886bd
fetch retroarch https://github.com/AERA-Plugins/retroarch.git aa5bdc9b30bfb9e1359d3bf780f234fd796970ac
fetch retroarch-src https://github.com/libretro/RetroArch.git 69a4f0ea1e8aaf442ae4858f2e7f2b31a1776576
fetch core-2048 https://github.com/libretro/libretro-2048.git 39333f7b13dc4daea7c151d9c38d22b961246343
fetch gambatte https://github.com/libretro/gambatte-libretro.git d9d6cd06382d1ced30de34d56d3609452323dab1
fetch retroarch-assets https://github.com/libretro/retroarch-assets.git 73106363e14e34c08a5854b4cfbc29f184e3b783
fetch common-overlays https://github.com/libretro/common-overlays.git 271f0b55c0716c7a18eb960a6b65b9ad6e2ea1cb

# Device patches for a plugin's own sources (patches/<name>/*.patch).
for name in recorder media doom retroarch core-2048; do
    for patch in "$here/patches/$name"/*.patch; do
        [ -e "$patch" ] && git -C "$work/$name" apply "$patch"
    done
done

# The media runtime takes AERA's audio sink element from the browser sources.
sink=$work/browser-root/usr/lib/gstreamer-1.0
mkdir -p "$sink"
# shellcheck disable=SC2046
"$work/clang" -std=c11 -Os -fPIC -shared -Wall -Wextra -Wno-unused-parameter \
    $("$work/pkg-config" --cflags gstreamer-audio-1.0 gstreamer-base-1.0) \
    "$work/browser/source/gst_aera_audio_sink.c" \
    $("$work/pkg-config" --libs gstreamer-audio-1.0 gstreamer-base-1.0) \
    -Wl,-z,relro,-z,now -o "$sink/libgstaeraaudio.so"

# AERA Streams: the Java engine needs glibc next to the musl of the player.
streams_runtime() {
    fetch streams https://github.com/AERA-Plugins/streams.git a8c54d2f4d07fd62156ff5d0e4ecb7814d365dc0
    local patch
    for patch in "$here/patches/streams"/*.patch; do
        git -C "$work/streams" apply "$patch"
    done
    bash "$here/streams/prepare.sh" "$work"
    mkdir -p "$work/browser-root/etc/ssl/certs"
    cp -L "$S/etc/ssl/certs/ca-certificates.crt" "$work/browser-root/etc/ssl/certs/"
    AERA_JAVA_ROOT=$work/jre-armv7 build_runtime streams
    local stage=$work/stage-streams glibc=$work/glibc-armhf lib
    mkdir -p "$stage/lib/arm-linux-gnueabihf"
    cp -L "$glibc/lib/ld-linux-armhf.so.3" "$stage/lib/"
    # what the launcher and the libraries of this Java runtime load
    for lib in libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 libgcc_s.so.1; do
        cp -L "$glibc/lib/arm-linux-gnueabihf/$lib" "$stage/lib/arm-linux-gnueabihf/"
    done
    # the locale the jail gives the engine
    mkdir -p "$stage/usr/lib/locale"
    cp -a "$glibc/usr/lib/locale/C.utf8" "$stage/usr/lib/locale/"
}

for name in ${AERA_APPS:-recorder media doom retroarch streams telegram}; do
    echo "== $name"
    case $name in
        streams) streams_runtime ;;
        telegram) telegram_runtime ;;
        *) build_runtime "$name" ;;
    esac
    package "$name"
done

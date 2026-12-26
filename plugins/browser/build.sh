#!/bin/bash
# Build the ARMv7 AERA browser package: WPE WebKit with the AERA jail patch, our
# freedreno-only Mesa, Debian's remaining libraries and the official AERA browser worker.
# Usage: build.sh <AERA source> <AERA-Plugins/browser checkout> <work directory> <output directory>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
aera=$(cd "$1" && pwd)
plugin=$(cd "$2" && pwd)
deb=$(mkdir -p "$3" && cd "$3" && pwd)
out=$(mkdir -p "$4" && cd "$4" && pwd)
# The compiler of the official AERA browser build; WebCore 2.52 does not compile with r530567.
llvm=$aera/prebuilts/clang/host/linux-x86/clang-r547379/bin
root=$deb/root
build=$deb/out

python3 "$here/../tools/debian_sysroot.py" "$deb" \
    libwpewebkit-2.0-dev libwpewebkit-2.0-1 libglib2.0-dev libsoup-3.0-dev libepoxy-dev \
    libgstreamer1.0-dev gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
    gstreamer1.0-plugins-bad glib-networking libgl1-mesa-dri libegl-mesa0 ca-certificates \
    fonts-dejavu-core libc6-dev libstdc++-15-dev libgcc-15-dev libdrm-dev libexpat1-dev \
    zlib1g-dev libzstd-dev libglvnd-dev libglvnd-core-dev bubblewrap xdg-dbus-proxy \
    libgcrypt20-dev libtasn1-6-dev libharfbuzz-dev libicu-dev libxkbcommon-dev libjpeg-dev \
    libpng-dev libwebp-dev libxml2-dev libxslt1-dev libsqlite3-dev libfreetype-dev \
    libfontconfig-dev liblcms2-dev libwoff-dev libseccomp-dev libgstreamer-plugins-base1.0-dev \
    libgstreamer-plugins-bad1.0-dev libgbm-dev libegl-dev libgles-dev libsysprof-capture-4-dev
for d in lib bin sbin; do [ -e "$root/$d" ] || ln -s "usr/$d" "$root/$d"; done

[ -d "$deb/mesa-install" ] || bash "$here/build-mesa.sh" "$deb" "$llvm"

wk=$deb/webkit-install
[ -d "$wk" ] || bash "$here/build-webkit.sh" "$deb" "$llvm"

# Changes to the official worker, applied once to the checkout.
for patch in "$here"/patches/0*.patch; do
    case $(basename "$patch") in *-wpe-*) continue ;; esac
    git -C "$plugin" apply --reverse --check "$patch" 2>/dev/null || git -C "$plugin" apply "$patch"
done
# The page height of this device; recovery is built with the same value.
height=$(sed -n 's/^AERA_BROWSER_FRAME_HEIGHT := *//p' "$here/../../BoardConfig.mk")

mkdir -p "$build"
export PKG_CONFIG_SYSROOT_DIR=$root
export PKG_CONFIG_LIBDIR=$root/usr/lib/arm-linux-gnueabihf/pkgconfig:$root/usr/share/pkgconfig
flags=(--target=armv7-linux-gnueabihf --sysroot="$root" --gcc-toolchain="$root/usr"
    -march=armv7-a -mfpu=neon -mfloat-abi=hard
    # Debian armhf libraries use 64-bit off_t and time_t; anything linked to them must too.
    -D_FILE_OFFSET_BITS=64 -D_TIME_BITS=64)
link=(-fuse-ld=lld --rtlib=libgcc --unwindlib=libgcc -Wl,-z,relro,-z,now -Wl,--gc-sections)
# Headers and library of the WebKit built above, never the ones of the Debian root.
read -r -a cflags <<<"-I$wk/usr/include/wpe-webkit-2.0 -I$wk/usr/include/wpe-webkit-2.0/wpe-platform $(pkg-config --cflags gio-unix-2.0 libsoup-3.0 epoxy)"
read -r -a libs <<<"-L$wk/usr/lib/arm-linux-gnueabihf -lWPEWebKit-2.0 $(pkg-config --libs gio-unix-2.0 gobject-2.0 libsoup-3.0 epoxy)"
"$llvm/clang++" "${flags[@]}" -std=c++17 -Os -g0 -Wall -Wextra -Werror "${cflags[@]}" \
    -DAERA_BROWSER_FRAME_HEIGHT="$height" -c "$plugin/source/worker.cpp" -o "$build/worker.o"
"$llvm/clang++" "${flags[@]}" "${link[@]}" "$build/worker.o" "${libs[@]}" -o "$build/aera-browser-worker"
read -r -a cflags <<<"$(pkg-config --cflags gstreamer-base-1.0)"
read -r -a libs <<<"$(pkg-config --libs gstreamer-base-1.0)"
"$llvm/clang" "${flags[@]}" -std=c11 -Os -g0 -fPIC -fvisibility=hidden -Wall -Wextra -Werror \
    "${cflags[@]}" -c "$plugin/source/gst_aera_audio_sink.c" -o "$build/gst_aera_audio_sink.o"
"$llvm/clang" "${flags[@]}" "${link[@]}" -shared "$build/gst_aera_audio_sink.o" "${libs[@]}" \
    -o "$build/libgstaeraaudio.so"
"$llvm/llvm-strip" --strip-unneeded "$build/aera-browser-worker" "$build/libgstaeraaudio.so"

stage=$deb/stage
python3 "$here/stage.py" --root "$root" --mesa "$deb/mesa-install" --webkit "$wk" --worker "$build" \
    --readelf "$llvm/llvm-readelf" "$stage"

python3 - "$plugin/plugin.json" "$deb/browser.manifest.json" <<'EOF'
import json, sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
manifest.pop("payload_url", None)  # this package carries its own ARM32 payload
json.dump(manifest, open(sys.argv[2], "w", encoding="utf-8"), ensure_ascii=False, indent=2)
EOF
args=()
while IFS= read -r file; do
    mode=644
    [ -x "$stage/$file" ] && mode=755
    args+=(--member "$file=$stage/$file:$mode")
done < <(cd "$stage" && find . \( -type f -o -type l \) -printf '%P\n' | sort)
python3 "$here/../pack_runtime.py" --manifest "$deb/browser.manifest.json" --out "$out" "${args[@]}"

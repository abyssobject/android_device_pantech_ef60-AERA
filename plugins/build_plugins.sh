#!/bin/bash
# Build the official AERA plugins written in C for ARMv7 from their sources.
# Usage: AERA_TREE=<AERA source> build_plugins.sh <work directory> <output directory>
# The sources are the published repositories at the commits below; fixes for
# upstream bugs are applied from patches/<name>/.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
: "${AERA_TREE:?Set AERA_TREE to the AERA Android source checkout}"
export AERA_TREE
work=$(mkdir -p "$1" && cd "$1" && pwd)
out=$(mkdir -p "$2" && cd "$2" && pwd)
cc=$here/cc-armv7
strip=$AERA_TREE/prebuilts/clang/host/linux-x86/clang-r530567/bin/llvm-strip
cflags="-std=c11 -Os -Wall -Wextra -Werror -ffunction-sections -fdata-sections"

fetch() {  # name commit
    local dir=$work/$1
    if [ ! -d "$dir/.git" ]; then
        git init -q "$dir"
        git -C "$dir" remote add origin "https://github.com/AERA-Plugins/$1.git"
    fi
    git -C "$dir" cat-file -e "$2^{commit}" 2>/dev/null ||
        git -C "$dir" fetch -q --depth 1 origin "$2"
    git -C "$dir" checkout -qf "$2"
    git -C "$dir" clean -qfdx
    local patch
    for patch in "$here/patches/$1"/*.patch; do
        [ -e "$patch" ] || continue
        git -C "$dir" apply "$patch"
    done
}

package() {  # name stage
    local args=() file mode
    while IFS= read -r file; do
        mode=644
        [ -x "$2/$file" ] && mode=755
        args+=(--member "$file=$2/$file:$mode")
    done < <(cd "$2" && find . -type f -printf '%P\n' | sort)
    python3 "$here/pack_runtime.py" --manifest "$work/$1/plugin.json" --out "$out" "${args[@]}"
}

# Every plugin stages into a fresh directory with usr/bin/aera-plugin in it.
stage() {
    local dir=$work/stage-$1
    rm -rf "$dir"
    mkdir -p "$dir/usr/bin"
    echo "$dir"
}

fetch settings-backup b41339d12c6bc20308e03fa600061378fd0ca751
s=$(stage settings-backup)
"$cc" $cflags "$work/settings-backup/source/main.c" -Wl,--gc-sections,-s -o "$s/usr/bin/aera-plugin"
package settings-backup "$s"

fetch sysinfo de17e774ac4954e9df079865abfe59df4c8f96fb
s=$(stage sysinfo)
python3 "$work/sysinfo/source/generate_i18n.py" "$work/sysinfo/source/main.c" \
    "$AERA_TREE/bootable/recovery/aeraui/localization/catalog/catalog.json" \
    "$work/sysinfo/source/translations.json" "$work/sysinfo/source/i18n_generated.h"
"$cc" $cflags "$work/sysinfo/source/main.c" -Wl,--gc-sections,-s -o "$s/usr/bin/aera-plugin"
package sysinfo "$s"

fetch mirror 2ca024478e2918a3ab381dd816c0712c8f500ffb
s=$(stage mirror)
"$cc" $cflags "$work/mirror/source/main.c" -Wl,--gc-sections,-z,relro,-z,now,-s -o "$s/usr/bin/aera-plugin"
mkdir -p "$s/usr/share/aera-mirror"
for f in start-aera-mirror-usb.cmd start-aera-mirror-usb.sh start-aera-mirror-usb.command README.txt; do
    cp "$work/mirror/desktop/$f" "$s/usr/share/aera-mirror/"
done
chmod 644 "$s"/usr/share/aera-mirror/*
package mirror "$s"

fetch storage-benchmark db2a6fc5e6a9fc53f0dc5cc50d7a7e8c5754aeca
src=$work/storage-benchmark
s=$(stage storage-benchmark)
(cd "$src/vendor/fio" &&
    CC="$cc" ./configure --cpu=arm --build-static \
        --disable-native --disable-numa --disable-rdma --disable-rados \
        --disable-rbd --disable-http --disable-gfapi --disable-libnfs \
        --disable-lex --disable-pmem --disable-xnvme --disable-isal \
        --disable-isal64 --disable-libblkio --disable-libzbc \
        --disable-tcmalloc --disable-dfs --disable-shm &&
    make -j"$(nproc)" fio)
"$cc" $cflags -Wno-misleading-indentation -pthread \
    "$src/source/main.c" "$src/source/bench.c" "$src/source/settings.c" \
    -Wl,--gc-sections -o "$s/usr/bin/aera-plugin"
install -m 0755 "$src/vendor/fio/fio" "$s/usr/bin/fio"
"$strip" "$s/usr/bin/fio" "$s/usr/bin/aera-plugin"
mkdir -p "$s/usr/share/licenses"
install -m 0644 "$src/vendor/fio/COPYING" "$s/usr/share/licenses/fio-GPL-2.0.txt"
install -m 0644 "$src/vendor/jsmn/LICENSE" "$s/usr/share/licenses/jsmn-MIT.txt"
package storage-benchmark "$s"

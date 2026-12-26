#!/bin/bash
# TDLib for AERA Telegram, cross-built for ARMv7 (musl) at the revision the
# plugin's README pins.
#   prepare.sh <work directory>     (build_apps.sh wrote <work>/clang, clang++)
# Needs cmake, ninja, gperf and the host's OpenSSL/zlib headers, and
# openssl-dev, zlib-dev in the Alpine root (AERA_SYSROOT).
set -euo pipefail
work=$(cd "$1" && pwd)
S=${AERA_SYSROOT:?}
clang=${AERA_TREE:?}/prebuilts/clang/host/linux-x86/clang-r530567/bin
commit=d1085f9cebc5a62379991ae1652673954f229c1f

src=$work/tdlib
if [ ! -d "$src/.git" ]; then
    git init -q "$src"
    git -C "$src" remote add origin https://github.com/tdlib/td.git
fi
git -C "$src" cat-file -e "$commit^{commit}" 2>/dev/null ||
    git -C "$src" fetch -q --depth 1 origin "$commit"
git -C "$src" checkout -qf "$commit"

# The source generators have to run on the host.
cmake -S "$src" -B "$work/tdlib-host" -G Ninja -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build "$work/tdlib-host" --target prepare_cross_compiling -j4

cat >"$work/toolchain-armv7.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR armv7)
set(CMAKE_C_COMPILER "$work/clang")
set(CMAKE_CXX_COMPILER "$work/clang++")
set(CMAKE_AR "$clang/llvm-ar" CACHE FILEPATH "")
set(CMAKE_RANLIB "$clang/llvm-ranlib" CACHE FILEPATH "")
# LTO archives use these; CMake cannot derive them from a wrapper compiler.
set(CMAKE_C_COMPILER_AR "$clang/llvm-ar" CACHE FILEPATH "")
set(CMAKE_CXX_COMPILER_AR "$clang/llvm-ar" CACHE FILEPATH "")
set(CMAKE_C_COMPILER_RANLIB "$clang/llvm-ranlib" CACHE FILEPATH "")
set(CMAKE_CXX_COMPILER_RANLIB "$clang/llvm-ranlib" CACHE FILEPATH "")
set(CMAKE_FIND_ROOT_PATH "$S")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF

cmake -S "$src" -B "$work/tdlib-armv7" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$work/toolchain-armv7.cmake" \
    -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON >/dev/null
cmake --build "$work/tdlib-armv7" --target tdclient -j"${AERA_TDLIB_JOBS:-5}"

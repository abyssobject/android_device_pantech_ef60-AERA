#!/bin/bash
# Build the ARM32 App Backup Vault package from the official restic sources.
# Usage: build.sh <work directory> <output directory>
# Needs a Go toolchain (GOROOT, or "go" in PATH); it fetches the toolchain and
# modules restic asks for, verified through sum.golang.org.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mkdir -p "$1" && cd "$1" && pwd)
out=$(mkdir -p "$2" && cd "$2" && pwd)
go=${GOROOT:+$GOROOT/bin/}go
version=0.19.1
sha256=bb9b1a19040744d26d8a79be029d4e6b189c45ccc9d8831d7fe367d3c33df725
tarball=restic-$version.tar.gz

cd "$work"
[ -f "$tarball" ] || curl -fL --retry 3 -o "$tarball" \
    "https://github.com/restic/restic/releases/download/v$version/$tarball"
echo "$sha256  $tarball" | sha256sum -c
rm -rf "restic-$version"
tar -xzf "$tarball"
for patch in "$here/../patches/appvault"/*.patch; do
    [ -e "$patch" ] || continue
    patch -d "restic-$version" -p1 --no-backup-if-mismatch <"$patch"
done

export GOENV=off GOFLAGS= GOTOOLCHAIN=go1.25.10
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
(cd "restic-$version" &&
    CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 "$go" build -mod=readonly \
        -trimpath -ldflags="-s -w -buildid=" -o "$work/restic" ./cmd/restic)

python3 "$here/../pack_runtime.py" --manifest "$here/plugin.in.json" --out "$out" \
    --member "usr/bin/restic=$work/restic:755" \
    --member "usr/share/licenses/restic/LICENSE=$work/restic-$version/LICENSE:644"

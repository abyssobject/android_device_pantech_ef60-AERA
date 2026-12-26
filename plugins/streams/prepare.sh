#!/bin/bash
# The parts of AERA Streams that upstream's build-runtime.sh expects to exist:
# the extraction engine (engine.jar) and a minimal Java 17 runtime, here for ARMv7.
#   prepare.sh <work directory>     (build_apps.sh has fetched <work>/streams)
# Java is Eclipse Temurin (glibc, hard float); its C library comes from Debian
# and goes into the plugin next to the musl one of the other programs.
set -euo pipefail
work=$(cd "$1" && pwd)
dl=$work/streams-dl
mkdir -p "$dl"

get() {  # url sha256 file
    [ -f "$3" ] && echo "$2  $3" | sha256sum -c --quiet && return
    curl -sfL -o "$3" "$1"
    echo "$2  $3" | sha256sum -c --quiet
}

# Pinned releases
T17=https://github.com/adoptium/temurin17-binaries/releases/download
T21=https://github.com/adoptium/temurin21-binaries/releases/download
jdk() {  # repository release file
    local url=$1/$2/$3 sum
    sum=$(curl -sfL "$url.sha256.txt" | cut -d' ' -f1)
    get "$url" "$sum" "$dl/$3"
}
jdk "$T17" jdk-17.0.21.1%2B2 OpenJDK17U-jdk_arm_linux_hotspot_17.0.21.1_2.tar.gz
jdk "$T17" jdk-17.0.21.1%2B2 OpenJDK17U-jdk_x64_linux_hotspot_17.0.21.1_2.tar.gz
jdk "$T21" jdk-21.0.13.1%2B2 OpenJDK21U-jdk_x64_linux_hotspot_21.0.13.1_2.tar.gz

unpack() {  # directory archive
    [ -x "$work/$1/bin/java" ] && return
    rm -rf "${work:?}/$1"
    mkdir -p "$work/$1"
    tar -xzf "$dl/$2" -C "$work/$1" --strip-components=1
}
unpack jdk-arm17 OpenJDK17U-jdk_arm_linux_hotspot_17.0.21.1_2.tar.gz
unpack jdk-host17 OpenJDK17U-jdk_x64_linux_hotspot_17.0.21.1_2.tar.gz
unpack jdk-host21 OpenJDK21U-jdk_x64_linux_hotspot_21.0.13.1_2.tar.gz

# Debian bookworm armhf C library; the archive's signed index is verified
tools=$(cd "$(dirname "$0")" && cd .. && pwd)/tools
rm -rf "$work/glibc-armhf"
python3 -I "$tools/debian_sysroot.py" "$work/glibc-deb" --suite=bookworm libc6 libc-bin libgcc-s1
cp -a "$work/glibc-deb/root" "$work/glibc-armhf"

# NewPipeExtractor, the revision the plugin's README pins
ext=$work/newpipe-extractor-upstream
if [ ! -d "$ext/.git" ]; then
    git init -q "$ext"
    git -C "$ext" remote add origin https://github.com/TeamNewPipe/NewPipeExtractor.git
fi
git -C "$ext" cat-file -e '8584a0d636ce6b8371d2c5c83dbe7f01a3d21d59^{commit}' 2>/dev/null ||
    git -C "$ext" fetch -q --depth 1 origin 8584a0d636ce6b8371d2c5c83dbe7f01a3d21d59
git -C "$ext" checkout -qf 8584a0d636ce6b8371d2c5c83dbe7f01a3d21d59

export JAVA_HOME=$work/jdk-host21
export GRADLE_USER_HOME=$work/gradle-home
# The extractor compiles with a Java 17 toolchain, which is not on the host.
gradle_args=(-q --no-daemon -Dorg.gradle.jvmargs=-Xmx1g
    -Porg.gradle.java.installations.paths="$work/jdk-host17")
(cd "$ext" && ./gradlew "${gradle_args[@]}" :extractor:jar)
"$ext/gradlew" "${gradle_args[@]}" -p "$work/streams" fatJar

# The module list of upstream's make-java-runtime.sh, with the ARMv7 modules
rm -rf "$work/jre-armv7"
"$work/jdk-host17/bin/jlink" --module-path "$work/jdk-arm17/jmods" \
    --add-modules java.base,java.net.http,java.logging,java.xml,java.scripting,java.naming,java.security.jgss,jdk.crypto.ec,jdk.unsupported,jdk.localedata,jdk.charsets \
    --no-header-files --no-man-pages --compress=2 --output "$work/jre-armv7"

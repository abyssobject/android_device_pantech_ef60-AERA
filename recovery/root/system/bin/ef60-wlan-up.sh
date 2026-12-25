#!/system/bin/sh
# Brings wlan0 up for AERA (mainline wcn36xx, built into the kernel).
# The WCNSS firmware is not part of this image: it is read, read only, from the
# modem partition of the phone and from the installed ROM.
log() { echo "ef60-wlan: $*" >>/tmp/recovery.log; }

# wpa_cli (user wifi) binds its reply socket here; the init of a ROM makes it too
mkdir -p /data/vendor/wifi/wpa/sockets
chown wifi:wifi /data/vendor/wifi /data/vendor/wifi/wpa /data/vendor/wifi/wpa/sockets
chmod 0770 /data/vendor/wifi/wpa/sockets

[ -e /sys/class/net/wlan0 ] && exit 0

FW=/vendor/firmware
WORK=/tmp/ef60-wlan
mkdir -p "$WORK/modem" "$WORK/system" "$FW/wlan/prima" /vendor/etc/wifi

copy() { # filesystem partition files...
    fs=$1 part=$2 dir=$WORK/$2
    mount -t "$fs" -o ro "/dev/block/by-name/$part" "$dir" || { log "cannot mount $part"; return 1; }
    shift 2
    ok=0
    for f in $1; do cp "$dir"/$f "$2" || ok=1; done
    umount "$dir"
    return $ok
}
copy vfat modem "image/wcnss.*" "$FW/" || exit 1
copy ext4 system "system/vendor/firmware/wlan/prima/*" "$FW/wlan/prima/" || exit 1

for r in /sys/class/remoteproc/remoteproc*; do
    [ "$(cat "$r/firmware")" = wcnss.mdt ] || continue
    [ "$(cat "$r/state")" = running ] || echo start >"$r/state" || { log "cannot start WCNSS"; exit 1; }
done

# wlan0 appears when the firmware has answered
n=0
while [ ! -e /sys/class/net/wlan0 ] && [ $n -lt 150 ]; do sleep 0.1; n=$((n + 1)); done
[ -e /sys/class/net/wlan0 ] || { log "wlan0 did not appear"; exit 1; }
log "wlan0 is up"

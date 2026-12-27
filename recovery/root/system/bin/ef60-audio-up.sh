#!/system/bin/sh
# The sound card of the ef60 appears when the audio DSP runs. Its firmware is not part of
# this image: it is read, read only, from the modem partition of the phone.
log() { echo "ef60-audio: $*" >>/tmp/recovery.log; }

FW=/vendor/firmware
DIR=/tmp/ef60-audio/modem
mkdir -p "$DIR" "$FW"
mount -t vfat -o ro /dev/block/by-name/modem "$DIR" || { log "cannot mount modem"; exit 1; }
cp "$DIR"/image/adsp.* "$FW/"
ok=$?
umount "$DIR"
[ $ok = 0 ] || { log "cannot copy the ADSP firmware"; exit 1; }

for r in /sys/class/remoteproc/remoteproc*; do
    [ "$(cat "$r/firmware")" = adsp.mdt ] || continue
    [ "$(cat "$r/state")" = running ] && continue
    echo start >"$r/state" || { log "cannot start the ADSP"; exit 1; }
    log "ADSP started"
done

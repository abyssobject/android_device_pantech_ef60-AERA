#!/system/bin/sh
# Copies the fingerprint HAL of the installed ROM (and the libraries only it has) out of the
# system partition for AERA's fingerprint helper. Mounted read-only and released at once, so
# that wiping and flashing the ROM are not affected.
DIR=/tmp/ef60-fingerprint
MNT=$DIR/system
MODULE=$DIR/fingerprint.fpc1080.so

[ -f $MODULE ] && exit 0
mkdir -p $MNT || exit 1
chmod 0755 $DIR
mount -t ext4 -o ro /dev/block/by-name/system $MNT 2>/dev/null ||
    mount -t f2fs -o ro /dev/block/by-name/system $MNT 2>/dev/null ||
    mount -t erofs -o ro /dev/block/by-name/system $MNT || exit 1
# system-as-root image: the tree is below system/
LIB=$MNT/system/vendor/lib
[ -d $LIB ] || LIB=$MNT/vendor/lib
ok=1
cp $LIB/libfpc1080_jni.so $LIB/libfpc1080bmp.so $DIR/ && cp $LIB/hw/fingerprint.fpc1080.so $MODULE.part || ok=0
umount $MNT && rmdir $MNT
[ $ok = 1 ] || exit 1
chmod 0755 $DIR/*.so $MODULE.part
mv $MODULE.part $MODULE
setprop vendor.aera.fingerprint.module $MODULE
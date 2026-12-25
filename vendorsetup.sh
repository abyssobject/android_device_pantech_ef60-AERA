#
# AERA build settings for ef60 (read by build/envsetup.sh)
#
FDEVICE="ef60"

if [ "$AERA_BUILD_DEVICE" = "$FDEVICE" ] || [ "$1" = "$FDEVICE" ]; then
	export LC_ALL="C"
	export AERA_BUILD_DEVICE="$FDEVICE"
	export AERA_PRODUCT_PREFIX=AERA
	# Stable turns on AERA's advanced security, which stops adbd and MTP when recovery
	# starts; this port is not a released Stable build.
	export AERA_BUILD_TYPE=Beta
	export AERA_TARGET_DEVICES="ef60,ef60s,ef61k,ef62l"
	export AERA_USE_UPDATED_MAGISKBOOT=1
	export AERA_USE_BASH_SHELL=1
	export AERA_ASH_IS_BASH=1
	export AERA_USE_XZ_UTILS=1
	export AERA_SETTINGS_ROOT_DIRECTORY=/data/recovery
	export AERA_MISCELLANEOUS_ROOT_DIRECTORY=/sdcard
fi

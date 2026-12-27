#
# SPDX-License-Identifier: Apache-2.0
#
# Pantech VEGA Secret UP (IM-A900S/K/L, ef60): AERA Recovery aera-16.0 on mainline Linux 7.x.
# Hardware values come from the Lunaris AOSP 3.14 tree of the device
# (github.com/abyssobject/android_device_pantech_ef60, branch Lunaris-AOSP-3.14/7.x) and from the
# TWRP tree that was tested on the phone (android_device_pantech_ef60-twrp-linux7).
#
DEVICE_PATH := device/pantech/ef60

# MSM8974, Krait, 32-bit only
TARGET_ARCH := arm
TARGET_ARCH_VARIANT := armv7-a-neon
TARGET_CPU_ABI := armeabi-v7a
TARGET_CPU_ABI2 := armeabi
TARGET_CPU_VARIANT := krait
TARGET_CPU_VARIANT_RUNTIME := krait
TARGET_BOARD_PLATFORM := msm8974
TARGET_BOOTLOADER_BOARD_NAME := MSM8974
TARGET_NO_BOOTLOADER := true
TARGET_SCREEN_DENSITY := 480

# Kernel: the prebuilt of the ROM (prebuilt/VERSION names the source commit)
TARGET_PREBUILT_KERNEL := $(DEVICE_PATH)/prebuilt/zImage
TARGET_FORCE_PREBUILT_KERNEL := true
BOARD_KERNEL_IMAGE_NAME := zImage
BOARD_KERNEL_BASE := 0x00000000
BOARD_KERNEL_PAGESIZE := 2048
# The boot loader puts the ramdisk at 0x02000000, whatever address the header has. The frame buffer with
# its logo is at 0x03200000: a larger ramdisk is written over the picture on the screen, and the kernel
# cannot reserve the frame buffer any more. mkbootimg.mk checks the size.
BOARD_MKBOOTIMG_ARGS := --kernel_offset 0x00008000 --ramdisk_offset 0x02000000 --tags_offset 0x01e00000
EF60_RAMDISK_MAX_SIZE := 18874368
# The same command line as the ROM (voltage, GPU and clock parameters included). The boot loader
# passes 511 bytes of it, no more.
BOARD_KERNEL_CMDLINE := androidboot.boot_devices=soc/f9824900.mmc
BOARD_KERNEL_CMDLINE += androidboot.usbcontroller=ci_hdrc.0
BOARD_KERNEL_CMDLINE += printk.devkmsg=on loop.max_part=7
BOARD_KERNEL_CMDLINE += fw_devlink.sync_state=timeout
BOARD_KERNEL_CMDLINE += androidboot.init_fatal_reboot_target=recovery
BOARD_KERNEL_CMDLINE += mem_sleep_default=deep cpuidle_qcom_spm.deep_l2=2 cpuidle_qcom_spm.deep_wake_s=900
BOARD_KERNEL_CMDLINE += log_buf_len=2M panic=10 softlockup_panic=1
BOARD_KERNEL_CMDLINE += ef60_gx_vote.auto_ms=8000 msm.hang_debug=1
BOARD_KERNEL_CMDLINE += ef60_krait_cpufreq.enable=1 ef60_krait_cpufreq.volt=1
BOARD_KERNEL_CMDLINE += ef60_krait_cpufreq.max_khz=2265600 ef60_krait_cpufreq.cx_turbo=1
BOARD_KERNEL_CMDLINE += gpu_sched.sched_policy=2
# No "twrpfastboot=1": the boot loader passes 511 bytes of the command line and the line above is
# already close to it (an extra word would cut off the last parameter). The flag would also be in the
# image that is started from the recovery partition. The command line stays the one of the ROM.
TW_NO_FASTBOOT_BOOT := true

# The Pantech boot loader takes the device tree from a QCDT block (mkbootimg.mk)
BOARD_CUSTOM_BOOTIMG := true
BOARD_CUSTOM_BOOTIMG_MK := $(DEVICE_PATH)/mkbootimg.mk

# Partitions (stock layout)
BOARD_FLASH_BLOCK_SIZE := 131072
BOARD_BOOTIMAGE_PARTITION_SIZE := 33554432
BOARD_RECOVERYIMAGE_PARTITION_SIZE := 33554432
BOARD_CACHEIMAGE_PARTITION_SIZE := 209715200
BOARD_CACHEIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_SYSTEMIMAGE_PARTITION_SIZE := 2566914048
BOARD_SYSTEMIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_USERDATAIMAGE_PARTITION_SIZE := 8625569280
# The ROM has no vendor partition (/vendor is a link to /system/vendor). No system image is built here,
# and the recovery installs files into a real /vendor directory of the ramdisk.
TARGET_COPY_OUT_VENDOR := vendor
TARGET_USERIMAGES_USE_EXT4 := true
TARGET_USERIMAGES_USE_F2FS := true
AB_OTA_UPDATER := false
TARGET_OTA_ASSERT_DEVICE := ef60,ef60s,ef61k,ef62l,IM-A900S,IM-A900K,IM-A900L

# Recovery
TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/recovery/root/system/etc/recovery.fstab
TARGET_RECOVERY_PIXEL_FORMAT := RGBX_8888
RECOVERY_SDCARD_ON_DATA := true
BOARD_HAS_NO_SELECT_BUTTON := true
# Empty on purpose: no text images of the AOSP recovery screen (set automatically for xxhdpi).
TARGET_RECOVERY_UI_SCREEN_WIDTH :=

# Build
ALLOW_MISSING_DEPENDENCIES := true
BUILD_BROKEN_DUP_RULES := true
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true
BUILD_BROKEN_MISSING_REQUIRED_MODULES := true

# recovery base
TW_THEME := portrait_hdpi
TW_DEVICE_VERSION := ef60
TW_EXTRA_LANGUAGES := true
TW_DEFAULT_LANGUAGE := en
# AERA's own interface reads these names, not the TW_ ones above (which only
# install the fallback fonts). Without them it is built with English only.
AERA_DEFAULT_LANGUAGE := en
AERA_EXTRA_LANGUAGES := true
# the reboot menu offers Fastbootd; without this the daemon is not in the image
AERA_INCLUDE_FASTBOOTD := true
TW_BRIGHTNESS_PATH := "/sys/class/backlight/fd922800.dsi.0/brightness"
TW_MAX_BRIGHTNESS := 216
TW_DEFAULT_BRIGHTNESS := 108
TW_CUSTOM_CPU_TEMP_PATH := "/sys/class/thermal/thermal_zone5/temp"
TW_CUSTOM_BATTERY_PATH := "/sys/class/power_supply/battery"
TW_FRAMERATE := 60
# The ROM fstab has two lines (ext4, f2fs) for /data; the recovery would keep the last one only and
# mount f2fs with ext4 options. recovery.fstab holds what the recovery needs.
TW_SKIP_ADDITIONAL_FSTAB := true
TW_NO_EXFAT_FUSE := true
TW_INCLUDE_NTFS_3G := true
# The RTC is a read-only counter. The ROM (ef60-timekeepd) saves the seconds to add to it.
TW_RTC_OFFSET_FILE := /data/vendor/ef60_time/offset

# The vibrator is an input force-feedback device (pm8xxx_vib_ffmemless), there is no
# timed_output or vibrator HAL in recovery.
TW_SUPPORT_INPUT_FF_HAPTICS := true
# recovery/root has its own init.recovery.usb.rc (configfs)
TW_EXCLUDE_DEFAULT_USB_INIT := true
TW_USE_TOOLBOX := true
TW_EXCLUDE_APEX := true
TW_EXCLUDE_PYTHON := true
TW_EXCLUDE_LPDUMP := true
TW_EXCLUDE_LPTOOLS := true
# nothing in the recovery links or loads libxml2 (0.8 MB)
TW_EXCLUDE_LIBXML2 := true
# Libraries that libtar needs (TW_INCLUDE_CRYPTO_FBE) and the list of AERA
# (bootable/recovery/prebuilt/Android.mk) does not name: without them recovery does not start.
# mkbootimg.mk checks that every library the ramdisk needs is in it (tools/check-needed.py).
TW_RECOVERY_ADDITIONAL_RELINK_LIBRARY_FILES += \
    $(TARGET_OUT_SHARED_LIBRARIES)/android.hardware.boot-V1-ndk.so \
    $(TARGET_OUT_SHARED_LIBRARIES)/libboot_control_client.so \
    $(TARGET_OUT_SHARED_LIBRARIES)/libsysutils.so
# File based encryption (Adiantum, policy v1) with keystore2
TW_INCLUDE_CRYPTO := true
TW_INCLUDE_CRYPTO_FBE := true
# Set up data/media before the DE keys are installed: setting it up unmounts /data, and an
# unmount drops the keys from the file system.
TW_PREPARE_DATA_MEDIA_EARLY := true
TW_USE_FSCRYPT_POLICY := 1

# system/vold (vold_defaults) reads this from the makeVarsPlugin Soong namespace,
# which nothing in the AERA tree exports.  Without it libvold is built for v2
# policies while libtar (Android.mk) is built for v1: tar allocates a v1 struct
# and libvold memsets a v2 one, which corrupts the heap during a backup.
SOONG_CONFIG_NAMESPACES += makeVarsPlugin
SOONG_CONFIG_makeVarsPlugin += TW_USE_FSCRYPT_POLICY
SOONG_CONFIG_makeVarsPlugin_TW_USE_FSCRYPT_POLICY := $(TW_USE_FSCRYPT_POLICY)
TARGET_RECOVERY_DEVICE_MODULES += \
    ef60.keymint.recovery \
    ef60.gatekeeper.recovery
RECOVERY_BINARY_SOURCE_FILES += \
    $(TARGET_OUT_EXECUTABLES)/ef60.keymint.recovery \
    $(TARGET_OUT_EXECUTABLES)/ef60.gatekeeper.recovery
# the wpa_supplicant of the recovery is the vendor build and links the vendor libnl
RECOVERY_LIBRARY_SOURCE_FILES += $(TARGET_OUT_VENDOR_SHARED_LIBRARIES)/libnl.so

# AERA
AERA_MAINTAINER := abyssobject
# the panel is 1080x1920; the UI scales the stock 1080-wide units by 4/3 (1440x2560 canvas)
AERA_UI_ADAPTIVE_RESOLUTION := true
AERA_SCREEN_H := 1920
# Browser page height that fits below its toolbar on this 16:9 panel: 2100 of the
# 1392 wide viewport, in 1080 wide frame pixels. plugins/browser/build.sh reads it too.
AERA_BROWSER_FRAME_HEIGHT := 1629
AERA_STATUS_H := 72
AERA_STATUS_INDENT_LEFT := 48
AERA_STATUS_INDENT_RIGHT := 48
AERA_CLOCK_POS := 1
# The camera flash LED (qcom,flash-led) registers as white:torch.
AERA_FL_PATH1 := /sys/class/leds/white:torch

# The Logcat quick setting records what logd holds; without these two the
# recovery has neither program and saves an empty logcat.txt.
AERA_INCLUDE_LOGCAT := true
TARGET_USES_LOGD := true
# no health HAL in this recovery
AERA_USE_LEGACY_BATTERY_SERVICES := 1
AERA_DISABLE_MIUI_SPECIFIC_FEATURES := 1
# the boot image of the ROM is a QCDT image the patch tools do not know, and its fstab keeps
# file based encryption
AERA_DONT_PATCH_ON_FRESH_INSTALLATION := 1
AERA_DONT_PATCH_ENCRYPTED_DEVICE := 1
AERA_QUICK_BACKUP_LIST := /boot;/data;
# sold in Korea only: UTC+9
AERA_DEFAULT_TIMEZONE := JST-9;JSTDT

# Wi-Fi, PC connection and network storage. WCNSS with the mainline wcn36xx driver: nl80211.
# recovery/root/system/bin/ef60-wlan-up.sh brings the interface up.
AERA_ENABLE_WLAN := 1

# Fingerprint unlock with the FPC1080 on the back: the HAL module of the installed ROM,
# copied from the system partition (ef60-fingerprint.sh) and loaded by AERA's legacy helper.
AERA_SUPPORT_FINGERPRINT := 1
AERA_FINGERPRINT_BACKEND := legacy

# Mobile data on the MSM8974 modem (cellular/): the provider and the EFS file server, which opens
# the modem's partitions read only.
AERA_ENABLE_MOBILE_DATA := 1
TARGET_RECOVERY_DEVICE_MODULES += \
    aera-cellular-provider \
    ef60-rmtfs
RECOVERY_BINARY_SOURCE_FILES += \
    $(TARGET_OUT_EXECUTABLES)/aera-cellular-provider \
    $(TARGET_OUT_EXECUTABLES)/ef60-rmtfs

# Sound of the plugins: the bridge AERA looks for before its silent one (audio/), and
# recovery/root/system/bin/ef60-audio-up.sh, which starts the DSP of the sound card.
TARGET_RECOVERY_DEVICE_MODULES += aera-audio-bridge
RECOVERY_BINARY_SOURCE_FILES += $(TARGET_OUT_EXECUTABLES)/aera-audio-bridge

# mkbootimg.mk packs the runtime itself:the decoder of its branch filter goes into the
# bootstrap (bootable/recovery/runtime_compression).
TARGET_RECOVERY_DEVICE_MODULES += aera-unbcj
BOARD_WPA_SUPPLICANT_DRIVER := NL80211
WPA_SUPPLICANT_VERSION := VER_0_8_X

# SELinux stays enforcing: sepolicy/private/recovery.te lists what the recovery needs. The neverallow
# rules of the platform say that the recovery never writes to /data, which is its purpose; they are
# checks of the build for the ROM (CTS), and this tree builds a recovery only.
SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += $(DEVICE_PATH)/sepolicy/private
SELINUX_IGNORE_NEVERALLOWS := true

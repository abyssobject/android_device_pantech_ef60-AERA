#
# SPDX-License-Identifier: Apache-2.0
#
# AERA Recovery (aera-16.0) for the Pantech VEGA Secret UP (ef60)
#
$(call inherit-product, $(SRC_TARGET_DIR)/product/base.mk)
$(call inherit-product, vendor/twrp/config/common.mk)

# ef60 launched with Android 4.4. Unset, the build takes 10000 and enforces the VINTF kernel
# requirements of new devices.
$(call inherit-product, $(SRC_TARGET_DIR)/product/product_launched_with_k.mk)

# Fastbootd under the USB ID of this phone's boot loader fastboot (18d1:d00d): a PC that can
# flash through the boot loader then has the driver for fastbootd as well.
PRODUCT_VENDOR_PROPERTIES += ro.recovery.usb.fastboot.pid=D00D

# Certificate (public) of the key the ef60 ROM releases are signed with ("Zip signature verification")
PRODUCT_EXTRA_RECOVERY_KEYS += \
    device/pantech/ef60/security/ef60-releasekey

PRODUCT_DEVICE := ef60
PRODUCT_NAME := twrp_ef60
PRODUCT_BRAND := VEGA
PRODUCT_MODEL := IM-A900
PRODUCT_MANUFACTURER := Pantech

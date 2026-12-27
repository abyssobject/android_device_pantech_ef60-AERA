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

# Certificate (public) of the key the ef60 ROM releases are signed with ("Zip signature verification")
PRODUCT_EXTRA_RECOVERY_KEYS += \
    device/pantech/ef60/security/ef60-releasekey

PRODUCT_DEVICE := ef60
PRODUCT_NAME := twrp_ef60
PRODUCT_BRAND := VEGA
PRODUCT_MODEL := IM-A900
# The spelling of the ROM: the fingerprint matcher keys its templates with it.
PRODUCT_MANUFACTURER := PANTECH

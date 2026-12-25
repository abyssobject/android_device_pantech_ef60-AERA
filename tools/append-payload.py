#!/usr/bin/env python3
"""append-payload.py IMAGE PAYLOAD PARTITION_SIZE: store PAYLOAD at the end of the partition image.

The offset is the one pack_ramdisk.py wrote into the ramdisk: the partition size minus the payload
size rounded up to 4 KiB. The boot loader reads only kernel, ramdisk and device tree.
"""
import sys

image, payload, size = sys.argv[1], open(sys.argv[2], 'rb').read(), int(sys.argv[3])
data = open(image, 'rb').read()
offset = size - ((len(payload) + 4095) & ~4095)
if len(data) > offset:
    sys.exit('boot image (%d) and runtime payload (%d) do not fit into %d bytes'
             % (len(data), len(payload), size))
open(image, 'wb').write(data + bytes(offset - len(data)) + payload)
print('boot image %d, payload %d at %d, %d bytes free' % (len(data), len(payload), offset, offset - len(data)))

#!/usr/bin/env python3
"""edid-4k-rb.py IN OUT -- a monitor's EDID with 3840x2160 at 25 and 24 Hz
added, in timings an Ivy Bridge HDMI port can send.

i915 caps HDMI on Ironlake, Sandy Bridge and Ivy Bridge at a 225 MHz pixel
clock. A 4K monitor offers its 24, 25 and 30 Hz modes in the CTA (television)
timings, at 297 MHz, so the driver drops every 4K mode and the screen stops at
1920x1080. 30 Hz cannot fit at all: 3840 x 2160 x 30 is 249 million visible
pixels a second before any blanking. 25 and 24 Hz do fit with CVT reduced
blanking (a horizontal blank of 160 pixels, a vertical blank of at least
460 us): 218.50 and 209.75 MHz.

The two modes take the place of two detailed timings the port cannot drive
anyway (a pixel clock above 225 MHz): those of the CTA extension first, then
the base block's, never the base block's first, which is the monitor's
preferred mode. Fails if there are fewer than two. IN is read as it is, so
read it from /sys/class/drm/card*-<connector>/edid while no override is on.
Each block's checksum is recomputed. edid-override.sh puts the result to use.
"""
import sys

LIMIT_10KHZ = 22500     # i915's HDMI ceiling on display versions 5 to 7

# CVT reduced blanking (v1): pixel clock in 10 kHz, h active, front porch,
# sync, back porch, v active, front porch, sync, back porch, what it is.
MODES = [
    (21850, 3840, 48, 32, 80, 2160, 3, 5, 18, '3840x2160 @ 24.989 Hz, 218.50 MHz'),
    (20975, 3840, 48, 32, 80, 2160, 3, 5, 17, '3840x2160 @ 23.997 Hz, 209.75 MHz'),
]


def dtd(mode, size):
    """An 18-byte detailed timing descriptor; size is the image size bytes."""
    pclk, ha, hfp, hsw, hbp, va, vfp, vsw, vbp, _ = mode
    hb, vb = hfp + hsw + hbp, vfp + vsw + vbp
    b = bytearray(18)
    b[0:2] = pclk.to_bytes(2, 'little')
    b[2], b[3], b[4] = ha & 255, hb & 255, (ha >> 8) << 4 | hb >> 8
    b[5], b[6], b[7] = va & 255, vb & 255, (va >> 8) << 4 | vb >> 8
    b[8], b[9] = hfp & 255, hsw & 255
    b[10] = (vfp & 15) << 4 | (vsw & 15)
    b[11] = (hfp >> 8) << 6 | (hsw >> 8) << 4 | (vfp >> 4) << 2 | (vsw >> 4)
    b[12:15] = size
    b[17] = 0x1A        # digital separate sync, hsync +, vsync - (as CVT-RB)
    return b


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    d = bytearray(open(sys.argv[1], 'rb').read())
    if d[:8] != b'\x00\xff\xff\xff\xff\xff\xff\x00' or len(d) != 128 * (1 + d[126]):
        sys.exit(f'{sys.argv[1]}: not an EDID')

    slots = []
    for ext in range(128, len(d), 128):
        dofs = d[ext + 2]
        if d[ext] != 0x02 or dofs < 4:
            continue
        o = ext + dofs
        while o + 18 <= ext + 127 and d[o] | d[o + 1]:
            slots.append(o)
            o += 18
    slots += [o for o in (72, 90, 108) if d[o] | d[o + 1]]
    slots = [o for o in slots if int.from_bytes(d[o:o + 2], 'little') > LIMIT_10KHZ]
    if len(slots) < len(MODES):
        sys.exit(f'Only {len(slots)} detailed timing(s) above 225 MHz to replace; '
                 f'{len(MODES)} are needed.')

    size = d[54 + 12:54 + 15]   # the preferred mode's: the panel's own size
    for o, mode in zip(slots, MODES):
        was = int.from_bytes(d[o:o + 2], 'little') / 100
        d[o:o + 18] = dtd(mode, size)
        print(f'byte {o}: {was:.2f} MHz timing -> {mode[-1]}')
    for blk in range(0, len(d), 128):
        d[blk + 127] = -sum(d[blk:blk + 127]) & 255
    open(sys.argv[2], 'wb').write(d)


if __name__ == '__main__':
    main()

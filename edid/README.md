# 4K at 25 Hz from Ivy Bridge HDMI

On a Gigabyte Z77M-D3H (Ivy Bridge, HD 4000), a 4K monitor on the board's HDMI
port stops at 1920x1080. The Linux driver (i915) caps HDMI on that generation
at a 225 MHz pixel clock, and a 4K monitor offers its 24, 25 and 30 Hz modes
in television timings at 297 MHz, so every 4K mode is dropped. The board has
no DisplayPort, and its DVI is single-link (165 MHz). VGA is not capped this
way, which is why a 2560x1440 monitor runs at 60 Hz there (241.5 MHz).

| Mode | Pixel clock | On this HDMI port |
|---|---|---|
| 3840x2160 at 30 Hz, the monitor's own timing | 297 MHz | dropped |
| 3840x2160 at 30 Hz, at the very least | 249 MHz | impossible: that is the visible pixels alone |
| 3840x2160 at 25 Hz, reduced blanking | 218.50 MHz | fits |
| 3840x2160 at 24 Hz, reduced blanking | 209.75 MHz | fits |

So the monitor's EDID (the description it sends of the modes it accepts) is
replaced by a copy that also offers the last two. Tested on dragon on
2026-12-06 with a Samsung U32J590: 4K at 25 Hz, crisp text, fine for terminals;
the pointer, scrolling and video at 25 Hz are another matter.

- `u32j590-rb.edid`: that copy, for the Samsung U32J590.
- `edid-4k-rb.py IN OUT`: makes one for any monitor. The two modes take the
  place of two timings the port cannot drive anyway.
- `edid-override.sh on|off|status CONNECTOR [FILE]`: puts one to use, until
  `off` or the next reboot.

## Use

```
./edid-override.sh status HDMI-A-2                    # with the monitor on the board's HDMI
./edid-override.sh on HDMI-A-2 u32j590-rb.edid        # asks for sudo
```

Then unplug the monitor's cable and plug it back in: GNOME reads the new list
of modes only on a real hotplug. In Settings, Displays, choose 3840 x 2160 and
25 Hz. If the screen stays black, wait: GNOME switches back after 20 seconds.
`./edid-override.sh off HDMI-A-2`, and the cable again, undoes it.

For another monitor, read its own EDID while no override is on, then make the
copy:

```
cat /sys/class/drm/card0-HDMI-A-2/edid > mine.edid
./edid-4k-rb.py mine.edid mine-rb.edid
```

## For good (not tested)

The kernel can load an EDID file at every boot: put it in
`/usr/lib/firmware/edid/`, add `drm.edid_firmware=HDMI-A-2:edid/u32j590-rb.edid`
to the kernel command line, and put the file in the initramfs too, since i915
loads there (for dracut, a file in `/etc/dracut.conf.d/` with
`install_items+=" /usr/lib/firmware/edid/u32j590-rb.edid "`). That suits a
machine managed by hand. On a clone kept in sync by `install.sh`, the command
line comes from the workstation's `/etc/default/grub` at every sync, so it
would need another route.

#!/bin/bash
set -euo pipefail

# edid-override.sh on CONNECTOR FILE   use FILE as that monitor's EDID
# edid-override.sh off CONNECTOR       back to the monitor's own
# edid-override.sh status CONNECTOR [FILE]
#                                      the 4K modes the kernel offers, and
#                                      whether FILE is the EDID in use
#
# CONNECTOR is the name in /sys/class/drm without the card: HDMI-A-2, say.
# FILE is an EDID made by edid-4k-rb.py, such as u32j590-rb.edid.
#
# The override is the kernel's debugfs edid_override: in memory only, so a
# reboot ends it as surely as "off". GNOME reads the new mode list only on a
# real hotplug, so unplug the monitor's cable and plug it back in (logging
# out and in should do too). Writing "detect" to the connector's sysfs status,
# done here, makes the kernel read the port again but tells nobody, and a
# synthetic uevent's HOTPLUG=1 arrives as SYNTH_ARG_HOTPLUG=1, which mutter
# ignores (both tried on dragon, 2026-12-06). Then pick the mode in Settings,
# Displays; with no picture, wait: GNOME switches back after 20 seconds.

usage() { sed -n '4,8p' "$0" | sed 's/^# //' >&2; exit 2; }

[ $# -ge 2 ] || usage
action=$1
conn=$2

sysfs=""
for c in /sys/class/drm/card*-"$conn"; do
    if [ -e "$c" ]; then sysfs=$c; break; fi
done
[ -n "$sysfs" ] || { echo "No connector $conn in /sys/class/drm." >&2; exit 1; }
card=${sysfs##*/card}
card=${card%%-*}
debug=/sys/kernel/debug/dri/$card/$conn/edid_override

show() {
    echo "$conn: $(cat "$sysfs/status"), $(grep -c '^3840x2160$' "$sysfs/modes" || true) mode(s) at 3840x2160 in the kernel's list"
}

case $action in
    on)
        [ $# -eq 3 ] || usage
        file=$3
        size=$(stat -c %s "$file")
        [ $((size % 128)) -eq 0 ] && [ "$size" -gt 0 ] || { echo "$file is not an EDID." >&2; exit 1; }
        sudo tee "$debug" < "$file" >/dev/null
        echo detect | sudo tee "$sysfs/status" >/dev/null
        if cmp -s "$sysfs/edid" "$file"; then
            echo "$conn now uses $file."
        else
            echo "$conn does not show $file as its EDID: is a monitor connected?" >&2
            exit 1
        fi
        show
        echo "Now unplug the monitor's cable and plug it back in, for GNOME to see the new modes."
        ;;
    off)
        # The bare word: "reset" with a newline would be taken for an EDID.
        printf reset | sudo tee "$debug" >/dev/null
        echo detect | sudo tee "$sysfs/status" >/dev/null
        echo "$conn uses the monitor's own EDID again."
        show
        echo "Unplug the monitor's cable and plug it back in, for GNOME to see the change."
        ;;
    status)
        show
        if [ $# -eq 3 ]; then
            if cmp -s "$sysfs/edid" "$3"; then echo "In use: $3"; else echo "Not in use: $3"; fi
        fi
        ;;
    *)
        usage
        ;;
esac

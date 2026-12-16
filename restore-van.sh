#!/bin/bash
set -euo pipefail

# An example of install.sh in use: restore-thinkpad.sh for van, whose BIOS cannot
# boot from NVMe. The clone that backup.sh kept on the portable T7 (its root-x99
# slot) is synced onto the internal disks as init-van.sh laid them out -- BIOS
# Boot, the ESP and /boot on the SATA SSD the BIOS can read, / and /data/disk3
# on the NVMe -- and --preserve leaves van's own addresses alone.
# The T7's data partition is mirrored afterwards, never alongside (see restore-t7.sh).
# Run from a third system, with neither the T7 nor the internal disks in use.
#
# van itself has been managed by hand since 2026-12-05: its system has drifted
# too far from the workstation's to be synced, so this is no longer run on it.
# The pair is kept as the worked example for a machine of that kind, and
# names the disks van has now; init-dragon.sh and restore-dragon.sh are
# dragon's.
#
#     restore-van.sh [install.sh options]
#
# --dry-run is passed on like any other option, and skips the data mirror too.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7 is sdg or
# sdh depending on what the machine was booted from, and the two NVMe drives
# are numbered in probe order.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"
SSD="ata-SAMSUNG_MZ7LH960HAJR-00005_S45NNA0M835573"
NVME="nvme-SAMSUNG_MZVLB1T0HBLR-00000_S4GJNX0R124520"

# part <disk id> <n> -- the device node of that disk's partition n. Dies when
#   there is none, since a name that resolves to nothing must not reach
#   install.sh as an empty string.
part() {
    local dev
    dev=$(readlink -f "/dev/disk/by-id/$1-part$2")
    if [ ! -b "$dev" ]; then
        echo "No partition $2 on $1: not attached, or not partitioned yet." >&2
        exit 1
    fi
    echo "$dev"
}

SRC_EFI=$(part "$T7" 2)
SRC_ROOT=$(part "$T7" 3)
SRC_DATA=$(part "$T7" 6)

BIOS=$(part "$SSD" 1)
ESP=$(part "$SSD" 2)
BOOT=$(part "$SSD" 3)

ROOT=$(part "$NVME" 1)
DISK3=$(part "$NVME" 2)

DRY_RUN=0
for arg in "$@"; do
    if [ "$arg" = --dry-run ]; then DRY_RUN=1; fi
done

cd "$(dirname "$(readlink -f "$0")")"

# The one password prompt, and kept fresh: the data mirror ends with an
# unmount, long after the sudo before it.
sudo -v
( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
KEEPALIVE=$!

RAW=""
DST=""

# release <mount point> -- unmount it if it is still mounted, waiting out an
#   interrupted rsync whose writes are still being flushed.
release() {
    local m=$1 _i
    [ -n "$m" ] || return 0
    for _i in $(seq 1 30); do
        mountpoint -q "$m" || break
        sudo umount "$m" 2>/dev/null && break
        sleep 2
    done
    if mountpoint -q "$m"; then
        echo "Still mounted: $m -- unmount it by hand." >&2
    else
        rmdir "$m" 2>/dev/null || true
    fi
}

cleanup() {
    pkill -P "$KEEPALIVE" 2>/dev/null || true
    kill "$KEEPALIVE" 2>/dev/null || true
    release "$DST"
    release "$RAW"
}
trap cleanup EXIT

# Sync root. /data/disk1, 2 and 4 are the workstation's own disks: they stay
# commented out, as they are on the T7.
./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-boot "$BOOT" --target-root "$ROOT" \
             --remap /data/disk1=none --remap /data/disk2=none --remap /data/disk3="$DISK3" --remap /data/disk4=none \
             --preserve /etc/netplan \
             --update --yes "$@"

if [ "$DRY_RUN" -eq 1 ]; then exit 0; fi

# Sync data. Both sides on private mount points, so nothing the booted system
# has under /data is hidden or written through.
RAW=$(mktemp -d /tmp/restore-data.XXXXXX)
DST=$(mktemp -d /tmp/restore-disk3.XXXXXX)
sudo mount -r -o noatime "$SRC_DATA" "$RAW"
sudo mount "$DISK3" "$DST"
sudo rsync --exclude=/swap --exclude=/lost+found --delete -ahvHAX "$RAW/" "$DST/"

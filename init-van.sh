#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the first install of van, whose BIOS cannot
# boot from NVMe. It lays out the two internal disks -- BIOS Boot, the ESP and
# /boot on the SATA SSD the BIOS can read, / and /data/disk3 on the NVMe --
# then mirrors the data partition of the portable T7 and installs the clone
# that backup.sh kept on it (its root-x99 slot, gone since init-t7.sh).
# Everything on both internal disks is lost. restore-van.sh keeps the result up
# to date afterwards.
# Run from a third system, with neither the T7 nor the internal disks in use.
#
# van itself has been managed by hand since 2026-12-05: its system has drifted
# too far from the workstation's to be synced, so this is no longer run on it.
# The pair is kept as the worked example for a machine of that kind, and
# names the disks van has now; init-dragon.sh and restore-dragon.sh are
# dragon's.
#
#     init-van.sh [install.sh options]
#     init-van.sh --dry-run          print the commands and write nothing
#
# It asks before erasing, and install.sh asks again before the copy, once its
# summary shows what goes where; --yes answers both. A dry run stops short of
# install.sh, whose own preview needs partitions that do not exist yet.
#
# The data is mirrored before install.sh runs, not after as in the restores:
# its --remap check then finds the bind sources on the new filesystem instead
# of warning that they are missing. Still never alongside (see restore-t7.sh).
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7 is sdg or
# sdh depending on what the machine was booted from, and the two NVMe drives
# are numbered in probe order.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"
SSD="ata-SAMSUNG_MZ7LH960HAJR-00005_S45NNA0M835573"
NVME="nvme-SAMSUNG_MZVLB1T0HBLR-00000_S4GJNX0R124520"

BOOT_MIB=1024      # /boot; the rest of the SSD stays unallocated
ROOT_MIB=65536     # /; the rest of the NVMe is /data/disk3

DRY_RUN=0
ASSUME_YES=0
ARGS=()
for arg in "$@"; do
    case $arg in
        --dry-run) DRY_RUN=1 ;;
        --yes|-y)  ASSUME_YES=1; ARGS+=("$arg") ;;
        *)         ARGS+=("$arg") ;;
    esac
done

# run <command...> -- run it, or under --dry-run print it.
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '+'
        printf ' %q' "$@"
        echo
    else
        "$@"
    fi
}

# disk <disk id> -- the device node of that whole disk, or die.
disk() {
    local dev
    dev=$(readlink -f "/dev/disk/by-id/$1")
    if [ ! -b "$dev" ]; then
        echo "Not attached: $1" >&2
        exit 1
    fi
    echo "$dev"
}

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

# made <disk id> <n> -- part, for a partition this run creates: in a dry run
#   it does not exist yet, and its by-id name stands in for the device node.
made() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "/dev/disk/by-id/$1-part$2"
    else
        part "$1" "$2"
    fi
}

SRC_EFI=$(part "$T7" 2)
SRC_ROOT=$(part "$T7" 3)
SRC_DATA=$(part "$T7" 6)

SSD_DISK=$(disk "$SSD")
NVME_DISK=$(disk "$NVME")

cd "$(dirname "$(readlink -f "$0")")"

# Not for a van that is running from these disks. parted would refuse a busy
# disk as well, but only after the first of the two had been wiped.
in_use=$(lsblk -nro MOUNTPOINTS "$SSD_DISK" "$NVME_DISK")
if [ -n "${in_use//[[:space:]]/}" ]; then
    echo "In use (mounted, or active swap): boot from another system first." >&2
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$SSD_DISK" "$NVME_DISK" >&2
    exit 1
fi

echo "Everything on these two disks will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL "$SSD_DISK" "$NVME_DISK"
if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "Type yes to go ahead: " answer || answer=""
    if [ "$answer" != yes ]; then
        echo "Nothing was changed."
        exit 1
    fi
fi

# The one password prompt, and kept fresh: the data mirror is one long sudo,
# and install.sh calls it again afterwards.
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    sudo -v
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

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
    if [ -n "$KEEPALIVE" ]; then
        pkill -P "$KEEPALIVE" 2>/dev/null || true
        kill "$KEEPALIVE" 2>/dev/null || true
    fi
    release "$DST"
    release "$RAW"
}
trap cleanup EXIT

# The SATA SSD: BIOS Boot, the ESP and /boot, as install.sh lays out a disk of
# its own, with /boot where its root would be.
run sudo parted -s "$SSD_DISK" mklabel gpt
run sudo parted -s "$SSD_DISK" mkpart primary 1MiB 2MiB
run sudo parted -s "$SSD_DISK" set 1 bios_grub on
run sudo parted -s "$SSD_DISK" mkpart primary fat32 2MiB 258MiB
run sudo parted -s "$SSD_DISK" set 2 esp on
run sudo parted -s "$SSD_DISK" mkpart primary ext4 258MiB "$((258 + BOOT_MIB))MiB"

# The NVMe: /, then /data/disk3 to the end.
run sudo parted -s "$NVME_DISK" mklabel gpt
run sudo parted -s "$NVME_DISK" mkpart primary ext4 1MiB "$((1 + ROOT_MIB))MiB"
run sudo parted -s "$NVME_DISK" mkpart primary ext4 "$((1 + ROOT_MIB))MiB" 100%

# The by-id names of the new partitions are udev's to make.
run udevadm settle

BIOS=$(made "$SSD" 1)
ESP=$(made "$SSD" 2)
BOOT=$(made "$SSD" 3)

ROOT=$(made "$NVME" 1)
DISK3=$(made "$NVME" 2)

# install.sh formats the roles it is given. The data partition is not one of
# them, and --remap wants a filesystem there before it will name it.
# stride=0,stripe_width=0 as in install.sh: an NVMe drive may report a minimum
# and an optimal I/O size, which mke2fs would take for RAID geometry.
run sudo wipefs -q -a "$DISK3"
run sudo mkfs.ext4 -F -L data -N 2097152 -m 0 -E lazy_itable_init=0,lazy_journal_init=0,stride=0,stripe_width=0 -O sparse_super2 "$DISK3"

# Sync data. Both sides on private mount points, and both released before
# install.sh opens the data partition itself.
if [ "$DRY_RUN" -eq 1 ]; then
    echo "Then $SRC_DATA is mirrored onto $DISK3, as restore-van.sh does it."
else
    RAW=$(mktemp -d /tmp/restore-data.XXXXXX)
    DST=$(mktemp -d /tmp/restore-disk3.XXXXXX)
    sudo mount -r -o noatime "$SRC_DATA" "$RAW"
    sudo mount "$DISK3" "$DST"
    sudo rsync --exclude=/swap --exclude=/lost+found --delete -ahvHAX "$RAW/" "$DST/"
    release "$DST"
    release "$RAW"
    DST=""
    RAW=""
fi

# Install root. /data/disk1, 2 and 4 are the workstation's own disks: they
# stay commented out, as they are on the T7, and naming all four keeps
# install.sh from asking about them. The name and the menu brand are given
# once, here: --update keeps both.
run ./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT" \
                 --target-bios-boot "$BIOS" --target-efi "$ESP" --target-boot "$BOOT" --target-root "$ROOT" \
                 --remap /data/disk1=none --remap /data/disk2=none --remap /data/disk3="$DISK3" --remap /data/disk4=none \
                 --hostname van --brand Van \
                 "${ARGS[@]}"

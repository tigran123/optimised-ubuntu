#!/bin/bash
set -euo pipefail

# An example of install.sh in use: thinkpad brought up to date. The portable
# T7, the whole copy of the workstation that init-t7.sh makes, is synced onto
# the ThinkPad T450s as init-thinkpad.sh laid it out -- BIOS Boot, the ESP and
# one root filesystem, with /home, /usr/local and /opt inside it, on the 1TB
# SSD -- and --preserve keeps what init-thinkpad.sh made thinkpad's own: its
# network and Bluetooth state, its screen brightness, its machine-id and its
# log (which also keeps the workstation's log off thinkpad). The brightness is
# what systemd-backlight saves at shutdown and puts back at boot; the
# workstation has no backlight and so no such directory, and without the
# --preserve each sync deleted thinkpad's and left the screen at its maximum.
# Thinkpad swaps to the first partition of its 2TB SSD, reformatted with each
# sync, and not to the workstation's /swapfile (--no-swapfile).
#
# /data/disk2 is the Kingston card in the SD slot, with /Audio and /Books.
# After install.sh, never alongside, the T7's own /data/disk2 is mirrored
# onto it: install.sh --remap opens the card itself, and borrows whatever
# mount point it finds it on. Its fstab line and the two binds keep the
# nofail the workstation's fstab gives them, so a boot without the card goes
# on without them.
#
# Run this on thinkpad, booted from a third system on USB (the SD slot is the
# card's), with the T7 plugged in and nothing on the 1TB SSD mounted.
#
#     restore-thinkpad.sh [install.sh options]
#
# --dry-run is passed on like any other option; the mirror is then only
# printed.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the letters
# depend on what the machine was booted from.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"           # the source: p2 ESP, p3 root, p4 /data/disk2
SSD="ata-SSD_1TB_AA202310251T80444378"                 # BIOS Boot, ESP, /
SSD2TB="ata-Fanxiang_S101_2TB_MX_00000000000040130"    # p1: swap
CARD="mmc-SD512_0x471803fb"                            # /data/disk2 (p1)

DRY_RUN=0
for arg in "$@"; do
    [ "$arg" != --dry-run ] || DRY_RUN=1
done

# part <disk id> <n> -- the device node of that disk's partition n. Dies when
#   there is none, since a name that resolves to nothing must not reach
#   install.sh or mount as an empty string.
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
SRC_DATA=$(part "$T7" 4)

BIOS=$(part "$SSD" 1)
ESP=$(part "$SSD" 2)
ROOT=$(part "$SSD" 3)
SWAP=$(part "$SSD2TB" 1)

DISK2=$(part "$CARD" 1)

# An SSD with a fourth partition is still as the first layout left it, a
# 48 GiB root and a data partition. The whole system does not fit that root,
# and a sync that runs out of room half way leaves one that does not boot.
if [ -b "$(readlink -f "/dev/disk/by-id/$SSD-part4")" ]; then
    echo "The SSD has a fourth partition: it is not laid out as init-thinkpad.sh makes it. Run that first." >&2
    exit 1
fi
# install.sh runs mkswap on it, which would erase anything else.
if [ "$(lsblk -dno FSTYPE "$SWAP")" != swap ]; then
    echo "$SWAP, the 2TB SSD's first partition, is not a swap partition: mkswap would erase whatever it is." >&2
    exit 1
fi
# The mirror deletes what its source lacks, so it must be the partition
# init-t7.sh made for it.
if [ "$(lsblk -dno LABEL "$SRC_DATA")" != data ]; then
    echo "$SRC_DATA is not labelled data: the T7 is not laid out as init-t7.sh makes it." >&2
    exit 1
fi

cd "$(dirname "$(readlink -f "$0")")"

# The one password prompt, and kept fresh: install.sh runs for a long time and
# the mirror needs sudo after it.
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    sudo -v
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

VIEWS=()   # the read-only mounts view() made
DST=""     # the card, mounted for the mirror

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
    # A second Ctrl-C must not end this half way, with the mounts left behind:
    # rsync takes the first one and exits, and release then waits for its
    # writes to be flushed.
    trap '' INT TERM
    if [ -n "$KEEPALIVE" ]; then
        pkill -P "$KEEPALIVE" 2>/dev/null || true
        kill "$KEEPALIVE" 2>/dev/null || true
    fi
    release "$DST"
    local v
    for v in ${VIEWS[@]+"${VIEWS[@]}"}; do release "$v"; done
}
trap cleanup EXIT

# view <partition> -- sets VIEW to a directory showing that whole filesystem:
#   where it is mounted already (a desktop mounts what appears on a USB disk),
#   else a read-only mount made here. The mount is picked by its root, so that
#   a bind of one of its directories is not taken for the filesystem.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    if [ -z "$VIEW" ]; then
        VIEW=$(mktemp -d /tmp/restore-thinkpad.XXXXXX)
        sudo mount -r -o noatime "$1" "$VIEW"
        VIEWS+=("$VIEW")
    fi
}

# The name and the menu brand need no option: --update keeps both.
./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-root "$ROOT" \
             --target-swap "$SWAP" --no-swapfile \
             --remap /data/disk2="$DISK2" \
             --preserve /etc/netplan --preserve /etc/NetworkManager/system-connections --preserve /var/lib/NetworkManager \
             --preserve /var/lib/bluetooth --preserve /var/lib/systemd/backlight \
             --preserve /etc/machine-id --preserve /var/log/journal \
             --update --yes "$@"

if [ "$DRY_RUN" -eq 1 ]; then
    echo
    echo "Then /data/disk2 ($SRC_DATA, the T7's) is mirrored onto $DISK2, the card: rsync -aHAX --numeric-ids --delete --exclude=/lost+found"
    exit 0
fi

# A card the desktop mounted already is mounted a second time here: the same
# filesystem, written through either.
view "$SRC_DATA"
DST=$(mktemp -d /tmp/restore-thinkpad-card.XXXXXX)
sudo mount -o noatime "$DISK2" "$DST"
echo "==> Mirroring /data/disk2 ($SRC_DATA, the T7's) onto $DISK2, the card..."
sudo rsync -aHAX --numeric-ids --delete --exclude=/lost+found --stats -h "$VIEW/" "$DST/"
release "$DST"
DST=""

echo
echo "Done. Thinkpad is a copy of the workstation as the T7 has it, on its own addresses."

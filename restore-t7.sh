#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the workstation's backup kept current. The
# portable T7, the whole copy of super that init-t7.sh makes, is brought up to
# date: install.sh --update syncs super's root filesystem onto the T7's third
# partition, and /data/disk2, with /Audio and /Books, is then mirrored onto its
# fourth. Nothing is made the T7's own: it is super, with super's name and
# machine-id, a backup that boots on this machine or another.
#
#     restore-t7.sh [install.sh options]
#
# --dry-run is passed on like any other option; the mirror is then only
# printed.
#
# It may run on super itself, from the system it copies (a backup at the end
# of a day's work), or from another system. Not from the T7, and with nothing
# on the T7 mounted but what a desktop mounted when it was plugged in, which is
# unmounted here, in a dry run too.
#
# The mirror comes after install.sh, never alongside: install.sh --remap opens
# the T7's fourth partition itself and borrows whatever mount point it finds
# it on, so a mirror that mounted that partition meanwhile would come up
# read-only, or have its mount point used after it had moved on. Neither side
# of the mirror is mounted over /data/disk2, which would hide the mount point
# install.sh reads through.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7's letter
# depends on what else is plugged in.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # super's system: the source
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"           # super's /data/disk2 (p1)
T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"             # the target

DRY_RUN=0
for arg in "$@"; do
    [ "$arg" != --dry-run ] || DRY_RUN=1
done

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

SRC_DISK=$(disk "$NVME")
SRC_DATA=$(part "$DISK2" 1)

T7_DISK=$(disk "$T7")
BIOS=$(part "$T7" 1)
ESP=$(part "$T7" 2)
ROOT=$(part "$T7" 3)
DATA=$(part "$T7" 4)

case $(findmnt -nvo SOURCE /) in
    "$T7_DISK"*) echo "This system runs from the T7, the target: boot another one." >&2; exit 1 ;;
esac
# The mirror deletes what its source lacks, so it must be the partition
# init-t7.sh made for it.
if [ "$(lsblk -dno LABEL "$DATA")" != data ]; then
    echo "$DATA is not labelled data: the T7 is not laid out as init-t7.sh makes it." >&2
    exit 1
fi

cd "$(dirname "$(readlink -f "$0")")"

# The one password prompt, and kept fresh: install.sh runs for a while and the
# mirror needs sudo after it.
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    sudo -v
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

VIEWS=()   # the read-only mounts view() made
DST=""     # the T7's fourth partition, mounted for the mirror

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
#   where it is mounted already (/data/disk2, on super itself), else a
#   read-only mount made here. The mount is picked by its root, so that a bind
#   of one of its directories (/Audio) is not taken for the filesystem.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    if [ -z "$VIEW" ]; then
        VIEW=$(mktemp -d /tmp/restore-t7.XXXXXX)
        sudo mount -r -o noatime "$1" "$VIEW"
        VIEWS+=("$VIEW")
    fi
}

# A desktop mounts what appears on a USB disk, and install.sh refuses a target
# that is in use, in a dry run too. Those mounts go, which writes nothing; any
# other is someone's work, and stops the run.
while read -r dev m; do
    case $m in
        /media/*|/run/media/*)
            echo "==> Unmounting $dev from $m (mounted by the desktop)"
            sudo umount "$m" ;;
        *)
            echo "$dev is mounted on $m: unmount it first." >&2
            exit 1 ;;
    esac
done < <(findmnt -rn -o SOURCE,TARGET | awk -v d="$T7_DISK" 'index($1, d) == 1')

# /data/disk2 is the T7's own fourth partition, as init-t7.sh named it. The
# name and the menu brand need no option: --update keeps both.
./install.sh --source "$SRC_DISK" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-root "$ROOT" \
             --remap /data/disk2="$DATA" \
             --update --yes "$@"

if [ "$DRY_RUN" -eq 1 ]; then
    echo
    echo "Then /data/disk2 ($SRC_DATA) is mirrored onto $DATA: rsync -aHAX --numeric-ids --delete --exclude=/lost+found"
    exit 0
fi

view "$SRC_DATA"
DST=$(mktemp -d /tmp/restore-t7-data.XXXXXX)
sudo mount -o noatime "$DATA" "$DST"
echo "==> Mirroring /data/disk2 ($SRC_DATA) onto $DATA..."
sudo rsync -aHAX --numeric-ids --delete --exclude=/lost+found --stats -h "$VIEW/" "$DST/"
release "$DST"
DST=""

echo
echo "Done. The T7 is a copy of super as it is now."

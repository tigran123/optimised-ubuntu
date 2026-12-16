#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the portable T7 made a whole copy of super
# in the single-rootfs layout. BIOS Boot, ESP and one root filesystem, as on
# any disk install.sh lays out, and a fourth partition for what super keeps on
# a disk of its own, /data/disk2 with /Audio and /Books, so that the T7 has
# them on whatever machine it boots. Everything on the T7 is lost: until now
# it carried a root filesystem per machine behind one ESP, and the data
# partition they shared.
#
#     init-t7.sh [install.sh options]
#     init-t7.sh --dry-run        print the commands and write nothing
#
# The source is super's system on its internal Crucial SSD, which must be
# idle: run this from another system (the 840 EVO). A dry run may be made
# from the Crucial itself.
#
# Three steps:
#   1. The T7 is partitioned here and not by install.sh, whose own layout
#      gives the root the rest of the disk. The fourth partition is made the
#      size of the one it copies, so that what fits there fits here, and the
#      root gets what is left.
#   2. /data/disk2 is mirrored onto it. Before install.sh runs, where the
#      backups mirror afterwards: its --remap check then finds /Audio and
#      /Books there instead of warning that they are missing. Never alongside
#      (see restore-t7.sh).
#   3. install.sh copies the root filesystem onto the third partition and
#      points /data/disk2 at the fourth.
#
# The copy is super itself, name and machine-id included: a backup that boots.
# It asks before erasing, and install.sh asks again before the root copy, once
# its summary shows what goes where; --yes answers both. A dry run stops short
# of install.sh, whose own preview needs partitions that do not exist yet.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7's letter
# depends on what the machine was booted from and on what else is plugged in.

SSD="ata-Crucial_CT525MX300SSD1_174819E37B50"            # super's system: the source
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"           # super's /data/disk2 (p1)
T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"             # the target

BRAND="Samsung T7 1TB"     # its GRUB menu: "GUI Samsung T7 1TB"
# install.sh would give a root this size 1.9M inodes, and super's system uses
# 1.3M of them (see init-merged.sh).
ROOT_INODES=4M
# The fourth partition's inodes: as many as the filesystem it copies has, the
# Toshiba's, which uses 110 thousand of them for /Audio and /Books.
DATA_INODES=305280

ESP_END=258                # MiB: BIOS Boot 1-2, ESP 2-258, as install.sh lays them out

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

# made <disk id> <n> -- part, for a partition this run creates: in a dry run
#   it is not there yet, or is an old one, and its by-id name stands in.
made() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "/dev/disk/by-id/$1-part$2"
    else
        part "$1" "$2"
    fi
}

gib() { echo "$(( ($1 + 1024**3 / 2) / 1024**3 )) GiB"; }

cd "$(dirname "$(readlink -f "$0")")"

SRC_DISK=$(disk "$SSD")
SRC_ROOT=$(part "$SSD" 3)
SRC_DATA=$(part "$DISK2" 1)
T7_DISK=$(disk "$T7")

case $(findmnt -nvo SOURCE /) in
    "$T7_DISK"*) echo "This system runs from the T7, the target: boot another one." >&2; exit 1 ;;
    "$SRC_DISK"*)
        if [ "$DRY_RUN" -eq 0 ]; then
            echo "This system runs from the Crucial, the source: boot another one (a dry run may stay)." >&2
            exit 1
        fi ;;
esac
in_use=$(lsblk -nro MOUNTPOINTS "$T7_DISK")
if [ -n "${in_use//[[:space:]]/}" ]; then
    echo "The T7 is in use (mounted): unmount it first." >&2
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$T7_DISK" >&2
    exit 1
fi

echo "Everything on this disk will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN "$T7_DISK"
if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "Type yes to go ahead: " answer || answer=""
    if [ "$answer" != yes ]; then
        echo "Nothing was changed."
        exit 1
    fi
fi

# The one password prompt, and kept fresh: the data mirror is one long sudo,
# and install.sh calls it again afterwards. A dry run from the Crucial reads
# what is mounted already and asks for none.
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    sudo -v
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

VIEWS=()   # the read-only mounts view() made
DST=""     # the T7's fourth partition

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

# unview -- release every mount view() made.
unview() {
    local v
    for v in ${VIEWS[@]+"${VIEWS[@]}"}; do release "$v"; done
    VIEWS=()
}

cleanup() {
    # A second Ctrl-C must not end this half way, with the mounts left behind:
    # rsync takes the first one and exits, and release then waits for its
    # writes to be flushed, which looks like a script that has not noticed.
    trap '' INT TERM
    if [ -n "$KEEPALIVE" ]; then
        pkill -P "$KEEPALIVE" 2>/dev/null || true
        kill "$KEEPALIVE" 2>/dev/null || true
    fi
    release "$DST"
    unview
}
trap cleanup EXIT

# view <partition> -- sets VIEW to a directory showing that whole filesystem:
#   where it is mounted already, else a read-only mount made here. The mount
#   is picked by its root, so that a bind of one of its directories (/Audio)
#   is not taken for the filesystem. findmnt fails for one mounted nowhere,
#   which must not end the script: that is the ordinary case.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    if [ -z "$VIEW" ]; then
        VIEW=$(mktemp -d /tmp/init-t7.XXXXXX)
        sudo mount -r -o noatime "$1" "$VIEW"
        VIEWS+=("$VIEW")
    fi
}

# The checks, before anything is erased. The source must be the merged
# system: a root that still binds /home in from a data partition would arrive
# here without it.
problems=()
view "$SRC_ROOT"
ROOT_VIEW=$VIEW
if awk '!/^[[:space:]]*#/ && ($1 ~ /^\/data\/disk3(\/|$)/ || $2 ~ /^\/data\/disk3(\/|$)/) { found = 1 } END { exit !found }' "$ROOT_VIEW/etc/fstab"; then
    problems+=("the source's fstab still mounts /data/disk3: it is not the merged system")
fi
[ -n "$(ls -A "$ROOT_VIEW/home" 2>/dev/null)" ] || problems+=("the source's /home is empty: it is not the merged system")
ROOT_USED=$(df -B1 --output=used "$ROOT_VIEW" | tail -1)
view "$SRC_DATA"
DATA_USED=$(df -B1 --output=used "$VIEW" | tail -1)
DATA_FILES=$(df --output=iused "$VIEW" | tail -1)
[ "$DATA_FILES" -le $(( DATA_INODES / 10 * 9 )) ] ||
    problems+=("/data/disk2 holds $DATA_FILES files, too many for the $DATA_INODES inodes its copy is to have (DATA_INODES)")

# The layout, in MiB. The disk's last MiB is left to the backup GPT.
T7_MIB=$(( $(lsblk -bdno SIZE "$T7_DISK") / 1024**2 ))
DATA_MIB=$(( ($(lsblk -bdno SIZE "$SRC_DATA") + 1024**2 - 1) / 1024**2 ))
DATA_START=$(( T7_MIB - 1 - DATA_MIB ))
ROOT_MIB=$(( DATA_START - ESP_END ))
echo "Layout: BIOS Boot, a $(( ESP_END - 2 )) MiB ESP, a root of $(gib $(( ROOT_MIB * 1024**2 ))) for the $(gib "$ROOT_USED") super's system holds,"
echo "and $(gib $(( DATA_MIB * 1024**2 ))) with $DATA_INODES inodes for the $(gib "$DATA_USED") in $DATA_FILES files of /data/disk2."
[ "$ROOT_MIB" -gt 0 ] && [ "$ROOT_USED" -le $(( ROOT_MIB * 1024**2 / 10 * 9 )) ] ||
    problems+=("$(gib "$ROOT_USED") does not fit the root that is left with a tenth of it kept free")

if [ "${#problems[@]}" -gt 0 ]; then
    for p in "${problems[@]}"; do echo "Refused: $p." >&2; done
    if [ "$DRY_RUN" -eq 0 ]; then
        echo "Nothing was changed." >&2
        exit 1
    fi
    echo "(A dry run goes on regardless.)" >&2
fi

# Step 1. install.sh checks the type of each partition it is given.
run sudo parted -s "$T7_DISK" mklabel gpt
run sudo parted -s "$T7_DISK" mkpart primary 1MiB 2MiB
run sudo parted -s "$T7_DISK" set 1 bios_grub on
run sudo parted -s "$T7_DISK" mkpart primary fat32 2MiB "${ESP_END}MiB"
run sudo parted -s "$T7_DISK" set 2 esp on
run sudo parted -s "$T7_DISK" mkpart primary ext4 "${ESP_END}MiB" "${DATA_START}MiB"
run sudo parted -s "$T7_DISK" mkpart primary ext4 "${DATA_START}MiB" 100%

# The by-id names of the new partitions are udev's to make.
run udevadm settle

BIOS=$(made "$T7" 1)
ESP=$(made "$T7" 2)
ROOT=$(made "$T7" 3)
DATA=$(made "$T7" 4)

# The new ESP and root start where the old ones did, so the old filesystems
# are still there to be seen, and a desktop that mounts what appears on a USB
# disk would have install.sh refuse them as in use. install.sh formats both.
run sudo wipefs -q -a "$ESP" "$ROOT"

# install.sh formats the roles it is given. The fourth partition is not one of
# them, and --remap wants a filesystem there before it will name it.
# stride=0,stripe_width=0 as in install.sh: the T7 reports its transfer limit
# as an optimal I/O size, which mke2fs would make a stripe of 8191 blocks.
run sudo wipefs -q -a "$DATA"
run sudo mkfs.ext4 -F -L data -N "$DATA_INODES" -m 0 -E lazy_itable_init=0,lazy_journal_init=0,stride=0,stripe_width=0 -O sparse_super2 "$DATA"

# Step 2. Every view is released before install.sh opens the partitions itself.
if [ "$DRY_RUN" -eq 1 ]; then
    echo "Then $SRC_DATA is mirrored onto $DATA: rsync -aHAX --numeric-ids --delete --exclude=/lost+found"
else
    DST=$(mktemp -d /tmp/init-t7-data.XXXXXX)
    sudo mount -o noatime "$DATA" "$DST"
    echo "==> Mirroring /data/disk2 ($SRC_DATA) onto $DATA..."
    sudo rsync -aHAX --numeric-ids --delete --exclude=/lost+found --stats -h "$VIEW/" "$DST/"
    release "$DST"
    DST=""
fi
unview
# Whatever is mounted on the T7 by now is the desktop's doing, not ours.
if [ "$DRY_RUN" -eq 0 ]; then
    while IFS= read -r m; do
        [ -z "$m" ] || sudo umount "$m"
    done < <(lsblk -nro MOUNTPOINTS "$T7_DISK")
fi

# Step 3. The T7 is a USB disk, so install.sh writes no firmware entry for it.
run ./install.sh --source "$SRC_DISK" \
                 --target-bios-boot "$BIOS" --target-efi "$ESP" --target-root "$ROOT" \
                 --remap /data/disk2="$DATA" \
                 --inodes-root "$ROOT_INODES" --brand "$BRAND" \
                 ${ARGS[@]+"${ARGS[@]}"}

if [ "$DRY_RUN" -eq 0 ]; then
    echo
    lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTTYPENAME "$T7_DISK"
    echo
    echo "Done. The T7 boots from the firmware's boot menu, on this machine or another."
fi

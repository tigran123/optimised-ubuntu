#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the first install of dragon, van's twin (a
# Gigabyte Z77M-D3H, whose BIOS cannot boot from NVMe), in the single-rootfs
# layout. BIOS Boot, the ESP and /boot stay where the BIOS can read them, the
# first three partitions of the 2TB SATA SSD, and the root filesystem, with
# /home, /usr/local and /opt inside it, is the whole NVMe in one partition.
# The SSD's fourth partition holds /Audio and /Books and is /data/disk2, where
# the workstation has them: it is named in fstab and not written.
#
#     init-dragon.sh [install.sh options]
#     init-dragon.sh --dry-run        show what would be done; write nothing
#
# The source is the portable T7, the whole copy of the workstation that
# init-t7.sh makes. Run this on dragon, booted from a third system (the public
# image on a card), with the T7 plugged in and nothing on dragon's own two
# disks mounted.
#
# Everything on the NVMe is lost, and so is what the ESP and /boot held:
# install.sh reformats those two, giving them new UUIDs. They stay the same
# partitions, so a firmware boot entry that names the ESP still does.
#
# The clone is made dragon's own, and restore-dragon.sh then keeps it so:
#   - its name and its menu brand, given to install.sh here;
#   - its machine-id. Dragon keeps the one the system now on the NVMe has,
#     read before that is erased, because licences hang on it. It gets a new
#     one when the NVMe holds none, or holds the source's own. Either reaches
#     install.sh as --machine-id, which writes it before building the
#     initramfs, which carries a copy, and leaves the workstation's log out of
#     the transfer. A --machine-id on the command line wins. A machine-id is
#     confidential, so none is written in this file;
#   - its addresses. make_own, below, puts them in the netplan the clone
#     brings, where the workstation's would put a second machine on
#     192.168.1.4 and 192.168.2.4.
#
# It asks before erasing, and install.sh asks again before the copy, once its
# summary shows what goes where; --yes answers both. A dry run prints the
# partitioning and then gives install.sh's own preview, made against the first
# partition the NVMe has now: the size it shows for the root is that
# partition's, not the whole disk's.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7's letter
# depends on what the machine was booted from, and NVMe drives are numbered in
# probe order.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"             # the source: p2 ESP, p3 root
SSD="ata-Fanxiang_S101_2TB_MX_00000000000030394"         # BIOS Boot, ESP, /boot, /data/disk2
NVME="nvme-Samsung_SSD_980_1TB_S649NF0R727686H"          # /

# install.sh would give a root this size 3.8M inodes. The T7's has 4M, and the
# clone should hold as many files as its source can.
INODES=4M

# The workstation's addresses in the netplan the clone brings, each with
# dragon's to put in its place.
ADDRESSES=(192.168.1.4:192.168.1.11 192.168.2.4:192.168.2.11)

DRY_RUN=0
ASSUME_YES=0
ID_GIVEN=0
ARGS=()
for arg in "$@"; do
    case $arg in
        --dry-run)    DRY_RUN=1 ;;
        --yes|-y)     ASSUME_YES=1; ARGS+=("$arg") ;;
        --machine-id) ID_GIVEN=1; ARGS+=("$arg") ;;
        *)            ARGS+=("$arg") ;;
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

# made <disk id> <n> -- part, for a partition this run creates. A dry run
#   creates none: it is then the partition of that number the disk has now, or
#   failing that the by-id name the new one will get.
made() {
    if [ "$DRY_RUN" -eq 1 ] && [ ! -b "$(readlink -f "/dev/disk/by-id/$1-part$2")" ]; then
        echo "/dev/disk/by-id/$1-part$2"
    else
        part "$1" "$2"
    fi
}

cd "$(dirname "$(readlink -f "$0")")"

T7_DISK=$(disk "$T7")
SRC_EFI=$(part "$T7" 2)
SRC_ROOT=$(part "$T7" 3)

# install.sh checks that each is of the type its role needs.
BIOS=$(part "$SSD" 1)
ESP=$(part "$SSD" 2)
BOOT=$(part "$SSD" 3)
DISK2=$(part "$SSD" 4)

SSD_DISK=$(disk "$SSD")
NVME_DISK=$(disk "$NVME")

# Not for a dragon that is running from any of the three. Nothing on the SSD
# may be mounted either: install.sh formats two of its partitions and opens a
# third.
case $(findmnt -nvo SOURCE /) in
    "$T7_DISK"*) echo "This system runs from the T7, the source: boot a third one." >&2; exit 1 ;;
esac
in_use=$(lsblk -nro MOUNTPOINTS "$SSD_DISK" "$NVME_DISK")
if [ -n "${in_use//[[:space:]]/}" ]; then
    echo "In use (mounted, or active swap): boot from another system, and unmount them." >&2
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$SSD_DISK" "$NVME_DISK" >&2
    exit 1
fi

# The one password prompt, and kept fresh: install.sh runs for a long time and
# make_own needs sudo after it. A dry run asks only for what its read-only
# mounts take.
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    sudo -v
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

VIEWS=()   # the read-only mounts view() made
OWN=""     # the installed root, mounted for make_own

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
    # A second Ctrl-C must not end this half way, with the mounts left behind.
    trap '' INT TERM
    if [ -n "$KEEPALIVE" ]; then
        pkill -P "$KEEPALIVE" 2>/dev/null || true
        kill "$KEEPALIVE" 2>/dev/null || true
    fi
    release "$OWN"
    unview
}
trap cleanup EXIT

# view <partition> -- sets VIEW to a directory showing that whole filesystem:
#   where it is mounted already (a desktop mounts what appears on a USB disk),
#   else a read-only mount made here. The mount is picked by its root, so that
#   a bind of one of its directories is not taken for the filesystem. Returns
#   1, with VIEW empty, when it cannot be mounted.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    [ -z "$VIEW" ] || return 0
    VIEW=$(mktemp -d /tmp/init-dragon.XXXXXX)
    if ! sudo mount -r -o noatime "$1" "$VIEW"; then
        rmdir "$VIEW"
        VIEW=""
        return 1
    fi
    VIEWS+=("$VIEW")
}

# make_own <root partition> -- put dragon's addresses in the installed clone's
#   netplan in place of the workstation's (ADDRESSES), before it ever boots.
#   Checked rather than trusted: left in place, the workstation's would put
#   dragon on the workstation's own addresses. The machine-id and the journal
#   are not this function's: install.sh's --machine-id sees to both.
#   restore-dragon.sh preserves all three.
make_own() {
    local f pair from to stale
    local -a files
    OWN=$(mktemp -d /tmp/init-dragon-root.XXXXXX)
    sudo mount "$1" "$OWN"

    files=("$OWN"/etc/netplan/*.yaml)
    [ -f "${files[0]}" ] || { echo "No netplan file in the clone: give dragon its addresses by hand before it boots." >&2; exit 1; }
    for pair in "${ADDRESSES[@]}"; do
        from=${pair%%:*}
        to=${pair#*:}
        sudo sed -i -E "s#(^|[^0-9.])${from//./\\.}/#\\1$to/#g" "${files[@]}"
        sudo grep -qF "$to/" "${files[@]}" \
            || { echo "$to is not in dragon's netplan now: set it by hand before dragon boots." >&2; exit 1; }
    done
    stale=$(for pair in "${ADDRESSES[@]}"; do f=${pair%%:*}; sudo grep -lE "(^|[^0-9.])${f//./\\.}/" "${files[@]}" || true; done)
    if [ -n "$stale" ]; then
        echo "Still the workstation's addresses, in: $stale -- fix them before dragon boots." >&2
        exit 1
    fi
    echo "==> dragon's own: machine-id $(cat "$OWN/etc/machine-id"), addresses ${ADDRESSES[*]}"
    release "$OWN"
    OWN=""
}

# The checks, before anything is erased. The source must be the merged system:
# a root that still binds /home in from a data partition would arrive here
# without it.
problems=()
view "$SRC_ROOT"
if awk '!/^[[:space:]]*#/ && ($1 ~ /^\/data\/disk3(\/|$)/ || $2 ~ /^\/data\/disk3(\/|$)/) { found = 1 } END { exit !found }' "$VIEW/etc/fstab"; then
    problems+=("the T7's fstab still mounts /data/disk3: it is not the merged system")
fi
[ -n "$(ls -A "$VIEW/home" 2>/dev/null)" ] || problems+=("the T7's /home is empty: it is not the merged system")
SRC_ID=$(cat "$VIEW/etc/machine-id" 2>/dev/null || true)

# The machine-id. "new" has install.sh make one.
MACHINE_ID=new
if [ "$ID_GIVEN" -eq 1 ]; then
    MACHINE_ID=""
    ID_NOTE="Dragon's machine-id is the one named on the command line."
else
    OLD_ID=""
    OLD_ROOT=$(readlink -f "/dev/disk/by-id/$NVME-part1")
    if [ -b "$OLD_ROOT" ] && [ "$(lsblk -dno FSTYPE "$OLD_ROOT")" = ext4 ] && view "$OLD_ROOT"; then
        OLD_ID=$(cat "$VIEW/etc/machine-id" 2>/dev/null || true)
    fi
    if [[ ! $OLD_ID =~ ^[0-9a-f]{32}$ ]]; then
        ID_NOTE="The NVMe holds no system with a machine-id: dragon gets a new one."
    elif [ "$OLD_ID" = "$SRC_ID" ]; then
        ID_NOTE="The system on the NVMe has the source's machine-id, not one of its own: dragon gets a new one."
    else
        MACHINE_ID=$OLD_ID
        ID_NOTE="Dragon keeps the machine-id of the system now on the NVMe."
    fi
fi

# Every view is released before the NVMe is partitioned and install.sh opens
# the partitions itself.
unview

echo "Everything on the NVMe will be erased, and the SSD's ESP and /boot reformatted:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL "$NVME_DISK" "$SSD_DISK"
echo "Kept as it is, and mounted as /data/disk2: $DISK2"
echo "$ID_NOTE"

if [ "${#problems[@]}" -gt 0 ]; then
    for p in "${problems[@]}"; do echo "Refused: $p." >&2; done
    if [ "$DRY_RUN" -eq 0 ]; then
        echo "Nothing was changed." >&2
        exit 1
    fi
    echo "(A dry run goes on regardless.)" >&2
fi

if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "Type yes to go ahead: " answer || answer=""
    if [ "$answer" != yes ]; then
        echo "Nothing was changed."
        exit 1
    fi
fi

# The NVMe: one partition, the root. install.sh makes the filesystem, and its
# mkfs discards the whole partition first.
run sudo parted -s "$NVME_DISK" mklabel gpt
run sudo parted -s "$NVME_DISK" mkpart primary ext4 1MiB 100%

# The by-id name of the new partition is udev's to make.
run udevadm settle

ROOT=$(made "$NVME" 1)

# /data/disk2 is where the workstation keeps /Audio and /Books, and here it is
# the SSD partition that holds them. The source has no separate /boot and
# --target-boot gives dragon one. The name and the menu brand are given once,
# here: --update keeps both.
INSTALL=(./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT"
         --target-bios-boot "$BIOS" --target-efi "$ESP" --target-boot "$BOOT" --target-root "$ROOT"
         --remap /data/disk2="$DISK2"
         --inodes-root "$INODES" --hostname dragon --brand Dragon)
[ -z "$MACHINE_ID" ] || INSTALL+=(--machine-id "$MACHINE_ID")
INSTALL+=(${ARGS[@]+"${ARGS[@]}"})

if [ "$DRY_RUN" -eq 1 ]; then
    if [ -b "$ROOT" ]; then
        echo
        echo "install.sh's preview, against $ROOT as it is now (the real run makes it the whole disk first):"
        "${INSTALL[@]}" --dry-run
    else
        run "${INSTALL[@]}"
    fi
    echo
    echo "Then the new root gets dragon's addresses in /etc/netplan/*.yaml: ${ADDRESSES[*]}"
    exit 0
fi

"${INSTALL[@]}"

make_own "$ROOT"

echo
lsblk -o NAME,SIZE,FSTYPE,LABEL "$NVME_DISK" "$SSD_DISK"
echo
echo "Done. Dragon boots from the SSD, in BIOS or UEFI mode, into the root on the NVMe."

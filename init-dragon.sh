#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the first install of dragon, van's twin
# (a Gigabyte Z77M-D3H, whose BIOS cannot boot from NVMe). It is init-van.sh
# with three differences:
#   - only the NVMe is partitioned. BIOS Boot, the ESP and /boot are already
#     the first three partitions of the 2TB SATA SSD, whose fourth holds
#     /Audio and /Books and becomes /data/disk2, where the workstation has
#     them (van's PM883 is laid out the same way). install.sh reformats the
#     ESP and /boot, giving them new UUIDs; the fourth is not touched;
#   - the clone is made dragon's own once installed (make_own, below): a
#     machine-id of its own, none of the workstation's log, and dragon's
#     addresses, since the workstation's netplan would put a second machine on
#     192.168.1.4 and 192.168.2.4;
#   - Chrome's caches stay out of the data mirror, as in backup.sh.
# Everything on the NVMe (/ and /data/disk3) is lost, and so is what the ESP
# and /boot held; dragon's other disks are not touched.
# restore-dragon.sh keeps the result up to date afterwards.
# Run from a third system, with neither the T7 nor the internal disks in use.
#
#     init-dragon.sh [install.sh options]
#     init-dragon.sh --dry-run          print the commands and write nothing
#
# It asks before erasing, and install.sh asks again before the copy, once its
# summary shows what goes where; --yes answers both. A dry run stops short of
# install.sh, whose own preview needs partitions that do not exist yet.
#
# The data is mirrored before install.sh runs, not after as in the restores:
# its --remap check then finds the bind sources on the new filesystem instead
# of warning that they are missing. Still never alongside (see backup.sh).
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7's letter
# depends on what the machine was booted from, and NVMe drives are numbered in
# probe order.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"
SSD="ata-Fanxiang_S101_2TB_MX_00000000000030394"         # BIOS Boot, ESP, /boot, /data/disk2
NVME="nvme-Samsung_SSD_980_1TB_S649NF0R727686H"          # /, /data/disk3

ROOT_MIB=65536     # /; the rest of the NVMe is /data/disk3

# The workstation's addresses in the netplan the clone brings, each with
# dragon's to put in its place.
ADDRESSES=(192.168.1.4:192.168.1.11 192.168.2.4:192.168.2.11)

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

# install.sh checks that each is of the type its role needs.
BIOS=$(part "$SSD" 1)
ESP=$(part "$SSD" 2)
BOOT=$(part "$SSD" 3)
DISK2=$(part "$SSD" 4)

SSD_DISK=$(disk "$SSD")
NVME_DISK=$(disk "$NVME")

cd "$(dirname "$(readlink -f "$0")")"

# Not for a dragon that is running from these disks. Nothing on the SSD may be
# mounted either: install.sh formats two of its partitions and opens a third.
in_use=$(lsblk -nro MOUNTPOINTS "$SSD_DISK" "$NVME_DISK")
if [ -n "${in_use//[[:space:]]/}" ]; then
    echo "In use (mounted, or active swap): boot from another system, and unmount them." >&2
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$SSD_DISK" "$NVME_DISK" >&2
    exit 1
fi

echo "Everything on the NVMe will be erased, and the SSD's ESP and /boot reformatted:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL "$NVME_DISK" "$SSD_DISK"
echo "Kept as it is, and mounted as /data/disk2: $DISK2"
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
OWN=""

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
    release "$OWN"
    release "$DST"
    release "$RAW"
}
trap cleanup EXIT

# make_own <root partition> -- make the installed clone dragon's, before it
#   ever boots. A fresh machine-id: the workstation's would give both machines
#   one identity, the name of their journal directories included. A concrete
#   one, and not the "uninitialized" that --public writes, which would make
#   dragon's first boot a first boot (ConditionFirstBoot units, systemd's unit
#   presets) when it is a copy of a system already set up. The workstation's
#   journal goes, so that dragon's log holds dragon's boots alone. And
#   dragon's addresses in place of the workstation's (ADDRESSES), checked
#   rather than trusted: left in place, the workstation's would put dragon on
#   the workstation's own addresses. restore-dragon.sh preserves all three.
make_own() {
    local f pair from to stale
    local -a files
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "Then $1 gets a new /etc/machine-id, an empty /var/log/journal, and in"
        echo "/etc/netplan/*.yaml dragon's addresses: ${ADDRESSES[*]}"
        return 0
    fi
    OWN=$(mktemp -d /tmp/init-dragon-root.XXXXXX)
    sudo mount "$1" "$OWN"

    systemd-id128 new | sudo tee "$OWN/etc/machine-id" >/dev/null
    sudo chmod 444 "$OWN/etc/machine-id"
    if sudo test -d "$OWN/var/log/journal"; then
        sudo find "$OWN/var/log/journal" -mindepth 1 -delete
    fi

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
    echo "==> dragon's own: machine-id $(cat "$OWN/etc/machine-id"), an empty journal, addresses ${ADDRESSES[*]}"
    release "$OWN"
    OWN=""
}

# The NVMe: /, then /data/disk3 to the end.
run sudo parted -s "$NVME_DISK" mklabel gpt
run sudo parted -s "$NVME_DISK" mkpart primary ext4 1MiB "$((1 + ROOT_MIB))MiB"
run sudo parted -s "$NVME_DISK" mkpart primary ext4 "$((1 + ROOT_MIB))MiB" 100%

# The by-id names of the new partitions are udev's to make.
run udevadm settle

ROOT=$(made "$NVME" 1)
DISK3=$(made "$NVME" 2)

# install.sh formats the roles it is given. The data partition is not one of
# them, and --remap wants a filesystem there before it will name it.
run sudo wipefs -q -a "$DISK3"
run sudo mkfs.ext4 -F -L data -N 2097152 -m 0 -E lazy_itable_init=0,lazy_journal_init=0 -O sparse_super2 "$DISK3"

# Sync data, without Chrome's caches (see backup.sh). Both sides on private
# mount points, and both released before install.sh opens the data partition
# itself.
if [ "$DRY_RUN" -eq 1 ]; then
    echo "Then $SRC_DATA is mirrored onto $DISK3, as restore-dragon.sh does it."
else
    RAW=$(mktemp -d /tmp/restore-data.XXXXXX)
    DST=$(mktemp -d /tmp/restore-disk3.XXXXXX)
    sudo mount -r -o noatime "$SRC_DATA" "$RAW"
    sudo mount "$DISK3" "$DST"
    sudo rsync --exclude=/swap --exclude=/lost+found --delete \
               --filter='H /home/*/.cache/google-chrome/' --filter='H /home/*/.cache/google-chrome-headless/' \
               -ahvHAX "$RAW/" "$DST/"
    release "$DST"
    release "$RAW"
    DST=""
    RAW=""
fi

# Install root. /data/disk2 is where the workstation keeps /Audio and /Books,
# and here it is the SSD partition that holds them. /data/disk1 and 4 are the
# workstation's own disks: they stay commented out, as they are on the T7, and
# naming all four keeps install.sh from asking about them. The name and the
# menu brand are given once, here: --update keeps both.
run ./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT" \
                 --target-bios-boot "$BIOS" --target-efi "$ESP" --target-boot "$BOOT" --target-root "$ROOT" \
                 --remap /data/disk1=none --remap /data/disk2="$DISK2" --remap /data/disk3="$DISK3" --remap /data/disk4=none \
                 --hostname dragon --brand Dragon \
                 "${ARGS[@]}"

make_own "$ROOT"

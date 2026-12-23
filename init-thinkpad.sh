#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the first install of thinkpad, a ThinkPad
# T450s, in the single-rootfs layout. install.sh lays out the internal 1TB SSD
# as it does any disk it is given whole -- BIOS Boot, the ESP and one root
# filesystem, with /home, /usr/local and /opt inside it -- and the Kingston
# card in the SD slot, which holds /Audio and /Books, becomes /data/disk2,
# where the workstation has them. Thinkpad swaps to the first partition of
# its 2TB SSD, reformatted by install.sh (--target-swap), and not to the
# workstation's /swapfile (--no-swapfile). The second, the first layout's
# /data/disk1, is named in the new fstab no more and is not written.
#
#     init-thinkpad.sh [install.sh options]
#     init-thinkpad.sh --dry-run        show what would be done; write nothing
#
# The source is the portable T7, the whole copy of the workstation that
# init-t7.sh makes. Run this on thinkpad, booted from a third system on USB
# (the public image on a stick: the SD slot is the card's), with the T7
# plugged in and nothing on the SSD mounted.
#
# The card is named in fstab and not written here. It must already carry
# /Audio and /Books, as Audio/ and Books/ at the top of an ext4 filesystem
# (filled by hand), or the run is refused; restore-thinkpad.sh then mirrors
# the T7's /data/disk2 onto it with every sync.
#
# Everything on the SSD is lost, its data partition included.
#
# The clone is made thinkpad's own, and restore-thinkpad.sh then keeps it so:
#   - its name and its menu brand, given to install.sh here;
#   - its network and Bluetooth state and its screen brightness (STATE): taken
#     from the system the SSD holds now, when that one is thinkpad, before it
#     is erased, and put in place of the workstation's. Without it the
#     workstation's addresses in the netplan become thinkpad's instead
#     (ADDRESSES), and Wi-Fi and Bluetooth start empty;
#   - its machine-id: the one that system has, when it is its own and not the
#     source's, licences hanging on it; else a new one. Either reaches
#     install.sh as --machine-id, which writes it before building the
#     initramfs and leaves the workstation's log out of the transfer. A
#     --machine-id on the command line wins. A machine-id is confidential, so
#     none is written in this file.
#
# The card's fstab line and the binds of /Audio and /Books carry nofail, so
# that a boot without the card goes on without them instead of stopping in
# emergency mode. They have it in the workstation's own fstab, from which
# every clone takes it, so a source without it is refused here: a T7 not
# refreshed by restore-t7.sh since nofail went in.
#
# It asks before erasing, and install.sh asks again before the copy, once its
# summary shows what goes where; --yes answers both.
#
# The machine is named T450s where a name is for people, the GRUB menu and
# the firmware's boot menu, a ThinkPad P70 being next: its entry is
# EFI_LABEL, like super's "X99 <disk> <size>". Naming it has install.sh
# replace rather than add: the new entry goes first in BootOrder, and every
# one that named the old ESP, which the new layout leaves dead, is deleted.
# That needs the third system booted under UEFI; install.sh refuses
# otherwise, at its summary, before writing anything. A T450s tries the
# removable path by itself, so the disk boots either way.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the letters
# depend on what the machine was booted from.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"           # the source: p2 ESP, p3 root
SSD="ata-SSD_1TB_AA202310251T80444378"                 # the target, the whole disk
SSD2TB="ata-Fanxiang_S101_2TB_MX_00000000000040130"    # p1: swap
CARD="mmc-SD512_0x471803fb"                            # /data/disk2 (p1)

NAME=thinkpad                # its hostname
BRAND=T450s                  # its GRUB menu: "GUI T450s"
EFI_LABEL="T450s SSD 1TB"    # its firmware boot entry

# install.sh would give a root this size 3.9M inodes. The T7's has 4M, and the
# clone should hold as many files as its source can.
INODES=4M

# What makes thinkpad thinkpad, and restore-thinkpad.sh preserves.
STATE=(/etc/netplan /etc/NetworkManager/system-connections /var/lib/NetworkManager
       /var/lib/bluetooth /var/lib/systemd/backlight)

# The workstation's addresses in the netplan the clone brings, each with
# thinkpad's to put in its place, for when there is no netplan of its own.
ADDRESSES=(192.168.1.4:192.168.1.3 192.168.2.4:192.168.2.3)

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

cd "$(dirname "$(readlink -f "$0")")"

T7_DISK=$(disk "$T7")
SRC_ROOT=$(part "$T7" 3)
SSD_DISK=$(disk "$SSD")
CARD_DISK=$(disk "$CARD")
DISK2=$(part "$CARD" 1)
SWAP=$(part "$SSD2TB" 1)

# Not for a thinkpad that runs from any of the three. Nothing on the SSD may be
# mounted either: install.sh repartitions it. The card may be, a desktop
# mounting it as it does any card: it is only read.
case $(findmnt -nvo SOURCE /) in
    "$T7_DISK"*)   echo "This system runs from the T7, the source: boot a third one." >&2; exit 1 ;;
    "$SSD_DISK"*)  echo "This system runs from the SSD, the target: boot a third one." >&2; exit 1 ;;
    "$CARD_DISK"*) echo "This system runs from the card, which is /data/disk2: boot a third one, from USB." >&2; exit 1 ;;
esac
in_use=$(lsblk -nro MOUNTPOINTS "$SSD_DISK")
if [ -n "${in_use//[[:space:]]/}" ]; then
    echo "The SSD is in use (mounted, or active swap): unmount it first." >&2
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$SSD_DISK" >&2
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
SAVED=""   # thinkpad's own STATE, root's alone, in /tmp until make_own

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
    # It holds the Wi-Fi passwords.
    case $SAVED in /tmp/init-thinkpad-state.*) sudo rm -rf "$SAVED" ;; esac
}
trap cleanup EXIT

# view <partition> -- sets VIEW to a directory showing that whole filesystem:
#   where it is mounted already (a desktop mounts what appears on a USB disk
#   or in the card slot), else a read-only mount made here. The mount is
#   picked by its root, so that a bind of one of its directories is not taken
#   for the filesystem. Returns 1, with VIEW empty, when it cannot be mounted.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    [ -z "$VIEW" ] || return 0
    VIEW=$(mktemp -d /tmp/init-thinkpad.XXXXXX)
    if ! sudo mount -r -o noatime "$1" "$VIEW"; then
        rmdir "$VIEW"
        VIEW=""
        return 1
    fi
    VIEWS+=("$VIEW")
}

# make_own <root partition> -- the installed clone made thinkpad's own before
#   it ever boots: its STATE put in place of the workstation's, or failing a
#   netplan of its own, thinkpad's ADDRESSES in the workstation's. The name
#   and the machine-id are install.sh's work.
make_own() {
    local p f pair from to stale
    local -a files
    OWN=$(mktemp -d /tmp/init-thinkpad-root.XXXXXX)
    sudo mount -o noatime "$1" "$OWN"

    for p in ${CARRY[@]+"${CARRY[@]}"}; do
        sudo mkdir -p "$OWN$p"
        sudo rsync -aHAX --delete "$SAVED$p/" "$OWN$p/"
        echo "==> $p: thinkpad's own, from the system the SSD held"
    done

    if [ "$OWN_NETPLAN" -eq 0 ]; then
        files=("$OWN"/etc/netplan/*.yaml)
        [ -f "${files[0]}" ] || { echo "No netplan file in the clone: give thinkpad its addresses by hand before it boots." >&2; exit 1; }
        for pair in "${ADDRESSES[@]}"; do
            from=${pair%%:*}
            to=${pair#*:}
            sudo sed -i -E "s#(^|[^0-9.])${from//./\\.}/#\\1$to/#g" "${files[@]}"
            sudo grep -qF "$to/" "${files[@]}" \
                || { echo "$to is not in thinkpad's netplan now: set it by hand before thinkpad boots." >&2; exit 1; }
        done
        stale=$(for pair in "${ADDRESSES[@]}"; do f=${pair%%:*}; sudo grep -lE "(^|[^0-9.])${f//./\\.}/" "${files[@]}" || true; done)
        if [ -n "$stale" ]; then
            echo "Still the workstation's addresses, in: $stale -- fix them before thinkpad boots." >&2
            exit 1
        fi
        echo "==> /etc/netplan: the workstation's, with thinkpad's addresses ${ADDRESSES[*]}"
    fi

    if [ "$(cat "$OWN/etc/machine-id")" = "$SRC_ID" ]; then
        echo "==> $(cat "$OWN/etc/hostname"): the source's machine-id (named on the command line)"
    else
        echo "==> $(cat "$OWN/etc/hostname"): a machine-id of its own"
    fi
    release "$OWN"
    OWN=""
}

# The checks, before anything is erased. The source must be the merged system:
# a root that still binds /home in from a data partition would arrive here
# without it.
problems=()
view "$SRC_ROOT" || { echo "Cannot read the T7's root filesystem, $SRC_ROOT." >&2; exit 1; }
if awk '!/^[[:space:]]*#/ && ($1 ~ /^\/data\/disk3(\/|$)/ || $2 ~ /^\/data\/disk3(\/|$)/) { found = 1 } END { exit !found }' "$VIEW/etc/fstab"; then
    problems+=("the T7's fstab still mounts /data/disk3: it is not the merged system")
fi
[ -n "$(ls -A "$VIEW/home" 2>/dev/null)" ] || problems+=("the T7's /home is empty: it is not the merged system")
# One live /data/disk2 line, and nofail on it and on every bind from it.
if ! awk -v mp=/data/disk2 '
        /^[[:space:]]*#/ || NF < 4 { next }
        $2 == mp { m++; if ($4 !~ /(^|,)nofail(,|$)/) bare++ }
        index($1, mp "/") == 1 && $4 ~ /(^|,)r?bind(,|$)/ { if ($4 !~ /(^|,)nofail(,|$)/) bare++ }
        END { exit !(m == 1 && bare == 0) }
    ' "$VIEW/etc/fstab"; then
    problems+=("the T7's fstab does not mount /data/disk2 and its binds with nofail: refresh the T7 with restore-t7.sh first")
fi
SRC_ID=$(cat "$VIEW/etc/machine-id" 2>/dev/null || true)

# The card, which /Audio and /Books are bound from. --remap wants a filesystem
# there, and install.sh checks the binds' sources on it.
if ! { [ "$(lsblk -dno FSTYPE "$DISK2")" = ext4 ] && view "$DISK2" && [ -d "$VIEW/Audio" ] && [ -d "$VIEW/Books" ]; }; then
    problems+=("the card, $DISK2, has no ext4 filesystem with Audio/ and Books/ at its top: fill it first")
fi

# install.sh runs mkswap on it, which would erase anything else.
[ "$(lsblk -dno FSTYPE "$SWAP")" = swap ] ||
    problems+=("$SWAP, the 2TB SSD's first partition, is not a swap partition: mkswap would erase whatever it is")

# The system on the SSD now. Its state is thinkpad's only when it is
# thinkpad: anything else would bring another machine's addresses.
OWN_SYSTEM=0
OLD_ID=""
CARRY=()
OLD_ROOT=$(readlink -f "/dev/disk/by-id/$SSD-part3")
if [ -b "$OLD_ROOT" ] && [ "$(lsblk -dno FSTYPE "$OLD_ROOT")" = ext4 ] && view "$OLD_ROOT" \
   && [ "$(cat "$VIEW/etc/hostname" 2>/dev/null)" = "$NAME" ]; then
    OWN_SYSTEM=1
    OLD_ID=$(cat "$VIEW/etc/machine-id" 2>/dev/null || true)
    for p in "${STATE[@]}"; do
        if sudo test -d "$VIEW$p"; then CARRY+=("$p"); fi
    done
    # Kept in RAM (/tmp), readable by root alone, until make_own puts it in
    # place. A dry run copies nothing.
    if [ "$DRY_RUN" -eq 0 ] && [ ${#CARRY[@]} -gt 0 ]; then
        SAVED=$(sudo mktemp -d /tmp/init-thinkpad-state.XXXXXX)
        for p in "${CARRY[@]}"; do
            sudo mkdir -p "$SAVED$p"
            sudo rsync -aHAX "$VIEW$p/" "$SAVED$p/"
        done
    fi
fi
OWN_NETPLAN=0
for p in ${CARRY[@]+"${CARRY[@]}"}; do
    [ "$p" != /etc/netplan ] || OWN_NETPLAN=1
done

# The machine-id. "new" has install.sh make one.
MACHINE_ID=new
if [ "$ID_GIVEN" -eq 1 ]; then
    MACHINE_ID=""
    ID_NOTE="Thinkpad's machine-id is the one named on the command line."
elif [ "$OWN_SYSTEM" -eq 0 ]; then
    ID_NOTE="The SSD holds no system named $NAME: thinkpad gets a new machine-id."
elif [[ ! $OLD_ID =~ ^[0-9a-f]{32}$ ]]; then
    ID_NOTE="The system on the SSD has no machine-id: thinkpad gets a new one."
elif [ "$OLD_ID" = "$SRC_ID" ]; then
    ID_NOTE="The system on the SSD has the source's machine-id, not one of its own: thinkpad gets a new one."
else
    MACHINE_ID=$OLD_ID
    ID_NOTE="Thinkpad keeps the machine-id of the system now on the SSD."
fi

if [ "$OWN_NETPLAN" -eq 1 ]; then
    STATE_NOTE="Taken from the system on the SSD, in place of the workstation's: ${CARRY[*]}"
else
    STATE_NOTE="No netplan of thinkpad's own on the SSD: the workstation's gets thinkpad's addresses (${ADDRESSES[*]})"
    [ ${#CARRY[@]} -eq 0 ] || STATE_NOTE+=", and the rest is taken from it: ${CARRY[*]}"
fi

# Every view is released before install.sh opens the partitions itself.
unview

echo "Everything on the SSD will be erased, its data partition included:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL "$SSD_DISK"
echo "Kept as it is, and mounted as /data/disk2 with nofail: $DISK2, the card."
echo "Swap: $SWAP, the 2TB SSD's first partition, reformatted; no /swapfile."
echo "$ID_NOTE"
echo "$STATE_NOTE."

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

# install.sh partitions the SSD itself, the root getting the rest of the disk,
# and makes its filesystems. A card with no filesystem yet has no UUID for
# --remap to name, so a dry run then previews without it.
REMAP=$DISK2
if [ "$DRY_RUN" -eq 1 ] && [ -z "$(lsblk -dno UUID "$DISK2")" ]; then
    REMAP=none
fi
INSTALL=(./install.sh --source "$T7_DISK" --target "$SSD_DISK"
         --target-swap "$SWAP" --no-swapfile
         --remap /data/disk2="$REMAP"
         --inodes-root "$INODES" --hostname "$NAME" --brand "$BRAND"
         --efi-entry-label "$EFI_LABEL")
[ -z "$MACHINE_ID" ] || INSTALL+=(--machine-id "$MACHINE_ID")
INSTALL+=(${ARGS[@]+"${ARGS[@]}"})

if [ "$DRY_RUN" -eq 1 ]; then
    echo
    [ "$REMAP" != none ] || echo "(The card has no filesystem yet: this preview leaves /data/disk2 as the source has it.)"
    "${INSTALL[@]}" --dry-run
    echo
    echo "Then the new root is made thinkpad's own: $STATE_NOTE."
    exit 0
fi

"${INSTALL[@]}"

# The by-id name of the new root partition is udev's to make.
udevadm settle
ROOT=$(part "$SSD" 3)
make_own "$ROOT"

echo
lsblk -o NAME,SIZE,FSTYPE,LABEL "$SSD_DISK" "$CARD_DISK"
echo
echo "Done. Thinkpad boots from its SSD, in BIOS or UEFI mode."

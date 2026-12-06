#!/bin/bash
set -euo pipefail

# An example of install.sh in use: this machine's system, cut down to fit a
# 64 GB flash drive, on a disk of three partitions -- BIOS Boot, the ESP and /.
# What the desktop keeps on its data partition and binds in (/home, /usr/local,
# /opt) is copied into the stick's root filesystem instead, in part. Everything
# on the stick is lost.
#
#     init-stick.sh [install.sh options]
#     init-stick.sh --dry-run          show what would be copied; write nothing
#
# Three steps:
#   1. install.sh partitions the stick and copies the root filesystem without
#      what exclude-stick.txt names, then purges what purge-stick.txt names.
#   2. What stick-data.txt names on the data partition is copied into the
#      stick's /home, /usr/local and /opt.
#   3. The stick gets an identity of its own: the name "stick", a machine-id
#      and SSH host keys of its own (the desktop's host keys are the whole clone
#      family's), and DHCP instead of the desktop's static addresses, which
#      would clash with the desktop's own on the LAN.
#
# None of the account's logins go: the stick is unencrypted, and sticks get
# lost (see exclude-stick.txt and stick-data.txt). Neither does swap: install.sh disables
# /data/disk3 and everything riding on it, the swap file included, and flash is
# no place for swap anyway.
#
# The data is copied once install.sh has finished, from the data partition
# mounted read-only on a private directory: never alongside, and never through
# /data (see backup.sh). It can run from this system or from another one.
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what else is plugged in.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # the source; /data/disk3 is p4
STICK="usb-VendorC_ProductCode_FC1018714B7D1-0:0"         # the 64 GB flash drive

NAME=stick    # its hostname
BRAND=Stick   # its GRUB menu (the stick's own model string is "ProductCode")

DRY_RUN=0
ASSUME_YES=0
ARGS=()
for arg in "$@"; do
    case $arg in
        --dry-run) DRY_RUN=1; ARGS+=("$arg") ;;
        --yes|-y)  ASSUME_YES=1; ARGS+=("$arg") ;;
        *)         ARGS+=("$arg") ;;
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

# rules <dir> -- the rules of stick-data.txt for the data partition's /<dir>,
#   anchored at /<dir> itself, as --filter options: "/home/tigran/x" becomes
#   "/tigran/x" for the pass that copies /home. A bare path is an exclude.
rules() {
    awk -v top="/$1/" '
        /^[[:space:]]*(#|$)/ { next }
        { sign = "- "; path = $0 }
        /^[+-] / { sign = substr($0, 1, 2); path = substr($0, 3) }
        index(path, top) == 1 { print "--filter=" sign substr(path, length(top)) }
    ' stick-data.txt
}

SRC_DISK=$(disk "$NVME")
SRC_DATA=$(part "$NVME" 4)
STICK_DISK=$(disk "$STICK")

cd "$(dirname "$(readlink -f "$0")")"

# The three passes: where on the data partition, where on the stick.
PASSES=("home:home" "local:usr/local" "opt:opt")
for pass in "${PASSES[@]}"; do
    if [ -z "$(rules "${pass%%:*}")" ]; then
        echo "stick-data.txt has no rules for /${pass%%:*}." >&2
        exit 1
    fi
done

in_use=$(lsblk -nro MOUNTPOINTS "$STICK_DISK")
if [ -n "${in_use//[[:space:]]/}" ]; then
    echo "The stick is in use (mounted): unmount it first." >&2
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$STICK_DISK" >&2
    exit 1
fi

echo "Everything on this disk will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN "$STICK_DISK"
if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "Type yes to go ahead: " answer || answer=""
    if [ "$answer" != yes ]; then
        echo "Nothing was changed."
        exit 1
    fi
fi

# The one password prompt, and kept fresh: the data copy is one long sudo,
# and install.sh calls it throughout.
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

# Step 1. /data/disk1, 2 and 4 are the desktop's other disks, and /data/disk3
# is the data partition the stick does not have: all four stay commented out,
# and naming them keeps install.sh from asking.
./install.sh --source "$SRC_DISK" --target "$STICK_DISK" \
             --exclude-from exclude-stick.txt --purge-from purge-stick.txt \
             --remap /data/disk1=none --remap /data/disk2=none --remap /data/disk3=none --remap /data/disk4=none \
             --hostname "$NAME" --brand "$BRAND" \
             "${ARGS[@]}"

RAW=$(mktemp -d /tmp/stick-data.XXXXXX)
sudo mount -r -o noatime "$SRC_DATA" "$RAW"

# A dry run ends with what step 2 would copy, counted by rsync itself against a
# destination that does not exist: the stick has no root filesystem yet.
if [ "$DRY_RUN" -eq 1 ]; then
    for pass in "${PASSES[@]}"; do
        from=${pass%%:*}
        to=${pass#*:}
        mapfile -t filters < <(rules "$from")
        echo
        echo "Step 2 would copy $SRC_DATA:/$from into the stick's /$to:"
        sudo rsync -n -aHAX --numeric-ids --stats -h "${filters[@]}" "$RAW/$from/" "$RAW.none/$to/" |
            grep -E '^(Number of files|Total file size):'
    done
    echo
    echo "Step 3 would give the stick a new machine-id and SSH host keys, and DHCP."
    exit 0
fi

# Step 2. install.sh has unmounted everything by now.
udevadm settle
ROOT=$(part "$STICK" 3)
DST=$(mktemp -d /tmp/stick-root.XXXXXX)
sudo mount -o noatime "$ROOT" "$DST"

for pass in "${PASSES[@]}"; do
    from=${pass%%:*}
    to=${pass#*:}
    mapfile -t filters < <(rules "$from")
    echo "==> Copying $SRC_DATA:/$from into the stick's /$to..."
    sudo rsync -aHAX --numeric-ids --stats -h "${filters[@]}" "$RAW/$from/" "$DST/$to/"
done

# Mathematica 14.0's kernel under the names the Wolfram Engine 15.0 had.
for f in wolfram WolframKernel; do
    sudo ln -sfn "/usr/local/Wolfram/Mathematica/14.0/Executables/$f" "$DST/usr/local/bin/$f"
done

# TeX Live without its documentation and sources, said where tlmgr looks, so
# that an update brings neither back; and a file database to match. Both act
# on the stick's tree, not this system's: tlmgr puts its own directory first
# in PATH and takes its root from the kpsewhich there (TEXMFROOT is
# $SELFAUTOPARENT, and no texmf.cnf names an absolute path), and mktexlsr
# writes only the directory it is given.
TL=$DST/usr/local/texlive/2026
sudo "$TL/bin/x86_64-linux/tlmgr" option docfiles 0
sudo "$TL/bin/x86_64-linux/tlmgr" option srcfiles 0
sudo "$TL/bin/x86_64-linux/mktexlsr" "$TL/texmf-dist"

# Step 3. A machine-id of its own: networkd and NetworkManager derive DHCP
# client identities and IPv6 addresses from it, so a shared one makes the stick
# and the desktop the same machine to the router.
echo "==> Identity"
systemd-id128 new | sudo tee "$DST/etc/machine-id" >/dev/null
# SSH host keys of its own (exclude-stick.txt left out the clone family's).
# sshd-keygen.service would make them only on a first boot, which this is not.
sudo ssh-keygen -A -f "$DST"
# DHCP: the desktop's static 192.168.1.4 and 192.168.2.4 set aside, leaving
# 01-network-manager-all.yaml, which hands every interface to NetworkManager.
for f in 50-fast.yaml 60-lan.yaml; do
    if sudo test -e "$DST/etc/netplan/$f"; then
        sudo mv "$DST/etc/netplan/$f" "$DST/etc/netplan/$f.backup"
    else
        echo "No /etc/netplan/$f on the stick: nothing to set aside." >&2
    fi
done

echo
df -h "$DST"
df -hi "$DST"
echo
echo "Done. On the stick, the logins are yours to make again: ssh-keygen (and add the"
echo "new key where you want it), Chrome sync, Telegram's QR code, nordvpn login,"
echo "claude, gh auth login, rclone config. Mathematica activates afresh off this machine."

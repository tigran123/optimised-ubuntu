#!/bin/bash
set -euo pipefail

# An example of install.sh in use: dragon brought up to date. The portable T7,
# the whole copy of the workstation that init-t7.sh makes, is synced onto
# dragon as init-dragon.sh laid it out -- BIOS Boot, the ESP and /boot on the
# 2TB SATA SSD the BIOS can read, the root filesystem, with /home, /usr/local
# and /opt inside it, on the whole NVMe -- and --preserve keeps what
# init-dragon.sh made dragon's own: its addresses, its machine-id and its log
# (which also keeps the workstation's log off dragon).
#
# /data/disk2, the SSD's fourth partition with /Audio and /Books, is named in
# fstab and never written. It is dragon's own copy, on a partition four times
# the size of the workstation's, and may come to hold what the workstation's
# does not, which a mirror would delete. Nor does it need a third system: when
# it is to follow the workstation's, an rsync between the two machines does
# that while both are running.
#
# Run this on dragon, booted from a third system (the public image on a card),
# with the T7 plugged in and nothing on dragon's own two disks mounted.
#
#     restore-dragon.sh [install.sh options]
#
# --dry-run is passed on like any other option.
#
# The disks are named by /dev/disk/by-id rather than as sdX: the T7's letter
# depends on what the machine was booted from, and NVMe drives are numbered in
# probe order.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"             # the source: p2 ESP, p3 root
SSD="ata-Fanxiang_S101_2TB_MX_00000000000030394"         # BIOS Boot, ESP, /boot, /data/disk2
NVME="nvme-Samsung_SSD_980_1TB_S649NF0R727686H"          # /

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

BIOS=$(part "$SSD" 1)
ESP=$(part "$SSD" 2)
BOOT=$(part "$SSD" 3)
DISK2=$(part "$SSD" 4)

ROOT=$(part "$NVME" 1)

# An NVMe with a second partition is still as the first init-dragon.sh left
# it, a 64 GiB root and a data partition. The whole system does not fit that
# root, and a sync that runs out of room half way leaves one that does not
# boot.
if [ -b "$(readlink -f "/dev/disk/by-id/$NVME-part2")" ]; then
    echo "The NVMe has a second partition: it is not laid out as init-dragon.sh makes it now. Run that first." >&2
    exit 1
fi

cd "$(dirname "$(readlink -f "$0")")"

# /data/disk2 is the SSD partition with /Audio and /Books. The Wolfram licence
# file (~/.Wolfram/Licensing/mathpass) comes with the home like everything
# else, although dragon has a machine-id, and so a MathID, of its own: the
# file holds one line per machine, each valid for the MathID it names, and the
# workstation's copy carries the lines of every machine here.
./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-boot "$BOOT" --target-root "$ROOT" \
             --remap /data/disk2="$DISK2" \
             --preserve /etc/netplan --preserve /etc/machine-id --preserve /var/log/journal \
             --update --yes "$@"

#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the workstation's second backup kept
# current. Its internal Crucial SSD, which init-merged.sh made super's whole
# system (BIOS Boot, the ESP and one root filesystem), is brought up to date
# from the NVMe by install.sh --update. Nothing is made the Crucial's own: it
# is super, with super's name and machine-id, booted from another disk.
#
# /data/disk2 stays the Toshiba, as on the NVMe: the same disk inside the
# same machine, so there is nothing to mirror. Its firmware entry, X99
# Crucial 525GB, is there already and names the ESP that --update keeps, so
# install.sh is told to leave NVRAM alone: a run that found no entry would
# add one first in BootOrder, ahead of the NVMe's.
#
#     restore-crucial.sh [install.sh options]
#
# --dry-run is passed on like any other option.
#
# It may run on super itself, from the system it copies, or from another
# system, but not from the Crucial. Alongside restore-t7.sh only on super
# itself, where /data/disk2 stays mounted: from another system both would
# mount the Toshiba, and install.sh borrows whatever mount point it finds.
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what else is plugged in.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # super's system: the source
SSD="ata-Crucial_CT525MX300SSD1_174819E37B50"           # the target
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"           # super's /data/disk2 (p1)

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

SRC_DISK=$(disk "$NVME")

BIOS=$(part "$SSD" 1)
ESP=$(part "$SSD" 2)
ROOT=$(part "$SSD" 3)

DATA2=$(part "$DISK2" 1)

cd "$(dirname "$(readlink -f "$0")")"

# The name and the menu brand need no option: --update keeps both.
./install.sh --source "$SRC_DISK" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-root "$ROOT" \
             --remap /data/disk2="$DATA2" \
             --no-efi-entry \
             --update --yes "$@"

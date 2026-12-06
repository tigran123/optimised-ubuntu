#!/bin/bash
set -euo pipefail

# An example of install.sh in use: backup.sh in reverse, on a ThinkPad T450s.
# The clone that backup.sh keeps on the portable T7 is synced onto the laptop's
# internal disks -- root and /data/disk3 on the 1TB SSD, swap and /data/disk1
# on the 2TB one -- and --preserve leaves the machine's own network and
# Bluetooth state alone.
# The data partition is mirrored afterwards, never alongside: --remap has
# install.sh open that partition itself (see backup.sh).
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what the machine was booted from and on what else is plugged in.

T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"
SSD_1TB="ata-SSD_1TB_AA202310251T80444378"
SSD_2TB="ata-Fanxiang_S101_2TB_MX_00000000000040130"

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
SRC_DATA=$(part "$T7" 6)

BIOS=$(part "$SSD_1TB" 1)
ESP=$(part "$SSD_1TB" 2)
ROOT=$(part "$SSD_1TB" 3)
DISK3=$(part "$SSD_1TB" 4)

SWAP=$(part "$SSD_2TB" 1)
DISK1=$(part "$SSD_2TB" 2)

# Sync root
./install.sh --source-efi "$SRC_EFI" --source-root "$SRC_ROOT" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-root "$ROOT" --target-swap "$SWAP" \
             --remap /data/disk1="$DISK1" --remap /data/disk3="$DISK3" \
             --preserve /etc/netplan --preserve /etc/NetworkManager/system-connections --preserve /var/lib/NetworkManager \
             --preserve /var/lib/bluetooth \
             --update --yes

# Sync data, without Chrome's caches (see backup.sh).
sudo mount -r -o noatime "$SRC_DATA" /data
sudo mount "$DISK3" /mnt
sudo rsync --exclude=/swap --exclude=/lost+found --delete \
           --filter='H /home/*/.cache/google-chrome/' --filter='H /home/*/.cache/google-chrome-headless/' \
           -ahvHAX /data/ /mnt/
sudo umount /mnt /data

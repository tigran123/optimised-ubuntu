#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the iMac14,2's own disk, an Acer SA100 in a
# USB caddy, made a copy of super's whole system, laid out like the T7: BIOS
# Boot, the ESP, one root filesystem with /home, /usr/local and /opt inside
# it, and a fourth partition for what super keeps on a disk of its own,
# /data/disk2 with /Audio and /Books. Everything on the Acer is lost, but for
# what is the iMac's own, which is carried over (below).
#
#     init-imac.sh [install.sh options]
#     init-imac.sh --dry-run          show what would be done; write nothing
#
# Run it on super with the caddy plugged in, from the system it copies or from
# another one (the 840 EVO). Not from the Acer, and with nothing on it mounted
# but what a desktop mounted when it was plugged in, which is unmounted here.
#
# Four steps:
#   1. The Acer is partitioned here and not by install.sh, whose own layout
#      gives the root the rest of the disk. The fourth partition is made the
#      size of the one it copies, so that what fits there fits here, and with
#      its inode count; the root gets what is left.
#   2. /data/disk2 is mirrored onto it. Before install.sh runs, where
#      restore-imac.sh mirrors afterwards: its --remap check then finds /Audio
#      and /Books there instead of warning that they are missing. Never
#      alongside (see restore-t7.sh).
#   3. install.sh copies super's root filesystem onto the third partition
#      under the name imac and points /data/disk2 at the fourth.
#   4. What is the iMac's own is put in place of super's (STATE), and the
#      kernel options only the iMac may have go into the new ESP's custom.cfg,
#      behind a test for Apple firmware, where every menu entry appends them
#      ($esp_options) and no install.sh run rewrites them.
#
# The iMac's own is what restore-imac.sh preserves: its network, Bluetooth,
# sound and display state, and its machine-id. All of it is read from the
# system the Acer holds now, when that one is the iMac's, before anything is
# erased. It is kept in SAVED, readable by root alone, until the new system
# has it: a run that stops half way leaves it there, and the next run takes it
# from there instead of from an Acer that no longer has it. The machine-id is
# kept when it is the iMac's own and not super's, licences hanging on it (the
# Wolfram licence file carries a line for it); else it is new. Either reaches
# install.sh as --machine-id, which writes it before building the initramfs.
# A --machine-id on the command line wins. A machine-id is confidential, so
# none is written in this file. With no system of the iMac's on the Acer, the
# rest comes from super, but for the netplan: lan0 and fast0 get the iMac's
# addresses in super's own form (60-lan.yaml, 50-fast.yaml), and Wi-Fi starts
# with no network.
#
# Super's root must carry what only the iMac uses: broadcom-sta-dkms, for its
# BCM4360 Wi-Fi, with the wl module built for the newest kernel; /etc/
# modprobe.d/nvidia-fallback.conf, which loads nouveau where NVIDIA driver 580
# will not load (its GK107M); tg3 in 81-lan-names.rules, which names its
# Ethernet lan0; and 62-usb-sata-discard.rules, for TRIM through its caddy.
# All four are checked first, as restore-imac.sh does. The SSH host keys stay
# super's, as on every clone of it.
#
# It asks before erasing, and install.sh asks again before the root copy, once
# its summary shows what goes where; --yes answers both. A dry run ends with
# install.sh's own preview, made against the partitions the Acer has now, and
# /data/disk2 left as the source has it when there is no fourth one yet.
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what else is plugged in. The Acer is named by the drive's own serial number
# (ata-...), which its caddies pass through.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # super's system: the source, p3 root
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"           # super's /data/disk2 (p1)
ACER="ata-Acer_SSD_SA100_960GB_ASAA46060100520"          # the target

NAME=imac     # its hostname: lower case, like every machine here
BRAND=iMac    # its GRUB menu: "GUI iMac", "TTY iMac"

# install.sh would give a root this size 1.7M inodes, and super's system uses
# 1.3M of them; 4M, as on every root of super's.
ROOT_INODES=4M
# The fourth partition's inodes: as many as the filesystem it copies has, the
# Toshiba's, which uses 110 thousand of them for /Audio and /Books.
DATA_INODES=305280

ESP_END=258   # MiB: BIOS Boot 1-2, ESP 2-258, as install.sh lays them out

# What makes the iMac the iMac, and restore-imac.sh preserves, but for the
# machine-id, which goes to install.sh, and the log, which starts afresh.
STATE=(/etc/netplan /etc/NetworkManager/system-connections /var/lib/NetworkManager
       /var/lib/bluetooth /var/lib/alsa /var/lib/systemd/backlight
       /home/tigran/.config/monitors.xml /home/tigran/.local/state/wireplumber)
SAVED=/var/tmp/init-imac-state

# The iMac's wired address. Its own netplan has it, which is how the netplan is
# told from super's; written afresh only when there is no netplan of its own.
LAN_ADDRESS=192.168.1.22/24
# Its 2.5G address, ending like the LAN one as every host's does (imacf: the
# Ugreen USB adapter, which 10-fast.link names fast0). Written with lan0's;
# not looked for in the iMac's own netplan, which may predate the adapter.
FAST_ADDRESS=192.168.2.22/24

# The iMac's own kernel options. libata.force=1.00:disable switches off the
# internal HDD, which is dying: reading it stalled every boot by 90 seconds.
# On any other machine it would switch off the first SATA disk, hence the
# Apple test around it. nouveau.config=NvClkMode=0x0a reclocks the GK107M.
# sdhci.debug_quirks2=4 (SDHCI_QUIRK2_NO_1_8_V) keeps the SD slot, a BCM57765
# reader on PCIe, out of UHS: at SDR104 its first read hangs and the card is
# never read (two cards, 2026-12-21), at high speed it reads, 25 MB/s at most.
# Writes still hang (a multi-block write, the same day), so a card in that
# slot is for reading. It replaces a reader's own quirks2 rather than adding
# to them, so it is no option for any other machine either.
IMAC_OPTIONS="libata.force=1.00:disable nouveau.config=NvClkMode=0x0a sdhci.debug_quirks2=4"
# Quirks for the Ugreen ASM1153 caddy (174c:1153), the Acer's first:
# usb-storage instead of UAS (u), and no link power management (k). Without
# them it lost the disk on the iMac 2 to 4 minutes into its second boot
# (2026-12-13). They do nothing for any other bridge, the ASM225 (174c:55aa)
# the Acer moved to on 2026-12-14 included. The kernel keeps only the last
# usb-storage.quirks= on its command line, and super's own already sets one,
# so this one repeats super's two entries. Empty for a bridge that needs
# nothing.
BRIDGE_OPTIONS="usb-storage.quirks=174c:1153:u,1561:0583:u,8564:4000:u usbcore.quirks=174c:1153:k"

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

# made <disk id> <n> -- part, for a partition this run creates: in a dry run
#   it is not there yet, or is an old one, and its by-id name stands in.
made() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "/dev/disk/by-id/$1-part$2"
    else
        part "$1" "$2"
    fi
}

# has <disk id> <n> -- whether that disk has partition n now.
has() { [ -b "$(readlink -f "/dev/disk/by-id/$1-part$2")" ]; }

gib() { echo "$(( ($1 + 1024**3 / 2) / 1024**3 )) GiB"; }

custom_cfg() {
    cat <<EOF
# custom.cfg -- written by init-imac.sh. install.sh never rewrites this file.
#
# This disk is the iMac14,2's. The options below are the iMac's alone, so they
# are given only when Apple firmware boots it: every menu entry appends
# \$esp_options to its kernel command line. libata.force=1.00:disable on any
# other machine would switch off its first SATA disk.
EOF
    [ -z "$BRIDGE_OPTIONS" ] || cat <<EOF
#
# The usb-storage.quirks and usbcore.quirks are for the Ugreen ASM1153 caddy
# (174c:1153): usb-storage instead of UAS, and no link power management.
# Without them it lost the disk within minutes of a boot. They do nothing for
# any other bridge. The kernel keeps only the last usb-storage.quirks=, so this
# one repeats the two entries of the command line it is appended to.
EOF
    cat <<EOF
if [ -n "\$esp_vendor" ]; then
    if regexp '^Apple' "\$esp_vendor"; then
        set esp_options="$IMAC_OPTIONS${BRIDGE_OPTIONS:+ $BRIDGE_OPTIONS}"
EOF
    [ -n "$BRIDGE_OPTIONS" ] || cat <<EOF
        # If the caddy drops out (the kernel log says "USB disconnect"), turn
        # off its link power management instead:
        # set esp_options="$IMAC_OPTIONS usbcore.quirks=<vendor>:<product>:k"
EOF
    cat <<EOF
    fi
fi
EOF
}

# The netplan of an iMac with none of its own: super's own form, with the ID
# lan0, whose UUID netplan derives from the ID.
lan_yaml() {
    cat <<EOF
network:
  version: 2
  renderer: NetworkManager
  ethernets:
    lan0:
      addresses:
      - "$LAN_ADDRESS"
      nameservers:
        addresses:
        - 8.8.8.8
        - 8.8.4.4
      dhcp4: false
      dhcp6: false
      routes:
      - to: "default"
        via: "192.168.1.1"
      networkmanager:
        passthrough:
          ipv6.method: "disabled"
EOF
}

# The same for fast0: jumbo frames, and no route (the default is lan0's).
fast_yaml() {
    cat <<EOF
network:
  version: 2
  renderer: NetworkManager
  ethernets:
    fast0:
      addresses:
      - "$FAST_ADDRESS"
      dhcp4: false
      dhcp6: false
      mtu: 9000
      networkmanager:
        passthrough:
          ipv6.method: "disabled"
EOF
}

cd "$(dirname "$(readlink -f "$0")")"

SRC_DISK=$(disk "$NVME")
SRC_ROOT=$(part "$NVME" 3)
SRC_DATA=$(part "$DISK2" 1)
ACER_DISK=$(disk "$ACER")

case $(findmnt -nvo SOURCE /) in
    "$ACER_DISK"*) echo "This system runs from the Acer, the target: boot another one." >&2; exit 1 ;;
esac
# install.sh finds super's root by its label; the checks below must read the
# same filesystem.
if [ "$(lsblk -dno LABEL "$SRC_ROOT")" != root ]; then
    echo "$SRC_ROOT is not labelled root: super's NVMe is not laid out as expected." >&2
    exit 1
fi

# The one password prompt, and kept fresh: the data mirror is one long sudo,
# and install.sh and the steps after it call it again.
sudo -v
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

VIEWS=()   # the read-only mounts view() made
DST=""     # the Acer's fourth partition, for the mirror
OWN=""     # the Acer's new root, for make_own
EFI=""     # the Acer's new ESP, for custom.cfg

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

# unview_but <mount point> -- release every mount view() made but that one.
#   Never one this run did not make: on super itself, super's root is /.
unview_but() {
    local v
    local -a kept=()
    for v in ${VIEWS[@]+"${VIEWS[@]}"}; do
        if [ "$v" = "$1" ]; then kept+=("$v"); else release "$v"; fi
    done
    VIEWS=(${kept[@]+"${kept[@]}"})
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
    release "$EFI"
    release "$OWN"
    release "$DST"
    unview
    if sudo test -d "$SAVED"; then
        echo "The iMac's own state is kept in $SAVED (root's alone: it holds the Wi-Fi passwords)." >&2
        echo "The next run takes it from there; once the iMac has it, delete it: sudo rm -r $SAVED" >&2
    fi
}
trap cleanup EXIT

# view <partition> -- sets VIEW to a directory showing that whole filesystem:
#   where it is mounted already (super's root is /, and the Toshiba
#   /data/disk2, when this runs on super itself), else a read-only mount made
#   here. The mount is picked by its root, so that a bind of one of its
#   directories (/Audio) is not taken for the filesystem. Returns 1, with VIEW
#   empty, when it cannot be mounted.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    [ -z "$VIEW" ] || return 0
    VIEW=$(mktemp -d /tmp/init-imac.XXXXXX)
    if ! sudo mount -r -o noatime "$1" "$VIEW"; then
        rmdir "$VIEW"
        VIEW=""
        return 1
    fi
    VIEWS+=("$VIEW")
}

# A desktop mounts what appears on a USB disk. Those mounts go, which writes
# nothing; any other is someone's work, and stops the run.
while read -r dev m; do
    case $m in
        /media/*|/run/media/*)
            echo "==> Unmounting $dev from $m (mounted by the desktop)"
            sudo umount "$m" ;;
        *)
            echo "$dev is mounted on $m: unmount it first." >&2
            exit 1 ;;
    esac
done < <(findmnt -rn -o SOURCE,TARGET | awk -v d="$ACER_DISK" 'index($1, d) == 1' | sort -r -k2)

# The checks, before anything is erased. The source must be the merged
# system, and carry what only the iMac uses.
problems=()
view "$SRC_ROOT" || { echo "Cannot read super's root filesystem, $SRC_ROOT." >&2; exit 1; }
S=$VIEW
if awk '!/^[[:space:]]*#/ && ($1 ~ /^\/data\/disk3(\/|$)/ || $2 ~ /^\/data\/disk3(\/|$)/) { found = 1 } END { exit !found }' "$S/etc/fstab"; then
    problems+=("super's fstab still mounts /data/disk3: it is not the merged system")
fi
[ -n "$(ls -A "$S/home" 2>/dev/null)" ] || problems+=("super's /home is empty: it is not the merged system")
dpkg-query --admindir="$S/var/lib/dpkg" -W -f='${db:Status-Abbrev}' broadcom-sta-dkms 2>/dev/null | grep -q '^ii' ||
    problems+=("super's root lacks broadcom-sta-dkms (the iMac's Wi-Fi)")
# The package is not the driver: a DKMS build that failed leaves no wl for the
# kernel the iMac will boot, the newest one.
kver=$(find "$S/boot" -maxdepth 1 -name 'vmlinuz-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -1)
[ -n "$kver" ] && compgen -G "$S/usr/lib/modules/$kver/updates/dkms/wl.ko*" >/dev/null ||
    problems+=("super's root lacks a wl module built for its newest kernel${kver:+, $kver} (did the broadcom-sta-dkms build fail?)")
[ -f "$S/etc/modprobe.d/nvidia-fallback.conf" ] ||
    problems+=("super's root lacks /etc/modprobe.d/nvidia-fallback.conf (nouveau for the iMac's GK107M)")
grep -qE '^[^#]*lan-index[^"]* tg3' "$S/etc/udev/rules.d/81-lan-names.rules" 2>/dev/null ||
    problems+=("super's root lacks tg3 in /etc/udev/rules.d/81-lan-names.rules (the iMac's Ethernet as lan0)")
[ -f "$S/etc/udev/rules.d/62-usb-sata-discard.rules" ] ||
    problems+=("super's root lacks /etc/udev/rules.d/62-usb-sata-discard.rules (TRIM through the iMac's caddy)")
SRC_ID=$(cat "$S/etc/machine-id" 2>/dev/null || true)
ROOT_USED=$(df -B1 --output=used "$S" | tail -1)

view "$SRC_DATA" || { echo "Cannot read /data/disk2, $SRC_DATA." >&2; exit 1; }
DATA_VIEW=$VIEW
[ -d "$DATA_VIEW/Audio" ] && [ -d "$DATA_VIEW/Books" ] ||
    problems+=("$SRC_DATA has no Audio/ and Books/ at its top: it is not super's /data/disk2")
DATA_USED=$(df -B1 --output=used "$DATA_VIEW" | tail -1)
DATA_FILES=$(df --output=iused "$DATA_VIEW" | tail -1)
[ "$DATA_FILES" -le $(( DATA_INODES / 10 * 9 )) ] ||
    problems+=("/data/disk2 holds $DATA_FILES files, too many for the $DATA_INODES inodes its copy is to have (DATA_INODES)")

# The layout, in MiB. The disk's last MiB is left to the backup GPT.
ACER_MIB=$(( $(lsblk -bdno SIZE "$ACER_DISK") / 1024**2 ))
DATA_MIB=$(( ($(lsblk -bdno SIZE "$SRC_DATA") + 1024**2 - 1) / 1024**2 ))
DATA_START=$(( ACER_MIB - 1 - DATA_MIB ))
ROOT_MIB=$(( DATA_START - ESP_END ))
[ "$ROOT_MIB" -gt 0 ] && [ "$ROOT_USED" -le $(( ROOT_MIB * 1024**2 / 10 * 9 )) ] ||
    problems+=("the $(gib "$ROOT_USED") of super's system do not fit the root that is left with a tenth of it kept free")

# The iMac's own state: from an earlier run that stopped half way, else from
# the system on the Acer, when that one is the iMac's. A system called imac
# whose netplan lacks the iMac's address is super's state under the iMac's
# name, which only a run that stopped half way leaves: refused, since carrying
# it would give the iMac super's addresses.
OWN_SYSTEM=0
OLD_ID=""
CARRY=()
OLD=""        # where the state is read from
FROM=""
LAN_IP=${LAN_ADDRESS%/*}
if sudo test -d "$SAVED"; then
    OLD=$SAVED
    FROM="kept in $SAVED by an earlier run that stopped half way"
    OWN_SYSTEM=1
    OLD_ID=$(sudo cat "$SAVED/machine-id" 2>/dev/null || true)
elif has "$ACER" 3 && [ "$(lsblk -dno FSTYPE "$(part "$ACER" 3)")" = ext4 ] && view "$(part "$ACER" 3)" \
     && [ "$(cat "$VIEW/etc/hostname" 2>/dev/null)" = "$NAME" ]; then
    OLD=$VIEW
    FROM="read from the system on the Acer"
    OWN_SYSTEM=1
    OLD_ID=$(cat "$VIEW/etc/machine-id" 2>/dev/null || true)
fi
if [ "$OWN_SYSTEM" -eq 1 ]; then
    for p in "${STATE[@]}"; do
        if sudo test -e "$OLD$p"; then CARRY+=("$p"); fi
    done
fi
OWN_NETPLAN=0
for p in ${CARRY[@]+"${CARRY[@]}"}; do
    [ "$p" != /etc/netplan ] || OWN_NETPLAN=1
done
if [ "$OWN_NETPLAN" -eq 1 ] && ! sudo grep -rqF "$LAN_IP/" "$OLD/etc/netplan"; then
    problems+=("the iMac's netplan ($FROM) does not give lan0 $LAN_IP: it is not the iMac's own (a run that stopped half way?)")
fi

# The machine-id. "new" has install.sh make one.
MACHINE_ID=new
if [ "$ID_GIVEN" -eq 1 ]; then
    MACHINE_ID=""
    ID_NOTE="The iMac's machine-id is the one named on the command line."
elif [ "$OWN_SYSTEM" -eq 0 ]; then
    ID_NOTE="The Acer holds no system named $NAME: the iMac gets a new machine-id."
elif [[ ! $OLD_ID =~ ^[0-9a-f]{32}$ ]]; then
    ID_NOTE="The iMac's system has no machine-id: it gets a new one."
elif [ "$OLD_ID" = "$SRC_ID" ]; then
    ID_NOTE="The iMac's system has super's machine-id, not one of its own: it gets a new one."
else
    MACHINE_ID=$OLD_ID
    ID_NOTE="The iMac keeps its machine-id."
fi

if [ "$OWN_NETPLAN" -eq 1 ]; then
    STATE_NOTE="The iMac's own, $FROM, in place of super's: ${CARRY[*]}"
else
    STATE_NOTE="No netplan of the iMac's own: super's goes, 60-lan.yaml gives lan0 $LAN_ADDRESS and 50-fast.yaml fast0 $FAST_ADDRESS; no Wi-Fi network"
    [ ${#CARRY[@]} -eq 0 ] || STATE_NOTE+=". The rest is the iMac's own, $FROM: ${CARRY[*]}"
fi

echo "Everything on this disk will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN "$ACER_DISK"
echo "Layout: BIOS Boot, a $(( ESP_END - 2 )) MiB ESP, a root of $(gib $(( ROOT_MIB * 1024**2 ))) with $ROOT_INODES inodes"
echo "for the $(gib "$ROOT_USED") super's system holds, and $(gib $(( DATA_MIB * 1024**2 ))) with $DATA_INODES inodes"
echo "for the $(gib "$DATA_USED") in $DATA_FILES files of /data/disk2."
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

# The state goes somewhere that outlives this run before the Acer is erased.
if [ "$DRY_RUN" -eq 0 ] && [ "$OLD" != "$SAVED" ] && [ "$OWN_SYSTEM" -eq 1 ]; then
    sudo mkdir -m 700 "$SAVED"
    for p in ${CARRY[@]+"${CARRY[@]}"}; do
        sudo mkdir -p "$SAVED$(dirname "$p")"
        sudo rsync -aHAX --numeric-ids "$OLD$p" "$SAVED$(dirname "$p")/"
    done
    printf '%s\n' "$OLD_ID" | sudo tee "$SAVED/machine-id" >/dev/null
fi

# Step 1. Every view of this run's is released before the Acer is
# repartitioned, the old root's among them, but the one of /data/disk2, which
# the mirror reads.
unview_but "$DATA_VIEW"

run sudo parted -s "$ACER_DISK" mklabel gpt
run sudo parted -s "$ACER_DISK" mkpart primary 1MiB 2MiB
run sudo parted -s "$ACER_DISK" set 1 bios_grub on
run sudo parted -s "$ACER_DISK" mkpart primary fat32 2MiB "${ESP_END}MiB"
run sudo parted -s "$ACER_DISK" set 2 esp on
run sudo parted -s "$ACER_DISK" mkpart primary ext4 "${ESP_END}MiB" "${DATA_START}MiB"
run sudo parted -s "$ACER_DISK" mkpart primary ext4 "${DATA_START}MiB" 100%

# The by-id names of the new partitions are udev's to make.
run udevadm settle

BIOS=$(made "$ACER" 1)
ESP=$(made "$ACER" 2)
ROOT=$(made "$ACER" 3)
DATA=$(made "$ACER" 4)

# The new ESP and root start where the old ones did, so the old filesystems
# are still there to be seen, and a desktop that mounts what appears on a USB
# disk would have install.sh refuse them as in use. install.sh formats both.
run sudo wipefs -q -a "$ESP" "$ROOT"

# install.sh formats the roles it is given. The fourth partition is not one of
# them, and --remap wants a filesystem there before it will name it.
# stride=0,stripe_width=0 as in install.sh: the caddy reports its transfer
# limit as an optimal I/O size, which mke2fs would make a stripe of 8191
# blocks.
run sudo wipefs -q -a "$DATA"
run sudo mkfs.ext4 -F -L data -N "$DATA_INODES" -m 0 -E lazy_itable_init=0,lazy_journal_init=0,stride=0,stripe_width=0 -O sparse_super2 "$DATA"

# Step 2.
if [ "$DRY_RUN" -eq 1 ]; then
    echo "Then $SRC_DATA is mirrored onto $DATA: rsync -aHAX --numeric-ids --delete --exclude=/lost+found"
else
    DST=$(mktemp -d /tmp/init-imac-data.XXXXXX)
    sudo mount -o noatime "$DATA" "$DST"
    echo "==> Mirroring /data/disk2 ($SRC_DATA) onto $DATA..."
    sudo rsync -aHAX --numeric-ids --delete --exclude=/lost+found --stats -h "$DATA_VIEW/" "$DST/"
    release "$DST"
    DST=""
fi
unview
# Whatever is mounted on the Acer by now is the desktop's doing, not ours.
if [ "$DRY_RUN" -eq 0 ]; then
    while IFS= read -r m; do
        [ -z "$m" ] || sudo umount "$m"
    done < <(lsblk -nro MOUNTPOINTS "$ACER_DISK" | sort -r)
fi

# Step 3. No firmware entry: the Acer is never a boot disk of the machine
# running this, which would get one if the Acer were ever on SATA.
# install_cmd <bios> <esp> <root> <data> -- sets INSTALL to the install.sh
#   command line for those partitions (<data> may be none).
install_cmd() {
    INSTALL=(./install.sh --source "$SRC_DISK"
             --target-bios-boot "$1" --target-efi "$2" --target-root "$3"
             --remap /data/disk2="$4"
             --inodes-root "$ROOT_INODES" --hostname "$NAME" --brand "$BRAND" --no-efi-entry)
    [ -z "$MACHINE_ID" ] || INSTALL+=(--machine-id "$MACHINE_ID")
    INSTALL+=(${ARGS[@]+"${ARGS[@]}"})
}

if [ "$DRY_RUN" -eq 1 ]; then
    echo
    install_cmd "$BIOS" "$ESP" "$ROOT" "$DATA"
    printf '+'; printf ' %q' "${INSTALL[@]}"; echo
    if has "$ACER" 1 && has "$ACER" 2 && has "$ACER" 3; then
        # The partitions the Acer has now stand in for the new ones.
        p4=none
        if has "$ACER" 4 && [ "$(lsblk -dno LABEL "$(part "$ACER" 4)")" = data ]; then
            p4=$(part "$ACER" 4)
        fi
        echo
        echo "install.sh's own preview, against the partitions the Acer has now:"
        [ "$p4" != none ] || echo "(No fourth partition yet: /data/disk2 is left as the source has it.)"
        install_cmd "$(part "$ACER" 1)" "$(part "$ACER" 2)" "$(part "$ACER" 3)" "$p4"
        "${INSTALL[@]}" --dry-run
    else
        echo "(The Acer has no partitions to preview install.sh against.)"
    fi
    echo
    echo "Then the new root is made the iMac's own: $STATE_NOTE."
    echo
    echo "And the ESP's boot/grub/custom.cfg is written:"
    custom_cfg | sed 's/^/    /'
    exit 0
fi

install_cmd "$BIOS" "$ESP" "$ROOT" "$DATA"
"${INSTALL[@]}"

# Step 4. The by-id names are udev's to make.
udevadm settle
OWN=$(mktemp -d /tmp/init-imac-root.XXXXXX)
sudo mount -o noatime "$(part "$ACER" 3)" "$OWN"
for p in ${CARRY[@]+"${CARRY[@]}"}; do
    if sudo test -d "$SAVED$p"; then
        sudo mkdir -p "$OWN$p"
        sudo rsync -aHAX --numeric-ids --delete "$SAVED$p/" "$OWN$p/"
    else
        sudo rsync -aHAX --numeric-ids "$SAVED$p" "$OWN$p"
    fi
    echo "==> $p: the iMac's own"
done
if [ "$OWN_NETPLAN" -eq 0 ]; then
    # Ubuntu's own file, which hands every device to NetworkManager, stays.
    sudo find "$OWN/etc/netplan" -mindepth 1 ! -name 01-network-manager-all.yaml -delete
    lan_yaml | sudo tee "$OWN/etc/netplan/60-lan.yaml" >/dev/null
    fast_yaml | sudo tee "$OWN/etc/netplan/50-fast.yaml" >/dev/null
    sudo chmod 600 "$OWN/etc/netplan/60-lan.yaml" "$OWN/etc/netplan/50-fast.yaml"
    echo "==> /etc/netplan: lan0 on $LAN_ADDRESS, fast0 on $FAST_ADDRESS, and no Wi-Fi network yet"
fi
if [ "$(cat "$OWN/etc/machine-id")" = "$SRC_ID" ]; then
    echo "==> machine-id: super's (named on the command line)"
elif [ "$(cat "$OWN/etc/machine-id")" = "$OLD_ID" ]; then
    echo "==> machine-id: the iMac's own, kept"
else
    echo "==> machine-id: a new one"
fi

# install.sh seeded a commented template on the new ESP; this replaces it.
echo "==> The ESP's custom.cfg: the iMac's kernel options"
EFI=$(mktemp -d /tmp/init-imac-efi.XXXXXX)
sudo mount "$(part "$ACER" 2)" "$EFI"
custom_cfg | sudo tee "$EFI/boot/grub/custom.cfg" >/dev/null
grub-script-check "$EFI/boot/grub/custom.cfg"
release "$EFI"
EFI=""

echo
grep -v '^#' "$OWN/etc/fstab" | grep .
echo
sudo ls -l "$OWN/etc/netplan"
echo
df -h "$OWN"
df -hi "$OWN"
release "$OWN"
OWN=""

# The new system has it all now.
sudo rm -rf "$SAVED"

echo
lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTTYPENAME "$ACER_DISK"
echo
echo "Done. Move the caddy to the iMac and boot it with Option held: \"EFI Boot\"."
echo "Then check: cat /proc/cmdline (the options above), lsblk (no internal HDD),"
echo "lsmod | grep -E 'wl|nouveau', ip -br addr (lan0), swapon --show, systemctl --failed."

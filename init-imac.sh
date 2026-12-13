#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the iMac14,2's own disk, an Acer SA100 in a
# USB caddy, made a copy of super's whole system with what super keeps on its
# data partition (/home, /usr/local, /opt) copied into the root filesystem --
# the first system of the single-rootfs layout. Everything on the Acer is lost.
# The T7, whose root-iMac slot the iMac booted until now, is only read.
#
#     init-imac.sh [install.sh options]
#     init-imac.sh --dry-run          show what would be done; write nothing
#
# Super's NVMe is the source, both its root and its data partition, so it must
# be idle: run this from another system (the 840 EVO), with the Acer and the T7
# attached and nothing on the three disks mounted.
#
# Five steps:
#   1. install.sh partitions the Acer (BIOS Boot, ESP, root) and copies super's
#      root filesystem under the name imac. Super's /data/diskN mounts, and the
#      binds and the swap file riding on them, are disabled in the copy.
#   2. /home, /usr/local and /opt are copied from super's data partition into
#      the Acer's root filesystem, without Chrome's caches. The fstab lines that
#      bound them in go, and the swap file moves to /swapfile, at the size of
#      super's.
#   3. What is the iMac's own comes from the T7's root-iMac slot: /etc/netplan
#      (its Wi-Fi networks), its display layout (~/.config/monitors.xml) and
#      its audio devices (~/.local/state/wireplumber). Its wired address is
#      written in super's own form instead (60-lan.yaml).
#   4. The kernel options only the iMac may have go into the Acer ESP's
#      custom.cfg, behind a test for Apple firmware, where every menu entry
#      appends them ($esp_options) and no install.sh run rewrites them.
#   5. The copy gets a machine-id of its own and none of super's log, and its
#      initramfs is rebuilt, since the one install.sh made carries super's id.
#
# Super's root must already carry what only the iMac uses: broadcom-sta-dkms,
# for its BCM4360 Wi-Fi, with the wl module built; /etc/modprobe.d/
# nvidia-fallback.conf, which loads nouveau where NVIDIA driver 580 will not
# load (its GK107M); and tg3 in 81-lan-names.rules, which names its Ethernet
# lan0. All three are checked first. The SSH host keys stay super's, as on
# every clone of it.
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what else is plugged in. The Acer is named by the drive's own serial number
# (ata-...), which the caddy passes through, so another caddy keeps the name.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # super: p3 root, p4 data (/data/disk3)
ACER="ata-Acer_SSD_SA100_960GB_ASAA46060100520"          # the target
T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"             # p5 is root-iMac, read only

NAME=imac     # its hostname: lower case, like every machine here
BRAND=iMac    # its GRUB menu: "GUI iMac", "TTY iMac"

# The iMac's own kernel options. libata.force=1.00:disable switches off the
# internal HDD, which is dying: reading it stalled every boot by 90 seconds.
# On any other machine it would switch off the first SATA disk, hence the
# Apple test around it. nouveau.config=NvClkMode=0x0a reclocks the GK107M.
IMAC_OPTIONS="libata.force=1.00:disable nouveau.config=NvClkMode=0x0a"
# The USB caddy's quirks: usb-storage instead of UAS (u), and no link power
# management (k). Without them the Ugreen ASM1153 lost the disk on the iMac
# 2 to 4 minutes into its second boot (2026-12-13); with them it carried this
# script's 250 GB copy on super without a single reset. The kernel keeps only
# the last usb-storage.quirks= on its command line, and super's own already
# sets one, so this one repeats super's two entries. Empty for a bridge that
# needs nothing.
BRIDGE_OPTIONS="usb-storage.quirks=174c:1153:u,1561:0583:u,8564:4000:u usbcore.quirks=174c:1153:k"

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

# idle <device> <what> -- die when anything on that disk is mounted.
idle() {
    local in_use
    in_use=$(lsblk -nro MOUNTPOINTS "$1")
    if [ -n "${in_use//[[:space:]]/}" ]; then
        echo "$2 is in use (mounted): unmount it first." >&2
        lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$1" >&2
        exit 1
    fi
}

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
# The usb-storage.quirks and usbcore.quirks are for the USB caddy (a Ugreen
# ASM1153, 174c:1153): usb-storage instead of UAS, and no link power
# management. Without them it lost the disk within minutes of a boot. The
# kernel keeps only the last usb-storage.quirks=, so this one repeats the two
# entries of the command line it is appended to.
EOF
    cat <<EOF
if [ -n "\$esp_vendor" ]; then
    if regexp '^Apple' "\$esp_vendor"; then
        set esp_options="$IMAC_OPTIONS${BRIDGE_OPTIONS:+ $BRIDGE_OPTIONS}"
EOF
    [ -n "$BRIDGE_OPTIONS" ] || cat <<EOF
        # If the caddy drops out (the kernel log says "USB disconnect"), turn
        # off its link power management instead:
        # set esp_options="$IMAC_OPTIONS usbcore.quirks=174c:1153:k"
EOF
    cat <<EOF
    fi
fi
EOF
}

cd "$(dirname "$(readlink -f "$0")")"

SRC_DISK=$(disk "$NVME")
SRC_ROOT=$(part "$NVME" 3)
SRC_DATA=$(part "$NVME" 4)
ACER_DISK=$(disk "$ACER")
# The T7 is read only in step 3, so a dry run goes ahead without it.
SLOT_DEV=""
if [ -b "$(readlink -f "/dev/disk/by-id/$T7-part5")" ]; then
    SLOT_DEV=$(part "$T7" 5)
    idle "$(disk "$T7")" "The T7"
elif [ "$DRY_RUN" -eq 0 ]; then
    part "$T7" 5 >/dev/null
fi

case $(findmnt -nvo SOURCE /) in
    "$SRC_DISK"*) echo "This system runs from super's NVMe, the source: boot another one." >&2; exit 1 ;;
esac
idle "$SRC_DISK" "Super's NVMe"
idle "$ACER_DISK" "The Acer"

echo "Everything on this disk will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN "$ACER_DISK"
if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "Type yes to go ahead: " answer || answer=""
    if [ "$answer" != yes ]; then
        echo "Nothing was changed."
        exit 1
    fi
fi

# The one password prompt, and kept fresh: the copies are long sudos, and
# install.sh calls it throughout.
sudo -v
( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
KEEPALIVE=$!

RAW=""     # super's data partition, read only
SLOT=""    # the T7's root-iMac, read only
DST=""     # the Acer's root
EFI=""     # the Acer's ESP

# release <mount point> -- unmount it if it is still mounted, waiting out an
#   interrupted rsync whose writes are still being flushed. With whatever is
#   mounted inside it (-R): step 5 binds /dev, /proc, /sys and /run into the
#   Acer's root, and a run that dies there leaves them.
release() {
    local m=$1 _i
    [ -n "$m" ] || return 0
    for _i in $(seq 1 30); do
        mountpoint -q "$m" || break
        sudo umount -R "$m" 2>/dev/null && break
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
    release "$EFI"
    release "$DST"
    release "$SLOT"
    release "$RAW"
}
trap cleanup EXIT

# What only the iMac needs, on super's root: refused without it, since the
# iMac would come up with no Wi-Fi, or with no display driver at all.
CHECK=$(mktemp -d /tmp/imac-check.XXXXXX)
sudo mount -r -o noatime "$SRC_ROOT" "$CHECK"
missing=()
dpkg-query --admindir="$CHECK/var/lib/dpkg" -W -f='${db:Status-Abbrev}' broadcom-sta-dkms 2>/dev/null | grep -q '^ii' ||
    missing+=("broadcom-sta-dkms (the iMac's Wi-Fi)")
# The package is not the driver: a DKMS build that failed leaves no wl for the
# kernel the iMac will boot, the newest one.
kver=$(find "$CHECK/boot" -maxdepth 1 -name 'vmlinuz-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -1)
[ -n "$kver" ] && compgen -G "$CHECK/usr/lib/modules/$kver/updates/dkms/wl.ko*" >/dev/null ||
    missing+=("a wl module built for its newest kernel${kver:+, $kver} (did the broadcom-sta-dkms build fail?)")
[ -f "$CHECK/etc/modprobe.d/nvidia-fallback.conf" ] ||
    missing+=("/etc/modprobe.d/nvidia-fallback.conf (nouveau for the iMac's GK107M)")
# The iMac's netplan, written in step 3, configures lan0, which only exists
# when the rule names the iMac's Broadcom port (tg3).
grep -qE '^[^#]*lan-index[^"]* tg3' "$CHECK/etc/udev/rules.d/81-lan-names.rules" 2>/dev/null ||
    missing+=("tg3 in /etc/udev/rules.d/81-lan-names.rules (the iMac's Ethernet as lan0)")
sudo umount "$CHECK"
rmdir "$CHECK"
if [ "${#missing[@]}" -gt 0 ]; then
    for m in "${missing[@]}"; do echo "Super's root lacks $m." >&2; done
    if [ "$DRY_RUN" -eq 0 ]; then
        exit 1
    fi
    echo "(A dry run goes on regardless.)" >&2
fi

# Step 1. Neither of super's data disks is the iMac's: naming both keeps
# install.sh from asking. No firmware entry: the Acer is never a boot disk of
# the machine running this, which would get one if the Acer were on SATA.
./install.sh --source "$SRC_DISK" --target "$ACER_DISK" \
             --remap /data/disk2=none --remap /data/disk3=none \
             --hostname "$NAME" --brand "$BRAND" --no-efi-entry \
             "${ARGS[@]}"

RAW=$(mktemp -d /tmp/imac-data.XXXXXX)
sudo mount -r -o noatime "$SRC_DATA" "$RAW"
if [ -n "$SLOT_DEV" ]; then
    SLOT=$(mktemp -d /tmp/imac-slot.XXXXXX)
    sudo mount -r -o noatime "$SLOT_DEV" "$SLOT"
fi

# The three passes: where on the data partition, where in the Acer's root.
PASSES=("home:home" "local:usr/local" "opt:opt")
# Chrome's caches are regenerable, and install.sh drops them from the root too.
HOME_FILTERS=(--filter='H /*/.cache/google-chrome/' --filter='H /*/.cache/google-chrome-headless/')
# The iMac's own files: in the T7 slot, and where they go in the Acer's root.
OWN=("var/local/tigran-state/config/monitors.xml:home/tigran/.config/monitors.xml"
     "var/local/tigran-state/local/state/wireplumber:home/tigran/.local/state/wireplumber")
# The iMac's wired address. The slot's wired profile is left behind: it has
# the UUID of a profile once deleted on super, and super's root keeps
# NetworkManager's record of that deletion (an .nmmeta link to /dev/null in
# /etc/NetworkManager/system-connections), which hides the profile -- lan0 came
# up on DHCP. Super's own form replaces it: 60-lan.yaml with the ID lan0, whose
# UUID netplan derives from the ID, so it is super's netplan-lan0 UUID.
LAN_ADDRESS=192.168.1.22/24
SLOT_WIRED=90-NM-6effa1b1-280b-3785-9b52-c723b445fb3e.yaml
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

# A dry run ends with what steps 2 to 4 would do, the copy counted by rsync
# itself against a destination that does not exist: the Acer has no root
# filesystem yet.
if [ "$DRY_RUN" -eq 1 ]; then
    for pass in "${PASSES[@]}"; do
        from=${pass%%:*}
        to=${pass#*:}
        filters=()
        [ "$from" != home ] || filters=("${HOME_FILTERS[@]}")
        echo
        echo "Step 2 would copy $SRC_DATA:/$from into the Acer's /$to:"
        sudo rsync -n -aHAX --numeric-ids --stats -h ${filters[@]+"${filters[@]}"} "$RAW/$from/" "$RAW.none/$to/" |
            grep -E '^(Number of files|Total file size):'
    done
    echo
    echo "Step 2 would also replace fstab's /data/disk3 lines with a $(sudo stat -c %s "$RAW/swap") byte /swapfile."
    echo
    if [ -n "$SLOT" ]; then
        echo "Step 3 would copy from the T7's root-iMac ($SLOT_DEV), all but $SLOT_WIRED:"
        sudo ls -l "$SLOT/etc/netplan" | sed 's|^|    /etc/netplan/: |'
        echo "    and write /etc/netplan/60-lan.yaml:"
        lan_yaml | sed 's/^/        /'
        for own in "${OWN[@]}"; do
            sudo test -e "$SLOT/${own%%:*}" && echo "    /${own%%:*} -> /${own#*:}" ||
                echo "    MISSING on the slot: /${own%%:*}"
        done
    else
        echo "Step 3 needs the T7 attached (its root-iMac slot): not attached now."
    fi
    echo
    echo "Step 4 would write the Acer ESP's boot/grub/custom.cfg:"
    custom_cfg | sed 's/^/    /'
    echo
    echo "Step 5 would give the Acer's root a new /etc/machine-id, empty its"
    echo "/var/log/journal and rebuild its initramfs."
    exit 0
fi

# Step 2. install.sh has unmounted everything by now.
udevadm settle
DST=$(mktemp -d /tmp/imac-root.XXXXXX)
sudo mount -o noatime "$(part "$ACER" 3)" "$DST"

for pass in "${PASSES[@]}"; do
    from=${pass%%:*}
    to=${pass#*:}
    filters=()
    [ "$from" != home ] || filters=("${HOME_FILTERS[@]}")
    echo "==> Copying $SRC_DATA:/$from into the Acer's /$to..."
    sudo rsync -aHAX --numeric-ids --stats -h ${filters[@]+"${filters[@]}"} "$RAW/$from/" "$DST/$to/"
done

# The fstab install.sh wrote has /data/disk3, the binds of /home, /usr/local
# and /opt, and /data/disk3/swap commented out. They go, the swap file's line
# becoming /swapfile's in place. A swap file is never copied (a run of zeros
# that fallocate makes for free) and is named by its path, so it needs no label.
echo "==> /etc/fstab: no /data/disk3; swap on /swapfile"
SWAPLINE=$(printf '%-56s%-26s%-7s%-25s%s' /swapfile none swap sw "0 0")
sudo awk -v line="$SWAPLINE" '
    { s = $1; m = $2; t = $3 }
    $1 == "#" && $2 == "[PORTABLE-SYNC-DISABLED]" { s = $3; m = $4; t = $5 }
    s ~ /^\/data\/disk3(\/|$)/ || m ~ /^\/data\/disk3(\/|$)/ {
        if (t == "swap" && !done) { print line; done = 1 }
        next
    }
    { print }
    END { if (!done) print line }
' "$DST/etc/fstab" | sudo tee "$DST/etc/fstab.new" >/dev/null
sudo chmod 644 "$DST/etc/fstab.new"
sudo mv "$DST/etc/fstab.new" "$DST/etc/fstab"
sudo fallocate -l "$(sudo stat -c %s "$RAW/swap")" "$DST/swapfile"
sudo chmod 600 "$DST/swapfile"
sudo mkswap "$DST/swapfile" >/dev/null

# Step 3.
echo "==> The iMac's own: netplan, display layout, audio devices"
sudo find "$DST/etc/netplan" -mindepth 1 -delete
sudo cp -a "$SLOT/etc/netplan/." "$DST/etc/netplan/"
sudo rm -f "$DST/etc/netplan/$SLOT_WIRED"
lan_yaml | sudo tee "$DST/etc/netplan/60-lan.yaml" >/dev/null
sudo chmod 600 "$DST/etc/netplan/60-lan.yaml"
for own in "${OWN[@]}"; do
    from=$SLOT/${own%%:*}
    to=$DST/${own#*:}
    if [ -d "$from" ]; then
        sudo rsync -aHAX --numeric-ids --delete "$from/" "$to/"
    else
        sudo cp -a "$from" "$to"
    fi
done

# Step 4. install.sh seeded a commented template on the new ESP; this replaces it.
echo "==> The ESP's custom.cfg: the iMac's kernel options"
EFI=$(mktemp -d /tmp/imac-efi.XXXXXX)
sudo mount "$(part "$ACER" 2)" "$EFI"
custom_cfg | sudo tee "$EFI/boot/grub/custom.cfg" >/dev/null
grub-script-check "$EFI/boot/grub/custom.cfg"

# Step 5. A machine-id of its own, and a concrete one: the "uninitialized" that
# --public writes would make the iMac's first boot a first boot. Super's log
# goes with it, its directory being named after super's id. The initramfs is
# rebuilt last, because dracut copies /etc/machine-id into it and install.sh
# built this one while the id was still super's. journald files what the
# initramfs logs under the id it finds there, and with two different ids that
# part of every boot, the kernel's first messages included, stays in /run and
# never reaches the journal on disk.
echo "==> The iMac's own machine-id, an empty journal, the initramfs rebuilt"
systemd-id128 new | sudo tee "$DST/etc/machine-id" >/dev/null
sudo chmod 444 "$DST/etc/machine-id"
if sudo test -d "$DST/var/log/journal"; then
    sudo find "$DST/var/log/journal" -mindepth 1 -delete
fi
# Slaves, as in install.sh: a plain bind joins the peer group of the mount it
# copies, and what is then mounted or unmounted inside it happens to this
# system's own copy as well.
for d in dev proc sys run; do
    sudo mount --bind --make-slave "/$d" "$DST/$d"
done
sudo chroot "$DST" update-initramfs -u -k all
for d in run sys proc dev; do
    sudo umount "$DST/$d"
done

echo
grep -v '^#' "$DST/etc/fstab" | grep .
echo
echo "machine-id: $(cat "$DST/etc/machine-id")"
sudo ls -l "$DST/etc/netplan"
echo
df -h "$DST"
df -hi "$DST"
echo
echo "Done. Move the Acer to the iMac and boot it with Option held: \"EFI Boot\"."
echo "Then check: cat /proc/cmdline (the options above), lsblk (no internal HDD),"
echo "lsmod | grep -E 'wl|nouveau', ip -br addr (lan0), swapon --show, systemctl --failed."

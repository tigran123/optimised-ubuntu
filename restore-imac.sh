#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the iMac brought up to date. Its own disk,
# the Acer SA100 in a USB caddy that init-imac.sh made a copy of super's whole
# system, is synced from super's NVMe by install.sh --update; /data/disk2,
# with /Audio and /Books, is then mirrored onto its fourth partition, after
# install.sh and never alongside (see restore-t7.sh). --preserve
# keeps what is the iMac's own: its network settings (its Wi-Fi networks and
# the wired address init-imac.sh wrote), its Bluetooth pairings, its sound
# card's mixer levels, its screen brightness, its machine-id and its log
# (which also keeps super's log off the iMac), and in the home its display
# layout and audio devices.
# Everything else becomes super's, /home included: what was made on the iMac
# and is not on super is deleted.
#
# The name and the menu brand need no option, --update keeping both. Nor do
# the kernel options only the iMac may have: they are in the ESP's custom.cfg,
# which no install.sh run rewrites.
#
# Run it on super with the caddy plugged in, from the system it copies (at the
# end of a day's work, as restore-t7.sh) or from another one, the 840 EVO. The
# disk comes to the source, so no third system has to boot on the iMac. Not
# from the Acer, and with nothing on it mounted but what a desktop mounted when
# it was plugged in, which is unmounted here, in a dry run too.
#
#     restore-imac.sh [install.sh options]
#
# --dry-run is passed on like any other option; the mirror is then only
# printed.
#
# Super's root must still carry what only the iMac uses, which init-imac.sh
# required as well, and which an upgrade on super can lose: broadcom-sta-dkms
# with a wl module built for the newest kernel (its Wi-Fi), /etc/modprobe.d/
# nvidia-fallback.conf (nouveau for its GK107M), tg3 in 81-lan-names.rules
# (its Ethernet as lan0, which its netplan configures), and 62-usb-sata-
# discard.rules (TRIM through its caddy, which advertises UNMAP but not LBPME).
# All four are checked first, as is the name of the system on the Acer, since
# an --update onto a disk that is not the iMac's would preserve nothing and
# bring super's addresses.
#
# The Wolfram licence file comes with the home like everything else: the
# iMac's machine-id is its own, so super's ~/.Wolfram/Licensing/mathpass must
# already carry the iMac's line.
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what else is plugged in. The Acer is named by the drive's own serial number
# (ata-...), which its caddies pass through.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # super's system: the source, p3 root
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"           # super's /data/disk2 (p1)
ACER="ata-Acer_SSD_SA100_960GB_ASAA46060100520"          # p1 BIOS Boot, p2 ESP, p3 root, p4 /data/disk2

NAME=imac     # the hostname init-imac.sh gave it: anything else is not the iMac's disk

# What the iMac keeps as it has it. A path the Acer lacks is copied from super
# as usual.
PRESERVE=(
    /etc/netplan                             # its Wi-Fi networks, and 60-lan.yaml
    /etc/NetworkManager/system-connections
    /var/lib/NetworkManager
    /var/lib/bluetooth                       # its own adapter, and what is paired with it
    /var/lib/alsa                            # its sound card's mixer levels
    /var/lib/systemd/backlight               # its screen brightness: super has none, so a sync would delete it
    /etc/machine-id                          # its own, from init-imac.sh
    /var/log/journal                         # its log, filed under that machine-id
    /home/tigran/.config/monitors.xml        # its display layout
    /home/tigran/.local/state/wireplumber    # its audio devices
)

DRY_RUN=0
for arg in "$@"; do
    [ "$arg" != --dry-run ] || DRY_RUN=1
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

SRC_DISK=$(disk "$NVME")
SRC_ROOT=$(part "$NVME" 3)
SRC_DATA=$(part "$DISK2" 1)

ACER_DISK=$(disk "$ACER")
BIOS=$(part "$ACER" 1)
ESP=$(part "$ACER" 2)
ROOT=$(part "$ACER" 3)
# The first layout had no fourth partition, and the mirror deletes what its
# source lacks, so it must be the partition init-imac.sh made for it.
if [ "$(lsblk -dno LABEL "$(readlink -f "/dev/disk/by-id/$ACER-part4")" 2>/dev/null)" != data ]; then
    echo "The Acer has no fourth partition labelled data: it is not laid out as init-imac.sh makes it now. Run that first." >&2
    exit 1
fi
DATA=$(part "$ACER" 4)

case $(findmnt -nvo SOURCE /) in
    "$ACER_DISK"*) echo "This system runs from the Acer, the target: boot another one." >&2; exit 1 ;;
esac
# install.sh finds super's root by its label; the checks below must read the
# same filesystem.
if [ "$(lsblk -dno LABEL "$SRC_ROOT")" != root ]; then
    echo "$SRC_ROOT is not labelled root: super's NVMe is not laid out as expected." >&2
    exit 1
fi

cd "$(dirname "$(readlink -f "$0")")"

# The one password prompt, and kept fresh: install.sh runs for a while and the
# mirror needs sudo after it.
sudo -v
KEEPALIVE=""
if [ "$DRY_RUN" -eq 0 ]; then
    ( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
    KEEPALIVE=$!
fi

VIEWS=()   # the read-only mounts view() made
DST=""     # the Acer's fourth partition, mounted for the mirror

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

release_views() {
    local v
    for v in ${VIEWS[@]+"${VIEWS[@]}"}; do release "$v"; done
    VIEWS=()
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
    release "$DST"
    release_views
}
trap cleanup EXIT

# view <partition> -- sets VIEW to a directory showing that whole filesystem:
#   where it is mounted already (super's root is /, and the Toshiba
#   /data/disk2, when this runs on super itself), else a read-only mount made here. The mount is picked by its root,
#   so that a bind of one of its directories is not taken for the filesystem.
view() {
    VIEW=$( { findmnt -rno TARGET,FSROOT -S "$1" || true; } | awk '$2 == "/" && !n++ { print $1 }')
    if [ -z "$VIEW" ]; then
        VIEW=$(mktemp -d /tmp/restore-imac.XXXXXX)
        sudo mount -r -o noatime "$1" "$VIEW"
        VIEWS+=("$VIEW")
    fi
}

# A desktop mounts what appears on a USB disk, and install.sh refuses a target
# that is in use, in a dry run too. Those mounts go, which writes nothing; any
# other is someone's work, and stops the run.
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

# What only the iMac needs, on super's root, and the iMac's name on the Acer's:
# refused without them, a dry run going on regardless.
problems=()
view "$SRC_ROOT"
S=$VIEW
dpkg-query --admindir="$S/var/lib/dpkg" -W -f='${db:Status-Abbrev}' broadcom-sta-dkms 2>/dev/null | grep -q '^ii' ||
    problems+=("Super's root lacks broadcom-sta-dkms (the iMac's Wi-Fi).")
# The package is not the driver: a DKMS build that failed leaves no wl for the
# kernel the iMac will boot, the newest one.
kver=$(find "$S/boot" -maxdepth 1 -name 'vmlinuz-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -1)
[ -n "$kver" ] && compgen -G "$S/usr/lib/modules/$kver/updates/dkms/wl.ko*" >/dev/null ||
    problems+=("Super's root lacks a wl module built for its newest kernel${kver:+, $kver} (did the broadcom-sta-dkms build fail?).")
[ -f "$S/etc/modprobe.d/nvidia-fallback.conf" ] ||
    problems+=("Super's root lacks /etc/modprobe.d/nvidia-fallback.conf (nouveau for the iMac's GK107M).")
grep -qE '^[^#]*lan-index[^"]* tg3' "$S/etc/udev/rules.d/81-lan-names.rules" 2>/dev/null ||
    problems+=("Super's root lacks tg3 in /etc/udev/rules.d/81-lan-names.rules (the iMac's Ethernet as lan0).")
[ -f "$S/etc/udev/rules.d/62-usb-sata-discard.rules" ] ||
    problems+=("Super's root lacks /etc/udev/rules.d/62-usb-sata-discard.rules (TRIM through the iMac's caddy).")
view "$ROOT"
name=$(cat "$VIEW/etc/hostname" 2>/dev/null || true)
[ "$name" = "$NAME" ] ||
    problems+=("The system on the Acer is called '${name:-?}', not $NAME: it is not the one init-imac.sh made.")
# install.sh refuses a target that is mounted, read-only or not.
release_views

if [ "${#problems[@]}" -gt 0 ]; then
    printf '%s\n' "${problems[@]}" >&2
    if [ "$DRY_RUN" -eq 0 ]; then
        exit 1
    fi
    echo "(A dry run goes on regardless.)" >&2
else
    echo "==> Super's root has what the iMac needs (wl built for $kver), and the Acer's system is $NAME."
fi

PRESERVE_ARGS=()
for p in "${PRESERVE[@]}"; do
    PRESERVE_ARGS+=(--preserve "$p")
done

# /data/disk2 is the Acer's own fourth partition, as init-imac.sh named it. No
# firmware entry: the Acer is never a boot disk of the machine running this,
# which would get one if the Acer were ever on SATA.
./install.sh --source "$SRC_DISK" \
             --target-bios-boot "$BIOS" --target-efi "$ESP" --target-root "$ROOT" \
             --remap /data/disk2="$DATA" --no-efi-entry \
             "${PRESERVE_ARGS[@]}" \
             --update --yes "$@"

if [ "$DRY_RUN" -eq 1 ]; then
    echo
    echo "Then /data/disk2 ($SRC_DATA) is mirrored onto $DATA: rsync -aHAX --numeric-ids --delete --exclude=/lost+found"
    exit 0
fi

view "$SRC_DATA"
DST=$(mktemp -d /tmp/restore-imac-data.XXXXXX)
sudo mount -o noatime "$DATA" "$DST"
echo "==> Mirroring /data/disk2 ($SRC_DATA) onto $DATA..."
sudo rsync -aHAX --numeric-ids --delete --exclude=/lost+found --stats -h "$VIEW/" "$DST/"
release "$DST"
DST=""

echo
echo "Done. Move the caddy to the iMac and boot it with Option held: \"EFI Boot\"."

#!/bin/bash
set -euo pipefail

# An example of install.sh in use: super's own system in the single-rootfs
# layout, on its internal Crucial SSD -- the trial of that layout on the
# machine itself, before its NVMe is converted. On the NVMe, / is one partition
# and /home, /usr/local, /opt and the swap file are on another, bound in from
# /data/disk3; the Crucial gets all of it in one root filesystem. Everything
# on the Crucial is lost: until now it was backup.sh's internal clone, in the
# old layout. The NVMe is only read.
#
#     init-merged.sh [install.sh options]
#     init-merged.sh --dry-run        show what would be done; write nothing
#
# Super's NVMe is the source, both its root and its data partition, so it must
# be idle: run this from another system (the 840 EVO), with nothing on the NVMe
# or the Crucial mounted.
#
# Three steps:
#   1. install.sh partitions the Crucial (BIOS Boot, ESP, root) and copies
#      super's root filesystem. /data/disk2, with /Audio and /Books, stays the
#      disk it is on super. /data/disk3, and the binds and the swap file riding
#      on it, are disabled in the copy.
#   2. /home, /usr/local and /opt are copied from super's data partition into
#      the Crucial's root filesystem, without Chrome's caches. The fstab lines
#      that bound them in go, and the swap file moves to /swapfile, at the size
#      of super's.
#   3. Whatever on the new system still names /data/disk3 is listed.
#
# What is not copied is lost once the NVMe is converted in its turn, so the
# run is refused, before anything is erased, when super's fstab has anything
# on /data/disk3 but those three binds and the swap file, when the data
# partition holds anything else at its top, or when the two filesystems
# together would not fit.
#
# The result is super itself, with its name, machine-id, addresses and keys:
# the same machine booted from another disk. install.sh puts it first in this
# machine's boot order, under the name its other disks have there
# (--efi-entry-label).
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what the machine was booted from and on what else is plugged in.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # super: p3 root, p4 data (/data/disk3)
SSD="ata-Crucial_CT525MX300SSD1_174819E37B50"           # the target
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"          # /data/disk2 (p1), kept as it is

# The GRUB menu ("GUI Crucial 525GB SSD"): the name this disk had as a clone.
BRAND="Crucial 525GB SSD"
# The firmware entry, named like this machine's other disks ("X99 NVMe 1TB",
# "X99 EVO 250GB") and not install.sh's "Ubuntu 26 (Crucial 525GB SSD)".
EFI_LABEL="X99 Crucial 525GB"
# install.sh would give a root this size 2.0M inodes, and super's merged
# system uses 1.3M of them. This is about what the NVMe, twice the size, gets
# by default; an inode is 256 bytes.
INODES=4M

# The three passes: where on the data partition, where in the Crucial's root.
# Super's fstab must bind exactly these.
PASSES=("home:home" "local:usr/local" "opt:opt")
# Chrome's caches are regenerable, and install.sh drops them from the root too.
HOME_FILTERS=(--filter='H /*/.cache/google-chrome/' --filter='H /*/.cache/google-chrome-headless/')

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

# data_lines <fstab> -- what that fstab mounts from /data/disk3, a line each:
#   "mount", "bind <path on the partition> <mount point, no leading slash>",
#   "swap <path on the partition>", or "other <the line>" for anything else.
#   Commented-out lines do not count: super does not use them.
data_lines() {
    awk '
        /^[[:space:]]*#/ || NF < 3 { next }
        $2 == "/data/disk3" { print "mount"; next }
        index($1, "/data/disk3/") == 1 && $3 == "swap" { print "swap " substr($1, 13); next }
        index($1, "/data/disk3/") == 1 && $4 ~ /(^|,)r?bind(,|$)/ { print "bind " substr($1, 13) " " substr($2, 2); next }
        index($1, "/data/disk3") == 1 || index($2, "/data/disk3") == 1 { print "other " $0 }
    ' "$1"
}

gib() { echo "$(( ($1 + 1024**3 / 2) / 1024**3 )) GiB"; }

cd "$(dirname "$(readlink -f "$0")")"

SRC_DISK=$(disk "$NVME")
SRC_ROOT=$(part "$NVME" 3)
SRC_DATA=$(part "$NVME" 4)
SSD_DISK=$(disk "$SSD")
DATA2=$(part "$DISK2" 1)

case $(findmnt -nvo SOURCE /) in
    "$SRC_DISK"*) echo "This system runs from super's NVMe, the source: boot another one." >&2; exit 1 ;;
    "$SSD_DISK"*) echo "This system runs from the Crucial, the target: boot another one." >&2; exit 1 ;;
esac
idle "$SRC_DISK" "Super's NVMe"
idle "$SSD_DISK" "The Crucial"

# Without its data partition the Crucial is no longer the clone this script
# was written to replace: it has been through here, and has since been the
# system in use. That question is not one for --yes.
CONVERTED=0
if [ ! -b "$(readlink -f "/dev/disk/by-id/$SSD-part4")" ] && [ -b "$(readlink -f "/dev/disk/by-id/$SSD-part3")" ]; then
    CONVERTED=1
fi

echo "Everything on this disk will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN "$SSD_DISK"
if [ "$CONVERTED" -eq 1 ]; then
    echo "It has no data partition: it looks converted already, and may by now hold"
    echo "work that super's NVMe, the source of this copy, does not have."
fi
if [ "$DRY_RUN" -eq 0 ]; then
    if [ "$CONVERTED" -eq 1 ] && [ "$ASSUME_YES" -eq 1 ]; then
        echo "Not with --yes: run it again without, and answer." >&2
        exit 1
    fi
    if [ "$ASSUME_YES" -eq 0 ]; then
        read -r -p "Type yes to go ahead: " answer || answer=""
        if [ "$answer" != yes ]; then
            echo "Nothing was changed."
            exit 1
        fi
    fi
fi

# The one password prompt, and kept fresh: the copies are long sudos, and
# install.sh calls it throughout.
sudo -v
( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
KEEPALIVE=$!

CHECK=""   # super's root, read only, for the checks
RAW=""     # super's data partition, read only
DST=""     # the Crucial's root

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
    release "$CHECK"
}
trap cleanup EXIT

# The checks, on both of super's filesystems, before anything is erased.
CHECK=$(mktemp -d /tmp/merged-check.XXXXXX)
RAW=$(mktemp -d /tmp/merged-data.XXXXXX)
sudo mount -r -o noatime "$SRC_ROOT" "$CHECK"
sudo mount -r -o noatime "$SRC_DATA" "$RAW"

problems=()
binds=()
SWAP_REL=""    # the swap file, as a path on the data partition; empty for none
mounted=0
while read -r kind first rest; do
    case $kind in
        mount) mounted=1 ;;
        bind)  binds+=("$first:$rest") ;;
        swap)  [ -z "$SWAP_REL" ] || problems+=("super's fstab has a second swap file on /data/disk3: /data/disk3/$first")
               SWAP_REL=$first ;;
        other) problems+=("super's fstab has a /data/disk3 line that is neither a bind nor a swap file: $first $rest") ;;
    esac
done < <(data_lines "$CHECK/etc/fstab")
[ "$mounted" -eq 1 ] || problems+=("super's fstab does not mount /data/disk3: not the source this script expects, or one converted already")
for pass in "${PASSES[@]}"; do
    case " ${binds[*]} " in
        *" $pass "*) ;;
        *) problems+=("super's fstab does not bind /data/disk3/${pass%%:*} at /${pass#*:}") ;;
    esac
done
for bind in ${binds[@]+"${binds[@]}"}; do
    case " ${PASSES[*]} " in
        *" $bind "*) ;;
        *) problems+=("super's fstab binds /data/disk3/${bind%%:*} at /${bind#*:}, which no pass here copies") ;;
    esac
done
[ -z "$SWAP_REL" ] || sudo test -f "$RAW/$SWAP_REL" ||
    problems+=("the swap file of super's fstab, /data/disk3/$SWAP_REL, is not on the data partition")

# The top of the data partition: the three trees, the swap file, lost+found.
while IFS= read -r entry; do
    known=0
    for pass in "${PASSES[@]}"; do
        [ "$entry" != "${pass%%:*}" ] || known=1
    done
    [ "$entry" != lost+found ] || known=1
    [ -z "$SWAP_REL" ] || [ "$entry" != "${SWAP_REL%%/*}" ] || known=1
    [ "$known" -eq 1 ] || problems+=("the data partition also holds /$entry, which no pass here copies")
done < <(sudo ls -A "$RAW")

# Room: what the two filesystems hold now (the swap file is in the count, and
# is made again at its size) against the disk, a tenth of it kept back.
USED=$(( $(df -B1 --output=used "$CHECK" | tail -1) + $(df -B1 --output=used "$RAW" | tail -1) ))
ROOM=$(lsblk -dbno SIZE "$SSD_DISK")
FILES=$(( $(df --output=iused "$CHECK" | tail -1) + $(df --output=iused "$RAW" | tail -1) ))
SWAP_BYTES=0
[ -z "$SWAP_REL" ] || SWAP_BYTES=$(sudo stat -c %s "$RAW/$SWAP_REL" 2>/dev/null || echo 0)
echo "Super's root and data partition hold $(gib "$USED") in $FILES files; the Crucial is $(gib "$ROOM")."
[ "$USED" -le $(( ROOM / 10 * 9 )) ] ||
    problems+=("$(gib "$USED") does not fit a $(gib "$ROOM") disk with a tenth of it kept free")

release "$RAW"
release "$CHECK"
RAW=""
CHECK=""

if [ "${#problems[@]}" -gt 0 ]; then
    for p in "${problems[@]}"; do echo "Refused: $p." >&2; done
    if [ "$DRY_RUN" -eq 0 ]; then
        echo "Nothing was changed." >&2
        exit 1
    fi
    echo "(A dry run goes on regardless.)" >&2
fi

# Step 1. /data/disk2 is the same disk here as on the NVMe system; naming it,
# and /data/disk3, keeps install.sh from asking. Naming the firmware
# entry is asking for one, so the entry that names the ESP about to be
# repartitioned is replaced instead of being left dead beside a new one.
./install.sh --source "$SRC_DISK" --target "$SSD_DISK" \
             --remap /data/disk2="$DATA2" --remap /data/disk3=none \
             --inodes-root "$INODES" --brand "$BRAND" \
             --efi-entry-label "$EFI_LABEL" \
             "${ARGS[@]}"

RAW=$(mktemp -d /tmp/merged-data.XXXXXX)
sudo mount -r -o noatime "$SRC_DATA" "$RAW"

# A dry run ends with what step 2 would do, the copy counted by rsync itself
# against a destination that does not exist: the Crucial has no root
# filesystem of that size yet.
if [ "$DRY_RUN" -eq 1 ]; then
    for pass in "${PASSES[@]}"; do
        from=${pass%%:*}
        to=${pass#*:}
        filters=()
        [ "$from" != home ] || filters=("${HOME_FILTERS[@]}")
        echo
        echo "Step 2 would copy $SRC_DATA:/$from into the Crucial's /$to:"
        sudo rsync -n -aHAX --numeric-ids --stats -h ${filters[@]+"${filters[@]}"} "$RAW/$from/" "$RAW.none/$to/" |
            grep -E '^(Number of files|Total file size):'
    done
    echo
    if [ -n "$SWAP_REL" ]; then
        echo "Step 2 would also replace fstab's /data/disk3 lines with a $SWAP_BYTES byte /swapfile."
    else
        echo "Step 2 would also drop fstab's /data/disk3 lines. Super has no swap file there: none is made."
    fi
    exit 0
fi

# Step 2. install.sh has unmounted everything by now.
udevadm settle
DST=$(mktemp -d /tmp/merged-root.XXXXXX)
sudo mount -o noatime "$(part "$SSD" 3)" "$DST"

for pass in "${PASSES[@]}"; do
    from=${pass%%:*}
    to=${pass#*:}
    filters=()
    [ "$from" != home ] || filters=("${HOME_FILTERS[@]}")
    echo "==> Copying $SRC_DATA:/$from into the Crucial's /$to..."
    sudo rsync -aHAX --numeric-ids --stats -h ${filters[@]+"${filters[@]}"} "$RAW/$from/" "$DST/$to/"
done

# The fstab install.sh wrote has /data/disk3, the three binds and the swap
# file commented out. They go, the swap file's line becoming /swapfile's in
# place. A swap file is never copied (a run of zeros that fallocate makes for
# free) and is named by its path, so it needs no label.
echo "==> /etc/fstab: no /data/disk3${SWAP_REL:+; swap on /swapfile}"
SWAPLINE=""
[ -z "$SWAP_REL" ] || SWAPLINE=$(printf '%-56s%-26s%-7s%-25s%s' /swapfile none swap sw "0 0")
sudo awk -v line="$SWAPLINE" '
    { s = $1; m = $2; t = $3 }
    $1 == "#" && $2 == "[PORTABLE-SYNC-DISABLED]" { s = $3; m = $4; t = $5 }
    s ~ /^\/data\/disk3(\/|$)/ || m ~ /^\/data\/disk3(\/|$)/ {
        if (t == "swap" && line != "" && !done) { print line; done = 1 }
        next
    }
    { print }
    END { if (line != "" && !done) print line }
' "$DST/etc/fstab" | sudo tee "$DST/etc/fstab.new" >/dev/null
sudo chmod 644 "$DST/etc/fstab.new"
sudo mv "$DST/etc/fstab.new" "$DST/etc/fstab"
if [ -n "$SWAP_REL" ]; then
    sudo fallocate -l "$SWAP_BYTES" "$DST/swapfile"
    sudo chmod 600 "$DST/swapfile"
    sudo mkswap "$DST/swapfile" >/dev/null
fi

# Step 3. /data/disk3 is an empty directory on this system, so whatever still
# names it finds nothing there. fstab is left out: its commented /data/disk2
# and /data/disk3 history is not a reference.
echo "==> What on the Crucial still names /data/disk3 (symbolic links, then files in /etc and /usr/local):"
sudo find "$DST" -xdev -lname '/data/disk3/*' -printf '    /%P -> %l\n' || true
sudo grep -rIl --exclude=fstab -e /data/disk3 "$DST/etc" "$DST/usr/local/bin" "$DST/usr/local/sbin" "$DST/usr/local/etc" 2>/dev/null |
    sed "s|^$DST|    |" || true
echo "    (end of list)"

echo
grep -v '^#' "$DST/etc/fstab" | grep .
echo
df -h "$DST"
df -hi "$DST"
echo
echo "Done. Unless install.sh said otherwise above, the Crucial is now first in"
echo "super's boot order. The NVMe is as it was, and the firmware boot menu still"
echo "boots it. Once on the Crucial, check: findmnt / (the Crucial), swapon --show,"
echo "ls /Audio /Books, systemctl --failed."

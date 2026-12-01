#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the public image, from the build to the files
# that are published. This machine's system disk (the NVMe, whichever disk the
# machine happens to be booted from) is copied with --public into an image file,
# and that image becomes what RELEASE-NOTES.md describes:
#
#     Ubuntu-26-Public-VERSION.img.xz    the image to write to a disk
#     Ubuntu-26-Public-VERSION.vdi.xz    the same system as a VirtualBox disk
#     ...and a .sha256 beside each
#
# They land beside this script. The image is built bigger than it is published:
# the whole copy has to fit before --purge-from (purge-public.txt) frees more
# than half of it, and only then are the root file system, its partition and
# the file shrunk to $SIZE. The first boot grows the root again, to the end of
# whatever disk the image was written to. The raw image and the VDI made from
# it are scratch and go in $TMPDIR, else /tmp -- which on this machine is RAM:
# they fit, and it spares the SSD.
# The disk is this machine's own, named by /dev/disk/by-id rather than as a
# device node, as the other wrappers name theirs.

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # the source
BUILD_SIZE=24G   # the image install.sh fills: the source's 19 GiB, before the purge
SIZE=14G         # the image as published: RELEASE-NOTES.md promises it fits a 16 GB disk
MIN_FREE=2G      # ...and what its root must still have free then, with this many
MIN_INODES=100000   # inodes: shrinking takes inodes away with the block groups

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

usage() {
    echo "Usage: ${0##*/} VERSION [install.sh options]"
    echo "  ${0##*/} v1.2             build Ubuntu-26-Public-v1.2.img.xz, .vdi.xz and their .sha256"
    echo "  ${0##*/} v1.2 --dry-run   only show what install.sh would do; nothing is written"
}

if [ $# -lt 1 ] || ! [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    usage >&2
    exit 1
fi
VERSION=$1
shift
NAME=Ubuntu-26-Public-$VERSION

# Whatever follows VERSION goes to install.sh as it is. --dry-run matters here
# as well: install.sh then writes nothing, so there is nothing to convert.
DRY_RUN=0
for arg in "$@"; do
    if [ "$arg" = --dry-run ]; then DRY_RUN=1; fi
done

cd "$(dirname "$(readlink -f "$0")")"

# Everything that can be refused is refused here, before the password prompt
# and long before a twenty-minute copy.
for tool in VBoxManage xz sha256sum sfdisk resize2fs e2fsck dumpe2fs; do
    command -v "$tool" >/dev/null || { echo "Missing: $tool" >&2; exit 1; }
done
SRC_DISK=$(disk "$NVME")
if [ "$DRY_RUN" -eq 0 ]; then
    for f in "$NAME".{img,vdi}.xz{,.sha256}; do
        if [ -e "$f" ]; then
            echo "$f is already here -- move it away, or pick another version." >&2
            exit 1
        fi
    done
fi

WORK=$(mktemp -d --tmpdir mkpublic.XXXXXX)
IMG=$WORK/$NAME.img
VDI=$WORK/$NAME.vdi
LOOP=""
KEEPALIVE=""

cleanup() {
    if [ -n "$KEEPALIVE" ]; then
        pkill -P "$KEEPALIVE" 2>/dev/null || true
        kill "$KEEPALIVE" 2>/dev/null || true
    fi
    if [ -n "$LOOP" ] && ! sudo losetup -d "$LOOP"; then
        echo "Still attached: $LOOP -- detach it by hand (sudo losetup -d $LOOP)." >&2
    fi
    rm -rf "$WORK"
    rm -f "$NAME".{img,vdi}.xz.part
}
trap cleanup EXIT

# detach -- losetup -d returns at once, and a device something still holds open
#   (udev, usually) only goes later. The file is cut and rewritten next, which
#   must not happen under a loop device that is still there.
detach() {
    local tries=0
    sudo losetup -d "$LOOP"
    while [ -n "$(losetup -j "$IMG")" ]; do
        tries=$((tries + 1))
        if [ "$tries" -ge 50 ]; then
            echo "$LOOP is still attached to $IMG after 10 s." >&2
            exit 1
        fi
        sleep 0.2
    done
    LOOP=""
}
# Bash runs these only once the command in the foreground has returned, so an
# interrupted install.sh has unmounted its trees before the loop device goes.
trap 'exit 130' INT TERM HUP

if [ "$DRY_RUN" -eq 0 ]; then
    need=$(( $(numfmt --from=iec "$BUILD_SIZE") + $(numfmt --from=iec "$SIZE") ))
    avail=$(df --output=avail -B1 "$WORK" | tail -n 1)
    if [ "$avail" -lt "$need" ]; then
        echo "$WORK has $(numfmt --to=iec "$avail") free; the image while it is built and its VDI can need $(numfmt --to=iec "$need")." >&2
        echo "Point TMPDIR at a filesystem with that much room." >&2
        exit 1
    fi
fi

# The one password prompt, and kept fresh: install.sh calls sudo for as long as
# it runs, and the loop device has to be detached at the very end.
sudo -v
( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
KEEPALIVE=$!

truncate -s "$BUILD_SIZE" "$IMG"
LOOP=$(sudo losetup -fP --show "$IMG")
echo "Building $NAME on $LOOP, backed by $IMG."

./install.sh --source "$SRC_DISK" --target "$LOOP" --public \
             --exclude-from exclude-personal.txt --purge-from purge-public.txt \
             --mask nordvpnd.service --mask nordvpnd.socket --mask nordvpnd-killswitch.service \
             "$@"

if [ "$DRY_RUN" -eq 1 ]; then
    detach
    exit 0
fi

# Shrink the image to $SIZE: the root file system first, then its partition,
# then the file -- what PiShrink does to a Raspberry Pi image, and what
# grow-root.service undoes at first boot. The root keeps its start and ends on
# the last whole MiB before the 33 sectors of the backup GPT. resize2fs is what
# refuses if the system does not fit; nothing has been cut by then.
root=${LOOP}p3
start=$(cat "/sys/class/block/${root##*/}/start")
sectors=$(( ($(numfmt --from=iec "$SIZE") / 512 - 33) / 2048 * 2048 - start ))
echo "Shrinking the root file system to $(numfmt --to=iec $((sectors * 512))), for an image of $SIZE..."
sudo e2fsck -f -p "$root" || [ $? -eq 1 ]   # 1: errors corrected
if ! sudo resize2fs "$root" "${sectors}s"; then
    echo "The root file system does not fit an image of $SIZE: purge more (purge-public.txt), or raise SIZE." >&2
    exit 1
fi
detach
# From here the image is an ordinary file of ours. Its partition table is
# dumped, the file cut, and the table written back with the root's new size and
# without the old last-lba: both GPT copies land where the shorter disk wants
# them, with the disk's GUID and every partition's start, type, GUID and name
# as they were (how growpart resizes, in the other direction). sfdisk keeps the
# first sector's boot code when it writes a label, and that is checked rather
# than trusted: those 440 bytes are GRUB's boot.img, and without them the image
# boots on UEFI only, with every other check still passing.
table=$(sfdisk -d "$IMG")
bootcode=$(head -c 440 "$IMG" | sha256sum)
truncate -s "$SIZE" "$IMG"
awk -v size="$sectors" '
    /^last-lba:/ { next }
    / : start=/ { if (++n == 3) sub(/size= *[0-9]+/, "size=" size) }
    { print }' <<<"$table" | sfdisk --quiet --wipe never --wipe-partitions never "$IMG"
sfdisk --quiet -V "$IMG"
if [ "$(head -c 440 "$IMG" | sha256sum)" != "$bootcode" ]; then
    echo "The boot code in the image's first sector changed while its partition table was rewritten." >&2
    exit 1
fi
# Nothing else may differ between the two tables.
same() { sed -e '/^last-lba:/d' -e 's/size= *[0-9]*,//'; }
if ! diff <(same <<<"$table") <(sfdisk -d "$IMG" | same) >&2; then
    echo "The rewritten partition table differs from the old one in more than the root's size." >&2
    exit 1
fi
# The file system as the published image has it, through its new partition,
# and what it leaves its owner: resize2fs only refuses what does not fit at all.
LOOP=$(sudo losetup -rfP --show "$IMG")
sudo e2fsck -f -n "${LOOP}p3"
read -r free inodes < <(sudo dumpe2fs -h "${LOOP}p3" 2>/dev/null | awk -F: '
    /^Free blocks/ { b = $2 } /^Block size/ { s = $2 } /^Free inodes/ { i = $2 }
    END { printf "%.0f %d\n", b * s, i }')
detach
echo "The root has $(numfmt --to=iec "$free") and $inodes inodes free in the image."
if [ "$free" -lt "$(numfmt --from=iec "$MIN_FREE")" ] || [ "$inodes" -lt "$MIN_INODES" ]; then
    echo "That is under $MIN_FREE or $MIN_INODES inodes: purge more (purge-public.txt), or raise SIZE." >&2
    exit 1
fi

echo "Making the VirtualBox disk..."
VBoxManage convertfromraw "$IMG" "$VDI" --format VDI

# pack <file> -- compress it into this directory and checksum the result. The
#   .part name is so that an interrupted xz cannot leave behind something that
#   looks like a finished download; the checksum names the bare file, which is
#   what "sha256sum -c" in the release notes expects.
pack() {
    local out=${1##*/}.xz
    echo "Compressing $out..."
    xz -T0 -c "$1" > "$out.part"
    mv "$out.part" "$out"
    sha256sum "$out" > "$out.sha256"
}

pack "$IMG"
rm -f "$IMG"    # only the VDI is still needed
pack "$VDI"

echo "Done after $((SECONDS / 60)) min:"
ls -l "$NAME".{img,vdi}.xz{,.sha256}

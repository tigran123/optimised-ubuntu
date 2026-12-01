#!/bin/bash
set -euo pipefail

# An example of install.sh in use: the public image, from the build to the files
# that are published. This machine's system disk (nvme0n1, whichever disk the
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
# The device name is this machine's own.

SRC_DISK=/dev/nvme0n1
BUILD_SIZE=24G   # the image install.sh fills: the source's 20 GiB, before the purge
SIZE=14G         # the image as published: RELEASE-NOTES.md promises it fits a 16 GB disk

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
for tool in VBoxManage xz sha256sum sfdisk resize2fs e2fsck; do
    command -v "$tool" >/dev/null || { echo "Missing: $tool" >&2; exit 1; }
done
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
    sudo losetup -d "$LOOP"
    LOOP=""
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
sudo losetup -d "$LOOP"
LOOP=""
# From here the image is an ordinary file of ours. Its partition table is
# dumped, the file cut, and the table written back with the root's new size and
# without the old last-lba: both GPT copies land where the shorter disk wants
# them, with the disk's GUID and every partition's start, type, GUID and name
# as they were (how growpart resizes, in the other direction).
table=$(sfdisk -d "$IMG")
truncate -s "$SIZE" "$IMG"
awk -v size="$sectors" '
    /^last-lba:/ { next }
    / : start=/ { if (++n == 3) sub(/size= *[0-9]+/, "size=" size) }
    { print }' <<<"$table" | sfdisk --quiet "$IMG"
sfdisk --quiet -V "$IMG"
# The file system as the published image has it, through its new partition.
LOOP=$(sudo losetup -rfP --show "$IMG")
sudo e2fsck -f -n "${LOOP}p3"
sudo losetup -d "$LOOP"
LOOP=""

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

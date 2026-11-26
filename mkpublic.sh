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
# They land beside this script. The raw image and the VDI made from it are
# scratch, about 45 GB between them, and go in $TMPDIR, else /tmp -- which on
# this machine is RAM: they fit, and it spares the SSD.
# The device name is this machine's own.

SRC_DISK=/dev/nvme0n1
SIZE=24G    # RELEASE-NOTES.md promises "a disk of at least 24 GiB"; the root grows on a bigger one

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
for tool in VBoxManage xz sha256sum; do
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
    need=$(( 2 * $(numfmt --from=iec "$SIZE") ))
    avail=$(df --output=avail -B1 "$WORK" | tail -n 1)
    if [ "$avail" -lt "$need" ]; then
        echo "$WORK has $(numfmt --to=iec "$avail") free; the image and its VDI can need $(numfmt --to=iec "$need")." >&2
        echo "Point TMPDIR at a filesystem with that much room." >&2
        exit 1
    fi
fi

# The one password prompt, and kept fresh: install.sh calls sudo for as long as
# it runs, and the loop device has to be detached at the very end.
sudo -v
( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
KEEPALIVE=$!

truncate -s "$SIZE" "$IMG"
LOOP=$(sudo losetup -fP --show "$IMG")
echo "Building $NAME on $LOOP, backed by $IMG."

./install.sh --source "$SRC_DISK" --target "$LOOP" --public \
             --exclude-from exclude-personal.txt \
             --mask nordvpnd.service --mask nordvpnd.socket --mask nordvpnd-killswitch.service \
             "$@"

sudo losetup -d "$LOOP"
LOOP=""
if [ "$DRY_RUN" -eq 1 ]; then exit 0; fi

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

#!/bin/bash
set -euo pipefail

# An example of install.sh in use: this machine's own backup. It runs off the
# NVMe and keeps two bootable clones of itself up to date -- one on an internal
# SSD, one on a portable T7 -- each with a mirror of the data partition beside
# it. The disks are this machine's own.
#
# One pipeline per target disk, the two side by side:
#
#     install.sh -> SSD, then data -> SSD p4    |    install.sh -> T7, then data -> T7 p6
#
# The data sync onto a disk waits for that disk's install.sh, and not only
# because both write the same SSD: install.sh --remap opens the disk's data
# partition itself -- read-only before the gate, read-write when the swap file
# is missing -- and borrows whatever mount point it finds it on. A sync that
# mounts the same partition meanwhile comes up read-only, or has its mount
# point used after it has moved on to the next disk.
#
# The disks are named by /dev/disk/by-id rather than as sdX, which depends on
# what else is plugged in: a card reader attached before the T7 takes sdf and
# pushes the T7 to sdg. A T7 that is not attached is skipped -- the internal
# SSD is still backed up -- and the run ends in failure, so that is not missed.
#
#     backup.sh              both clones (the T7 only when it is attached)
#     backup.sh --t7-only    the T7 alone; the internal SSD is left as it is

NVME="nvme-SAMSUNG_MZVLW1T0HMLH-00000_S2U3NX0HA03797"   # the source, and /data (p4)
SSD="ata-Crucial_CT525MX300SSD1_174819E37B50"           # internal clone, /data/disk3 (p4)
T7="usb-Samsung_PSSD_T7_S6U9NS0R909911H-0:0"            # portable clone, /data/disk3 (p6)
DISK2="ata-TOSHIBA_THNSNJ512GCSU_253S100GT8PW"          # /data/disk2 (p1)
DISK4="ata-Fanxiang_S101_2TB_MX_00000000000040302"      # /data/disk4 (p1)

usage() {
    echo "Usage: ${0##*/} [--t7-only]"
    echo "  ${0##*/}             update the internal SSD and, when it is attached, the T7"
    echo "  ${0##*/} --t7-only   update the T7 alone"
}

T7_ONLY=0
for arg in "$@"; do
    case $arg in
        --t7-only) T7_ONLY=1 ;;
        -h|--help) usage; exit 0 ;;
        *)         usage >&2; exit 1 ;;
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

# Every name is resolved here, before the password prompt and before anything
# is mounted.
SRC_DISK=$(disk "$NVME")
SRC_DATA=$(part "$NVME" 4)

# The internal SSD's disks are only looked for when that clone is made, so
# --t7-only works without them.
SSD_DISK=""
if [ "$T7_ONLY" -eq 0 ]; then
    SSD_DISK=$(disk "$SSD")
    SSD_BIOS=$(part "$SSD" 1)
    SSD_ESP=$(part "$SSD" 2)
    SSD_ROOT=$(part "$SSD" 3)
    SSD_DATA=$(part "$SSD" 4)

    DATA2=$(part "$DISK2" 1)
    DATA4=$(part "$DISK4" 1)
fi

# Absent is a skip; present but without its partitions is still an error.
if [ -b "/dev/disk/by-id/$T7" ]; then
    T7_ATTACHED=1
    T7_DISK=$(disk "$T7")
    T7_BIOS=$(part "$T7" 1)
    T7_ESP=$(part "$T7" 2)
    T7_ROOT=$(part "$T7" 3)
    T7_DATA=$(part "$T7" 6)
else
    T7_ATTACHED=0
    T7_DISK=""
    if [ "$T7_ONLY" -eq 1 ]; then
        echo "T7 not attached: nothing to back up (--t7-only)." >&2
        exit 1
    fi
fi

echo "Source: $SRC_DISK    Internal SSD: ${SSD_DISK:-skipped (--t7-only)}    T7: ${T7_DISK:-not attached}"
if [ "$T7_ATTACHED" -eq 0 ]; then
    echo "T7 not attached: backing up to the internal SSD only." >&2
fi

cd "$(dirname "$(readlink -f "$0")")"

# The one password prompt, and kept fresh: both pipelines call sudo for as long
# as they run, and neither can be asked once its output goes to a log.
sudo -v
( while sleep 120; do sudo -n -v || exit; done ) </dev/null >/dev/null 2>&1 &
KEEPALIVE=$!

LOGS=$(mktemp -d /tmp/backup-logs.XXXXXX)
# The data partition as it is on disk, without the binds the running system
# has inside /data/disk3. Not on /data: a mount there hides /data/disk1..4,
# which is where install.sh looks to check what each --remap points at.
RAW=$(mktemp -d /tmp/backup-data.XXXXXX)
DST_SSD=""
if [ "$T7_ONLY" -eq 0 ]; then
    DST_SSD=$(mktemp -d /tmp/backup-ssd-data.XXXXXX)
fi
DST_T7=""
if [ "$T7_ATTACHED" -eq 1 ]; then
    DST_T7=$(mktemp -d /tmp/backup-t7-data.XXXXXX)
fi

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
    release "$DST_SSD"
    release "$DST_T7"
    release "$RAW"
}
trap cleanup EXIT

# Ctrl-C alone does not stop a backgrounded install.sh (bash starts background
# jobs with SIGINT ignored), so TERM the whole process group: install.sh
# unmounts its own trees on TERM, and each pipeline exits once its command has.
interrupted() {
    trap '' INT TERM HUP
    echo "Interrupted -- stopping the pipelines and waiting for them to unmount..." >&2
    kill 0
    wait
    exit 130
}
trap interrupted INT TERM HUP

# sync_data <partition> <mount point> -- mirror the data partition onto one target.
#   Chrome's caches stay behind, as install.sh leaves them out of a root
#   filesystem: H (hide) and not --exclude, which would also protect the copy
#   already on the target from --delete.
sync_data() {
    sudo mount "$1" "$2"
    sudo rsync --delete --exclude=/lost+found --exclude=/swap \
               --filter='H /home/*/.cache/google-chrome/' --filter='H /home/*/.cache/google-chrome-headless/' \
               -ahvHAX "$RAW/" "$2/"
    sudo umount "$2"
}

sudo mount -r -o noatime "$SRC_DATA" "$RAW"

declare -A RUNNING=()
FOLLOW=()

# Internal SSD. It boots this machine, so it mounts this machine's other data
# disks. All but /data/disk1, which is empty since /Books moved to disk2
# (2026-12-07).
if [ "$T7_ONLY" -eq 0 ]; then
    (
        trap 'exit 143' TERM
        ./install.sh --source "$SRC_DISK" \
                     --target-bios-boot "$SSD_BIOS" --target-efi "$SSD_ESP" --target-root "$SSD_ROOT" \
                     --remap /data/disk1=none --remap /data/disk2="$DATA2" --remap /data/disk3="$SSD_DATA" --remap /data/disk4="$DATA4" \
                     --update --yes
        sync_data "$SSD_DATA" "$DST_SSD"
    ) >"$LOGS/ssd.log" 2>&1 </dev/null &
    RUNNING[$!]=ssd
    FOLLOW+=("$LOGS/ssd.log")
fi

# T7.
if [ "$T7_ATTACHED" -eq 1 ]; then
    (
        trap 'exit 143' TERM
        ./install.sh --source "$SRC_DISK" \
                     --target-bios-boot "$T7_BIOS" --target-efi "$T7_ESP" --target-root "$T7_ROOT" \
                     --remap /data/disk1=none --remap /data/disk2=none --remap /data/disk3="$T7_DATA" --remap /data/disk4=none \
                     --update --keep-efi --yes
        sync_data "$T7_DATA" "$DST_T7"
    ) >"$LOGS/t7.log" 2>&1 </dev/null &
    RUNNING[$!]=t7
    FOLLOW+=("$LOGS/t7.log")
fi

echo "Running. Follow with:"
echo "    tail -f ${FOLLOW[*]}"

# Report each pipeline as it finishes, whichever is first. A bare "wait" would
# return 0 whatever either of them did.
rc=0
while [ ${#RUNNING[@]} -gt 0 ]; do
    pid=""
    if wait -n -p pid "${!RUNNING[@]}"; then
        echo "${RUNNING[$pid]}: done after $((SECONDS / 60)) min."
    else
        rc=1
        [ -n "$pid" ] || { echo "Lost track of the pipelines -- see $LOGS" >&2; break; }
        echo "${RUNNING[$pid]}: FAILED after $((SECONDS / 60)) min -- see $LOGS/${RUNNING[$pid]}.log" >&2
    fi
    unset "RUNNING[$pid]"
done
if [ "$T7_ATTACHED" -eq 0 ]; then
    echo "t7: SKIPPED -- not attached." >&2
    rc=1
fi
if [ "$T7_ONLY" -eq 1 ]; then
    echo "ssd: left as it is (--t7-only)."
fi
exit "$rc"

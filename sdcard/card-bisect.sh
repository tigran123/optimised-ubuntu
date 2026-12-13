#!/bin/bash
# card-bisect.sh: where on a flash card do writes start to fail?
#
# Each probe writes a fresh random MiB with O_DIRECT, so an error comes back to
# dd straight away instead of piling up in the page cache the way mkfs's did,
# then reads it back with O_DIRECT and compares. A spot check at evenly spaced
# points comes first. Only when it shows a clean split (every point good up to
# some offset, every point bad after it) does a bisection between the last
# good and the first bad point narrow the boundary down to one MiB. Scattered
# failures have no boundary to find, and the script says so instead.
#
# DESTRUCTIVE: every probed MiB is overwritten. MiB 0, which holds the
# partition table, is left alone, but the last MiB holds GPT's backup copy, so
# the kernel may complain about that afterwards.
#
# A pass means the card accepted the MiB and gave it back. The reader may have
# served the read from its own buffer, so a pass does not prove the card keeps it.
#
# GNU dd only (gnudd on Ubuntu 26.04). uutils dd 0.10 puts its buffer 16 bytes
# past a page boundary, and a USB reader's queue wants 512-byte alignment for
# O_DIRECT (dma_alignment 511; NVMe asks for 4). Its direct reads then fail with
# EINVAL, and its writes quietly go through the page cache, so dd reports
# success and the card's error shows up only in the kernel log. conv=fsync on
# the write is the backstop: if anything does go through the page cache, the
# writeback error comes back to dd.

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: sudo card-bisect.sh [--size SIZE] [--points N] [--yes] DEVICE

  --size SIZE   write each probed MiB in pieces of SIZE: a power of two from
                4K to 1M (default 1M, a single request)
  --points N    number of evenly spaced spot-check points (default 17)
  --yes         do not ask before writing
EOF
}

die() { echo "card-bisect: $*" >&2; exit 1; }

gib() { awk -v m="$1" 'BEGIN { printf "%.2f", m / 1024 }'; }

# Sets BS (bytes per write), CNT (writes per MiB) and SIZE_LABEL.
parse_size() {
    local s=${1^^} n
    [[ $s =~ ^[0-9]+[KM]?$ ]] || die "--size $1: give a number of bytes, or one ending in K or M"
    case $s in
        *K) n=$(( ${s%K} * 1024 )) ;;
        *M) n=$(( ${s%M} * 1048576 )) ;;
        *)  n=$s ;;
    esac
    (( n >= 4096 && n <= 1048576 && (n & (n - 1)) == 0 )) ||
        die "--size $1: must be a power of two from 4K to 1M"
    BS=$n
    CNT=$(( 1048576 / n ))
    if (( n == 1048576 )); then SIZE_LABEL=1M; else SIZE_LABEL=$(( n / 1024 ))K; fi
}

# Sets DD (see the header).
pick_dd() {
    if command -v gnudd > /dev/null; then
        DD=gnudd
    elif [[ $(dd --version 2> /dev/null) == *"GNU coreutils"* ]]; then
        DD="dd"
    else
        die "needs GNU dd: install the gnu-coreutils package, which provides gnudd"
    fi
}

# Sets DEV (canonical), NAME and TOTAL_MIB; dies on anything it should not write to.
check_device() {
    local h
    [ -b "$DEV" ] || die "$DEV is not a block device"
    DEV=$(readlink -f "$DEV")
    NAME=${DEV##*/}
    [ -d "/sys/block/$NAME" ] || die "$DEV is a partition: give the whole disk"
    if lsblk -nro MOUNTPOINTS "$DEV" | grep -q .; then
        die "$DEV is in use: $(lsblk -nro NAME,MOUNTPOINTS "$DEV" | awk 'NF > 1' | sed 's/\\x0a/,/g' | tr '\n' ' ')"
    fi
    shopt -s nullglob
    for h in "/sys/block/$NAME"/holders/* "/sys/block/$NAME/$NAME"*/holders/*; do
        die "$DEV is held by ${h##*/}"
    done
    shopt -u nullglob
    TOTAL_MIB=$(( $(cat "/sys/block/$NAME/size") / 2048 ))
    (( TOTAL_MIB > POINTS + 1 )) || die "$DEV is too small for $POINTS points"
}

# probe MIB: write a fresh random MiB there, read it back, compare.
# Sets P_STATE (ok, write-error, read-error, mismatch), P_MS (the write's
# duration) and P_MSG (dd's complaint, if any). Returns 0 for ok.
probe() {
    local mib=$1 t0
    head -c 1048576 /dev/urandom > "$TMP/w"
    t0=$(date +%s%N)
    if ! "$DD" if="$TMP/w" of="$DEV" bs="$BS" count="$CNT" seek=$(( mib * CNT )) \
            oflag=direct conv=notrunc,fsync status=none 2> "$TMP/err"; then
        P_MS=$(( ($(date +%s%N) - t0) / 1000000 ))
        P_STATE=write-error P_MSG=$(head -n 1 "$TMP/err")
        return 1
    fi
    P_MS=$(( ($(date +%s%N) - t0) / 1000000 ))
    # A read past the end exits 0 with nothing read, so cmp is the judge, not dd.
    if ! "$DD" if="$DEV" of="$TMP/r" bs="$BS" count="$CNT" skip=$(( mib * CNT )) \
            iflag=direct status=none 2> "$TMP/err"; then
        P_STATE=read-error P_MSG=$(head -n 1 "$TMP/err")
        return 1
    fi
    if ! cmp -s "$TMP/w" "$TMP/r"; then
        P_STATE=mismatch P_MSG="read back different data"
        return 1
    fi
    P_STATE=ok P_MSG=
}

show() {
    local note=$P_MSG
    if [ "$P_STATE" = ok ] && (( P_MS >= 1000 )); then note="slow"; fi
    printf '  MiB %7d %9s GiB  %-11s %7d ms  %s\n' "$1" "$(gib "$1")" "$P_STATE" "$P_MS" "$note"
}

survey() {
    local i p n=$POINTS last=$(( TOTAL_MIB - 1 )) first_bad=-1 later_good=0
    local g b m steps drift=0
    local -a mib ok

    echo "Spot check, $n points across the device:"
    for (( i = 0; i < n; i++ )); do
        p=$(( 1 + i * (last - 1) / (n - 1) ))
        mib[i]=$p
        if probe "$p"; then ok[i]=1; else ok[i]=0; fi
        show "$p"
    done

    for (( i = 0; i < n; i++ )); do
        if (( ok[i] == 0 )); then
            if (( first_bad < 0 )); then first_bad=$i; fi
        elif (( first_bad >= 0 )); then
            later_good=1
        fi
    done

    echo
    if (( first_bad < 0 )); then
        echo "Every point took $SIZE_LABEL writes and gave them back, so no region of the card"
        echo "refuses writes of that size, at least not now."
        return
    fi
    if (( later_good )); then
        echo "The failures are scattered: a bad point has good ones after it, so there is"
        echo "no single boundary to bisect for."
        return
    fi
    if (( first_bad == 0 )); then
        echo "Every point failed, the start of the card included: with $SIZE_LABEL writes"
        echo "there is no usable start."
        if (( BS > 65536 )); then echo "Try --size 64K to see whether smaller writes get through."; fi
        return
    fi

    g=${mib[first_bad - 1]} b=${mib[first_bad]}
    steps=$(awk -v d=$(( b - g )) 'BEGIN { s = 0; while (2 ^ s < d) s++; print s }')
    echo "Bisecting between MiB $g (good) and MiB $b (bad), $steps probes:"
    while (( b - g > 1 )); do
        m=$(( (g + b) / 2 ))
        if probe "$m"; then g=$m; else b=$m; fi
        show "$m"
    done

    # This card got worse within a minute once, so look again at what passed.
    echo
    echo "Re-checking the first point and the last good MiB:"
    for p in "${mib[0]}" "$g"; do
        if ! probe "$p"; then drift=1; fi
        show "$p"
        if (( p == g )); then break; fi
    done

    echo
    echo "$SIZE_LABEL writes fail from MiB $b ($(gib "$b") GiB) on; MiB $g was the last that worked."
    if (( drift )); then
        echo "But a MiB that passed earlier in this run has failed since: the card is still"
        echo "getting worse, so that boundary will not hold."
        return
    fi
    echo "Below it only the spot-check points and the bisection's probes were tested."
    echo "To test all of the first $b MiB (four patterns, each written and read back,"
    echo "in 1 MiB requests; it destroys everything there):"
    echo "  sudo badblocks -svw -b 4096 -c 256 $DEV $(( b * 256 - 1 )) 0"
}

main() {
    local size=1M model tran serial msk answer
    POINTS=17 YES=0 DEV=
    while (( $# )); do
        case $1 in
            --size)     (( $# >= 2 )) || die "--size needs a value"; size=$2; shift 2 ;;
            --size=*)   size=${1#*=}; shift ;;
            --points)   (( $# >= 2 )) || die "--points needs a value"; POINTS=$2; shift 2 ;;
            --points=*) POINTS=${1#*=}; shift ;;
            --yes|-y)   YES=1; shift ;;
            -h|--help)  usage; exit 0 ;;
            -*)         die "unknown option $1 (see --help)" ;;
            *)          [ -z "$DEV" ] || die "give one device"; DEV=$1; shift ;;
        esac
    done
    [ -n "$DEV" ] || { usage >&2; exit 1; }
    parse_size "$size"
    [[ $POINTS =~ ^[0-9]+$ ]] && (( POINTS >= 2 )) || die "--points must be a number, 2 or more"
    check_device
    pick_dd

    model=$(lsblk -dno MODEL "$DEV") tran=$(lsblk -dno TRAN "$DEV") serial=$(lsblk -dno SERIAL "$DEV")
    msk=$(cat "/sys/block/$NAME/queue/max_sectors_kb")
    echo "Device:     $DEV: ${model:-?} on ${tran:-?}, serial ${serial:-?}"
    echo "Size:       $TOTAL_MIB MiB ($(gib "$TOTAL_MIB") GiB)"
    echo "Each probe: $DD if=<random MiB> of=$DEV bs=$BS count=$CNT seek=<MiB x $CNT> oflag=direct conv=fsync"
    echo "            $DD if=$DEV of=<copy> bs=$BS count=$CNT skip=<MiB x $CNT> iflag=direct, then cmp"
    if (( BS / 1024 > msk )); then
        echo "Note:       max_sectors_kb is $msk, so the kernel splits each $SIZE_LABEL write into ${msk}K requests."
    fi
    echo "A failing write can take tens of seconds, because the kernel retries it."
    echo

    (( EUID == 0 )) || die "writing to $DEV needs root: run it with sudo"
    # Read-only, and it catches a dd or a device that cannot do direct I/O
    # before anything is written.
    "$DD" if="$DEV" of=/dev/null bs="$BS" count="$CNT" iflag=direct status=none 2> /dev/null ||
        die "a direct read of MiB 0 failed: $("$DD" if="$DEV" of=/dev/null bs="$BS" count="$CNT" iflag=direct status=none 2>&1 | head -n 1)"
    if (( ! YES )); then
        [ -t 0 ] || die "not asking on a non-terminal: pass --yes"
        echo "This overwrites around $(( POINTS + 25 )) scattered MiB of $DEV. Treat everything on it as lost."
        read -r -p "Type $NAME to go on: " answer
        [ "$answer" = "$NAME" ] || die "not confirmed"
        echo
    fi

    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT
    survey
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi

#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler
# =============================================================================
# Runs the sc55-hdl test suite: the four test benches against the RTL in
# rtl/, each at its two bus latencies. The PCM benches run one after the
# other, because they share harness/. The other benches run in parallel with
# them. Prints one line per bench with its time and its case counts, and
# exits with status 1 if a bench fails.
#
# Usage: tools/test.sh [pcm-mk1] [pcm-mk2] [sm] [h8]
#
# With no argument all four benches run. The ROM images are optional. A bench
# without its images skips the cases that need them and must report the
# pass counts in the README. A bench with its images must pass every case.
# Give the images in one of two ways:
#
#   ROM_DIR=<dir>    a directory in the layout of rollin-llama's roms/:
#                      sc55-mk1/sc55mk1_rom1.bin, sc55mk1_rom2.bin,
#                        sc55mk1_waverom1.bin, sc55mk1_waverom2.bin,
#                        sc55mk1_waverom3.bin
#                      sc55-mk2/sc55mk2_rom1.bin, sc55mk2_rom2.bin,
#                        sc55mk2_rom_sm.bin, sc55mk2_waverom1.bin,
#                        sc55mk2_waverom2.bin
#                    A missing file only affects the bench that reads it.
#
#   PCM_MK1_DIR, PCM_MK2_DIR
#                    a directory of wave dumps named wave0.bin, wave1.bin
#                    and, for the mk1, wave2.bin
#   SM_ROM           the sub-MCU control ROM, 4096 bytes
#   MK1_ROM1, MK1_ROM2, MK2_ROM1, MK2_ROM2
#                    the main processor's program and extension stores
#
# A variable set by name takes precedence over ROM_DIR. An image whose SHA-256
# differs from the one the vectors were recorded with stops the script with
# status 2.
#
# The logs go to a temporary directory. The script deletes it when every
# bench passes, and prints its path when one fails.
# =============================================================================
set -u
cd "$(dirname "$0")/.."
ROOT=$(pwd)

usage() {
    sed -n '/^# Usage/,/^# The logs/p' "$0" | sed '$d' | cut -c3- >&2
    exit 2
}

BENCHES=${*:-pcm-mk1 pcm-mk2 sm h8}
for b in $BENCHES; do
    case $b in
        pcm-mk1|pcm-mk2|sm|h8) ;;
        *) usage ;;
    esac
done
for tool in verilator make c++; do
    command -v "$tool" >/dev/null 2>&1 || { echo "test.sh: $tool not found" >&2; exit 2; }
done

LOGDIR=$(mktemp -d "${TMPDIR:-/tmp}/sc55-hdl-test.XXXXXX")

# ---------------------------------------------------------------- ROM images
# Prints its argument if that file exists.
present() { [ -f "$1" ] && echo "$1"; }

PCM_MK1_DIR=${PCM_MK1_DIR:-}
PCM_MK2_DIR=${PCM_MK2_DIR:-}
SM_ROM=${SM_ROM:-}
MK1_ROM1=${MK1_ROM1:-}
MK1_ROM2=${MK1_ROM2:-}
MK2_ROM1=${MK2_ROM1:-}
MK2_ROM2=${MK2_ROM2:-}

if [ -n "${ROM_DIR:-}" ]; then
    if [ ! -d "$ROM_DIR" ]; then
        echo "test.sh: ROM_DIR is not a directory: $ROM_DIR" >&2
        exit 2
    fi
    ROM_DIR=$(cd "$ROM_DIR" && pwd)
    m1=$ROM_DIR/sc55-mk1
    m2=$ROM_DIR/sc55-mk2
    # The PCM bench reads wave0.bin, wave1.bin and wave2.bin. Link the dumps
    # under those names, in bank order.
    if [ -z "$PCM_MK1_DIR" ] && [ -f "$m1/sc55mk1_waverom1.bin" ] &&
       [ -f "$m1/sc55mk1_waverom2.bin" ] && [ -f "$m1/sc55mk1_waverom3.bin" ]; then
        PCM_MK1_DIR=$LOGDIR/wave-mk1
        mkdir "$PCM_MK1_DIR"
        ln -s "$m1/sc55mk1_waverom1.bin" "$PCM_MK1_DIR/wave0.bin"
        ln -s "$m1/sc55mk1_waverom2.bin" "$PCM_MK1_DIR/wave1.bin"
        ln -s "$m1/sc55mk1_waverom3.bin" "$PCM_MK1_DIR/wave2.bin"
    fi
    if [ -z "$PCM_MK2_DIR" ] && [ -f "$m2/sc55mk2_waverom1.bin" ] &&
       [ -f "$m2/sc55mk2_waverom2.bin" ]; then
        PCM_MK2_DIR=$LOGDIR/wave-mk2
        mkdir "$PCM_MK2_DIR"
        ln -s "$m2/sc55mk2_waverom1.bin" "$PCM_MK2_DIR/wave0.bin"
        ln -s "$m2/sc55mk2_waverom2.bin" "$PCM_MK2_DIR/wave1.bin"
    fi
    SM_ROM=${SM_ROM:-$(present "$m2/sc55mk2_rom_sm.bin")}
    MK1_ROM1=${MK1_ROM1:-$(present "$m1/sc55mk1_rom1.bin")}
    MK1_ROM2=${MK1_ROM2:-$(present "$m1/sc55mk1_rom2.bin")}
    MK2_ROM1=${MK2_ROM1:-$(present "$m2/sc55mk2_rom1.bin")}
    MK2_ROM2=${MK2_ROM2:-$(present "$m2/sc55mk2_rom2.bin")}
fi

# A path set by name must exist. Make it absolute, because the benches run
# in their own directories.
for v in PCM_MK1_DIR PCM_MK2_DIR SM_ROM MK1_ROM1 MK1_ROM2 MK2_ROM1 MK2_ROM2; do
    eval "path=\$$v"
    [ -n "$path" ] || continue
    if [ ! -e "$path" ]; then
        echo "test.sh: $v not found: $path" >&2
        exit 2
    fi
    path=$(cd "$(dirname "$path")" && pwd)/$(basename "$path")
    eval "$v=\$path"
done

# The recorded results hold only for the dumps they came from. Stop on any
# other file, because its cases would fail for a reason unrelated to the RTL.
# The digests are the ones that "ROM images" in README.md points to.
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi |
        awk '{print $1}'
}
bad_rom=0
# check_rom <file> <SHA-256>: an empty file name passes.
check_rom() {
    [ -n "$1" ] || return 0
    [ "$(sha256 "$1")" = "$2" ] && return 0
    f=$1
    [ -L "$f" ] && f=$(readlink "$f")
    echo "test.sh: $f is not the dump the vectors were recorded from" >&2
    echo "  its SHA-256 should be $2" >&2
    bad_rom=1
}
if [ -n "$PCM_MK1_DIR" ]; then
    check_rom "$PCM_MK1_DIR/wave0.bin" 5655509a531804f97ea2d7ef05b8fec20ebf46216b389a84c44169257a4d2007
    check_rom "$PCM_MK1_DIR/wave1.bin" c655b159792d999b90df9e4fa782cf56411ba1eaa0bb3ac2bdaf09e1391006b1
    check_rom "$PCM_MK1_DIR/wave2.bin" 334b2d16be3c2362210fdbec1c866ad58badeb0f84fd9bf5d0ac599baf077cc2
fi
if [ -n "$PCM_MK2_DIR" ]; then
    check_rom "$PCM_MK2_DIR/wave0.bin" c6429e21b9b3a02fbd68ef0b2053668433bee0bccd537a71841bc70b8874243b
    check_rom "$PCM_MK2_DIR/wave1.bin" 5b753f6cef4cfc7fcafe1430fecbb94a739b874e55356246a46abe24097ee491
fi
check_rom "$SM_ROM" b0b5f865a403f7308b4be8d0ed3ba2ed1c22db881b8a8326769dea222f6431d8
check_rom "$MK1_ROM1" 7e1bacd1d7c62ed66e465ba05597dcd60dfc13fc23de0287fdbce6cf906c6544
check_rom "$MK1_ROM2" effc6132d68f7e300aaef915ccdd08aba93606c22d23e580daf9ea6617913af1
check_rom "$MK2_ROM1" 8a1eb33c7599b746c0c50283e4349a1bb1773b5c0ec0e9661219bf6c067d2042
check_rom "$MK2_ROM2" a4c9fd821059054c7e7681d61f49ce6f42ed2fe407a7ec1ba0dfdc9722582ce0
if [ $bad_rom = 1 ]; then
    rm -rf "$LOGDIR"
    exit 2
fi

# The main processor bench takes each generation's stores as a pair.
if [ -n "$MK1_ROM1" ] && [ -n "$MK1_ROM2" ]; then h8_mk1=1; else h8_mk1=0; MK1_ROM1=; MK1_ROM2=; fi
if [ -n "$MK2_ROM1" ] && [ -n "$MK2_ROM2" ]; then h8_mk2=1; else h8_mk2=0; MK2_ROM1=; MK2_ROM2=; fi

# ROM state per bench: none, all, or some (the h8 bench with one generation).
state() { if [ -n "$1" ]; then echo all; else echo none; fi; }
ROMS_pcm_mk1=$(state "$PCM_MK1_DIR")
ROMS_pcm_mk2=$(state "$PCM_MK2_DIR")
ROMS_sm=$(state "$SM_ROM")
case $h8_mk1$h8_mk2 in
    11) ROMS_h8=all ;;
    00) ROMS_h8=none ;;
    *) ROMS_h8=some ;;
esac

# --------------------------------------------------------------------- benches
# Case counts: the total, and the passes without any ROM image. They match the
# tables in README.md. Update both when the vectors change.
#               total  passes without ROMs
COUNTS_pcm_mk1="1504   1108"
COUNTS_pcm_mk2="1797   1302"
COUNTS_sm="700         688"
COUNTS_h8="4339        4337"

# Prints "pass fail skip error" from the last summary line in a log. The PCM
# bench prints "harness: cases=N pass=N fail=N error=N skip=N", the other
# two "TOTAL N pass, N fail, N skip, N error".
counts_of() {
    grep -E '^harness: cases=|^TOTAL ' "$1" | tail -1 | sed -E \
        -e 's/^harness: cases=[0-9]+ pass=([0-9]+) fail=([0-9]+) error=([0-9]+) skip=([0-9]+).*/\1 \2 \4 \3/' \
        -e 's/^TOTAL ([0-9]+) pass, ([0-9]+) fail, ([0-9]+) skip, ([0-9]+) error.*/\1 \2 \3 \4/'
}

# bench <name> <directory> <latency variable> <second latency> <make args...>
# Runs the bench at latency 0 and at the second latency, checks the counts,
# and writes "<PASS|FAIL> <seconds> <pass> <fail> <skip> <error> <reason>" to
# $LOGDIR/<name>.result.
bench() {
    name=$1 dir=$2 latvar=$3 lat2=$4
    shift 4
    log=$LOGDIR/$name.log
    key=$(echo "$name" | tr - _)
    eval "roms=\$ROMS_$key; set_counts=\$COUNTS_$key"
    total=$(echo "$set_counts" | awk '{print $1}')
    norom=$(echo "$set_counts" | awk '{print $2}')
    # Without every image a bench exits with status 3 after a clean run.
    if [ "$roms" = all ]; then skiparg=; else skiparg=--allow-skip; fi
    t0=$(date +%s)
    result=PASS reason= first=
    for lat in 0 "$lat2"; do
        echo "== $latvar=$lat" >>"$log"
        if ! make -C "$dir" run "$@" "$latvar=$lat" "ARGS=$skiparg" >>"$log" 2>&1; then
            result=FAIL reason="exit status at $latvar=$lat"
        fi
        c=$(counts_of "$log")
        read -r p f s e <<EOF
${c:-0 0 0 0}
EOF
        if [ -z "$c" ]; then
            result=FAIL reason="no case counts at $latvar=$lat"
        elif [ "$f" != 0 ] || [ "$e" != 0 ]; then
            result=FAIL reason="failures at $latvar=$lat"
        elif [ $((p + s)) != "$total" ]; then
            result=FAIL reason="$((p + s)) cases at $latvar=$lat, expected $total"
        elif [ "$roms" = all ] && [ "$s" != 0 ]; then
            result=FAIL reason="skips with every ROM image given"
        elif [ "$roms" = none ] && [ "$p" != "$norom" ]; then
            result=FAIL reason="$p passes without ROM images, expected $norom"
        elif [ -n "$first" ] && [ "$first" != "$c" ]; then
            result=FAIL reason="the two latencies report different counts"
        fi
        first=$c
    done
    echo "$result $(($(date +%s) - t0)) ${first:-- - - -} $reason" >"$LOGDIR/$name.result"
}

run_pcm() {
    for b in $BENCHES; do
        case $b in
            pcm-mk1)
                bench pcm-mk1 harness WV_LATENCY 3 MK1=1 \
                    VECTORS=../vectors DUT=../rtl/pcm_engine.sv ROM_DIR="$PCM_MK1_DIR" ;;
            pcm-mk2)
                bench pcm-mk2 harness WV_LATENCY 3 MK1=0 \
                    VECTORS=../vectors-mk2 DUT=../rtl/pcm_engine.sv ROM_DIR="$PCM_MK2_DIR" ;;
        esac
    done
}

echo "ROM images: pcm-mk1 $ROMS_pcm_mk1, pcm-mk2 $ROMS_pcm_mk2, sm $ROMS_sm, h8 $ROMS_h8"
case " $BENCHES " in *" pcm-"*) run_pcm & ;; esac
for b in $BENCHES; do
    case $b in
        sm)
            bench sm sm37450/harness PM_LATENCY 7 \
                VECTORS=../vectors DUT=../../rtl/sm37450_cpu.sv ROM="$SM_ROM" & ;;
        h8)
            bench h8 h8532/harness XB_LATENCY 7 \
                VECTORS=../vectors DUT=../../rtl/h8532_cpu.sv \
                MK1_ROM1="$MK1_ROM1" MK1_ROM2="$MK1_ROM2" \
                MK2_ROM1="$MK2_ROM1" MK2_ROM2="$MK2_ROM2" & ;;
    esac
done
wait

status=0
for b in $BENCHES; do
    if [ ! -f "$LOGDIR/$b.result" ]; then
        printf 'FAIL %-8s  no result\n' "$b"
        status=1
        continue
    fi
    read -r result secs p f s e reason <"$LOGDIR/$b.result"
    printf '%-4s %-8s %4ss  %s pass, %s fail, %s skip, %s error' "$result" "$b" "$secs" "$p" "$f" "$s" "$e"
    [ -n "$reason" ] && printf '  (%s)' "$reason"
    echo
    [ "$result" = PASS ] || status=1
done

if [ $status -eq 0 ]; then
    rm -rf "$LOGDIR"
else
    echo "logs: $LOGDIR"
fi
exit $status

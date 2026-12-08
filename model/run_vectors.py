# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler
#
# The ROM descramble routine in load_rom comes from the source code of
# Nuked-SC55, https://github.com/jcmoyer/Nuked-SC55:
#   Copyright (C) 2021, 2024 nukeykt
#   Copyright (C) 2024-2026 J.C. Moyer
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

"""Replay the vector corpus against the Python reference model.

    python3 -m model.run_vectors [--rom-dir DIR] [--family F] [--id ID]
                                 [--limit N] [-v] [--first-fail]

Mirrors harness/sim_main.cpp: same stimulus order, same read-back sequence,
same comparisons.  It exists to iterate on the arithmetic quickly; the
harness against the RTL is what actually decides.
"""

import argparse
import glob
import hashlib
import json
import os
import struct
import sys

from .sc55 import Engine

A1 = {0: 0x0D, 1: 0x2D, 2: 0x09, 3: 0x29, 4: 0x05, 5: 0x25}


def a2(ix):
    return 0x10 + 2 * ix if ix < 8 else 0x30 + 2 * (ix - 8)


def load_rom(rom_dir, mk1=True):
    """Load and de-permute the wave dumps exactly as the harness does.

    mk1: three 1 MiB devices at banks 0/1/2.
    mk2: one 2 MiB device at bank 0 and one 1 MiB at bank 1, the latter with
    no connection for offset bit 20 so it answers twice inside its 2 MiB
    window (vectors-mk2/README.md S7).  The permutation acts within each
    1 MiB half; the 2 MiB device's own bit 20 passes through untouched.
    """
    aa = [2, 0, 3, 4, 1, 9, 13, 10, 18, 17, 6, 15, 11, 16, 8, 5, 12, 7, 14, 19]
    dd = [2, 0, 4, 5, 7, 6, 3, 1]
    perm_a = [0] * 0x100000
    for i in range(0x100000):
        a = 0
        for j in range(20):
            if i & (1 << j):
                a |= 1 << aa[j]
        perm_a[i] = a
    perm_d = bytes(
        sum(1 << j for j in range(8) if s & (1 << dd[j])) for s in range(256)
    )
    def deperm(raw, dst, base):
        for h in range(0, len(raw), 0x100000):      # per 1 MiB half
            for i in range(0x100000):
                dst[base + h + i] = perm_d[raw[h + perm_a[i]]]

    if mk1:
        out = bytearray(3 * 0x100000)
        for b in range(3):
            raw = open(os.path.join(rom_dir, "wave%d.bin" % b), "rb").read()
            deperm(raw.ljust(0x100000, b"\0"), out, b * 0x100000)
        return bytes(out)

    out = bytearray(4 * 0x100000)
    raw0 = open(os.path.join(rom_dir, "wave0.bin"), "rb").read().ljust(0x200000, b"\0")
    deperm(raw0, out, 0x000000)                     # bank 0: 2 MiB
    raw1 = open(os.path.join(rom_dir, "wave1.bin"), "rb").read().ljust(0x100000, b"\0")
    deperm(raw1, out, 0x200000)                     # bank 1: 1 MiB ...
    out[0x300000:0x400000] = out[0x200000:0x300000] # ... mirrored at +1 MiB
    return bytes(out)


def run_case(case, wave, mk1=True):
    eng = Engine(wave, mk1=mk1)
    reads = []

    def ops(seq):
        for a, v in seq:
            if v < 0:
                reads.append(eng.host_read(a))
            else:
                eng.host_write(a, v)

    ops(case.get("writes", []))
    sched = sorted(case.get("at", []), key=lambda e: e[0])
    done = 0
    for when, o in sched:
        while done < when:
            eng.tick()
            done += 1
        ops(o)
    while done < case.get("ticks", 0):
        eng.tick()
        done += 1

    status = eng.host_read(0x3C)
    rdl20, rdl16 = {}, {}
    peek = case.get("peek") or {}
    for ch, ix in peek.get("rdl20", []):
        eng.host_write(0x3E, ch)
        eng.host_read(A1[ix])
        v = (eng.host_read(0x39) & 0x0F) << 16
        v |= eng.host_read(0x3A) << 8
        v |= eng.host_read(0x3B)
        rdl20["%d.%d" % (ch, ix)] = v
    for ch, ix in peek.get("rdl16", []):
        eng.host_write(0x3E, ch)
        eng.host_read(a2(ix))
        v = eng.host_read(0x3A) << 8
        v |= eng.host_read(0x3B)
        rdl16["%d.%d" % (ch, ix)] = v

    return eng, reads, status, rdl20, rdl16


def check(case, wave, mk1=True):
    eng, reads, status, rdl20, rdl16 = run_case(case, wave, mk1)
    exp = case["expect"]
    bad = []
    frames = eng.frames

    if "frames" in exp and len(frames) != exp["frames"]:
        bad.append("frames: expected %d got %d" % (exp["frames"], len(frames)))
    blob = b"".join(struct.pack("<ii", l, r) for l, r in frames)
    if "audio_sha256" in exp:
        got = hashlib.sha256(blob).hexdigest()
        if got != exp["audio_sha256"]:
            bad.append("audio_sha256: expected %s… got %s…"
                       % (exp["audio_sha256"][:16], got[:16]))
    if "audio_nonzero" in exp:
        nz = sum(1 for l, r in frames if l or r)
        if nz != exp["audio_nonzero"]:
            bad.append("audio_nonzero: expected %d got %d" % (exp["audio_nonzero"], nz))
    if "audio_peak" in exp:
        pk = [max((abs(f[i]) for f in frames), default=0) for i in (0, 1)]
        if pk != list(exp["audio_peak"]):
            bad.append("audio_peak: expected %s got %s" % (exp["audio_peak"], pk))
    if "audio_tail" in exp:
        want = exp["audio_tail"]
        got = frames[-len(want):] if want else []
        for i, (w, g) in enumerate(zip(want, got)):
            if list(g) != list(w):
                bad.append("audio_tail[%d]: expected %s got %s" % (i, w, list(g)))
                if len(bad) > 8:
                    break
    if "audio" in exp:
        if [list(f) for f in frames] != [list(x) for x in exp["audio"]]:
            bad.append("audio stream differs")
    if "irq_line" in exp and int(eng.irq) != exp["irq_line"]:
        bad.append("irq_line: expected %d got %d" % (exp["irq_line"], int(eng.irq)))
    if "irq_rises" in exp and eng.irq_rises != exp["irq_rises"]:
        bad.append("irq_rises: expected %d got %d" % (exp["irq_rises"], eng.irq_rises))
    if "reads" in exp and reads != list(exp["reads"]):
        bad.append("reads: expected %s got %s" % (exp["reads"], reads))
    if "status" in exp and status != exp["status"]:
        bad.append("status: expected %d got %d" % (exp["status"], status))
    for key, got in (("rdl20", rdl20), ("rdl16", rdl16)):
        if key in exp:
            for k, v in exp[key].items():
                if got.get(k) != v:
                    bad.append("%s[%s]: expected 0x%x got 0x%x"
                               % (key, k, v, got.get(k, -1)))
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rom-dir")
    ap.add_argument("--family")
    ap.add_argument("--id")
    ap.add_argument("--prefix")
    ap.add_argument("--limit", type=int)
    ap.add_argument("--first-fail", action="store_true")
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("--vectors", default="vectors")
    ap.add_argument("--mk2", action="store_true",
                    help="elaborate the model with MK1=0 and use the mk2 ROM layout")
    args = ap.parse_args()

    mk1 = not args.mk2
    if args.mk2 and args.vectors == "vectors":
        args.vectors = "vectors-mk2"
    wave = load_rom(args.rom_dir, mk1) if args.rom_dir else None

    files = sorted(glob.glob(os.path.join(args.vectors, "*.jsonl")))
    if args.family:
        files = [f for f in files if os.path.basename(f).startswith(args.family)]

    npass = nfail = nskip = 0
    fails = []
    for f in files:
        for line in open(f):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            case = json.loads(line)
            cid = case.get("id", "?")
            if args.id and cid != args.id:
                continue
            if args.prefix and not cid.startswith(args.prefix):
                continue
            if case.get("rom", "none") != "none" and wave is None:
                nskip += 1
                continue
            bad = check(case, wave, mk1)
            if bad:
                nfail += 1
                fails.append((cid, bad))
                if args.verbose or args.first_fail:
                    print("FAIL %s" % cid)
                    for b in bad[:10]:
                        print("   ", b)
                if args.first_fail:
                    return 1
            else:
                npass += 1
            if args.limit and npass + nfail >= args.limit:
                break

    print("model: pass=%d fail=%d skip=%d" % (npass, nfail, nskip))
    if fails and not args.verbose:
        import collections
        c = collections.Counter(".".join(cid.split(".")[:2]) for cid, _ in fails)
        for k, v in sorted(c.items()):
            print("   fail %-22s %d" % (k, v))
    return 0 if nfail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())

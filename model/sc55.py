# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler

"""Bit-exact behavioural model of the SC-55 mk1 PCM/synthesis ASIC.

Built solely from the sealed bundle in this repository (regmap.md,
math-pitch.md, math-filter.md, math-envelope.md, math-mixer.md,
math-effects.md, quirks.md, port-contract.md).  Its purpose is to be a fast,
fully-observable oracle while the SystemVerilog in rtl/ is developed: the
vectors decide, and anything this model gets wrong the corpus reports.

Section references in comments are to those documents.
"""

from .lut import INTERP_LUT

M20 = 0xFFFFF


def sx20(v):
    """Reduce to 20 bits, sign-extended (math-filter.md S3)."""
    v &= M20
    return v - 0x100000 if v & 0x80000 else v


def s8(v):
    v &= 0xFF
    return v - 0x100 if v & 0x80 else v


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


def add20(a, b, c):
    """ADD(a, b, c) = <a> + <b> + c, kept as the 20-bit pattern.

    The adder itself does not reduce its output, but every consumer in the
    device re-applies sx20, so carrying the 20-bit pattern is equivalent.
    """
    return (sx20(a) + sx20(b) + c) & M20


def sx32(v):
    """A 20-bit datapath result on its way into the 32-bit register file."""
    v &= M20
    return (v - 0x100000 if v & 0x80000 else v) & 0xFFFFFFFF


def sxw(v):
    """Sign-extend a 32-bit pattern to a Python int."""
    v &= 0xFFFFFFFF
    return v - 0x100000000 if v & 0x80000000 else v


def sub20(a, b):
    """SUB(a, b) = ADD(a, b XOR 0xFFFFF, 1)  (math-effects.md S2.2)."""
    return add20(a, (~b) & M20, 1)


# ---------------------------------------------------------------------------
# host offset  <->  register-file index  (regmap.md S3.1, quirks.md Q04,
# math-effects.md S4.3)
# ---------------------------------------------------------------------------
W20_BASE_TO_IDX = {0x04: 4, 0x08: 2, 0x0C: 0, 0x24: 5, 0x28: 3, 0x2C: 1}
W16_BASE_TO_IDX = {0x10: 0, 0x12: 1, 0x14: 2, 0x16: 3, 0x18: 4, 0x1A: 5,
                   0x1C: 6, 0x1E: 7, 0x30: 8, 0x32: 9, 0x34: 10, 0x36: 11}


def _is_w20(a):
    return 0x04 <= a <= 0x0F or 0x24 <= a <= 0x2F


def _is_w16(a):
    return 0x10 <= a <= 0x1F or 0x30 <= a <= 0x37


# ---------------------------------------------------------------------------
# delay-memory codec (math-effects.md S3)
# ---------------------------------------------------------------------------
def dm_pack(v):
    v &= M20
    top = (v >> 13) & 0x7F
    if top & 0x40:
        top ^= 0x7F
    scale = 3 if top >= 16 else 2 if top >= 4 else 1 if top >= 1 else 0
    mant = (v >> (2 * scale)) & 0x3FFF
    return mant | (scale << 14)


def dm_unpack(word, g=0):
    m = word & 0x3FFF
    sh = (word >> 14) & 3
    sm = m - 0x4000 if m & 0x2000 else m          # sign-extend from bit 13
    return (sm << 18) >> (18 - 2 * sh + g)


class Engine:
    """One SC-55 mk1 PCM ASIC, reset to its power-on state."""

    def __init__(self, wave=None, mk1=True):
        # wave: bytes-like flat image, indexed by the emitted fetch address
        self.wave = wave
        self.mk1 = mk1
        self.reset()

    def red32(self, v):
        """TVF node reduction: 20 bits on the mk1, full width on the mk2.

        mk2-deltas.md S3.1 — the only datapath difference inside the filter.
        """
        if self.mk1:
            v &= M20
            return v - 0x100000 if v & 0x80000 else v
        return sxw(v)

    # -- reset ------------------------------------------------------------
    def reset(self):
        self.rf20 = [[0] * 8 for _ in range(32)]
        self.rf16 = [[0] * 16 for _ in range(32)]
        self.keyen_pend = 0
        self.keyen_comm = 0
        self.upd = False
        self.irqslot = 0
        self.irq = False
        self.wrl = 0
        self.rdl = 0
        self.slotsel = 0
        self.slotcfg = 0
        self.cfg_offset = 0
        self.cfg_dither = 0
        self.cfg_trunc = 0
        self.cfg_ovs = False
        self.peek_addr = 0
        self.peek_byte = 0
        self.rot = 0                       # 14-bit; also the envelope ECNT
        self.pass_count = 0
        self.sum_l = 0
        self.sum_r = 0
        self.bus0 = 0
        self.bus1 = 0
        self.dmem = [0] * 16384
        self.frames = []
        self.irq_rises = 0

    # -- wave memory ------------------------------------------------------
    def wave_read(self, a):
        """A is the 24-bit {HIADR, SPTR} address; regmap.md S2.2 bank decode.

        The bank decode is the same on both revisions; the packing is not —
        the mk1 drops offset bit 20, the mk2 keeps it, which is what makes
        bank 0 a 2 MiB device (mk2-deltas.md S4.1).
        """
        a &= 0xFFFFFF
        bank = (a >> 21) & 7 if (self.slotcfg >> 5) & 1 else (a >> 19) & 7
        if bank >= 3:
            return 0                       # no window: reads as 0x00
        if self.wave is None:
            return 0
        idx = ((bank << 20) | (a & 0xFFFFF)) if self.mk1 else \
              ((bank << 21) | (a & 0x1FFFFF))
        return self.wave[idx] if idx < len(self.wave) else 0

    # -- host bus ---------------------------------------------------------
    def status(self):
        return (0x20 if self.upd else 0) | (self.irqslot & 0x1F)

    def host_write(self, a, d):
        a &= 0x3F
        d &= 0xFF
        if a <= 0x03:                                   # KEYEN, regmap S2.1
            sh = (3 - a) * 8
            if a == 0:
                self.keyen_pend = (self.keyen_pend & 0x00FFFFFF) | ((d & 0x0F) << 24)
            else:
                self.keyen_pend = (self.keyen_pend & ~(0xFF << sh) & 0x0FFFFFFF) | (d << sh)
            self.upd = True
            return
        if _is_w20(a):
            idx = W20_BASE_TO_IDX[a & 0xFC]
            off = a & 3
            if off == 0:
                return                                  # inert, latch untouched
            if off == 1:
                self.wrl = (self.wrl & 0x0FFFF) | ((d & 0x0F) << 16)
            elif off == 2:
                self.wrl = (self.wrl & 0xF00FF) | (d << 8)
            else:
                self.wrl = (self.wrl & 0xFFF00) | d
                # a host write delivers an unsigned 20-bit word (D1-W4)
                self.rf20[self.slotsel][idx] = self.wrl & M20
            return
        if _is_w16(a):
            idx = W16_BASE_TO_IDX[a & 0xFE]
            if a & 1:
                self.wrl = (self.wrl & 0xFFF00) | d
                self.rf16[self.slotsel][idx] = self.wrl & 0xFFFF
            else:
                self.wrl = (self.wrl & 0xF00FF) | (d << 8)
            return
        if a == 0x21:
            self.peek_addr = (self.peek_addr & 0x00FFFF) | (d << 16)
        elif a == 0x22:
            self.peek_addr = (self.peek_addr & 0xFF00FF) | (d << 8)
        elif a == 0x23:
            self.peek_addr = (self.peek_addr & 0xFFFF00) | d
            self.peek_byte = self.wave_read(self.peek_addr)
        elif a == 0x3C:
            self.write_daccfg(d)
        elif a == 0x3D:
            self.slotcfg = d
        elif a == 0x3E:
            self.slotsel = d & 0x1F
        # 0x20, 0x38..0x3B, 0x3F: accepted and discarded

    def host_read(self, a):
        a &= 0x3F
        if a <= 0x03:                                   # commit the key mask
            self.keyen_comm = self.keyen_pend
            self.upd = False
            return 0
        if _is_w20(a):
            if (a & 3) == 1:                            # byte 1 loads RDL
                self.rdl = self.rf20[self.slotsel][W20_BASE_TO_IDX[a & 0xFC]] & M20
            return 0
        if _is_w16(a):
            if (a & 1) == 0:                            # even address loads RDL
                self.rdl = self.rf16[self.slotsel][W16_BASE_TO_IDX[a & 0xFE]] & 0xFFFF
            return 0
        if a == 0x39:
            return (self.rdl >> 16) & 0x0F
        if a == 0x3A:
            return (self.rdl >> 8) & 0xFF
        if a == 0x3B:
            return self.rdl & 0xFF
        if a == 0x3C:
            return self.status()                        # does NOT acknowledge
        if a == 0x3E:
            st = self.status()
            self.irq = False                            # acknowledging read
            return st
        if a == 0x3F:
            return self.peek_byte
        return 0

    def write_daccfg(self, b):
        """regmap.md S2.3 / math-mixer.md S6.1, with quirks.md Q57's stickiness."""
        wide = (b & 0x30) != 0
        if wide:
            dith = (0, 3, 7, 15)[(b >> 2) & 3]
            off = (0, 0x100, 0x400, 0)[b & 3]
            tmask = 15
        else:
            dith = (0, 0, 1, 3)[(b >> 2) & 3]
            off = (0, 0x40, 0x100, 0)[b & 3]
            tmask = 3
        if (b & 0x80) == 0:
            tmask = 0
        if (b & 0x30) == 0x30:
            off |= 0x1000
        # The DC offset and the oversampling flag are only ever set (Q57); the
        # truncation mask and the dither width are re-assigned.
        self.cfg_offset |= off
        self.cfg_ovs = self.cfg_ovs or ((b & 0x40) != 0)
        self.cfg_trunc = tmask
        if ((b >> 2) & 3) != 0:            # sub-code 0 holds (math-mixer S6.3)
            self.cfg_dither = dith

    # ==================================================================
    # service pass
    # ==================================================================
    def tick(self):
        first = (self.pass_count == 0)
        N = (self.slotcfg & 0x1F) + 1

        self.output_stage()

        # rotation / envelope counter (math-effects S4.1, math-envelope S2)
        if first:
            self.rot = (self.rf16[31][8] - 1) & 0x3FFF
        else:
            self.rot = (self.rot - 1) & 0x3FFF

        self.depth_pair()
        self.intake(1)
        self.env_global(first)
        self.intake(0)

        # accumulators cleared before the first voice slot (math-mixer S4.1.1)
        self.rf20[31][1] = sx32(0)
        self.rf20[31][3] = sx32(0)
        self.bus0 = 0
        self.bus1 = 0

        for s in range(N):
            last = (s == N - 1)
            p = 31 if last else s + 1
            # At the last slot the accumulation result goes to the hold
            # registers instead of back into the file, so ACC_L/ACC_R keep the
            # second-to-last partial sum (math-mixer.md S4.4.2).  This also
            # keeps the sum clear of slot 31's own voice write-back at N = 32.
            self._last = last
            self.effect_return(p)
            self.effect_group(p, first)
            self.voice(s, first)

        if not first:
            self.rf16[31][7] |= 0x20              # slot 31 RUN forced set
        self.pass_count += 1

    # -- output stage (math-mixer.md S7) ----------------------------------
    def output_stage(self):
        off, dith, tmask = self.cfg_offset, self.cfg_dither, self.cfg_trunc
        acc_l = add20(self.sum_l, self.rf20[30][0], 0)
        acc_r = add20(self.sum_r, self.rf20[30][1], 0)

        lfsr = self.lfsr_step(self.rf16[30][10])
        self.rf16[30][10] = lfsr
        n = off | (lfsr & dith)
        mix_l = add20(acc_l, n, 0)
        mix_r = add20(acc_r, n, 0)
        res_l = acc_l & tmask
        res_r = acc_r & tmask
        self.rf20[30][0] = sx32(res_l)
        self.rf20[30][1] = sx32(res_r)
        self.emit(mix_l, mix_r, tmask)

        lfsr2 = self.lfsr_step(lfsr)
        acc_l2 = add20(acc_l, res_l, 0)
        acc_r2 = add20(acc_r, res_r, 0)
        n2 = off | (lfsr2 & dith)
        mix2_l = add20(acc_l2, n2, 0)
        mix2_r = add20(acc_r2, n2, 0)
        if self.cfg_ovs:
            self.rf20[30][0] = sx32(acc_l2 & tmask)
            self.rf20[30][1] = sx32(acc_r2 & tmask)
            self.rf16[30][10] = lfsr2
            self.emit(mix2_l, mix2_r, tmask)

        self.rf20[30][2] = sx32(mix_l)
        self.rf20[30][3] = sx32(mix2_l)
        self.rf20[30][4] = sx32(mix_r)
        self.rf20[30][5] = sx32(mix2_r)

    @staticmethod
    def lfsr_step(v):
        xr = (v ^ (v >> 1) ^ (v >> 7) ^ (v >> 12)) & 1
        return ((v >> 1) | (xr << 15)) & 0xFFFF

    def emit(self, ml, mr, tmask):
        self.frames.append((sx20(ml & ~tmask) << 12, sx20(mr & ~tmask) << 12))

    # -- effect engine ----------------------------------------------------
    def depth_pair(self):
        """math-effects.md S7.2 / regmap.md S4.3.  Note the stale-word case."""
        p = self.rf16[31][8] & 0xFFFF
        d = (0x4000 - p) & 0xFFFF
        if p & 0x8000:
            self.rf16[31][9] = p & 0x7FFF
        else:
            self.rf16[31][10] = p & 0x7FFF
        if d & 0x8000:
            self.rf16[31][10] = d & 0x7FFF
        else:
            self.rf16[31][9] = d & 0x7FFF

    def intake(self, b):
        """math-mixer.md S5.2 — one-pole into the effect input node."""
        k = self.rf16[30][1] if b == 0 else self.rf16[31][1]
        node = self.rf20[29][b]
        bus = self.bus0 if b == 0 else self.bus1
        f = (sx20(node) * s8(k >> 8)) >> 5
        g = (sx20(bus) * s8(k & 0xFF)) >> 5
        self.rf20[29][b] = sx32(add20(f >> 1, g >> 1, (f & 1) | (g & 1)))

    def dm_a(self, base, lead=0):
        return (base + self.rot + lead) & 0x3FFF

    def dm_rd(self, base, g=0, lead=0):
        return dm_unpack(self.dmem[self.dm_a(base, lead)], g)

    def dm_wr(self, base, v):
        self.dmem[self.dm_a(base)] = dm_pack(v)

    def diffuser(self, u, kd, rbase):
        """math-effects.md S6.1 — one all-pass diffuser stage."""
        s_h = self.dm_rd(rbase, g=1)
        s = self.dm_rd(rbase, g=0)
        f = s_h if (kd & 0x30) != 0 else 0
        z = sub20(u, f)
        m = (sx20(z) * s8(kd & 0xFF)) >> 5
        y = add20(m >> 1, s, m & 1)
        return z, y

    def tank_a(self, side):
        """math-effects.md S6.4 section A."""
        kt = self.rf16[30][6]
        if side == 0:
            di, xi = (28, 2), (28, 3)
        else:
            di, xi = (28, 4), (28, 5)
        d = self.rf20[di[0]][di[1]]
        x = self.rf20[xi[0]][xi[1]]
        m1 = (sx20(d) * s8(kt >> 8)) >> 5
        z = add20(x, m1 >> 1, m1 & 1)
        self.rf20[xi[0]][xi[1]] = z
        m2 = (sx20(z) * s8(kt & 0xFF)) >> 5
        self.rf20[di[0]][di[1]] = add20(d, m2 >> 1, m2 & 1)

    def tank_b(self, side):
        """math-effects.md S6.4 section B."""
        kt = self.rf16[30][6]
        if side == 0:
            vi, sbase, yi = (28, 1), self.rf16[28][8], (29, 5)
        else:
            vi, sbase, yi = (29, 4), self.rf16[29][4], (28, 0)
        v = self.rf20[vi[0]][vi[1]]
        s = self.dm_rd(sbase)
        m1 = (sx20(v) * s8(kt >> 8)) >> 5
        z = add20(m1 >> 1, s, m1 & 1)
        self.rf20[vi[0]][vi[1]] = z
        m2 = (sx20(z) * s8(kt & 0xFF)) >> 5
        self.rf20[yi[0]][yi[1]] = add20(m2 >> 1, v, m2 & 1)

    def damping(self, side):
        """math-effects.md S6.3."""
        if side == 0:
            k, base, st = self.rf16[30][7], self.rf16[29][0], (29, 2)
        else:
            k, base, st = self.rf16[30][8], self.rf16[29][8], (29, 3)
        s = self.dm_rd(base)
        f = (sx20(self.rf20[st[0]][st[1]]) * s8(k >> 8)) >> 5
        g = (sx20(s) * s8(k & 0xFF)) >> 5
        self.rf20[st[0]][st[1]] = add20(f >> 1, g >> 1, (f & 1) | (g & 1))

    def mod_tap(self, which):
        """math-effects.md S6.7 — linear interpolation between adjacent cells."""
        if which == 0:
            s = self.dm_rd(self.rf16[29][10])
            lead = self._lead0
            a = s8(self.rf16[31][9] >> 8)
            dst = (29, 5)
        else:
            s = self.dm_rd(self.rf16[29][11])
            lead = self._lead1
            a = s8(self.rf16[31][10] >> 8)
            dst = (28, 1)
        m1 = (sx20(s) * a) >> 5
        m2 = (sx20(lead) * a) >> 5
        t = sub20(s, m1 >> 1)
        self.rf20[dst[0]][dst[1]] = add20(t, m2 >> 1, m2 & 1)

    def effect_group(self, p, first):
        b28, b29 = self.rf16[28], self.rf16[29]
        r20 = self.rf20
        if p == 1:
            u = (sx20(r20[29][0]) * s8(self.rf16[30][4] >> 8)) >> 6
            z, y = self.diffuser(u, self.rf16[30][4], b28[1])
            r20[29][4] = sx32(z)
            r20[28][3] = sx32(y)
        elif p == 2:
            z, y = self.diffuser(r20[28][3], self.rf16[30][4], b28[2])
            r20[29][5] = sx32(z)
            r20[28][3] = sx32(y)
        elif p == 3:
            z, y = self.diffuser(r20[28][3], self.rf16[30][4], b28[3])
            r20[28][0] = sx32(z)
            r20[28][3] = sx32(y)
            r20[28][2] = sx32(self.dm_rd(b28[5]))
        elif p == 4:
            z, y = self.diffuser(r20[28][3], self.rf16[30][5], b28[4])
            r20[28][1] = sx32(z)
            r20[28][3] = sx32(y)
            r20[28][4] = sx32(self.dm_rd(b29[1]))
        elif p == 5:
            self.damping(0)
            self.dm_wr(b28[0], r20[29][4])
        elif p == 6:
            self.damping(1)
            self.dm_wr(b28[1], r20[29][5])
            self.dm_wr(b28[2], r20[28][0])
        elif p == 7:
            x = r20[28][3]
            g = s8(self.rf16[30][9] >> 8)
            ml = (sx20(r20[29][2]) * g) >> 5
            mr = (sx20(r20[29][3]) * g) >> 5
            r20[28][3] = sx32(add20(x, ml >> 1, ml & 1))
            r20[28][5] = sx32(add20(x, mr >> 1, mr & 1))
            self.dm_wr(b28[3], r20[28][1])
        elif p == 8:
            self.tank_a(0)
            r20[28][1] = sx32(self.dm_rd(b28[9]))
        elif p == 9:
            self.tank_a(1)
            r20[29][4] = sx32(self.dm_rd(b29[5]))
        elif p == 10:
            self.tank_b(0)
            self.dm_wr(b28[4], r20[28][3])
        elif p == 11:
            self.tank_b(1)
            self.dm_wr(b28[5], r20[28][2])
            self.dm_wr(b29[0], r20[28][5])
        elif p == 12:
            r20[28][5] = sx32(self.dm_rd(b28[6]))
        elif p == 13:
            r20[28][5] = sx32(add20(r20[28][5], self.dm_rd(b28[10]), 0))
            r20[28][2] = sx32(self.dm_rd(b29[2]))
        elif p == 14:
            t = r20[28][2]
            r20[28][5] = sx32(add20(add20(self.dm_rd(b29[6]), t, 0), r20[28][5], 0))
            r20[28][2] = sx32(self.dm_rd(b28[7]))
        elif p == 15:
            r20[28][2] = sx32(add20(r20[28][2], self.dm_rd(b28[11]), 0))
            r20[28][3] = sx32(self.dm_rd(b29[3]))
        elif p == 16:
            u = r20[28][3]
            r20[28][2] = sx32(add20(add20(self.dm_rd(b29[7]), r20[28][2], 0), u, 0))
            self.dm_wr(b29[1], r20[28][4])
            self.dm_wr(b28[8], r20[28][1])
        elif p == 17:
            self._lead0 = self.dm_rd(b29[10], lead=1)
            self.dm_wr(b28[9], r20[29][5])
        elif p == 18:
            self._lead1 = self.dm_rd(b29[11], lead=1)
        elif p == 19:
            self.mod_tap(0)
            self.dm_wr(b29[4], r20[29][4])
        elif p == 20:
            self.mod_tap(1)
            self.dm_wr(b29[5], r20[28][0])
            self.dm_wr(b29[9], r20[29][1])
        elif p == 31:
            self.mod_sweep(first)

    RETURN_TAPS = {
        17: ((28, 5), (30, 2), 'L', 1),
        18: ((28, 2), (30, 3), 'R', 1),
        21: ((29, 5), (31, 2), 'L', 0),
        22: ((29, 5), (31, 3), 'R', 1),
        23: ((28, 1), (31, 4), 'L', 0),
        31: ((28, 1), (31, 5), 'R', 1),
    }

    def acc_add(self, side, val, c):
        """Effect-return injection: always lands in ACC_L/ACC_R itself."""
        i = 1 if side == 0 else 3
        self.rf20[31][i] = sx32(add20(self.rf20[31][i], val, c))

    def effect_return(self, p):
        tap = self.RETURN_TAPS.get(p)
        if tap is None:
            return
        node, coefw, dest, busdst = tap
        t = self.rf20[node[0]][node[1]]
        coeff = self.rf16[coefw[0]][coefw[1]]
        r_main = (sx20(t) * s8(coeff >> 8)) >> 5
        r_bus = (sx20(t) * s8(coeff & 0xFF)) >> 5
        self.acc_add(0 if dest == 'L' else 1, r_main >> 1, r_main & 1)
        if busdst == 0:
            self.bus0 = add20(self.bus0, r_bus >> 1, r_bus & 1)
        else:
            self.bus1 = add20(self.bus1, r_bus >> 1, r_bus & 1)

    def mod_sweep(self, first):
        """math-pitch.md S12 / math-effects.md S7.1."""
        vcfg = self.rf16[31][7]
        run = (vcfg >> 5) & 1
        active = run
        phase = self.rf16[31][8]
        psrc = vcfg & 0x1F
        total = (phase & 0x3FFF) + self.rf16[psrc][0]
        frac = total & 0x3FFF
        steps = (total >> 14) & 7
        sptr = self.rf20[31][4] & M20
        sloop = self.rf20[31][2] & M20
        sstop = self.rf20[31][0] & M20
        ppdir = (phase >> 15) & 1
        a1, d1 = step_addr(sptr, ppdir, sloop, sstop,
                           (vcfg >> 6) & 1, (vcfg >> 7) & 1)
        if steps >= 1:
            a_next, d_next = a1, d1
        else:
            a_next, d_next = sptr, ppdir
        if not first:
            if active:
                self.rf20[31][4] = sx32(a_next)
            self.rf16[31][8] = (d_next << 15) | (phase & 0x4000) | frac
        sptr = self.rf20[31][4] & M20
        self.rf16[29][10] = (sstop - (sptr - sloop)) & 0xFFFF
        self.rf16[29][11] = sptr & 0xFFFF

    # -- envelope generator (math-envelope.md S4) --------------------------
    ENV_CLASS = {12: (5, 0x3), 13: (7, 0xF), 14: (9, 0x3F), 15: (11, 0x7F)}

    def env_step(self, cmd, lvl, active, inst, first):
        """Returns (new_lvl, gain).  gain is meaningless for instance 2."""
        tgt = (cmd >> 8) & 0xFF
        spd = cmd & 0xFF
        exp = (spd >> 4) & 0xF
        man = spd & 0xF

        if exp >= 12:
            msb, mask = self.ENV_CLASS[exp]
            wen = (self.rot & mask) == 0
        else:
            msb, wen = 3, True
        if not active:
            wen = True                     # forced true while silent (S4.3)

        dth = 0
        for i in range(4):
            dth |= ((self.rot >> (msb - i)) & 1) << i

        lvl &= 0x7FFF                      # bit 15 cleared every tick (S4.1)
        gated = (inst != 2) or active
        base = (lvl << 4) if gated else 0
        err = sx20((tgt << 11) - base)
        n = 1 if err < 0 else 0

        if first or exp >= 11:             # first tick forces approach (S8)
            s = (10 - man) & 0xF
            a = base + dth + (err >> s)
            ovr = 0
        else:
            s = 10 - max(exp, 1)
            mag = (man << 9) | (0x2000 if exp != 0 else 0)
            stepv = -(mag + 64) if n else mag
            a = (stepv >> s) + (((lvl << 4) + dth) if gated else 0)
        a = sx20(a)
        q = a >> 4                          # s16
        if not (first or exp >= 11):
            err2 = sx20((tgt << 11) - ((q << 4) & M20))
            ovr = 1 if ((1 if err2 < 0 else 0) != n) else 0

        qu = q & 0xFFFF
        new = lvl
        if wen and not first:
            new = (tgt << 7) if ovr else (qu & 0x7FFF)
        if inst == 1:
            gain = (tgt << 7) if ovr else (qu & 0x7FFE)
        else:
            gain = qu & 0x7FFE
        return new, gain

    def env_global(self, first):
        """math-effects.md S6.6 — the swept recirculation gain."""
        active = (self.rf16[31][7] >> 5) & 1
        new, _ = self.env_step(self.rf16[30][0], self.rf16[30][9],
                               active, 0, first)
        self.rf16[30][9] = new

    # -- one voice slot ----------------------------------------------------
    def voice(self, s, first):
        r20 = self.rf20[s]
        r16 = self.rf16[s]
        sptr, sloop, sstop = r20[4] & M20, r20[2] & M20, r20[0] & M20
        sref = r20[5] & M20
        flp, fbp = sxw(r20[3]), sxw(r20[1])   # wide on the mk2
        pan, fxsend = r16[1], r16[2]
        vctl, vcfg, phase = r16[6], r16[7], r16[8]
        lev = [r16[9], r16[10], r16[11]]
        cmd = [r16[3], r16[4], r16[5]]

        key = 1 if (s < 28 and ((self.keyen_comm & self.keyen_pend) >> s) & 1) else 0
        run = (vcfg >> 5) & 1
        active = key & run
        kon = key & (1 - run)

        nib = (vcfg >> 12) & 0xF
        hiadr = (vcfg >> 8) & 0xF
        dirb = (vcfg >> 7) & 1
        loopmode = (vcfg >> 6) & 1
        psrc = vcfg & 0x1F
        ppdir = (phase >> 15) & 1
        irqlat = (phase >> 14) & 1

        # ---- phase (S5.2) ----
        r = (phase >> 7) & 0x7F
        total = (phase & 0x3FFF) + self.rf16[psrc][0]
        steps = (total >> 14) & 7
        frac = total & 0x3FFF

        # ---- exponent prefetch (S6.3) ----
        tgt = sloop if ppdir else sstop
        bcmp = 1 if (tgt >> 4) == (sptr >> 4) else 0
        na = sloop if ((not loopmode) and bcmp) else sptr
        n4 = (na >> 4) & 1
        x2 = n4 ^ dirb
        chk = x2 & active
        x1 = ppdir ^ (1 - bcmp)
        if loopmode:
            nadd = chk & x1
            nsub = (1 - x1) & active & (1 - x2)
        else:
            nadd = (1 - bcmp) & chk
            nsub = 0
        delta = nadd - nsub
        nb = ((na >> 5) - delta if dirb else (na >> 5) + delta) & M20
        byte = self.wave_read((hiadr << 20) | nb)
        nsel = n4 ^ ((loopmode | (1 - bcmp)) & run)
        xnew = (byte >> 4) & 0xF if nsel else byte & 0xF

        # ---- four-step walk (S7.4) ----
        a_k, d_k = sptr, ppdir
        samp = [0] * 4
        blk = [0] * 5
        a_next, d_next, leftblk = sptr, ppdir, 0
        for k in range(5):
            if k < 4:
                b = self.wave_read((hiadr << 20) | a_k)
                samp[k] = b - 256 if b & 0x80 else b
            blk[k] = 1 if (a_k >> 4) == (sptr >> 4) else 0
            if k == 0 or steps >= k:
                a_next = a_k
                leftblk = 1 - blk[k]
                if k < 4:
                    d_next = d_k
            if k < 4:
                a_k, d_k = step_addr(a_k, d_k, sloop, sstop, loopmode, dirb)

        # ---- end-of-wave flag (S7.6) ----
        if kon:
            ef = ((tgt + sloop) >> 20) & 1
        else:
            ef = ((sptr + ((-sloop) & M20)) >> 20) & 1
        ef ^= dirb

        # ---- delta decode (S8) and interpolation (S9) ----
        sh = [0] * 4
        tvals = [0] * 4
        acc = sref
        for k in range(4):
            e = nib if blk[k] else xnew
            sh[k] = (10 - e) & 0xF
            tvals[k] = (samp[k] << 11) >> sh[k]
            if steps >= k + 1:
                acc = add20(acc, tvals[k] >> 1, tvals[k] & 1)
        sref_new = acc

        y = sref
        for k in range(3):
            u = (sx20(INTERP_LUT[k][r] << 6) * samp[k]) >> 8
            v = (u * 2) >> sh[k]
            y = add20(y, v >> 1, v & 1)

        # ---- filter (math-filter.md S5) ----
        lev2 = lev[2]
        fc_h = s8(lev2 >> 8)
        fc_l = (lev2 >> 1) & 0x7F
        fcoef = (vctl >> 8) & 0x7F
        tap = (vctl >> 1) & 1
        r = self.red32
        phi = r(fbp) * fc_h
        plo = r(fbp) * fc_l
        pq = r(fbp) * fcoef
        t = r(r(flp) + r(phi >> 6) + ((phi >> 5) & 1))
        flp_new = r(t + r(plo >> 13) + ((plo >> 12) & 1))
        dnode = r(flp_new + r(pq >> 6) + ((pq >> 5) & 1))
        fdif = r(sx20(y) - dnode)              # XIN reduced on both (D1-W5)
        qhi = r(fdif) * fc_h
        qlo = r(fdif) * fc_l
        uu = r(r(fbp) + r(qhi >> 6) + ((qhi >> 5) & 1))
        fbp_new = r(uu + r(qlo >> 13) + ((qlo >> 12) & 1))
        yf = (fdif if tap else flp_new) & M20  # the tap is 20 bits (D1-W6)

        # ---- envelopes (evaluated after the filter, math-filter.md S1) ----
        nl = [0, 0, 0]
        gain = [0, 0, 0]
        for i in range(3):
            nl[i], gain[i] = self.env_step(cmd[i], lev[i], active, i, first)

        # ---- TVA (math-envelope.md S7) ----
        x1v = tva(yf, gain[0])
        x2v = tva(x1v, gain[1])

        # ---- pan / sends / accumulate (math-mixer.md S3-S5) ----
        if active:
            cl, cr = s8(pan >> 8), s8(pan & 0xFF)
            c0, c1 = s8(fxsend >> 8), s8(fxsend & 0xFF)
        else:
            cl = cr = c0 = c1 = 0
        sl = sx20(x2v) * cl
        sr = sx20(x2v) * cr
        d0 = (sx20(x2v) * c0) >> 5
        d1 = (sx20(x2v) * c1) >> 5
        # The last slot's voice accumulation is what hands off to the hold
        # pair; ACC_L/ACC_R keep the second-to-last partial sum
        # (math-mixer.md S4.4.2).
        if self._last:
            self.sum_l = add20(self.rf20[31][1], sl >> 6, (sl >> 5) & 1)
            self.sum_r = add20(self.rf20[31][3], sr >> 6, (sr >> 5) & 1)
        else:
            self.rf20[31][1] = sx32(add20(self.rf20[31][1], sl >> 6, (sl >> 5) & 1))
            self.rf20[31][3] = sx32(add20(self.rf20[31][3], sr >> 6, (sr >> 5) & 1))
        self.bus0 = add20(self.bus0, d0 >> 1, d0 & 1)
        self.bus1 = add20(self.bus1, d1 >> 1, d1 & 1)

        # ---- write-back ----
        r20[5] = sx32(sref_new)              # SREF is written unconditionally
        r20[3] = flp_new & 0xFFFFFFFF        # wide on the mk2 (D1-W3)
        r20[1] = fbp_new & 0xFFFFFFFF
        for i in range(3):
            self.rf16[s][9 + i] = nl[i]

        # The line asserts even on the suppressed first pass; only the IRQLAT
        # bit, which lives in the PHASE word, misses its write-back there.
        raise_irq = bool(active and (vctl & 1) and not irqlat
                         and not self.irq and ef)
        if not first:
            if active:
                r20[4] = sx32(a_next)
            phase = (d_next << 15) | (irqlat << 14) | frac
            if raise_irq:
                phase |= 0x4000
            r16[8] = phase
            if key:
                r16[7] = ((xnew if (leftblk or kon) else nib) << 12) | \
                         (vcfg & 0x0FC0) | 0x20 | psrc
        if raise_irq:
            self.irq = True
            self.irq_rises += 1
            self.irqslot = s

        # ---- inactive-voice clear (regmap.md S3.9, quirks.md Q16) ----
        if not active:
            self.rf16[s][8] = 0
            self.rf16[s][9] = 0
            self.rf16[s][10] = 0
            if not first:                    # the 20-bit clears are suppressed
                r20[5] = 0                   # on the first pass out of reset
                r20[3] = 0
                r20[1] = 0


def step_addr(a, ppdir, sloop, sstop, loopmode, dirb):
    """One counter step (math-pitch.md S7.3)."""
    tgt = sloop if ppdir else sstop
    hit = 1 if tgt == a else 0
    base = sloop if ((not loopmode) and hit) else a
    inc = ((1 - hit) & (1 - loopmode)) | ((1 - hit) & loopmode & (1 - ppdir))
    dec = (1 - hit) & loopmode & ppdir
    delta = inc - dec
    a2 = (base - delta if dirb else base + delta) & M20
    pp2 = loopmode & (ppdir ^ hit)
    return a2, pp2


def tva(x, gain):
    """math-envelope.md S7 — one amplitude stage."""
    ph = sx20(x) * ((gain >> 8) & 0x7F)
    pl = sx20(x) * ((gain >> 1) & 0x7F)
    return (sx20(ph >> 6) + sx20(pl >> 13) + (((ph >> 5) & 1) | ((pl >> 12) & 1))) & M20

// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler

#pragma once
// ===========================================================================
// The external-bus map: what lies OUTSIDE the CPU+devices boundary, and where
// each external address lands.
//
// This is the harness's model of the world the module talks to, and it is the
// normative statement of ../port-contract.md 3. It is a separate header so
// that it can be compiled on its own and checked, address by address, against
// the recorded corpus.
//
// The module asserts an external cycle for exactly the addresses XB_CLASS
// names, and for no others: everything else -- the internal RAM, the register
// field, the glue registers the part answers itself, and every address in the
// decode that reads 0xFF or 0x00 -- is served inside.
// ===========================================================================

#include <cstdint>

enum XbClass
{
    XB_NONE = -1,   // not an external address: the module answers it itself
    XB_PROG = 0,    // program store, 32 KiB, read-only
    XB_EXT  = 1,    // extension store, read-only
    XB_WORK = 2,    // work memory, 32 KiB
    XB_SND  = 3,    // the sound-generation block's register window
    XB_CMP  = 4,    // the companion processor's register window [mk2]
    XB_DSP  = 5,    // the two display data registers, write-only
};

// The extension store as the instrument deploys it: 256 KiB on the first
// generation and 512 KiB on the second. The eight windows fold within it.
static inline uint32_t xb_ext_mask(bool mk2) { return mk2 ? 0x7FFFFu : 0x3FFFFu; }

// The eight pages that reach the extension store, and the offset each shows.
// A page not listed reaches no external address.
static inline int32_t xb_ext_base(uint32_t page)
{
    static const int32_t T[16] = {-1, 0x10000, 0x20000, 0x30000, 0x00000,
                                  -1, -1, -1, 0x40000, 0x50000, -1, -1,
                                  -1, -1, 0x60000, 0x70000};
    return T[page & 0xF];
}

// Classify a 24-bit address. `off` receives the offset inside the region.
static inline XbClass xb_classify(uint32_t addr, bool mk2, uint32_t& off)
{
    uint32_t page = (addr >> 16) & 0xF;
    uint32_t a = addr & 0xFFFF;
    off = 0;
    if (page == 0)
    {
        if (a < 0x8000)  { off = a; return XB_PROG; }
        if (a < 0xE000)  { off = a - 0x8000; return XB_WORK; }
        if (!mk2)
        {
            if (a < 0xE040) { off = a & 0x3F; return XB_SND; }
            if (a == 0xF104 || a == 0xF105) { off = a & 1; return XB_DSP; }
            return XB_NONE;
        }
        if (a < 0xE400) { off = a & 0x3F; return XB_SND; }
        if (a == 0xE404 || a == 0xE405) { off = a & 1; return XB_DSP; }
        if (a >= 0xEC00 && a < 0xF000) { off = a & 0xFF; return XB_CMP; }
        return XB_NONE;
    }
    int32_t eb = xb_ext_base(page);
    if (eb >= 0) { off = ((uint32_t)eb + a) & xb_ext_mask(mk2); return XB_EXT; }
    if (!mk2 && page == 5) { off = a & 0x7FFF; return XB_WORK; }
    if (mk2 && (page == 10 || page == 11)) { off = a & 0x7FFF; return XB_WORK; }
    return XB_NONE;
}

// The external addresses whose WRITE the part discards inside. The module must
// not issue an external write cycle for one of these.
static inline bool xb_readonly(uint32_t addr, bool mk2)
{
    uint32_t page = (addr >> 16) & 0xF;
    uint32_t a = addr & 0xFFFF;
    if (page == 0)  return a < 0x8000;
    if (page == 5)  return mk2;          // work memory on the first generation
    if (page == 10) return !mk2;         // work memory on the second
    if (page == 11) return true;         // read-only on the second, dead on the first
    return true;                         // the extension store
}

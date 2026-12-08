// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler
//
// The ROM descramble routine (depermute) comes from the source code of
// Nuked-SC55, https://github.com/jcmoyer/Nuked-SC55:
//   Copyright (C) 2021, 2024 nukeykt
//   Copyright (C) 2024-2026 J.C. Moyer
//
// This program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public License
// as published by the Free Software Foundation; either version 2
// of the License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.

// =============================================================================
// sim_main.cpp — vector replay driver for the PCM engine port contract.
//
// Drives every pin of the module described in ../port-contract.md, serves its
// external wave-memory fetch port, replays a JSONL vector corpus and reports
// pass/fail per case. Self-contained: no dependencies beyond Verilator's
// runtime and the C++17 standard library — the JSON reader and the digest
// below are written for this file.
//
// Everything the driver observes comes from the pins: audio frames and bytes
// the host bus returned. It never reaches inside the device.
//
// Usage:  pcm_harness <vectors-dir-or-file> [options]
//   --wave <file>        flat wave image, indexed directly by the fetch address
//   --rom-dir <dir>      wave dumps to load and de-permute into that image
//   --rom-layout <l>     storage geometry behind --rom-dir: mk1 (default) or
//                        mk2, per the address packing of ../port-contract.md
//   --wave-out <file>    write the assembled wave image (the bytes the fetch
//                        port will serve, indexed by address) and exit
//   --wv-latency <n>     cycles of fetch latency to inject (default 0)
//   --max-cycles <n>     per-tick watchdog, in clk cycles (default 200000)
//   --allow-skip         exit 0 even if cases were skipped for want of an image
//   --stop-on-fail       stop at the first failing case
//   -v / --verbose       print every case, not only failures
//   -q / --quiet         summary line only
// Exit: 0 all passed, 1 failures or errors, 3 skips only, 2 usage/no input.
// =============================================================================

#include "Vpcm_engine.h"
#include "verilated.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cctype>
#include <cerrno>
#include <string>
#include <vector>
#include <map>
#include <algorithm>
#include <fstream>
#include <sstream>
#include <dirent.h>
#include <sys/stat.h>

// -----------------------------------------------------------------------------
// host-bus geometry (see ../regmap.md; repeated here so the harness stands alone)
// -----------------------------------------------------------------------------
static const uint8_t SEL_ADDR  = 0x3E;   // window select (write) / status+ack (read)
static const uint8_t STAT_ADDR = 0x3C;   // status without acknowledge (read)
static const uint8_t RDL[3]    = {0x39, 0x3A, 0x3B};  // read latch [19:16][15:8][7:0]
static const uint8_t R1_HI[6]  = {0x0D, 0x2D, 0x09, 0x29, 0x05, 0x25};

static inline uint8_t r2_hi(unsigned ix) {
    return (uint8_t)(ix < 8 ? (0x10 + 2 * ix) : (0x30 + 2 * (ix - 8)));
}

// -----------------------------------------------------------------------------
// SHA-256 (FIPS 180-4), used for the audio digest
// -----------------------------------------------------------------------------
struct Sha256 {
    uint32_t h[8];
    uint64_t len = 0;
    uint8_t  buf[64];
    size_t   n = 0;

    Sha256() {
        static const uint32_t iv[8] = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
                                       0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u};
        memcpy(h, iv, sizeof h);
    }
    static uint32_t ror(uint32_t x, int r) { return (x >> r) | (x << (32 - r)); }

    void block(const uint8_t* p) {
        static const uint32_t k[64] = {
            0x428a2f98u,0x71374491u,0xb5c0fbcfu,0xe9b5dba5u,0x3956c25bu,0x59f111f1u,
            0x923f82a4u,0xab1c5ed5u,0xd807aa98u,0x12835b01u,0x243185beu,0x550c7dc3u,
            0x72be5d74u,0x80deb1feu,0x9bdc06a7u,0xc19bf174u,0xe49b69c1u,0xefbe4786u,
            0x0fc19dc6u,0x240ca1ccu,0x2de92c6fu,0x4a7484aau,0x5cb0a9dcu,0x76f988dau,
            0x983e5152u,0xa831c66du,0xb00327c8u,0xbf597fc7u,0xc6e00bf3u,0xd5a79147u,
            0x06ca6351u,0x14292967u,0x27b70a85u,0x2e1b2138u,0x4d2c6dfcu,0x53380d13u,
            0x650a7354u,0x766a0abbu,0x81c2c92eu,0x92722c85u,0xa2bfe8a1u,0xa81a664bu,
            0xc24b8b70u,0xc76c51a3u,0xd192e819u,0xd6990624u,0xf40e3585u,0x106aa070u,
            0x19a4c116u,0x1e376c08u,0x2748774cu,0x34b0bcb5u,0x391c0cb3u,0x4ed8aa4au,
            0x5b9cca4fu,0x682e6ff3u,0x748f82eeu,0x78a5636fu,0x84c87814u,0x8cc70208u,
            0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u};
        uint32_t w[64];
        for (int i = 0; i < 16; i++)
            w[i] = ((uint32_t)p[4*i] << 24) | ((uint32_t)p[4*i+1] << 16) |
                   ((uint32_t)p[4*i+2] << 8) | (uint32_t)p[4*i+3];
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = ror(w[i-15],7) ^ ror(w[i-15],18) ^ (w[i-15] >> 3);
            uint32_t s1 = ror(w[i-2],17) ^ ror(w[i-2],19)  ^ (w[i-2] >> 10);
            w[i] = w[i-16] + s0 + w[i-7] + s1;
        }
        uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = ror(e,6) ^ ror(e,11) ^ ror(e,25);
            uint32_t ch = (e & f) ^ (~e & g);
            uint32_t t1 = hh + S1 + ch + k[i] + w[i];
            uint32_t S0 = ror(a,2) ^ ror(a,13) ^ ror(a,22);
            uint32_t mj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + mj;
            hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
        }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
    }
    void update(const uint8_t* p, size_t l) {
        len += l;
        while (l) {
            size_t take = std::min(l, sizeof(buf) - n);
            memcpy(buf + n, p, take);
            n += take; p += take; l -= take;
            if (n == 64) { block(buf); n = 0; }
        }
    }
    std::string hex() {
        uint64_t bits = len * 8;
        uint8_t pad = 0x80;
        update(&pad, 1);
        uint8_t z = 0;
        while (n != 56) update(&z, 1);
        uint8_t tail[8];
        for (int i = 0; i < 8; i++) tail[i] = (uint8_t)(bits >> (56 - 8*i));
        update(tail, 8);
        char out[65];
        for (int i = 0; i < 8; i++) snprintf(out + 8*i, 9, "%08x", h[i]);
        return std::string(out, 64);
    }
};

// -----------------------------------------------------------------------------
// minimal JSON value + parser (objects, arrays, strings, integers, bools, null)
// -----------------------------------------------------------------------------
struct JVal {
    enum Kind { NUL, BOOL, NUM, STR, ARR, OBJ } kind = NUL;
    bool        b    = false;
    bool        neg  = false;
    uint64_t    mag  = 0;
    std::string str;
    std::vector<JVal> arr;
    std::vector<std::pair<std::string, JVal>> obj;

    const JVal* find(const std::string& key) const {
        if (kind != OBJ) return nullptr;
        for (const auto& kv : obj) if (kv.first == key) return &kv.second;
        return nullptr;
    }
    int64_t  i64() const { return neg ? -(int64_t)mag : (int64_t)mag; }
    uint64_t u64() const { return neg ? (uint64_t)(-(int64_t)mag) : mag; }
};

struct JParser {
    const std::string& s;
    size_t i = 0;
    std::string err;
    explicit JParser(const std::string& t) : s(t) {}

    void ws() { while (i < s.size() && (s[i]==' '||s[i]=='\t'||s[i]=='\r'||s[i]=='\n')) i++; }
    bool fail(const std::string& m) { if (err.empty()) err = m; return false; }

    bool value(JVal& v) {
        ws();
        if (i >= s.size()) return fail("unexpected end of line");
        char c = s[i];
        if (c == '{') return object(v);
        if (c == '[') return array(v);
        if (c == '"') { v.kind = JVal::STR; return string(v.str); }
        if (!s.compare(i, 4, "true"))  { i += 4; v.kind = JVal::BOOL; v.b = true;  return true; }
        if (!s.compare(i, 5, "false")) { i += 5; v.kind = JVal::BOOL; v.b = false; return true; }
        if (!s.compare(i, 4, "null"))  { i += 4; v.kind = JVal::NUL;  return true; }
        return number(v);
    }
    bool object(JVal& v) {
        v.kind = JVal::OBJ; i++;
        ws();
        if (i < s.size() && s[i] == '}') { i++; return true; }
        for (;;) {
            ws();
            std::string k;
            if (i >= s.size() || s[i] != '"') return fail("object key expected");
            if (!string(k)) return false;
            ws();
            if (i >= s.size() || s[i] != ':') return fail("':' expected");
            i++;
            JVal child;
            if (!value(child)) return false;
            v.obj.emplace_back(k, child);
            ws();
            if (i < s.size() && s[i] == ',') { i++; continue; }
            if (i < s.size() && s[i] == '}') { i++; return true; }
            return fail("',' or '}' expected");
        }
    }
    bool array(JVal& v) {
        v.kind = JVal::ARR; i++;
        ws();
        if (i < s.size() && s[i] == ']') { i++; return true; }
        for (;;) {
            JVal child;
            if (!value(child)) return false;
            v.arr.push_back(child);
            ws();
            if (i < s.size() && s[i] == ',') { i++; continue; }
            if (i < s.size() && s[i] == ']') { i++; return true; }
            return fail("',' or ']' expected");
        }
    }
    bool string(std::string& out) {
        out.clear(); i++;
        while (i < s.size() && s[i] != '"') {
            if (s[i] == '\\' && i + 1 < s.size()) {
                i++;
                switch (s[i]) {
                    case 'n': out.push_back('\n'); break;
                    case 't': out.push_back('\t'); break;
                    case 'r': out.push_back('\r'); break;
                    case 'b': out.push_back('\b'); break;
                    case 'f': out.push_back('\f'); break;
                    case 'u': {
                        if (i + 4 >= s.size()) return fail("bad \\u escape");
                        unsigned cp = (unsigned)strtoul(s.substr(i + 1, 4).c_str(), nullptr, 16);
                        i += 4;
                        out.push_back(cp < 0x80 ? (char)cp : '?');
                        break;
                    }
                    default: out.push_back(s[i]);
                }
                i++;
            } else out.push_back(s[i++]);
        }
        if (i >= s.size()) return fail("unterminated string");
        i++;
        return true;
    }
    bool number(JVal& v) {
        size_t start = i;
        if (i < s.size() && (s[i] == '-' || s[i] == '+')) i++;
        bool hex = (i + 1 < s.size() && s[i] == '0' && (s[i+1] == 'x' || s[i+1] == 'X'));
        if (hex) i += 2;
        size_t digits = i;
        while (i < s.size()) {
            char c = s[i];
            if (hex ? isxdigit((unsigned char)c)
                    : (isdigit((unsigned char)c) || c=='.' || c=='e' || c=='E' ||
                       ((c=='+'||c=='-') && i>digits && (s[i-1]=='e'||s[i-1]=='E'))))
                i++;
            else break;
        }
        if (i == digits) return fail("number expected");
        std::string tok = s.substr(start, i - start);
        v.kind = JVal::NUM;
        v.neg = (tok[0] == '-');
        std::string body = (tok[0] == '-' || tok[0] == '+') ? tok.substr(1) : tok;
        if (!hex && (body.find('.') != std::string::npos ||
                     body.find('e') != std::string::npos || body.find('E') != std::string::npos)) {
            double d = strtod(body.c_str(), nullptr);
            v.mag = (uint64_t)(d < 0 ? -d : d);
        } else {
            v.mag = strtoull(hex ? body.c_str() + 2 : body.c_str(), nullptr, hex ? 16 : 10);
        }
        return true;
    }
};

static bool as_i64(const JVal& v, int64_t& out) {
    if (v.kind == JVal::NUM)  { out = v.i64(); return true; }
    if (v.kind == JVal::BOOL) { out = v.b ? 1 : 0; return true; }
    if (v.kind == JVal::STR) {
        const std::string& t = v.str;
        if (t.empty()) return false;
        bool minus = (t[0] == '-');
        const char* p = t.c_str() + (minus ? 1 : 0);
        int base = (strlen(p) > 2 && p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) ? 16 : 10;
        errno = 0;
        uint64_t m = strtoull(base == 16 ? p + 2 : p, nullptr, base);
        if (errno) return false;
        out = minus ? -(int64_t)m : (int64_t)m;
        return true;
    }
    return false;
}
static bool as_u64(const JVal& v, uint64_t& out) {
    int64_t s;
    if (!as_i64(v, s)) return false;
    out = (uint64_t)s;
    return true;
}

// -----------------------------------------------------------------------------
// wave memory server
// -----------------------------------------------------------------------------
// Contents when no image is supplied: a fully specified deterministic pattern,
// so an ad-hoc vector can touch wave memory without shipping an image.
//     x = a * 2654435761; x ^= x >> 15; x *= 2246822519; x ^= x >> 13; byte = x
static inline uint8_t wave_default(uint32_t a) {
    uint32_t x = a * 2654435761u;
    x ^= x >> 15;
    x *= 2246822519u;
    x ^= x >> 13;
    return (uint8_t)(x & 0xFFu);
}

struct WaveMem {
    std::vector<uint8_t> image;                 // empty => wave_default
    std::map<uint32_t, uint8_t> overlay;

    bool have() const { return !image.empty(); }

    bool load_flat(const std::string& path, std::string& err) {
        std::ifstream f(path, std::ios::binary);
        if (!f) { err = "cannot open wave image " + path; return false; }
        image.assign(std::istreambuf_iterator<char>(f), std::istreambuf_iterator<char>());
        return true;
    }

    // Wave dumps carry the board's address- and data-line permutation between
    // the storage device and the engine. Undo it so index == fetch address.
    static void depermute(const std::vector<uint8_t>& src, uint8_t* dst, size_t len) {
        static const int aa[20] = {2,0,3,4,1,9,13,10,18,17,6,15,11,16,8,5,12,7,14,19};
        static const int dd[8]  = {2,0,4,5,7,6,3,1};
        for (size_t i = 0; i < len; i++) {
            size_t a = i & ~(size_t)0xFFFFF;
            for (int j = 0; j < 20; j++) if (i & ((size_t)1 << j)) a |= (size_t)1 << aa[j];
            uint8_t s = (a < src.size()) ? src[a] : 0, d = 0;
            for (int j = 0; j < 8; j++) if (s & (1u << dd[j])) d |= (uint8_t)(1u << j);
            dst[i] = d;
        }
    }

    static bool slurp(const std::string& p, std::vector<uint8_t>& raw,
                      size_t len, std::string& err) {
        std::ifstream f(p, std::ios::binary);
        if (!f) { err = "cannot open " + p; return false; }
        raw.assign(std::istreambuf_iterator<char>(f),
                   std::istreambuf_iterator<char>());
        raw.resize(len, 0);
        return true;
    }

    // banks of 1 MB, laid out at the fetch addresses the engine emits
    bool load_dir(const std::string& dir, std::string& err) {
        static const char* names[3] = {"wave0.bin", "wave1.bin", "wave2.bin"};
        image.assign(3 * 0x100000, 0);
        for (int b = 0; b < 3; b++) {
            std::vector<uint8_t> raw;
            if (!slurp(dir + "/" + names[b], raw, 0x100000, err)) {
                image.clear(); return false;
            }
            depermute(raw, image.data() + (size_t)b * 0x100000, 0x100000);
        }
        return true;
    }

    // The later revision's storage: bank 0 is one 2 MB device and bank 1 one
    // 1 MB device, and the offset field is 21 bits wide for both. The bank-1
    // device has no address line for offset bit 20, so its contents appear
    // twice in its 2 MB window. There is no bank-2 device: those addresses,
    // and everything above, read zero.
    bool load_dir_mk2(const std::string& dir, std::string& err) {
        static const char* names[2] = {"wave0.bin", "wave1.bin"};
        static const size_t sz[2] = {0x200000, 0x100000};
        image.assign(4 * 0x100000, 0);
        for (int b = 0; b < 2; b++) {
            std::vector<uint8_t> raw;
            if (!slurp(dir + "/" + names[b], raw, sz[b], err)) {
                image.clear(); return false;
            }
            depermute(raw, image.data() + (size_t)b * 0x200000, sz[b]);
        }
        // mirror the 1 MB bank-1 device over the upper half of its window
        memcpy(image.data() + 0x300000, image.data() + 0x200000, 0x100000);
        return true;
    }

    uint8_t byte(uint32_t a) const {
        auto it = overlay.find(a);
        if (it != overlay.end()) return it->second;
        if (!image.empty()) return a < image.size() ? image[a] : 0;
        return wave_default(a);
    }
};

// -----------------------------------------------------------------------------
struct Opts {
    std::string vectors, wave_path, rom_dir, rom_layout = "mk1", wave_out;
    unsigned    wv_latency = 0;
    uint64_t    max_cycles = 200000;
    bool stop_on_fail = false, verbose = false, quiet = false, allow_skip = false;
};

struct Frame { int32_t l, r; };

// -----------------------------------------------------------------------------
// device driver — every pin motion the contract defines lives here
// -----------------------------------------------------------------------------
struct Driver {
    Vpcm_engine* dut;
    const WaveMem* wave;
    unsigned     wv_latency;
    unsigned     wv_wait = 0;
    unsigned     irq_rises = 0;
    uint8_t      prev_irq = 0;
    std::vector<Frame> frames;
    uint8_t      last_rdata = 0;
    bool         saw_tick_done = false;
    std::string  fault;

    Driver(Vpcm_engine* d, const WaveMem* w, unsigned lat) : dut(d), wave(w), wv_latency(lat) {}

    void drive_wave() {
        if (dut->wv_req) {
            if (wv_wait >= wv_latency) {
                dut->wv_ack  = 1;
                dut->wv_data = wave->byte((uint32_t)dut->wv_a & 0xFFFFFFu);
            } else {
                dut->wv_ack = 0; dut->wv_data = 0; wv_wait++;
            }
        } else {
            dut->wv_ack = 0; dut->wv_data = 0; wv_wait = 0;
        }
        dut->eval();
    }

    void post_edge() {
        if (dut->irq_line && !prev_irq) irq_rises++;
        prev_irq = (uint8_t)(dut->irq_line ? 1 : 0);
        if (dut->tick_done) {
            saw_tick_done = true;
            unsigned n = (unsigned)dut->samp_n;
            if (n > 2) { if (fault.empty()) fault = "samp_n out of range (must be 0, 1 or 2)"; n = 0; }
            if (n >= 1) frames.push_back({(int32_t)dut->samp_l0, (int32_t)dut->samp_r0});
            if (n >= 2) frames.push_back({(int32_t)dut->samp_l1, (int32_t)dut->samp_r1});
        }
    }

    void step() {
        drive_wave();
        bool acked = (dut->wv_ack != 0) && (dut->wv_req != 0);
        dut->clk = 1; dut->eval();
        if (acked) wv_wait = 0;
        post_edge();
        dut->clk = 0; dut->eval();
    }

    bool wait_idle(uint64_t limit) {
        uint64_t spent = 0;
        while (dut->cmd_busy) {
            step();
            if (++spent > limit) { fault = "cmd_busy never released"; return false; }
        }
        return true;
    }

    void tie_off() {
        dut->cmd = 0; dut->addr = 0; dut->wdata = 0;
        dut->rom_we = 0; dut->rom_sel = 0; dut->rom_addr = 0; dut->rom_data = 0;
        dut->dbg_slot = 0; dut->dbg_idx = 0;
        dut->wv_ack = 0; dut->wv_data = 0;
        dut->clk = 0;
    }

    bool reset() {
        fault.clear(); frames.clear(); saw_tick_done = false;
        last_rdata = 0; wv_wait = 0; irq_rises = 0; prev_irq = 0;
        tie_off();
        dut->rst_n = 0;
        for (int k = 0; k < 4; k++) step();
        irq_rises = 0;
        dut->rst_n = 1;
        uint64_t spent = 0;
        step();
        while (dut->cmd_busy) {
            step();
            if (++spent > 65536) { fault = "initialisation exceeded 65536 cycles after reset"; return false; }
        }
        irq_rises = 0;
        prev_irq = (uint8_t)(dut->irq_line ? 1 : 0);
        if (dut->cycle_count != 0) { fault = "cycle_count nonzero in the power-on state"; return false; }
        if (dut->wv_req)           { fault = "wv_req asserted in the power-on state"; return false; }
        return true;
    }

    bool issue(uint8_t cmdv, uint8_t a, uint8_t d, uint64_t limit) {
        if (!wait_idle(limit)) return false;
        dut->cmd = cmdv; dut->addr = (uint8_t)(a & 0x3F); dut->wdata = d;
        dut->eval();
        drive_wave();
        bool acked = (dut->wv_ack != 0) && (dut->wv_req != 0);
        dut->clk = 1; dut->eval();
        if (acked) wv_wait = 0;
        post_edge();
        if (cmdv == 2) last_rdata = (uint8_t)dut->rdata;   // registered at this edge
        dut->cmd = 0; dut->addr = 0; dut->wdata = 0;
        dut->clk = 0; dut->eval();
        return true;
    }

    bool write(uint8_t a, uint8_t d, uint64_t limit) { return issue(1, a, d, limit); }
    bool read (uint8_t a,            uint64_t limit) { return issue(2, a, 0, limit); }

    bool tick(uint64_t limit) {
        saw_tick_done = false;
        if (!issue(3, 0, 0, limit)) return false;
        uint64_t spent = 0;
        while (!saw_tick_done) {
            step();
            if (++spent > limit) { fault = "tick_done not asserted within the watchdog"; return false; }
        }
        if (dut->cmd_busy) { fault = "cmd_busy still high in the tick_done cycle"; return false; }
        return !fault.size();
    }
};

// -----------------------------------------------------------------------------
// case execution + comparison
// -----------------------------------------------------------------------------
struct CaseResult {
    bool ok = true, error = false, skipped = false;
    std::vector<std::string> notes;
};

static std::string s32str(int32_t v) {
    char b[48]; snprintf(b, sizeof b, "%d (0x%08x)", v, (uint32_t)v); return b;
}

static void note(CaseResult& r, const std::string& s) { r.ok = false; r.notes.push_back("  " + s); }

template <typename T>
static void cmp_int(CaseResult& r, const char* key, T got, int64_t exp) {
    if ((int64_t)got != exp) {
        char b[160];
        snprintf(b, sizeof b, "%s: expected %lld, got %lld",
                 key, (long long)exp, (long long)got);
        note(r, b);
    }
}

struct RunState {
    std::vector<uint8_t> stim_reads;
    uint8_t status = 0;
    std::vector<std::pair<std::string, uint32_t>> rdl20vals, rdl16vals;
};

// stimulus pair: [addr, value]; a negative value means "read this address"
static bool apply_ops(Driver& drv, const JVal& ops, RunState& rs, uint64_t limit,
                      CaseResult& r) {
    if (ops.kind != JVal::ARR) { r.error = true; note(r, "stimulus is not an array"); return false; }
    for (const JVal& e : ops.arr) {
        if (e.kind != JVal::ARR || e.arr.size() < 2) {
            r.error = true; note(r, "stimulus entries must be [addr, value]"); return false;
        }
        int64_t a = 0, v = 0;
        if (!as_i64(e.arr[0], a) || !as_i64(e.arr[1], v)) {
            r.error = true; note(r, "non-integer address or value in the stimulus"); return false;
        }
        bool ok = (v < 0) ? drv.read((uint8_t)a, limit)
                          : drv.write((uint8_t)a, (uint8_t)v, limit);
        if (!ok) { r.error = true; note(r, drv.fault); return false; }
        if (v < 0) rs.stim_reads.push_back(drv.last_rdata);
    }
    return true;
}

// bring one stored word back out through the read latch
static bool peek_word(Driver& drv, unsigned ch, unsigned ix, bool wide,
                      uint32_t& out, uint64_t limit) {
    if (wide && ix >= 6) return false;
    uint8_t hi_addr = wide ? R1_HI[ix] : r2_hi(ix);
    if (!drv.write(SEL_ADDR, (uint8_t)ch, limit)) return false;
    if (!drv.read(hi_addr, limit)) return false;          // loads the latch
    uint32_t v = 0;
    if (wide) {
        if (!drv.read(RDL[0], limit)) return false; v |= (uint32_t)(drv.last_rdata & 0x0F) << 16;
        if (!drv.read(RDL[1], limit)) return false; v |= (uint32_t)drv.last_rdata << 8;
        if (!drv.read(RDL[2], limit)) return false; v |= drv.last_rdata;
    } else {
        if (!drv.read(RDL[1], limit)) return false; v |= (uint32_t)drv.last_rdata << 8;
        if (!drv.read(RDL[2], limit)) return false; v |= drv.last_rdata;
    }
    out = v;
    return true;
}

static CaseResult run_case(Vpcm_engine* dut, const JVal& c, const Opts& opt,
                           const WaveMem& wave, const std::string& vec_dir) {
    CaseResult r;
    if (c.kind != JVal::OBJ) {
        r.error = true; note(r, "case is not a JSON object"); return r;
    }

    // ---- wave memory for this case ----
    WaveMem case_wave = wave;
    case_wave.overlay.clear();
    if (const JVal* wf = c.find("wave_file")) {
        if (wf->kind == JVal::STR) {
            std::string p = wf->str;
            if (!p.empty() && p[0] != '/') p = vec_dir + "/" + p;
            std::string err;
            if (!case_wave.load_flat(p, err)) { r.error = true; note(r, err); return r; }
        }
    }
    if (const JVal* wo = c.find("wave")) {
        if (wo->kind == JVal::OBJ) {
            for (const auto& kv : wo->obj) {
                const std::string& ks = kv.first;
                uint64_t a = strtoull(ks.compare(0, 2, "0x") == 0 ? ks.c_str() + 2 : ks.c_str(),
                                      nullptr, ks.compare(0, 2, "0x") == 0 ? 16 : 10);
                uint64_t v = 0;
                if (as_u64(kv.second, v)) case_wave.overlay[(uint32_t)a] = (uint8_t)v;
            }
        }
    }
    // a case that reads wave memory needs the real contents
    if (const JVal* rom = c.find("rom")) {
        if (rom->kind == JVal::STR && rom->str != "none" && !case_wave.have()) {
            r.skipped = true;
            r.notes.push_back("  needs wave image \"" + rom->str +
                              "\" (pass --rom-dir or --wave)");
            return r;
        }
    }

    unsigned lat = opt.wv_latency;
    if (const JVal* wl = c.find("wv_latency")) { uint64_t v; if (as_u64(*wl, v)) lat = (unsigned)v; }

    Driver drv(dut, &case_wave, lat);
    if (!drv.reset()) { r.error = true; note(r, drv.fault); return r; }

    if (const JVal* pr = c.find("probe")) {          // optional direct probe select
        uint64_t slot = 0, idx = 0;
        if (pr->kind == JVal::ARR && pr->arr.size() >= 2) {
            as_u64(pr->arr[0], slot); as_u64(pr->arr[1], idx);
        } else if (pr->kind == JVal::OBJ) {
            if (const JVal* s = pr->find("slot")) as_u64(*s, slot);
            if (const JVal* x = pr->find("idx"))  as_u64(*x, idx);
        }
        dut->dbg_slot = (uint8_t)(slot & 0x1F);
        dut->dbg_idx  = (uint8_t)(idx & 0x0F);
        dut->eval();
    }

    RunState rs;
    const uint64_t lim = opt.max_cycles;

    // ---- stimulus ----
    if (const JVal* w = c.find("writes"))
        if (!apply_ops(drv, *w, rs, lim, r)) return r;

    // ticks, with any mid-run stimulus scheduled by "at"
    int64_t total_ticks = 0;
    if (const JVal* t = c.find("ticks")) as_i64(*t, total_ticks);

    std::vector<std::pair<int64_t, const JVal*>> sched;
    if (const JVal* at = c.find("at")) {
        if (at->kind == JVal::ARR) {
            for (const JVal& e : at->arr) {
                if (e.kind != JVal::ARR || e.arr.size() < 2) {
                    r.error = true; note(r, "\"at\" entries must be [tick, ops]"); return r;
                }
                int64_t when = 0;
                as_i64(e.arr[0], when);
                sched.emplace_back(when, &e.arr[1]);
            }
            std::stable_sort(sched.begin(), sched.end(),
                             [](const std::pair<int64_t, const JVal*>& a,
                                const std::pair<int64_t, const JVal*>& b) { return a.first < b.first; });
        }
    }

    int64_t done = 0;
    auto run_ticks = [&](int64_t upto) -> bool {
        while (done < upto) {
            if (!drv.tick(lim)) {
                r.error = true;
                char b[96]; snprintf(b, sizeof b, "at tick %lld: ", (long long)done);
                note(r, b + drv.fault);
                return false;
            }
            done++;
        }
        return true;
    };
    for (const auto& s : sched) {
        if (!run_ticks(s.first)) return r;
        if (!apply_ops(drv, *s.second, rs, lim, r)) return r;
    }
    if (!run_ticks(total_ticks)) return r;

    // ---- read-back ----
    // The status read comes first and does not acknowledge the interrupt.
    if (!drv.read(STAT_ADDR, lim)) { r.error = true; note(r, drv.fault); return r; }
    rs.status = drv.last_rdata;

    if (const JVal* pk = c.find("peek")) {
        if (pk->kind == JVal::OBJ) {
            for (int wide = 1; wide >= 0; wide--) {
                const JVal* lst = pk->find(wide ? "rdl20" : "rdl16");
                if (!lst || lst->kind != JVal::ARR) continue;
                for (const JVal& e : lst->arr) {
                    if (e.kind != JVal::ARR || e.arr.size() < 2) {
                        r.error = true; note(r, "\"peek\" entries must be [window, index]"); return r;
                    }
                    int64_t ch = 0, ix = 0;
                    as_i64(e.arr[0], ch); as_i64(e.arr[1], ix);
                    uint32_t v = 0;
                    if (!peek_word(drv, (unsigned)ch, (unsigned)ix, wide != 0, v, lim)) {
                        r.error = true;
                        note(r, drv.fault.empty() ? "unreadable peek selector" : drv.fault);
                        return r;
                    }
                    char key[32];
                    snprintf(key, sizeof key, "%lld.%lld", (long long)ch, (long long)ix);
                    (wide ? rs.rdl20vals : rs.rdl16vals).emplace_back(key, v);
                }
            }
        }
    }

    if (!drv.fault.empty()) { r.error = true; note(r, drv.fault); return r; }

    // ---- comparisons ----
    const JVal* ex = c.find("expect");
    if (!ex || ex->kind != JVal::OBJ) {
        r.error = true; note(r, "case has no \"expect\" object");
        return r;
    }

    dut->eval();
    const std::vector<Frame>& fr = drv.frames;

    for (const auto& kv : ex->obj) {
        const std::string& k = kv.first;
        const JVal& v = kv.second;

        if (k == "frames") {
            if (v.kind == JVal::ARR) {                       // explicit frame list
                if (v.arr.size() != fr.size()) {
                    char b[128];
                    snprintf(b, sizeof b, "frames: expected %zu frame(s), got %zu",
                             v.arr.size(), fr.size());
                    note(r, b);
                }
                size_t n = std::min(v.arr.size(), fr.size()), shown = 0;
                for (size_t f = 0; f < n; f++) {
                    const JVal& p = v.arr[f];
                    if (p.kind != JVal::ARR || p.arr.size() < 2) {
                        note(r, "frames: entries must be [left, right]"); break;
                    }
                    int64_t el = 0, er = 0;
                    as_i64(p.arr[0], el); as_i64(p.arr[1], er);
                    if ((int32_t)el != fr[f].l || (int32_t)er != fr[f].r) {
                        if (shown < 8) {
                            char b[192];
                            snprintf(b, sizeof b, "frames[%zu]: expected (%d, %d), got (%d, %d)",
                                     f, (int32_t)el, (int32_t)er, fr[f].l, fr[f].r);
                            note(r, b);
                            shown++;
                        } else r.ok = false;
                    }
                }
                if (shown == 8) r.notes.push_back("  frames: further mismatches suppressed");
            } else {                                          // frame count
                int64_t e = 0;
                if (!as_i64(v, e)) { note(r, "frames: expected value is not an integer"); continue; }
                cmp_int(r, "frames", (int64_t)fr.size(), e);
            }
            continue;
        }

        if (k == "audio" || k == "audio_tail") {
            if (v.kind != JVal::ARR) { note(r, k + ": expected value is not an array"); continue; }
            size_t want = v.arr.size();
            size_t base = (k == "audio_tail") ? (fr.size() > want ? fr.size() - want : 0) : 0;
            if (k == "audio" && want != fr.size()) {
                char b[128];
                snprintf(b, sizeof b, "audio: expected %zu frame(s), got %zu", want, fr.size());
                note(r, b);
            }
            size_t shown = 0;
            for (size_t f = 0; f < want; f++) {
                if (base + f >= fr.size()) {
                    note(r, k + ": ran out of frames to compare"); break;
                }
                const JVal& p = v.arr[f];
                if (p.kind != JVal::ARR || p.arr.size() < 2) {
                    note(r, k + ": entries must be [left, right]"); break;
                }
                int64_t el = 0, er = 0;
                as_i64(p.arr[0], el); as_i64(p.arr[1], er);
                const Frame& g = fr[base + f];
                if ((int32_t)el != g.l || (int32_t)er != g.r) {
                    if (shown < 8) {
                        char b[224];
                        snprintf(b, sizeof b, "%s[%zu]: expected (%s, %s), got (%s, %s)",
                                 k.c_str(), f, s32str((int32_t)el).c_str(), s32str((int32_t)er).c_str(),
                                 s32str(g.l).c_str(), s32str(g.r).c_str());
                        note(r, b);
                        shown++;
                    } else r.ok = false;
                }
            }
            if (shown == 8) r.notes.push_back("  " + k + ": further mismatches suppressed");
            continue;
        }

        if (k == "audio_sha256") {
            if (v.kind != JVal::STR) { note(r, "audio_sha256: expected value is not a string"); continue; }
            Sha256 sh;
            for (const Frame& f : fr) {
                uint8_t p[8];
                uint32_t l = (uint32_t)f.l, rr = (uint32_t)f.r;
                for (int i = 0; i < 4; i++) p[i]     = (uint8_t)(l  >> (8 * i));
                for (int i = 0; i < 4; i++) p[4 + i] = (uint8_t)(rr >> (8 * i));
                sh.update(p, 8);
            }
            std::string got = sh.hex();
            std::string exp = v.str;
            std::transform(exp.begin(), exp.end(), exp.begin(),
                           [](unsigned char ch) { return (char)tolower(ch); });
            if (got != exp)
                note(r, "audio_sha256: expected " + exp.substr(0, 16) + "..., got " +
                        got.substr(0, 16) + "... (" + std::to_string(fr.size()) + " frames)");
            continue;
        }

        if (k == "audio_peak") {
            if (v.kind != JVal::ARR || v.arr.size() < 2) {
                note(r, "audio_peak: expected [left, right]"); continue;
            }
            int64_t pl = 0, pr = 0;
            for (const Frame& f : fr) {
                int64_t al = f.l < 0 ? -(int64_t)f.l : f.l;
                int64_t ar = f.r < 0 ? -(int64_t)f.r : f.r;
                if (al > pl) pl = al;
                if (ar > pr) pr = ar;
            }
            int64_t el = 0, er = 0;
            as_i64(v.arr[0], el); as_i64(v.arr[1], er);
            if (el != pl || er != pr) {
                char b[160];
                snprintf(b, sizeof b, "audio_peak: expected (%lld, %lld), got (%lld, %lld)",
                         (long long)el, (long long)er, (long long)pl, (long long)pr);
                note(r, b);
            }
            continue;
        }

        if (k == "audio_nonzero") {
            int64_t e = 0;
            if (!as_i64(v, e)) { note(r, "audio_nonzero: expected value is not an integer"); continue; }
            int64_t n = 0;
            for (const Frame& f : fr) if (f.l || f.r) n++;
            cmp_int(r, "audio_nonzero", n, e);
            continue;
        }

        if (k == "reads") {
            if (v.kind != JVal::ARR) { note(r, "reads: expected value is not an array"); continue; }
            if (v.arr.size() != rs.stim_reads.size()) {
                char b[128];
                snprintf(b, sizeof b, "reads: expected %zu value(s), got %zu",
                         v.arr.size(), rs.stim_reads.size());
                note(r, b);
            }
            size_t n = std::min(v.arr.size(), rs.stim_reads.size());
            for (size_t i = 0; i < n; i++) {
                int64_t e = 0;
                as_i64(v.arr[i], e);
                if ((uint8_t)e != rs.stim_reads[i]) {
                    char b[128];
                    snprintf(b, sizeof b, "reads[%zu]: expected 0x%02x, got 0x%02x",
                             i, (unsigned)(e & 0xFF), (unsigned)rs.stim_reads[i]);
                    note(r, b);
                }
            }
            continue;
        }

        if (k == "rdl20" || k == "rdl16") {
            const auto& got = (k == "rdl20") ? rs.rdl20vals : rs.rdl16vals;
            if (v.kind != JVal::OBJ) { note(r, k + ": expected value is not an object"); continue; }
            for (const auto& e : v.obj) {
                int64_t want = 0;
                as_i64(e.second, want);
                bool found = false;
                for (const auto& g : got) {
                    if (g.first == e.first) {
                        found = true;
                        if ((uint32_t)want != g.second) {
                            char b[160];
                            snprintf(b, sizeof b, "%s[%s]: expected 0x%05x, got 0x%05x",
                                     k.c_str(), e.first.c_str(), (unsigned)want, g.second);
                            note(r, b);
                        }
                        break;
                    }
                }
                if (!found) note(r, k + "[" + e.first + "]: not read back (missing from \"peek\")");
            }
            continue;
        }

        int64_t e = 0;
        if (!as_i64(v, e)) { note(r, k + ": expected value is not an integer"); continue; }

        if      (k == "status")      cmp_int(r, "status", (int64_t)rs.status, e);
        else if (k == "irq_line")    cmp_int(r, "irq_line", (int64_t)(dut->irq_line ? 1 : 0), e);
        else if (k == "irq_rises")   cmp_int(r, "irq_rises", (int64_t)drv.irq_rises, e);
        else if (k == "frame_count") cmp_int(r, "frame_count", (int64_t)fr.size(), e);
        else if (k == "cycle_count") cmp_int(r, "cycle_count", (int64_t)dut->cycle_count, e);
        else if (k == "state_hash") {
            if ((uint64_t)dut->state_hash != (uint64_t)e) {
                char b[160];
                snprintf(b, sizeof b, "state_hash: expected 0x%016llx, got 0x%016llx",
                         (unsigned long long)e, (unsigned long long)dut->state_hash);
                note(r, b);
            }
        }
        else if (k == "rdata")       cmp_int(r, "rdata", (int64_t)drv.last_rdata, e & 0xFF);
        else if (k == "samp_n")      cmp_int(r, "samp_n", (int64_t)dut->samp_n, e);
        else if (k == "samp_l0")     { if ((int32_t)e != (int32_t)dut->samp_l0) note(r, "samp_l0: expected " + s32str((int32_t)e) + ", got " + s32str((int32_t)dut->samp_l0)); }
        else if (k == "samp_r0")     { if ((int32_t)e != (int32_t)dut->samp_r0) note(r, "samp_r0: expected " + s32str((int32_t)e) + ", got " + s32str((int32_t)dut->samp_r0)); }
        else if (k == "samp_l1")     { if ((int32_t)e != (int32_t)dut->samp_l1) note(r, "samp_l1: expected " + s32str((int32_t)e) + ", got " + s32str((int32_t)dut->samp_l1)); }
        else if (k == "samp_r1")     { if ((int32_t)e != (int32_t)dut->samp_r1) note(r, "samp_r1: expected " + s32str((int32_t)e) + ", got " + s32str((int32_t)dut->samp_r1)); }
        else if (k == "dbg_state32") cmp_int(r, "dbg_state32", (int64_t)dut->dbg_state32, e);
        else if (k == "dbg_state16") cmp_int(r, "dbg_state16", (int64_t)dut->dbg_state16, e & 0xFFFF);
        else if (k == "dbg_mix_l")   cmp_int(r, "dbg_mix_l", (int64_t)(int32_t)dut->dbg_mix_l, e);
        else if (k == "dbg_mix_r")   cmp_int(r, "dbg_mix_r", (int64_t)(int32_t)dut->dbg_mix_r, e);
        else if (k == "dbg_fx0")     cmp_int(r, "dbg_fx0", (int64_t)(int32_t)dut->dbg_fx0, e);
        else if (k == "dbg_fx1")     cmp_int(r, "dbg_fx1", (int64_t)(int32_t)dut->dbg_fx1, e);
        else note(r, "unsupported expect key \"" + k + "\"");
    }
    return r;
}

// -----------------------------------------------------------------------------
static bool is_dir(const std::string& p) {
    struct stat st;
    return stat(p.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

static std::vector<std::string> collect(const std::string& path) {
    std::vector<std::string> out;
    if (!is_dir(path)) { out.push_back(path); return out; }
    DIR* d = opendir(path.c_str());
    if (!d) return out;
    struct dirent* e;
    while ((e = readdir(d)) != nullptr) {
        std::string n = e->d_name;
        if (n.size() > 6 && n.compare(n.size() - 6, 6, ".jsonl") == 0)
            out.push_back(path + "/" + n);
    }
    closedir(d);
    std::sort(out.begin(), out.end());
    return out;
}

static std::string dirname_of(const std::string& p) {
    size_t s = p.find_last_of('/');
    return s == std::string::npos ? std::string(".") : p.substr(0, s);
}

int main(int argc, char** argv) {
    Opts opt;
    std::vector<std::string> positional;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&](const char* what) -> std::string {
            if (i + 1 >= argc) { fprintf(stderr, "harness: %s needs an argument\n", what); exit(2); }
            return argv[++i];
        };
        if      (a == "--wave")         opt.wave_path = next("--wave");
        else if (a == "--rom-dir")      opt.rom_dir = next("--rom-dir");
        else if (a == "--rom-layout")   opt.rom_layout = next("--rom-layout");
        else if (a == "--wave-out")     opt.wave_out = next("--wave-out");
        else if (a == "--wv-latency")   opt.wv_latency = (unsigned)strtoul(next("--wv-latency").c_str(), nullptr, 0);
        else if (a == "--max-cycles")   opt.max_cycles = strtoull(next("--max-cycles").c_str(), nullptr, 0);
        else if (a == "--stop-on-fail") opt.stop_on_fail = true;
        else if (a == "--allow-skip")   opt.allow_skip = true;
        else if (a == "-v" || a == "--verbose") opt.verbose = true;
        else if (a == "-q" || a == "--quiet")   opt.quiet = true;
        else if (a.size() > 1 && a[0] == '-')   { fprintf(stderr, "harness: unknown option %s\n", a.c_str()); return 2; }
        else positional.push_back(a);
    }
    if (positional.empty() && opt.wave_out.empty()) {
        fprintf(stderr,
            "usage: pcm_harness <vectors-dir-or-file> [--wave f] [--rom-dir d]\n"
            "                   [--rom-layout mk1|mk2] [--wave-out f]\n"
            "                   [--wv-latency n] [--max-cycles n] [--allow-skip]\n"
            "                   [--stop-on-fail] [-v|-q]\n");
        return 2;
    }
    if (!positional.empty()) opt.vectors = positional[0];

    WaveMem wave;
    std::string err;
    if (opt.rom_layout != "mk1" && opt.rom_layout != "mk2") {
        fprintf(stderr, "harness: --rom-layout must be mk1 or mk2\n"); return 2;
    }
    if (!opt.rom_dir.empty()) {
        bool ok = (opt.rom_layout == "mk2") ? wave.load_dir_mk2(opt.rom_dir, err)
                                            : wave.load_dir(opt.rom_dir, err);
        if (!ok) { fprintf(stderr, "harness: %s\n", err.c_str()); return 2; }
    }
    if (!opt.wave_path.empty() && !wave.load_flat(opt.wave_path, err)) {
        fprintf(stderr, "harness: %s\n", err.c_str()); return 2;
    }

    if (!opt.wave_out.empty()) {
        std::ofstream o(opt.wave_out, std::ios::binary);
        if (!o) { fprintf(stderr, "harness: cannot write %s\n", opt.wave_out.c_str()); return 2; }
        o.write((const char*)wave.image.data(), (std::streamsize)wave.image.size());
        printf("harness: wrote %zu bytes of wave image to %s\n",
               wave.image.size(), opt.wave_out.c_str());
        return 0;
    }

    std::vector<std::string> files = collect(opt.vectors);
    if (files.empty()) {
        fprintf(stderr, "harness: no .jsonl vector files under %s\n", opt.vectors.c_str());
        return 2;
    }

    Verilated::commandArgs(argc, argv);
    Vpcm_engine* dut = new Vpcm_engine;

    unsigned total = 0, passed = 0, failed = 0, errored = 0, skipped = 0;
    bool stop = false;

    for (const std::string& f : files) {
        if (stop) break;
        std::ifstream in(f);
        if (!in) { fprintf(stderr, "harness: cannot open %s\n", f.c_str()); errored++; continue; }
        std::string vdir = dirname_of(f);
        std::string line;
        unsigned lineno = 0;
        while (std::getline(in, line)) {
            lineno++;
            size_t p = line.find_first_not_of(" \t\r\n");
            if (p == std::string::npos || line[p] == '#') continue;

            JParser jp(line);
            JVal c;
            char lb[512];
            snprintf(lb, sizeof lb, "%s:%u", f.c_str(), lineno);
            std::string label = lb;
            total++;
            if (!jp.value(c)) {
                errored++;
                printf("ERROR %s: malformed JSON (%s)\n", label.c_str(), jp.err.c_str());
                if (opt.stop_on_fail) { stop = true; break; }
                continue;
            }
            {
                const JVal* nm = c.find("id");
                if (!nm) nm = c.find("name");
                if (nm && nm->kind == JVal::STR) label += " " + nm->str;
            }

            CaseResult res = run_case(dut, c, opt, wave, vdir);
            if (res.skipped) {
                skipped++;
                if (opt.verbose && !opt.quiet) {
                    printf("SKIP  %s\n", label.c_str());
                    for (const auto& n : res.notes) printf("%s\n", n.c_str());
                }
            } else if (res.error) {
                errored++;
                if (!opt.quiet) {
                    printf("ERROR %s\n", label.c_str());
                    for (const auto& n : res.notes) printf("%s\n", n.c_str());
                }
            } else if (!res.ok) {
                failed++;
                if (!opt.quiet) {
                    printf("FAIL  %s\n", label.c_str());
                    for (const auto& n : res.notes) printf("%s\n", n.c_str());
                }
            } else {
                passed++;
                if (opt.verbose && !opt.quiet) printf("PASS  %s\n", label.c_str());
            }
            if ((failed || errored) && opt.stop_on_fail) { stop = true; break; }
        }
    }

    dut->final();
    delete dut;

    printf("harness: cases=%u pass=%u fail=%u error=%u skip=%u\n",
           total, passed, failed, errored, skipped);
    if (total == 0) { fprintf(stderr, "harness: no cases found\n"); return 2; }
    if (failed || errored) return 1;
    if (skipped && !opt.allow_skip) {
        printf("harness: %u case(s) skipped for want of a wave image — "
               "pass --rom-dir or --allow-skip\n", skipped);
        return 3;
    }
    return 0;
}

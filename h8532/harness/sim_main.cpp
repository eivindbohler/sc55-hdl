// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler

// ===========================================================================
// H8/532 main-processor verification harness
//
// Replays the vector corpus in ../vectors/ against a design under test that
// implements the module contract of ../port-contract.md. Everything it
// observes comes from the pins and from the state read-back port; it never
// reaches inside the design.
//
// Self-contained: the JSON reader and the SHA-256 used for the state digest
// are below. Verilator 5.x and a C++17 compiler are the only requirements.
// ===========================================================================

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cmath>
#include <string>
#include <vector>
#include <map>
#include <set>
#include <memory>
#include <fstream>
#include <sstream>
#include <algorithm>

#include "xbus_map.h"
#include "Vh8532_cpu.h"
#include "verilated.h"

// ===========================================================================
// SHA-256
// ===========================================================================

namespace sha {

static inline uint32_t ror(uint32_t x, int r) { return (x >> r) | (x << (32 - r)); }

struct Ctx
{
    uint32_t h[8]; uint64_t len; uint8_t buf[64]; size_t n;
    void init()
    {
        static const uint32_t iv[8] = {0x6a09e667u,0xbb67ae85u,0x3c6ef372u,0xa54ff53au,
                                       0x510e527fu,0x9b05688cu,0x1f83d9abu,0x5be0cd19u};
        memcpy(h, iv, sizeof(h)); len = 0; n = 0;
    }
    void block(const uint8_t* p)
    {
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
            w[i] = ((uint32_t)p[i*4]<<24)|((uint32_t)p[i*4+1]<<16)|
                   ((uint32_t)p[i*4+2]<<8)|(uint32_t)p[i*4+3];
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = ror(w[i-15],7)^ror(w[i-15],18)^(w[i-15]>>3);
            uint32_t s1 = ror(w[i-2],17)^ror(w[i-2],19)^(w[i-2]>>10);
            w[i] = w[i-16]+s0+w[i-7]+s1;
        }
        uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = ror(e,6)^ror(e,11)^ror(e,25);
            uint32_t ch = (e&f)^(~e&g);
            uint32_t t1 = hh+S1+ch+k[i]+w[i];
            uint32_t S0 = ror(a,2)^ror(a,13)^ror(a,22);
            uint32_t mj = (a&b)^(a&c)^(b&c);
            uint32_t t2 = S0+mj;
            hh=g;g=f;f=e;e=d+t1;d=c;c=b;b=a;a=t1+t2;
        }
        h[0]+=a;h[1]+=b;h[2]+=c;h[3]+=d;h[4]+=e;h[5]+=f;h[6]+=g;h[7]+=hh;
    }
    void update(const uint8_t* p, size_t l)
    {
        len += l;
        while (l) { size_t t = 64 - n; if (t > l) t = l;
                    memcpy(buf + n, p, t); n += t; p += t; l -= t;
                    if (n == 64) { block(buf); n = 0; } }
    }
    std::string final()
    {
        uint64_t bits = len * 8; uint8_t pad = 0x80; update(&pad, 1);
        uint8_t z = 0; while (n != 56) update(&z, 1);
        uint8_t lb[8]; for (int i = 0; i < 8; i++) lb[i] = (uint8_t)(bits >> (56 - 8*i));
        update(lb, 8);
        char out[65];
        for (int i = 0; i < 8; i++) sprintf(out + i*8, "%08x", h[i]);
        out[64] = 0; return std::string(out);
    }
};

inline std::string hex(const uint8_t* p, size_t n)
{ Ctx c; c.init(); c.update(p, n); return c.final(); }

} // namespace sha

// ===========================================================================
// A minimal JSON reader
// ===========================================================================

struct JVal;
using JPtr = std::shared_ptr<JVal>;

struct JVal
{
    enum Kind { NUL, BOOL, NUM, STR, ARR, OBJ } kind = NUL;
    bool b = false;
    double num = 0;
    std::string str;
    std::vector<JPtr> arr;
    std::vector<std::pair<std::string, JPtr>> obj;

    const JPtr get(const std::string& k) const
    {
        for (auto& kv : obj) if (kv.first == k) return kv.second;
        return nullptr;
    }
    bool has(const std::string& k) const { return get(k) != nullptr; }
    int64_t asInt() const
    {
        if (kind == NUM) return (int64_t)llround(num);
        if (kind == STR) return (int64_t)strtoll(str.c_str(), nullptr, 0);
        return 0;
    }
};

struct JParser
{
    const char* p; const char* end; bool ok = true;
    JParser(const std::string& s) : p(s.data()), end(s.data() + s.size()) {}
    void ws() { while (p < end && (*p==' '||*p=='\t'||*p=='\n'||*p=='\r')) p++; }
    JPtr parse()
    {
        ws();
        if (p >= end) { ok = false; return nullptr; }
        auto v = std::make_shared<JVal>();
        if (*p == '{') {
            v->kind = JVal::OBJ; p++;
            ws(); if (p < end && *p == '}') { p++; return v; }
            while (p < end) {
                ws(); auto key = parse(); if (!key || key->kind != JVal::STR) { ok = false; return v; }
                ws(); if (p >= end || *p != ':') { ok = false; return v; } p++;
                auto val = parse(); if (!val) { ok = false; return v; }
                v->obj.emplace_back(key->str, val);
                ws(); if (p < end && *p == ',') { p++; continue; }
                if (p < end && *p == '}') { p++; break; }
                ok = false; return v;
            }
            return v;
        }
        if (*p == '[') {
            v->kind = JVal::ARR; p++;
            ws(); if (p < end && *p == ']') { p++; return v; }
            while (p < end) {
                auto e = parse(); if (!e) { ok = false; return v; }
                v->arr.push_back(e);
                ws(); if (p < end && *p == ',') { p++; continue; }
                if (p < end && *p == ']') { p++; break; }
                ok = false; return v;
            }
            return v;
        }
        if (*p == '"') {
            v->kind = JVal::STR; p++;
            std::string s;
            while (p < end && *p != '"') {
                if (*p == '\\' && p + 1 < end) {
                    p++;
                    switch (*p) {
                    case 'n': s += '\n'; break; case 't': s += '\t'; break;
                    case 'r': s += '\r'; break; case 'b': s += '\b'; break;
                    case 'f': s += '\f'; break; case '/': s += '/'; break;
                    case '"': s += '"'; break; case '\\': s += '\\'; break;
                    case 'u': {
                        unsigned cp = 0;
                        for (int i = 0; i < 4 && p + 1 < end; i++) {
                            p++; cp = cp * 16 + (unsigned)(isdigit((unsigned char)*p) ? *p - '0'
                                        : (tolower(*p) - 'a' + 10));
                        }
                        if (cp < 0x80) s += (char)cp;
                        else if (cp < 0x800) { s += (char)(0xC0|(cp>>6)); s += (char)(0x80|(cp&0x3F)); }
                        else { s += (char)(0xE0|(cp>>12)); s += (char)(0x80|((cp>>6)&0x3F)); s += (char)(0x80|(cp&0x3F)); }
                        break; }
                    default: s += *p; break;
                    }
                    p++;
                } else { s += *p++; }
            }
            if (p < end) p++;
            v->str = s; return v;
        }
        if (!strncmp(p, "true", 4)) { v->kind = JVal::BOOL; v->b = true; p += 4; return v; }
        if (!strncmp(p, "false", 5)) { v->kind = JVal::BOOL; v->b = false; p += 5; return v; }
        if (!strncmp(p, "null", 4)) { v->kind = JVal::NUL; p += 4; return v; }
        {
            char* e2 = nullptr;
            v->kind = JVal::NUM; v->num = strtod(p, &e2);
            if (e2 == p) { ok = false; return v; }
            p = e2; return v;
        }
    }
};

// ===========================================================================
// The canonical state image
// ===========================================================================

static const int IMG_WORK    = 0;
static const int IMG_RAM     = 32768;
static const int IMG_FIELD   = 33792;
static const int IMG_CPU     = 33920;
static const int IMG_IRQ     = 33952;
static const int IMG_FRT     = 33956;
static const int IMG_TMR     = 34004;
static const int IMG_DEVTAIL = 34012;
static const int IMG_SIZE    = 34032;

static const int WORK_SIZE = 32768;
static const int PROG_SIZE = 32768;
static const int EXT_SIZE  = 524288;

// ===========================================================================
// The case
// ===========================================================================

struct Op { uint64_t q; std::vector<uint8_t> bytes; };

#include <optional>

struct Case
{
    std::string id, family, note, variant, roms;
    uint64_t quanta = 0;
    std::map<uint32_t, std::vector<uint8_t>> prog, ext;
    std::map<uint32_t, std::vector<uint8_t>> state0;
    std::vector<uint8_t> snd_tape, cmp_tape;
    uint32_t btn = 0;
    std::vector<Op> serial;
    std::vector<std::pair<uint64_t, int>> irq0;
    std::vector<std::array<uint64_t, 3>> lines;
    std::vector<uint64_t> reset_at, checkpoint_at;
    std::string rom1_sha256, rom2_sha256;
    JPtr expect;
};

static std::optional<std::string> c_rom_digest(const Case& c, const char* which)
{
    const std::string& s = (strcmp(which, "rom1_sha256") == 0) ? c.rom1_sha256
                                                               : c.rom2_sha256;
    if (s.empty()) return std::nullopt;
    return s;
}

static std::vector<uint8_t> unhex(const std::string& s)
{
    std::vector<uint8_t> out;
    out.reserve(s.size() / 2);
    auto nib = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    for (size_t i = 0; i + 1 < s.size(); i += 2)
        out.push_back((uint8_t)((nib(s[i]) << 4) | nib(s[i + 1])));
    return out;
}

// ===========================================================================
// The external memory model
// ===========================================================================

struct Memory
{
    std::vector<uint8_t> prog, ext, work;
    bool mk2 = true;
    Memory() : prog(PROG_SIZE, 0), ext(EXT_SIZE, 0), work(WORK_SIZE, 0) {}

    int classify(uint32_t addr, uint32_t& off) const
    { return (int)xb_classify(addr, mk2, off); }

    bool readonly(uint32_t addr) const { return xb_readonly(addr, mk2); }
};

// ===========================================================================
// The driver
// ===========================================================================

struct Options
{
    std::string vectors;
    std::string mk1_rom1, mk1_rom2, mk2_rom1, mk2_rom2;
    int xb_latency = 0;
    uint64_t max_quanta = 0;
    bool stop_on_fail = false, allow_skip = false, verbose = false, quiet = false;
    uint64_t watchdog = 65536;
};

static Options g_opt;

struct Result { int pass = 0, fail = 0, skip = 0, error = 0; };

struct Fail
{
    std::vector<std::string> msgs;
    void add(const std::string& s) { if (msgs.size() < 12) msgs.push_back(s); }
    bool bad() const { return !msgs.empty(); }
};

// -- the running instance ---------------------------------------------------

struct Sim
{
    Vh8532_cpu* dut = nullptr;
    uint64_t cyc = 0;
    Memory mem;
    // external-bus service
    int lat_left = 0;
    bool serving = false;
    // instrument-window tapes
    const std::vector<uint8_t>* snd = nullptr;
    const std::vector<uint8_t>* cmp = nullptr;
    size_t snd_p = 0, cmp_p = 0;
    // the transcript
    std::vector<std::array<uint8_t, 3>> xb;
    // the serial line
    std::vector<uint8_t> rxq;
    size_t rx_p = 0;
    uint64_t taken = 0;
    // protocol faults
    std::string fault;

    void tick()
    {
        dut->clk = 0; dut->eval();
        dut->clk = 1; dut->eval();
        cyc++;
    }

    // One clock with the external bus served and the serial line sampled.
    void advance()
    {
        service();
        tick();
        if (dut->rx_take && rx_p < rxq.size()) { rx_p++; taken++; }
    }

    void service()
    {
        // external bus: request/acknowledge, honouring the configured latency
        if (dut->xb_req) {
            if (!serving) { serving = true; lat_left = g_opt.xb_latency; }
            if (lat_left > 0) { lat_left--; dut->xb_ack = 0; return; }
            uint32_t off = 0;
            uint32_t addr = dut->xb_addr & 0xFFFFFF;
            int cls = mem.classify(addr, off);
            uint8_t data = 0xFF;
            if (dut->xb_we) {
                if (mem.readonly(addr) && fault.empty()) {
                    char b[160];
                    snprintf(b, sizeof(b),
                             "external write to 0x%06X, whose write the part "
                             "discards inside", addr);
                    fault = b;
                }
                switch (cls) {
                case XB_WORK: mem.work[off % WORK_SIZE] = dut->xb_wdata; break;
                case XB_SND: xb.push_back({1, (uint8_t)off, (uint8_t)dut->xb_wdata}); break;
                case XB_CMP: xb.push_back({3, (uint8_t)off, (uint8_t)dut->xb_wdata}); break;
                case XB_DSP: xb.push_back({4, (uint8_t)off, (uint8_t)dut->xb_wdata}); break;
                case XB_PROG: case XB_EXT: break;   // accepted and discarded
                default:
                    if (fault.empty()) {
                        char b[160];
                        snprintf(b, sizeof(b),
                                 "external cycle at 0x%06X, which is not "
                                 "outside the boundary", addr);
                        fault = b;
                    }
                    break;
                }
            } else {
                switch (cls) {
                case XB_PROG: data = mem.prog[off % PROG_SIZE]; break;
                case XB_EXT: data = mem.ext[off % EXT_SIZE]; break;
                case XB_WORK: data = mem.work[off % WORK_SIZE]; break;
                case XB_SND:
                    data = (snd && snd_p < snd->size()) ? (*snd)[snd_p++] : 0x00;
                    xb.push_back({0, (uint8_t)off, data});
                    break;
                case XB_CMP:
                    data = (cmp && cmp_p < cmp->size()) ? (*cmp)[cmp_p++] : 0x00;
                    xb.push_back({2, (uint8_t)off, data});
                    break;
                case XB_DSP:
                    data = 0xFF;                     // write-only
                    if (fault.empty()) fault = "external read of a display data register";
                    break;
                default:
                    if (fault.empty()) {
                        char b[160];
                        snprintf(b, sizeof(b),
                                 "external cycle at 0x%06X, which is not "
                                 "outside the boundary", addr);
                        fault = b;
                    }
                    break;
                }
            }
            dut->xb_rdata = data;
            dut->xb_ack = 1;
            serving = false;
        } else {
            dut->xb_ack = 0;
            serving = false;
        }
        // the serial receive line
        if (rx_p < rxq.size()) { dut->rx_valid = 1; dut->rx_data = rxq[rx_p]; }
        else                   { dut->rx_valid = 0; dut->rx_data = 0; }
    }

    void step_quantum(bool& executed)
    {
        executed = false;
        uint64_t guard = 0;
        while (dut->busy) {
            advance();
            if (++guard > 4096) { fault = "busy never released"; return; }
        }
        service();
        dut->step = 1;
        tick();
        if (dut->rx_take && rx_p < rxq.size()) { rx_p++; taken++; }
        dut->step = 0;
        guard = 0;
        while (!dut->retire) {
            advance();
            if (++guard > 4096) { fault = "retire did not arrive inside the quantum watchdog"; return; }
        }
        executed = dut->did_exec != 0;
        service();
    }

    void reset_pulse()
    {
        dut->rst_n = 0;
        for (int i = 0; i < 4; i++) advance();
        dut->rst_n = 1;
        uint64_t guard = 0;
        advance();
        while (dut->busy) {
            advance();
            if (++guard > g_opt.watchdog) { fault = "initialisation longer than the reset watchdog"; return; }
        }
        service();
    }

    void preload(uint32_t off, uint8_t v)
    {
        dut->pre_idx = off;
        dut->pre_data = v;
        dut->pre_we = 1;
        advance();
        dut->pre_we = 0;
    }

    void read_image(uint8_t* img)
    {
        memcpy(img, mem.work.data(), WORK_SIZE);
        for (int i = IMG_RAM; i < IMG_SIZE; i++) {
            dut->dbg_idx = i;
            dut->eval();
            img[i] = dut->dbg_rdata;
        }
    }
};

// ===========================================================================
// Comparison
// ===========================================================================

static const char* XBK[5] = {"sr", "sw", "cr", "cw", "dw"};

static std::string hexstr(const uint8_t* p, size_t n)
{
    static const char* d = "0123456789abcdef";
    std::string s; s.reserve(n * 2);
    for (size_t i = 0; i < n; i++) { s += d[p[i] >> 4]; s += d[p[i] & 15]; }
    return s;
}

static const std::set<std::string> KNOWN_EXPECT = {
    "executed", "state_sha256", "regs", "sleep", "inhibit", "exc", "traps",
    "irq", "field", "timers", "devtail", "ram", "ram_sha256", "ram_n",
    "work", "work_n", "work_sha256", "xb", "xb_n", "xb_sha256", "xb_head",
    "xb_tail", "serial_taken", "checkpoints"};

struct Checker
{
    Fail f;
    void cmpu(const char* name, int64_t want, int64_t got)
    {
        if (want != got) {
            char b[160];
            snprintf(b, sizeof(b), "%s: expected %lld, got %lld", name,
                     (long long)want, (long long)got);
            f.add(b);
        }
    }
    void cmps(const char* name, const std::string& want, const std::string& got)
    {
        if (want != got) {
            char b[400];
            snprintf(b, sizeof(b), "%s: expected %.160s, got %.160s", name,
                     want.c_str(), got.c_str());
            f.add(b);
        }
    }
};

static uint16_t img_u16(const uint8_t* img, int off)
{ return (uint16_t)((img[off] << 8) | img[off + 1]); }

static const char* EXC_NAME[4] = {"none", "address", "invalid", "trace"};

static void check_state(Checker& ck, const JPtr& exp, const uint8_t* img,
                        const char* prefix)
{
    static const char* RN[10] = {"r0","r1","r2","r3","r4","r5","r6","r7","pc","sr"};
    auto regs = exp->get("regs");
    if (regs) {
        for (int i = 0; i < 10; i++) {
            auto v = regs->get(RN[i]);
            if (!v) continue;
            char want[16], got[16];
            snprintf(want, sizeof(want), "%s", v->str.c_str());
            snprintf(got, sizeof(got), "0x%04X", img_u16(img, IMG_CPU + i * 2));
            if (v->str != got) {
                char b[120]; snprintf(b, sizeof(b), "%sregs.%s: expected %s, got %s",
                                      prefix, RN[i], want, got);
                ck.f.add(b);
            }
        }
        static const char* PN[5] = {"cp","dp","ep","tp","br"};
        for (int i = 0; i < 5; i++) {
            auto v = regs->get(PN[i]);
            if (!v) continue;
            char got[16]; snprintf(got, sizeof(got), "0x%02X", img[IMG_CPU + 20 + i]);
            if (v->str != got) {
                char b[120]; snprintf(b, sizeof(b), "%sregs.%s: expected %s, got %s",
                                      prefix, PN[i], v->str.c_str(), got);
                ck.f.add(b);
            }
        }
    }
    if (auto v = exp->get("sleep"))   ck.cmpu("sleep", v->asInt(), img[IMG_CPU + 25]);
    if (auto v = exp->get("inhibit")) ck.cmpu("inhibit", v->asInt(), img[IMG_CPU + 26]);
    if (auto v = exp->get("exc")) {
        int e = img[IMG_CPU + 27];
        ck.cmps("exc", v->str, EXC_NAME[e < 4 ? e : 0]);
    }
    if (auto v = exp->get("traps")) {
        char got[16]; snprintf(got, sizeof(got), "0x%04X", img_u16(img, IMG_CPU + 28));
        ck.cmps("traps", v->str, got);
    }
    if (auto v = exp->get("irq")) {
        char got[16];
        snprintf(got, sizeof(got), "0x%08X",
                 (unsigned)((img[IMG_IRQ] << 24) | (img[IMG_IRQ+1] << 16) |
                            (img[IMG_IRQ+2] << 8) | img[IMG_IRQ+3]));
        ck.cmps("irq", v->str, got);
    }
    if (auto v = exp->get("field"))
        ck.cmps("field", v->str, hexstr(img + IMG_FIELD, 128));
    if (auto v = exp->get("timers"))
        ck.cmps("timers", v->str, hexstr(img + IMG_FRT, 56));
    if (auto v = exp->get("devtail"))
        ck.cmps("devtail", v->str, hexstr(img + IMG_DEVTAIL, 20));
    if (auto v = exp->get("ram")) {
        for (auto& kv : v->obj) {
            uint32_t o = (uint32_t)strtoul(kv.first.c_str(), nullptr, 16);
            uint8_t want = (uint8_t)strtoul(kv.second->str.c_str(), nullptr, 16);
            if (img[IMG_RAM + o] != want) {
                char b[120]; snprintf(b, sizeof(b), "ram[0x%04X]: expected 0x%02X, got 0x%02X",
                                      o, want, img[IMG_RAM + o]);
                ck.f.add(b);
            }
        }
        for (int i = 0; i < 1024; i++) {
            char key[16]; snprintf(key, sizeof(key), "0x%04X", i);
            if (img[IMG_RAM + i] && !v->has(key)) {
                char b[120]; snprintf(b, sizeof(b),
                    "ram[0x%04X] is 0x%02X but the map does not name it", i,
                    img[IMG_RAM + i]);
                ck.f.add(b); break;
            }
        }
    }
    if (auto v = exp->get("ram_n")) {
        int n = 0; for (int i = 0; i < 1024; i++) if (img[IMG_RAM + i]) n++;
        ck.cmpu("ram_n", v->asInt(), n);
    }
    if (auto v = exp->get("work")) {
        for (auto& kv : v->obj) {
            uint32_t o = (uint32_t)strtoul(kv.first.c_str(), nullptr, 16);
            uint8_t want = (uint8_t)strtoul(kv.second->str.c_str(), nullptr, 16);
            if (img[IMG_WORK + o] != want) {
                char b[120]; snprintf(b, sizeof(b), "work[0x%04X]: expected 0x%02X, got 0x%02X",
                                      o, want, img[IMG_WORK + o]);
                ck.f.add(b);
            }
        }
        for (int i = 0; i < WORK_SIZE; i++) {
            char key[16]; snprintf(key, sizeof(key), "0x%04X", i);
            if (img[IMG_WORK + i] && !v->has(key)) {
                char b[140]; snprintf(b, sizeof(b),
                    "work[0x%04X] is 0x%02X but the map does not name it", i,
                    img[IMG_WORK + i]);
                ck.f.add(b); break;
            }
        }
    }
    if (auto v = exp->get("work_n")) {
        int n = 0; for (int i = 0; i < WORK_SIZE; i++) if (img[IMG_WORK + i]) n++;
        ck.cmpu("work_n", v->asInt(), n);
    }
}

// ===========================================================================
// The run
// ===========================================================================

struct Loaded { std::vector<uint8_t> rom1, rom2; bool have = false; };
static std::map<std::string, Loaded> g_roms;      // by the case's "roms" tag

static bool read_file(const std::string& path, std::vector<uint8_t>& out)
{
    std::ifstream f(path, std::ios::binary);
    if (!f) return false;
    out.assign(std::istreambuf_iterator<char>(f), std::istreambuf_iterator<char>());
    return true;
}

static int run_case(const Case& c, Result& res)
{
    bool mk2 = (c.variant != "mk1");
    Sim sim;
    sim.mem.mk2 = mk2;
    sim.dut = new Vh8532_cpu;
    sim.dut->mk2 = mk2 ? 1 : 0;
    sim.dut->clk = 0; sim.dut->rst_n = 0; sim.dut->step = 0;
    sim.dut->xb_ack = 0; sim.dut->xb_rdata = 0;
    sim.dut->rx_valid = 0; sim.dut->rx_data = 0;
    sim.dut->irq0_wr = 0; sim.dut->irq0_st = 0;
    sim.dut->ga_wr = 0; sim.dut->ga_line = 0; sim.dut->ga_st = 0;
    sim.dut->btn = c.btn;
    sim.dut->pre_we = 0; sim.dut->pre_idx = 0; sim.dut->pre_data = 0;
    sim.dut->dbg_idx = 0;

    // -- external memory ----------------------------------------------------
    if (!c.roms.empty()) {
        auto it = g_roms.find(c.roms);
        if (it == g_roms.end() || !it->second.have) { delete sim.dut; return 2; }
        const Loaded& L = it->second;
        memcpy(sim.mem.prog.data(), L.rom1.data(),
               std::min(L.rom1.size(), (size_t)PROG_SIZE));
        memcpy(sim.mem.ext.data(), L.rom2.data(),
               std::min(L.rom2.size(), (size_t)EXT_SIZE));
    }
    for (auto& kv : c.prog)
        for (size_t i = 0; i < kv.second.size(); i++)
            sim.mem.prog[(kv.first + i) % PROG_SIZE] = kv.second[i];
    for (auto& kv : c.ext)
        for (size_t i = 0; i < kv.second.size(); i++)
            sim.mem.ext[(kv.first + i) % EXT_SIZE] = kv.second[i];

    sim.snd = &c.snd_tape;
    sim.cmp = &c.cmp_tape;

    // -- reset, then preload -------------------------------------------------
    sim.reset_pulse();
    if (!sim.fault.empty()) {
        printf("ERROR %-40s %s\n", c.id.c_str(), sim.fault.c_str());
        delete sim.dut; res.error++; return 1;
    }
    for (auto& kv : c.state0) {
        for (size_t i = 0; i < kv.second.size(); i++) {
            uint32_t off = kv.first + (uint32_t)i;
            if (off < (uint32_t)IMG_RAM) sim.mem.work[off] = kv.second[i];
            else if (off < (uint32_t)IMG_SIZE) sim.preload(off, kv.second[i]);
        }
    }

    // -- the schedule ---------------------------------------------------------
    std::map<uint64_t, std::vector<const Op*>> ser;
    for (auto& o : c.serial) ser[o.q].push_back(&o);
    std::map<uint64_t, std::vector<std::pair<int,int>>> gal;   // line, level
    for (auto& l : c.lines) gal[l[0]].push_back({(int)l[1], (int)l[2]});
    std::map<uint64_t, std::vector<int>> irqs;
    for (auto& l : c.irq0) irqs[l.first].push_back(l.second);
    std::set<uint64_t> rst(c.reset_at.begin(), c.reset_at.end());
    std::set<uint64_t> ckq(c.checkpoint_at.begin(), c.checkpoint_at.end());

    auto ckexp = c.expect->get("checkpoints");
    size_t ck_i = 0;
    Checker ck;
    uint64_t executed = 0;
    std::vector<uint8_t> img(IMG_SIZE);

    auto boundary = [&](uint64_t q) {
        auto si = ser.find(q);
        if (si != ser.end())
            for (auto* o : si->second)
                for (uint8_t b : o->bytes) sim.rxq.push_back(b);
        auto gi = gal.find(q);
        if (gi != gal.end())
            for (auto& e : gi->second) {
                sim.dut->ga_line = e.first; sim.dut->ga_st = e.second;
                sim.dut->ga_wr = 1; sim.advance(); sim.dut->ga_wr = 0;
            }
        auto ii = irqs.find(q);
        if (ii != irqs.end())
            for (int lv : ii->second) {
                sim.dut->irq0_st = lv; sim.dut->irq0_wr = 1;
                sim.advance(); sim.dut->irq0_wr = 0;
            }
        if (rst.count(q)) sim.reset_pulse();
        if (ckq.count(q)) {
            sim.read_image(img.data());
            std::string got = sha::hex(img.data(), IMG_SIZE);
            if (ckexp && ck_i < ckexp->arr.size()) {
                auto& e = ckexp->arr[ck_i];
                if ((uint64_t)e->get("quantum")->asInt() != q) {
                    char b[120]; snprintf(b, sizeof(b),
                        "checkpoint %zu: expected quantum %lld, at %llu",
                        ck_i, (long long)e->get("quantum")->asInt(),
                        (unsigned long long)q);
                    ck.f.add(b);
                } else {
                    char pfx[48]; snprintf(pfx, sizeof(pfx), "ckpt@%llu ",
                                           (unsigned long long)q);
                    if (e->get("state_sha256")->str != got) {
                        char b[200]; snprintf(b, sizeof(b),
                            "%sstate_sha256: expected %s, got %s", pfx,
                            e->get("state_sha256")->str.c_str(), got.c_str());
                        ck.f.add(b);
                    }
                    if (auto v = e->get("executed"))
                        if ((uint64_t)v->asInt() != executed) {
                            char b[140]; snprintf(b, sizeof(b),
                                "%sexecuted: expected %lld, got %llu", pfx,
                                (long long)v->asInt(),
                                (unsigned long long)executed);
                            ck.f.add(b);
                        }
                    if (auto v = e->get("xb_n"))
                        if ((uint64_t)v->asInt() != sim.xb.size()) {
                            char b[140]; snprintf(b, sizeof(b),
                                "%sxb_n: expected %lld, got %zu", pfx,
                                (long long)v->asInt(), sim.xb.size());
                            ck.f.add(b);
                        }
                }
            }
            ck_i++;
        }
    };

    boundary(0);
    for (uint64_t q = 1; q <= c.quanta; q++) {
        bool did = false;
        sim.step_quantum(did);
        if (!sim.fault.empty()) {
            printf("ERROR %-40s %s\n", c.id.c_str(), sim.fault.c_str());
            delete sim.dut; res.error++; return 1;
        }
        if (did) executed++;
        boundary(q);
    }

    // -- compare ---------------------------------------------------------------
    sim.read_image(img.data());
    auto exp = c.expect;
    for (auto& kv : exp->obj)
        if (!KNOWN_EXPECT.count(kv.first))
            ck.f.add("unrecognised expect key: " + kv.first);

    if (auto v = exp->get("executed")) ck.cmpu("executed", v->asInt(), (int64_t)executed);
    if (auto v = exp->get("serial_taken")) ck.cmpu("serial_taken", v->asInt(), (int64_t)sim.taken);
    if (auto v = exp->get("state_sha256"))
        ck.cmps("state_sha256", v->str, sha::hex(img.data(), IMG_SIZE));
    check_state(ck, exp, img.data(), "");

    if (auto v = exp->get("xb_n")) ck.cmpu("xb_n", v->asInt(), (int64_t)sim.xb.size());
    {
        std::vector<uint8_t> flat;
        flat.reserve(sim.xb.size() * 3);
        for (auto& e : sim.xb) { flat.push_back(e[0]); flat.push_back(e[1]); flat.push_back(e[2]); }
        if (auto v = exp->get("xb_sha256"))
            ck.cmps("xb_sha256", v->str, sha::hex(flat.data(), flat.size()));
    }
    if (auto v = exp->get("xb")) {
        // run-length encoded: [count, kind, addr, data]
        size_t i = 0;
        for (auto& e : v->arr) {
            uint64_t n = (uint64_t)e->arr[0]->asInt();
            std::string kind = e->arr[1]->str;
            int a = (int)e->arr[2]->asInt(), d = (int)e->arr[3]->asInt();
            for (uint64_t k = 0; k < n; k++, i++) {
                if (i >= sim.xb.size()) { ck.f.add("xb: the transcript is short"); break; }
                if (std::string(XBK[sim.xb[i][0]]) != kind || sim.xb[i][1] != a ||
                    sim.xb[i][2] != d) {
                    char b[200];
                    snprintf(b, sizeof(b),
                             "xb[%zu]: expected %s 0x%02X 0x%02X, got %s 0x%02X 0x%02X",
                             i, kind.c_str(), a, d, XBK[sim.xb[i][0]],
                             sim.xb[i][1], sim.xb[i][2]);
                    ck.f.add(b);
                    break;
                }
            }
            if (ck.f.msgs.size() >= 12) break;
        }
    }
    if (ckexp && ck_i != ckexp->arr.size()) {
        char b[120]; snprintf(b, sizeof(b),
            "checkpoints: expected %zu, took %zu", ckexp->arr.size(), ck_i);
        ck.f.add(b);
    }

    delete sim.dut;
    if (ck.f.bad()) {
        printf("FAIL  %-44s %s\n", c.id.c_str(), c.note.c_str());
        for (auto& m : ck.f.msgs) printf("        %s\n", m.c_str());
        res.fail++;
        return 1;
    }
    if (g_opt.verbose) printf("PASS  %-44s %s\n", c.id.c_str(), c.note.c_str());
    res.pass++;
    return 0;
}

// ===========================================================================
// Loading
// ===========================================================================

static bool parse_case(const std::string& line, Case& c)
{
    JParser jp(line);
    auto o = jp.parse();
    if (!jp.ok || !o || o->kind != JVal::OBJ) return false;
    auto S = [&](const char* k, std::string& d) { if (auto v = o->get(k)) d = v->str; };
    S("id", c.id); S("family", c.family); S("note", c.note);
    S("variant", c.variant); S("roms", c.roms);
    S("rom1_sha256", c.rom1_sha256); S("rom2_sha256", c.rom2_sha256);
    if (auto v = o->get("quanta")) c.quanta = (uint64_t)v->asInt();
    if (auto v = o->get("btn")) c.btn = (uint32_t)v->asInt();
    if (auto v = o->get("buttons")) c.btn = (uint32_t)v->asInt();
    auto blob = [&](const char* k, std::map<uint32_t, std::vector<uint8_t>>& m) {
        if (auto v = o->get(k))
            for (auto& kv : v->obj)
                m[(uint32_t)strtoul(kv.first.c_str(), nullptr, 16)] = unhex(kv.second->str);
    };
    blob("prog", c.prog); blob("ext", c.ext); blob("state0", c.state0);
    if (auto v = o->get("snd_tape")) c.snd_tape = unhex(v->str);
    if (auto v = o->get("cmp_tape")) c.cmp_tape = unhex(v->str);
    if (auto v = o->get("serial"))
        for (auto& e : v->arr) {
            Op op; op.q = (uint64_t)e->arr[0]->asInt();
            for (auto& b : e->arr[1]->arr) op.bytes.push_back((uint8_t)b->asInt());
            c.serial.push_back(op);
        }
    if (auto v = o->get("irq0"))
        for (auto& e : v->arr)
            c.irq0.push_back({(uint64_t)e->arr[0]->asInt(), (int)e->arr[1]->asInt()});
    if (auto v = o->get("lines"))
        for (auto& e : v->arr)
            c.lines.push_back({(uint64_t)e->arr[0]->asInt(),
                               (uint64_t)e->arr[1]->asInt(),
                               (uint64_t)e->arr[2]->asInt()});
    if (auto v = o->get("reset_at"))
        for (auto& e : v->arr) c.reset_at.push_back((uint64_t)e->asInt());
    if (auto v = o->get("checkpoint_at"))
        for (auto& e : v->arr) c.checkpoint_at.push_back((uint64_t)e->asInt());
    c.expect = o->get("expect");
    if (!c.expect) return false;
    if (c.variant.empty()) c.variant = "mk2";
    return true;
}

static void gather(const std::string& path, std::vector<std::string>& files)
{
    if (path.size() > 6 && path.substr(path.size() - 6) == ".jsonl") {
        files.push_back(path);
        return;
    }
    static const char* NAMES[] = {
        "core.jsonl", "addr.jsonl", "stack.jsonl", "flow.jsonl", "exc.jsonl",
        "quirks.jsonl", "field.jsonl", "timer.jsonl", "serial.jsonl",
        "analog.jsonl", "irq.jsonl", "glue.jsonl", "reset.jsonl",
        "session.jsonl"};
    for (const char* n : NAMES) {
        std::string p = path + "/" + n;
        std::ifstream f(p);
        if (f) files.push_back(p);
    }
}

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    std::vector<std::string> pos;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto nx = [&]() { return (i + 1 < argc) ? std::string(argv[++i]) : std::string(); };
        if (a == "--mk1-rom1") g_opt.mk1_rom1 = nx();
        else if (a == "--mk1-rom2") g_opt.mk1_rom2 = nx();
        else if (a == "--mk2-rom1") g_opt.mk2_rom1 = nx();
        else if (a == "--mk2-rom2") g_opt.mk2_rom2 = nx();
        else if (a == "--xb-latency") g_opt.xb_latency = atoi(nx().c_str());
        else if (a == "--max-quanta") g_opt.max_quanta = strtoull(nx().c_str(), nullptr, 0);
        else if (a == "--stop-on-fail") g_opt.stop_on_fail = true;
        else if (a == "--allow-skip") g_opt.allow_skip = true;
        else if (a == "-v") g_opt.verbose = true;
        else if (a == "-q") g_opt.quiet = true;
        else if (a.size() && a[0] == '+') continue;      // Verilator plusargs
        else if (a.size() && a[0] == '-') { fprintf(stderr, "unknown option %s\n", a.c_str()); return 2; }
        else pos.push_back(a);
    }
    if (pos.empty()) {
        fprintf(stderr,
                "usage: Vh8532_cpu <vectors-dir-or-file>\n"
                "                  [--mk1-rom1 f --mk1-rom2 f]\n"
                "                  [--mk2-rom1 f --mk2-rom2 f]\n"
                "                  [--xb-latency n] [--max-quanta n]\n"
                "                  [--stop-on-fail] [--allow-skip] [-v|-q]\n");
        return 2;
    }
    g_opt.vectors = pos[0];

    auto load_set = [&](const char* tag, const std::string& a, const std::string& b) {
        if (a.empty() || b.empty()) return;
        Loaded L;
        if (read_file(a, L.rom1) && read_file(b, L.rom2)) {
            L.have = true;
            g_roms[tag] = L;
        } else {
            fprintf(stderr, "cannot read the %s control ROMs\n", tag);
        }
    };
    load_set("sc55-mk1", g_opt.mk1_rom1, g_opt.mk1_rom2);
    load_set("sc55-mk2", g_opt.mk2_rom1, g_opt.mk2_rom2);

    std::vector<std::string> files;
    gather(g_opt.vectors, files);
    if (files.empty()) { fprintf(stderr, "no vector files at %s\n", g_opt.vectors.c_str()); return 2; }

    Result res;
    for (auto& path : files) {
        std::ifstream f(path);
        std::string line;
        Result before = res;
        while (std::getline(f, line)) {
            if (line.empty() || line[0] == '#') continue;
            Case c;
            if (!parse_case(line, c)) {
                printf("ERROR %-40s malformed case\n", path.c_str());
                res.error++;
                continue;
            }
            if (g_opt.max_quanta && c.quanta > g_opt.max_quanta) { res.skip++; continue; }
            if (!c.roms.empty()) {
                auto it = g_roms.find(c.roms);
                if (it == g_roms.end() || !it->second.have) {
                    if (g_opt.verbose)
                        printf("SKIP  %-44s needs the %s control ROMs\n",
                               c.id.c_str(), c.roms.c_str());
                    res.skip++;
                    continue;
                }
                bool bad = false;
                if (auto v = c_rom_digest(c, "rom1_sha256"))
                    if (*v != sha::hex(it->second.rom1.data(), it->second.rom1.size())) bad = true;
                if (auto v = c_rom_digest(c, "rom2_sha256"))
                    if (*v != sha::hex(it->second.rom2.data(), it->second.rom2.size())) bad = true;
                if (bad) {
                    printf("SKIP  %-44s the %s control ROMs are a different "
                           "revision\n", c.id.c_str(), c.roms.c_str());
                    res.skip++;
                    continue;
                }
            }
            int r = run_case(c, res);
            if (r == 2) { res.skip++; continue; }
            if (r && g_opt.stop_on_fail) goto done;
        }
        if (!g_opt.quiet) {
            size_t slash = path.find_last_of('/');
            printf("%-16s pass %5d  fail %4d  skip %4d  error %3d\n",
                   path.substr(slash == std::string::npos ? 0 : slash + 1).c_str(),
                   res.pass - before.pass, res.fail - before.fail,
                   res.skip - before.skip, res.error - before.error);
        }
    }
done:
    printf("TOTAL %d pass, %d fail, %d skip, %d error\n",
           res.pass, res.fail, res.skip, res.error);
    if (res.fail || res.error) return 1;
    if (res.skip && !g_opt.allow_skip) return 3;
    return 0;
}

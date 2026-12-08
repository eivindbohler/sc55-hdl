// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler

// =============================================================================
// Verification harness for the sub-MCU module contract in ../port-contract.md.
//
// It drives every pin, serves the program-memory fetch port, presents serial
// bytes on the receive line, issues host-window accesses, replays the vector
// corpus in ../vectors/ and reports pass or fail per case.
//
// Self-contained: the JSON reader and the SHA-256 used for the state digest
// are below.  Verilator 5.x and a C++17 compiler are the only requirements.
// =============================================================================

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cctype>
#include <string>
#include <vector>
#include <array>
#include <map>
#include <memory>
#include <algorithm>

#include "verilated.h"
#include "Vsm37450_cpu.h"

// -----------------------------------------------------------------------------
// SHA-256
// -----------------------------------------------------------------------------

namespace sha {

struct Ctx {
    uint32_t h[8];
    uint64_t len;
    uint8_t buf[64];
    size_t n;
};

static const uint32_t K[64] = {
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
    0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u };

static inline uint32_t ror(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

static void block(Ctx& c, const uint8_t* p)
{
    uint32_t w[64];
    for (int i = 0; i < 16; i++)
        w[i] = (uint32_t)p[4*i] << 24 | (uint32_t)p[4*i+1] << 16 |
               (uint32_t)p[4*i+2] << 8 | (uint32_t)p[4*i+3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = ror(w[i-15],7) ^ ror(w[i-15],18) ^ (w[i-15] >> 3);
        uint32_t s1 = ror(w[i-2],17) ^ ror(w[i-2],19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    uint32_t a=c.h[0],b=c.h[1],cc=c.h[2],d=c.h[3],e=c.h[4],f=c.h[5],g=c.h[6],h=c.h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = ror(e,6) ^ ror(e,11) ^ ror(e,25);
        uint32_t ch = (e & f) ^ (~e & g);
        uint32_t t1 = h + S1 + ch + K[i] + w[i];
        uint32_t S0 = ror(a,2) ^ ror(a,13) ^ ror(a,22);
        uint32_t mj = (a & b) ^ (a & cc) ^ (b & cc);
        uint32_t t2 = S0 + mj;
        h=g; g=f; f=e; e=d+t1; d=cc; cc=b; b=a; a=t1+t2;
    }
    c.h[0]+=a; c.h[1]+=b; c.h[2]+=cc; c.h[3]+=d;
    c.h[4]+=e; c.h[5]+=f; c.h[6]+=g; c.h[7]+=h;
}

static void init(Ctx& c)
{
    c.h[0]=0x6a09e667u; c.h[1]=0xbb67ae85u; c.h[2]=0x3c6ef372u; c.h[3]=0xa54ff53au;
    c.h[4]=0x510e527fu; c.h[5]=0x9b05688cu; c.h[6]=0x1f83d9abu; c.h[7]=0x5be0cd19u;
    c.len = 0; c.n = 0;
}

static void update(Ctx& c, const uint8_t* p, size_t n)
{
    c.len += n;
    while (n) {
        size_t k = std::min(n, sizeof(c.buf) - c.n);
        memcpy(c.buf + c.n, p, k);
        c.n += k; p += k; n -= k;
        if (c.n == 64) { block(c, c.buf); c.n = 0; }
    }
}

static std::string final(Ctx& c)
{
    uint64_t bits = c.len * 8;
    uint8_t pad = 0x80;
    update(c, &pad, 1);
    uint8_t z = 0;
    while (c.n != 56) update(c, &z, 1);
    uint8_t l[8];
    for (int i = 0; i < 8; i++) l[i] = (uint8_t)(bits >> (56 - 8*i));
    c.len -= 8;                       // the length bytes are not message data
    update(c, l, 8);
    char out[65];
    for (int i = 0; i < 8; i++) snprintf(out + i*8, 9, "%08x", c.h[i]);
    return std::string(out, 64);
}

static std::string hex(const std::vector<uint8_t>& v)
{
    Ctx c; init(c);
    if (!v.empty()) update(c, v.data(), v.size());
    return final(c);
}

}  // namespace sha

// -----------------------------------------------------------------------------
// JSON
// -----------------------------------------------------------------------------

struct JV;
using JPtr = std::shared_ptr<JV>;

struct JV {
    enum Kind { NUL, BOOL, NUM, STR, ARR, OBJ } kind = NUL;
    bool b = false;
    double num = 0;
    std::string str;
    std::vector<JPtr> arr;
    std::vector<std::pair<std::string, JPtr>> obj;

    const JPtr* find(const std::string& k) const {
        for (auto& e : obj) if (e.first == k) return &e.second;
        return nullptr;
    }
    bool has(const std::string& k) const { return find(k) != nullptr; }
    const JV& at(const std::string& k) const { return *(*find(k)); }
};

struct JParser {
    const char* p;
    const char* end;
    std::string err;

    void ws() { while (p < end && (*p==' '||*p=='\t'||*p=='\n'||*p=='\r')) p++; }

    JPtr parse() {
        ws();
        if (p >= end) { err = "empty"; return nullptr; }
        char c = *p;
        if (c == '{') return object();
        if (c == '[') return array();
        if (c == '"') { auto v = std::make_shared<JV>(); v->kind = JV::STR;
                        if (!string(v->str)) return nullptr; return v; }
        if (c == 't' || c == 'f') {
            auto v = std::make_shared<JV>(); v->kind = JV::BOOL;
            if (end - p >= 4 && !strncmp(p, "true", 4)) { v->b = true; p += 4; return v; }
            if (end - p >= 5 && !strncmp(p, "false", 5)) { v->b = false; p += 5; return v; }
            err = "bad literal"; return nullptr;
        }
        if (c == 'n') {
            if (end - p >= 4 && !strncmp(p, "null", 4)) { p += 4; return std::make_shared<JV>(); }
            err = "bad literal"; return nullptr;
        }
        return number();
    }

    JPtr number() {
        const char* s = p;
        if (p < end && (*p == '-' || *p == '+')) p++;
        while (p < end && (isdigit((unsigned char)*p) || *p=='.' || *p=='e' ||
                           *p=='E' || *p=='-' || *p=='+')) p++;
        if (s == p) { err = "bad number"; return nullptr; }
        auto v = std::make_shared<JV>();
        v->kind = JV::NUM;
        v->num = strtod(std::string(s, p - s).c_str(), nullptr);
        return v;
    }

    bool string(std::string& out) {
        if (p >= end || *p != '"') { err = "expected string"; return false; }
        p++;
        while (p < end && *p != '"') {
            if (*p == '\\') {
                p++;
                if (p >= end) { err = "bad escape"; return false; }
                char e = *p++;
                switch (e) {
                    case 'n': out += '\n'; break;
                    case 't': out += '\t'; break;
                    case 'r': out += '\r'; break;
                    case 'b': out += '\b'; break;
                    case 'f': out += '\f'; break;
                    case 'u': {
                        if (end - p < 4) { err = "bad \\u"; return false; }
                        unsigned cp = (unsigned)strtoul(std::string(p, 4).c_str(), nullptr, 16);
                        p += 4;
                        if (cp < 0x80) out += (char)cp;
                        else if (cp < 0x800) {
                            out += (char)(0xC0 | (cp >> 6));
                            out += (char)(0x80 | (cp & 0x3F));
                        } else {
                            out += (char)(0xE0 | (cp >> 12));
                            out += (char)(0x80 | ((cp >> 6) & 0x3F));
                            out += (char)(0x80 | (cp & 0x3F));
                        }
                        break;
                    }
                    default: out += e; break;
                }
            } else out += *p++;
        }
        if (p >= end) { err = "unterminated string"; return false; }
        p++;
        return true;
    }

    JPtr array() {
        auto v = std::make_shared<JV>(); v->kind = JV::ARR;
        p++; ws();
        if (p < end && *p == ']') { p++; return v; }
        for (;;) {
            auto e = parse();
            if (!e) return nullptr;
            v->arr.push_back(e);
            ws();
            if (p < end && *p == ',') { p++; ws(); continue; }
            if (p < end && *p == ']') { p++; return v; }
            err = "expected , or ]"; return nullptr;
        }
    }

    JPtr object() {
        auto v = std::make_shared<JV>(); v->kind = JV::OBJ;
        p++; ws();
        if (p < end && *p == '}') { p++; return v; }
        for (;;) {
            std::string k;
            ws();
            if (!string(k)) return nullptr;
            ws();
            if (p >= end || *p != ':') { err = "expected :"; return nullptr; }
            p++;
            auto e = parse();
            if (!e) return nullptr;
            v->obj.emplace_back(k, e);
            ws();
            if (p < end && *p == ',') { p++; continue; }
            if (p < end && *p == '}') { p++; return v; }
            err = "expected , or }"; return nullptr;
        }
    }
};

// An integer field may be a JSON number or a "0x.." / "0b.." string.
static bool jint(const JV& v, long long& out)
{
    if (v.kind == JV::NUM) { out = (long long)v.num; return true; }
    if (v.kind == JV::STR) {
        out = (long long)strtoll(v.str.c_str(), nullptr, 0);
        return true;
    }
    return false;
}

static long long jint(const JV& v) { long long x = 0; jint(v, x); return x; }

// -----------------------------------------------------------------------------
// harness
// -----------------------------------------------------------------------------

static const int    RESET_CYCLES   = 4;
static const int    INIT_LIMIT     = 65536;
static const int    SLOT_LIMIT     = 4096;      // clk cycles per service slot
static const int    HANDSHAKE_LIMIT = 4096;

struct Options {
    std::string path;
    std::string rom;
    int pm_latency = 0;
    int verbose = 0;
    bool stop_on_fail = false;
    bool allow_skip = false;
    long long max_slots = 0;                    // 0 = no limit
};

struct Observed {
    uint8_t a=0,x=0,y=0,s=0,ps=0,sleep=0;
    uint16_t pc=0;
    uint64_t cyc=0;
    long long retired=0;
    std::vector<uint8_t> state;                 // canonical 392-byte image
    std::string state_sha;
    int ga=0;
    long long ga_edges=0;
    long long serial_taken=0;
    std::vector<uint8_t> host_reads;
    std::vector<std::array<long long,3>> sw;    // slot, addr, data
    std::vector<std::string> ckpt_sha;
    std::vector<long long> ckpt_cyc, ckpt_slot, ckpt_ret, ckpt_pc, ckpt_s,
                           ckpt_sleep;
};

class Bench {
public:
    Bench(Vsm37450_cpu* dut, const Options& o) : d(dut), opt(o) {}

    Vsm37450_cpu* d;
    const Options& opt;
    std::vector<uint8_t> image = std::vector<uint8_t>(4096, 0);
    std::vector<uint8_t> rxq;
    size_t rxq_head = 0;
    int pm_wait = 0;
    int last_req = 0;
    long long ga_edges = 0;
    long long serial_taken = 0;
    std::vector<std::array<long long,3>> sw;
    long long slot_now = 0;
    std::string fault;

    void tick() {
        // --- serve the program memory fetch port -------------------------
        if (d->pm_req) {
            if (pm_wait >= opt.pm_latency) {
                d->pm_data = image[d->pm_addr & 0xFFF];
                d->pm_ack = 1;
            } else {
                pm_wait++;
                d->pm_ack = 0;
            }
        } else {
            pm_wait = 0;
            d->pm_ack = 0;
        }
        // --- present the serial line ------------------------------------
        d->rx_valid = (rxq_head < rxq.size()) ? 1 : 0;
        d->rx_data  = (rxq_head < rxq.size()) ? rxq[rxq_head] : 0;

        d->clk = 0; d->eval();
        d->clk = 1; d->eval();

        if (d->pm_ack && d->pm_req) pm_wait = 0;
        if (d->rx_take && rxq_head < rxq.size()) { rxq_head++; serial_taken++; }
        if (d->req_out != last_req) { last_req = d->req_out; ga_edges++; }
        if (d->sw_valid)
            sw.push_back({slot_now, (long long)d->sw_addr, (long long)d->sw_data});
    }

    void reset() {
        d->rst_n = 0;
        d->step = 0; d->h_req = 0; d->h_we = 0; d->h_addr = 0; d->h_wdata = 0;
        d->dbg_sel = 0; d->dbg_idx = 0;
        for (int i = 0; i < RESET_CYCLES; i++) tick();
        d->rst_n = 1;
        last_req = 0;
        int n = 0;
        while (d->busy && n < INIT_LIMIT) { tick(); n++; }
        if (n >= INIT_LIMIT) fault = "initialisation did not complete";
        last_req = d->req_out;
    }

    // one service slot
    bool run_slot() {
        int n = 0;
        while (d->busy && n < SLOT_LIMIT) { tick(); n++; }
        if (n >= SLOT_LIMIT) { fault = "busy never released before a step"; return false; }
        d->step = 1;
        tick();
        d->step = 0;
        n = 0;
        while (!d->retire && n < SLOT_LIMIT) { tick(); n++; }
        if (n >= SLOT_LIMIT) { fault = "retire did not arrive within the slot watchdog"; return false; }
        bool exec = d->did_exec;
        tick();                       // retire is one cycle
        slot_now++;
        return exec;
    }

    bool host_op(bool we, uint8_t addr, uint8_t wdata, uint8_t* rdata) {
        d->h_req = 1; d->h_we = we ? 1 : 0;
        d->h_addr = addr; d->h_wdata = wdata;
        int n = 0;
        while (!d->h_ack && n < HANDSHAKE_LIMIT) { tick(); n++; }
        if (n >= HANDSHAKE_LIMIT) { fault = "the host window never acknowledged"; return false; }
        if (rdata) *rdata = d->h_rdata;
        tick();
        d->h_req = 0; d->h_we = 0;
        return true;
    }

    uint8_t dbg(int sel, int idx) {
        d->dbg_sel = sel; d->dbg_idx = idx;
        d->eval();
        return d->dbg_rdata;
    }

    std::vector<uint8_t> state_image() {
        std::vector<uint8_t> v;
        v.reserve(392);
        for (int i = 0; i < 128; i++) v.push_back(dbg(0, i));
        for (int i = 0; i < 192; i++) v.push_back(dbg(1, i));
        for (int i = 0; i < 24;  i++) v.push_back(dbg(2, i));
        for (int i = 0; i < 32;  i++) v.push_back(dbg(3, i));
        for (int i = 0; i < 8;   i++) v.push_back(dbg(4, i));
        for (int i = 0; i < 8;   i++) v.push_back(dbg(5, i));
        return v;
    }
};

// -----------------------------------------------------------------------------
// case execution
// -----------------------------------------------------------------------------

struct Event {
    std::vector<uint8_t> serial;
    std::vector<std::array<long long,3>> host;   // is_write, addr, value
    bool reset = false;
    bool checkpoint = false;
};

static bool build_image(const JV& c, const Options& opt,
                        std::vector<uint8_t>& img, std::string& why,
                        bool& skip)
{
    img.assign(4096, 0);
    std::string rom = c.has("rom") ? c.at("rom").str : "synthetic";
    if (rom == "synthetic") {
        if (!c.has("image")) { why = "synthetic case with no image"; return false; }
        for (auto& e : c.at("image").obj) {
            long long off = strtoll(e.first.c_str(), nullptr, 16);
            const std::string& h = e.second->str;
            for (size_t i = 0; i * 2 + 1 < h.size() + 1 && i * 2 + 2 <= h.size(); i++) {
                unsigned b = (unsigned)strtoul(h.substr(i * 2, 2).c_str(), nullptr, 16);
                img[(size_t)((off + (long long)i) & 0xFFF)] = (uint8_t)b;
            }
        }
        return true;
    }
    if (opt.rom.empty()) { skip = true; why = "needs the control ROM (--rom)"; return false; }
    FILE* f = fopen(opt.rom.c_str(), "rb");
    if (!f) { why = "cannot open " + opt.rom; return false; }
    size_t n = fread(img.data(), 1, 4096, f);
    fclose(f);
    if (n != 4096) { why = "the control ROM must be 4096 bytes"; return false; }
    return true;
}

static bool run_case(Bench& b, const JV& c, Observed& ob, std::string& why)
{
    long long slots = c.has("slots") ? jint(c.at("slots")) : 0;

    std::map<long long, Event> ev;
    if (c.has("serial"))
        for (auto& e : c.at("serial").arr) {
            long long s = jint(*e->arr[0]);
            for (auto& x : e->arr[1]->arr) ev[s].serial.push_back((uint8_t)jint(*x));
        }
    if (c.has("host"))
        for (auto& e : c.at("host").arr) {
            long long s = jint(*e->arr[0]);
            for (auto& x : e->arr[1]->arr) {
                const JV& op = *x;
                bool w = (op.arr[0]->str == "w");
                long long addr = jint(*op.arr[1]);
                long long val = w ? jint(*op.arr[2]) : 0;
                ev[s].host.push_back({w ? 1LL : 0LL, addr, val});
            }
        }
    if (c.has("reset_at"))
        for (auto& e : c.at("reset_at").arr) ev[jint(*e)].reset = true;
    if (c.has("checkpoint_at"))
        for (auto& e : c.at("checkpoint_at").arr) ev[jint(*e)].checkpoint = true;

    b.reset();
    if (!b.fault.empty()) { why = b.fault; return false; }

    long long retired = 0;
    for (long long s = 0; s <= slots; s++) {
        auto it = ev.find(s);
        if (it != ev.end()) {
            Event& e = it->second;
            for (uint8_t byte : e.serial) b.rxq.push_back(byte);
            for (auto& h : e.host) {
                uint8_t rd = 0;
                if (!b.host_op(h[0] != 0, (uint8_t)h[1], (uint8_t)h[2],
                               h[0] ? nullptr : &rd)) { why = b.fault; return false; }
                if (!h[0]) ob.host_reads.push_back(rd);
            }
            if (e.reset) {
                b.reset();
                if (!b.fault.empty()) { why = b.fault; return false; }
            }
            if (e.checkpoint) {
                auto img = b.state_image();
                ob.ckpt_sha.push_back(sha::hex(img));
                ob.ckpt_cyc.push_back((long long)b.d->clk_count);
                ob.ckpt_slot.push_back(s);
                ob.ckpt_ret.push_back(retired);
                ob.ckpt_pc.push_back((long long)(img[381] | (img[382] << 8)));
                ob.ckpt_s.push_back(img[379]);
                ob.ckpt_sleep.push_back(img[383]);
            }
        }
        if (s == slots) break;
        bool exec = b.run_slot();
        if (!b.fault.empty()) { why = b.fault; return false; }
        if (exec) retired++;
    }

    ob.state = b.state_image();
    ob.state_sha = sha::hex(ob.state);
    ob.a = ob.state[376]; ob.x = ob.state[377]; ob.y = ob.state[378];
    ob.s = ob.state[379]; ob.ps = ob.state[380];
    ob.pc = (uint16_t)(ob.state[381] | (ob.state[382] << 8));
    ob.sleep = ob.state[383];
    ob.cyc = b.d->clk_count;
    ob.retired = retired;
    ob.ga = b.d->req_out;
    ob.ga_edges = b.ga_edges;
    ob.serial_taken = b.serial_taken;
    ob.sw = b.sw;
    return true;
}

// -----------------------------------------------------------------------------
// comparison
// -----------------------------------------------------------------------------

struct Report { std::vector<std::string> bad; };

static void cmp_i(Report& r, const char* k, long long want, long long got)
{
    if (want != got) {
        char buf[160];
        snprintf(buf, sizeof(buf), "%s: expected %lld, observed %lld", k, want, got);
        r.bad.push_back(buf);
    }
}

static void cmp_s(Report& r, const char* k, const std::string& want,
                  const std::string& got)
{
    if (want != got)
        r.bad.push_back(std::string(k) + ": expected " + want + ", observed " + got);
}

static void cmp_sparse(Report& r, const char* k, const JV& want,
                       const std::vector<uint8_t>& buf, size_t base, size_t len)
{
    // every named offset must match, and every offset not named must be zero
    std::vector<int> named(len, -1);
    for (auto& e : want.obj) {
        long long off = strtoll(e.first.c_str(), nullptr, 16);
        if (off < 0 || (size_t)off >= len) {
            r.bad.push_back(std::string(k) + ": offset " + e.first + " out of range");
            continue;
        }
        named[(size_t)off] = (int)jint(*e.second);
    }
    for (size_t i = 0; i < len; i++) {
        int w = named[i] < 0 ? 0 : named[i];
        int g = buf[base + i];
        if (w != g) {
            char b[160];
            snprintf(b, sizeof(b), "%s[0x%02x]: expected 0x%02x, observed 0x%02x",
                     k, (unsigned)i, (unsigned)w, (unsigned)g);
            r.bad.push_back(b);
            if (r.bad.size() > 24) return;
        }
    }
}

static const char* KNOWN[] = {
    "regs", "pc", "sleep", "cyc", "retired", "state_sha256", "ga", "ga_edges",
    "serial_taken", "ram", "shared", "flags", "sfr", "ram_sha256",
    "shared_sha256", "flags_sha256", "sfr_sha256", "ports", "timer", "rx",
    "host_reads", "host_reads_n", "host_reads_sha256", "host_reads_tail",
    "sm_writes", "sm_writes_n", "sm_writes_sha256", "sm_writes_tail",
    "checkpoints", nullptr };

static void compare(Report& r, const JV& exp, const Observed& ob)
{
    for (auto& e : exp.obj) {
        bool known = false;
        for (int i = 0; KNOWN[i]; i++) if (e.first == KNOWN[i]) { known = true; break; }
        if (!known)
            r.bad.push_back("unsupported expect key '" + e.first + "'");
    }
    if (exp.has("regs")) {
        const JV& g = exp.at("regs");
        if (g.has("a")) cmp_i(r, "a", jint(g.at("a")), ob.a);
        if (g.has("x")) cmp_i(r, "x", jint(g.at("x")), ob.x);
        if (g.has("y")) cmp_i(r, "y", jint(g.at("y")), ob.y);
        if (g.has("s")) cmp_i(r, "s", jint(g.at("s")), ob.s);
        if (g.has("ps")) cmp_i(r, "ps", jint(g.at("ps")), ob.ps);
    }
    if (exp.has("pc")) cmp_i(r, "pc", jint(exp.at("pc")), ob.pc);
    if (exp.has("sleep")) cmp_i(r, "sleep", jint(exp.at("sleep")), ob.sleep);
    if (exp.has("cyc")) cmp_i(r, "cyc", jint(exp.at("cyc")), (long long)ob.cyc);
    if (exp.has("retired")) cmp_i(r, "retired", jint(exp.at("retired")), ob.retired);
    if (exp.has("state_sha256"))
        cmp_s(r, "state_sha256", exp.at("state_sha256").str, ob.state_sha);
    if (exp.has("ga")) cmp_i(r, "ga", jint(exp.at("ga")), ob.ga);
    if (exp.has("ga_edges")) cmp_i(r, "ga_edges", jint(exp.at("ga_edges")), ob.ga_edges);
    if (exp.has("serial_taken"))
        cmp_i(r, "serial_taken", jint(exp.at("serial_taken")), ob.serial_taken);

    if (exp.has("ram")) cmp_sparse(r, "ram", exp.at("ram"), ob.state, 0, 128);
    if (exp.has("shared")) cmp_sparse(r, "shared", exp.at("shared"), ob.state, 128, 192);
    if (exp.has("flags")) cmp_sparse(r, "flags", exp.at("flags"), ob.state, 320, 24);
    if (exp.has("sfr")) cmp_sparse(r, "sfr", exp.at("sfr"), ob.state, 344, 32);
    struct { const char* k; size_t base, len; } BIG[] = {
        {"ram_sha256", 0, 128}, {"shared_sha256", 128, 192},
        {"flags_sha256", 320, 24}, {"sfr_sha256", 344, 32} };
    for (auto& g : BIG)
        if (exp.has(g.k)) {
            std::vector<uint8_t> v(ob.state.begin() + g.base,
                                   ob.state.begin() + g.base + g.len);
            cmp_s(r, g.k, exp.at(g.k).str, sha::hex(v));
        }
    if (exp.has("ports")) {
        const JV& g = exp.at("ports");
        static const char* nm[4] = {"p0", "p1", "p0_dir", "p1_dir"};
        static const int ix[4] = {388, 389, 386, 387};
        for (size_t i = 0; i < g.arr.size() && i < 4; i++)
            cmp_i(r, nm[i], jint(*g.arr[i]), ob.state[ix[i]]);
    }
    if (exp.has("timer")) {
        const JV& g = exp.at("timer");
        if (g.arr.size() > 0) cmp_i(r, "prescaler", jint(*g.arr[0]), ob.state[384]);
        if (g.arr.size() > 1) cmp_i(r, "counter", jint(*g.arr[1]), ob.state[385]);
    }
    if (exp.has("rx")) {
        const JV& g = exp.at("rx");
        if (g.arr.size() > 0) cmp_i(r, "rx_byte", jint(*g.arr[0]), ob.state[390]);
        if (g.arr.size() > 1) cmp_i(r, "rx_full", jint(*g.arr[1]), ob.state[391]);
    }
    if (exp.has("host_reads")) {
        const JV& g = exp.at("host_reads");
        cmp_i(r, "host_reads count", (long long)g.arr.size(),
              (long long)ob.host_reads.size());
        for (size_t i = 0; i < g.arr.size() && i < ob.host_reads.size(); i++) {
            long long w = jint(*g.arr[i]);
            if (w != ob.host_reads[i]) {
                char b[128];
                snprintf(b, sizeof(b), "host_reads[%zu]: expected 0x%02x, observed 0x%02x",
                         i, (unsigned)w, (unsigned)ob.host_reads[i]);
                r.bad.push_back(b);
                if (r.bad.size() > 24) break;
            }
        }
    }
    if (exp.has("host_reads_n"))
        cmp_i(r, "host_reads_n", jint(exp.at("host_reads_n")),
              (long long)ob.host_reads.size());
    if (exp.has("host_reads_sha256"))
        cmp_s(r, "host_reads_sha256", exp.at("host_reads_sha256").str,
              sha::hex(ob.host_reads));
    if (exp.has("host_reads_tail")) {
        const JV& g = exp.at("host_reads_tail");
        size_t n = g.arr.size();
        if (ob.host_reads.size() >= n)
            for (size_t i = 0; i < n; i++)
                cmp_i(r, "host_reads_tail", jint(*g.arr[i]),
                      ob.host_reads[ob.host_reads.size() - n + i]);
    }
    if (exp.has("sm_writes")) {
        const JV& g = exp.at("sm_writes");
        cmp_i(r, "sm_writes count", (long long)g.arr.size(), (long long)ob.sw.size());
        for (size_t i = 0; i < g.arr.size() && i < ob.sw.size(); i++) {
            long long ws = jint(*g.arr[i]->arr[0]);
            long long wa = jint(*g.arr[i]->arr[1]);
            long long wd = jint(*g.arr[i]->arr[2]);
            if (ws != ob.sw[i][0] || wa != ob.sw[i][1] || wd != ob.sw[i][2]) {
                char b[192];
                snprintf(b, sizeof(b),
                         "sm_writes[%zu]: expected [%lld,0x%02x,0x%02x], "
                         "observed [%lld,0x%02x,0x%02x]", i, ws, (unsigned)wa,
                         (unsigned)wd, ob.sw[i][0], (unsigned)ob.sw[i][1],
                         (unsigned)ob.sw[i][2]);
                r.bad.push_back(b);
                if (r.bad.size() > 24) break;
            }
        }
    }
    if (exp.has("sm_writes_n"))
        cmp_i(r, "sm_writes_n", jint(exp.at("sm_writes_n")), (long long)ob.sw.size());
    if (exp.has("sm_writes_sha256")) {
        std::vector<uint8_t> v;
        for (auto& w : ob.sw) { v.push_back((uint8_t)w[1]); v.push_back((uint8_t)w[2]); }
        cmp_s(r, "sm_writes_sha256", exp.at("sm_writes_sha256").str, sha::hex(v));
    }
    if (exp.has("sm_writes_tail")) {
        const JV& g = exp.at("sm_writes_tail");
        size_t n = g.arr.size();
        if (ob.sw.size() >= n)
            for (size_t i = 0; i < n; i++) {
                size_t j = ob.sw.size() - n + i;
                cmp_i(r, "sm_writes_tail slot", jint(*g.arr[i]->arr[0]), ob.sw[j][0]);
                cmp_i(r, "sm_writes_tail addr", jint(*g.arr[i]->arr[1]), ob.sw[j][1]);
                cmp_i(r, "sm_writes_tail data", jint(*g.arr[i]->arr[2]), ob.sw[j][2]);
            }
    }
    if (exp.has("checkpoints")) {
        const JV& g = exp.at("checkpoints");
        cmp_i(r, "checkpoint count", (long long)g.arr.size(),
              (long long)ob.ckpt_sha.size());
        for (size_t i = 0; i < g.arr.size() && i < ob.ckpt_sha.size(); i++) {
            const JV& k = *g.arr[i];
            char tag[64];
            snprintf(tag, sizeof(tag), "checkpoint[%zu]", i);
            std::string t(tag);
            if (k.has("slot")) cmp_i(r, (t + ".slot").c_str(), jint(k.at("slot")), ob.ckpt_slot[i]);
            if (k.has("cyc")) cmp_i(r, (t + ".cyc").c_str(), jint(k.at("cyc")), ob.ckpt_cyc[i]);
            if (k.has("retired")) cmp_i(r, (t + ".retired").c_str(), jint(k.at("retired")), ob.ckpt_ret[i]);
            if (k.has("pc")) cmp_i(r, (t + ".pc").c_str(), jint(k.at("pc")), ob.ckpt_pc[i]);
            if (k.has("s")) cmp_i(r, (t + ".s").c_str(), jint(k.at("s")), ob.ckpt_s[i]);
            if (k.has("sleep")) cmp_i(r, (t + ".sleep").c_str(), jint(k.at("sleep")), ob.ckpt_sleep[i]);
            if (k.has("state_sha256"))
                cmp_s(r, (t + ".state_sha256").c_str(), k.at("state_sha256").str,
                      ob.ckpt_sha[i]);
            if (r.bad.size() > 24) break;
        }
    }
}

// -----------------------------------------------------------------------------
// main
// -----------------------------------------------------------------------------

static bool ends_with(const std::string& s, const char* suf)
{
    size_t n = strlen(suf);
    return s.size() >= n && s.compare(s.size() - n, n, suf) == 0;
}

static void list_files(const std::string& path, std::vector<std::string>& out)
{
    if (ends_with(path, ".jsonl")) { out.push_back(path); return; }
    static const char* NAMES[] = {
        "opcode.jsonl", "flags.jsonl", "addr.jsonl", "stack.jsonl",
        "irq.jsonl", "periph.jsonl", "reset.jsonl", "session.jsonl", nullptr };
    for (int i = 0; NAMES[i]; i++) {
        std::string p = path + "/" + NAMES[i];
        FILE* f = fopen(p.c_str(), "rb");
        if (f) { fclose(f); out.push_back(p); }
    }
}

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    Options opt;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--rom" && i + 1 < argc) opt.rom = argv[++i];
        else if (a == "--pm-latency" && i + 1 < argc) opt.pm_latency = atoi(argv[++i]);
        else if (a == "--max-slots" && i + 1 < argc) opt.max_slots = atoll(argv[++i]);
        else if (a == "--stop-on-fail") opt.stop_on_fail = true;
        else if (a == "--allow-skip") opt.allow_skip = true;
        else if (a == "-v") opt.verbose = 1;
        else if (a == "-q") opt.verbose = -1;
        else if (a.size() && a[0] == '-' && a[1] == '-') { /* verilator arg */ }
        else if (a.size() && a[0] == '+') { /* verilator plusarg */ }
        else if (opt.path.empty()) opt.path = a;
    }
    if (opt.path.empty()) {
        fprintf(stderr,
                "usage: Vsm37450_cpu <vectors-dir-or-file> [--rom <control-rom>]\n"
                "                    [--pm-latency n] [--max-slots n]\n"
                "                    [--stop-on-fail] [--allow-skip] [-v|-q]\n");
        return 2;
    }
    std::vector<std::string> files;
    list_files(opt.path, files);
    if (files.empty()) { fprintf(stderr, "no vector files under %s\n", opt.path.c_str()); return 2; }

    long long pass = 0, fail = 0, skip = 0, err = 0;
    for (auto& fn : files) {
        FILE* f = fopen(fn.c_str(), "rb");
        if (!f) { fprintf(stderr, "cannot open %s\n", fn.c_str()); return 2; }
        std::string all;
        char buf[65536];
        size_t n;
        while ((n = fread(buf, 1, sizeof(buf), f)) > 0) all.append(buf, n);
        fclose(f);

        long long fpass = 0, ffail = 0, fskip = 0, ferr = 0;
        size_t pos = 0;
        while (pos < all.size()) {
            size_t nl = all.find('\n', pos);
            if (nl == std::string::npos) nl = all.size();
            std::string line = all.substr(pos, nl - pos);
            pos = nl + 1;
            if (line.empty() || line[0] == '#') continue;

            JParser jp{line.c_str(), line.c_str() + line.size(), ""};
            JPtr root = jp.parse();
            if (!root || root->kind != JV::OBJ) {
                printf("ERROR %s: malformed case (%s)\n", fn.c_str(), jp.err.c_str());
                ferr++; continue;
            }
            const JV& c = *root;
            std::string id = c.has("id") ? c.at("id").str : "?";

            if (opt.max_slots && c.has("slots") && jint(c.at("slots")) > opt.max_slots) {
                if (opt.verbose > 0) printf("SKIP  %s (over --max-slots)\n", id.c_str());
                fskip++; continue;
            }

            std::vector<uint8_t> img;
            std::string why;
            bool sk = false;
            if (!build_image(c, opt, img, why, sk)) {
                if (sk) { if (opt.verbose > 0) printf("SKIP  %s: %s\n", id.c_str(), why.c_str());
                          fskip++; continue; }
                printf("ERROR %s: %s\n", id.c_str(), why.c_str());
                ferr++; continue;
            }

            auto dut = std::make_unique<Vsm37450_cpu>();
            Bench b(dut.get(), opt);
            b.image = img;
            Observed ob;
            if (!run_case(b, c, ob, why)) {
                printf("ERROR %s: %s\n", id.c_str(), why.c_str());
                ferr++;
                if (opt.stop_on_fail) { printf("stopping on first failure\n"); return 1; }
                continue;
            }
            Report r;
            if (c.has("expect")) compare(r, c.at("expect"), ob);
            if (r.bad.empty()) {
                fpass++;
                if (opt.verbose > 0) printf("PASS  %s\n", id.c_str());
            } else {
                ffail++;
                printf("FAIL  %s\n", id.c_str());
                for (size_t i = 0; i < r.bad.size() && i < 12; i++)
                    printf("        %s\n", r.bad[i].c_str());
                if (r.bad.size() > 12)
                    printf("        ... and %zu more\n", r.bad.size() - 12);
                if (opt.stop_on_fail) { printf("stopping on first failure\n"); return 1; }
            }
        }
        if (opt.verbose >= 0)
            printf("%-16s %5lld pass  %5lld fail  %5lld skip  %5lld error\n",
                   fn.c_str(), fpass, ffail, fskip, ferr);
        pass += fpass; fail += ffail; skip += fskip; err += ferr;
    }
    printf("TOTAL %lld pass, %lld fail, %lld skip, %lld error\n", pass, fail, skip, err);
    if (fail || err) return 1;
    if (skip && !opt.allow_skip) return 3;
    return 0;
}

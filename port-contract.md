<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# PCM engine — module port contract (chunk C8)

This chunk defines the **pin-level contract** of the synthesis engine module,
`pcm_engine`. It is normative for any implementation that must drop into the
integration described here: a host CPU model on one side, an external wave
memory server on the other, a stereo frame stream out.

Everything below is a statement about **what must happen at the pins**. It says
nothing about how the inside is built: pipeline depth, storage organisation,
state encoding, and cycles-per-tick are all free, subject only to the timing
budget in §9.

Companion chunks: `regmap.md` (what each register address means),
`math-*.md` (what the datapath computes), `quirks.md` (anomalies),
`vectors/` (the authority wherever this prose could be read two ways).

---

## 1. Module declaration

```systemverilog
module pcm_engine #(parameter bit MK1 = 1'b1) (
    // ---- clock / reset -------------------------------------------------
    input  logic               clk,
    input  logic               rst_n,

    // ---- host command port ---------------------------------------------
    input  logic  [1:0]        cmd,
    input  logic  [5:0]        addr,
    input  logic  [7:0]        wdata,
    output logic  [7:0]        rdata,
    output logic               cmd_busy,
    output logic               tick_done,
    output logic               irq_line,
    output logic [63:0]        cycle_count,

    // ---- audio frame port ------------------------------------------------
    output logic signed [31:0] samp_l0,
    output logic signed [31:0] samp_r0,
    output logic signed [31:0] samp_l1,
    output logic signed [31:0] samp_r1,
    output logic  [1:0]        samp_n,

    // ---- external wave memory fetch --------------------------------------
    output logic               wv_req,
    output logic [23:0]        wv_a,
    output logic  [4:0]        wv_slot,
    input  logic  [7:0]        wv_data,
    input  logic               wv_ack,

    // ---- reserved loader port (tie inactive) -----------------------------
    input  logic               rom_we,
    input  logic  [1:0]        rom_sel,
    input  logic [20:0]        rom_addr,
    input  logic  [7:0]        rom_data,

    // ---- observability (verification only) -------------------------------
    output logic [63:0]        state_hash,
    input  logic  [4:0]        dbg_slot,
    input  logic  [3:0]        dbg_idx,
    output logic [31:0]        dbg_state32,
    output logic [15:0]        dbg_state16,
    output logic signed [31:0] dbg_mix_l,
    output logic signed [31:0] dbg_mix_r,
    output logic signed [31:0] dbg_fx0,
    output logic signed [31:0] dbg_fx1,
    output logic  [1:0]        dbg_section
);
```

**34 ports, 1 parameter.** The port list, names, widths and directions above are
normative: the module is instantiated by name-based connection against exactly
this list.

`MK1` selects the chip generation: `1` = mk1, `0` = mk2. The two differ in
exactly two places, both parameter-selected and both specified in full by
`mk2-deltas.md`: the filter datapath width (§3) and the wave-memory bank-0
address extent (§4, which is what §7.2 below packs). Everywhere else they are
identical, and this document applies to both. An implementation targeting mk1
only must still accept the parameter and may ignore `MK1 = 0`.

---

## 2. Clocking and reset

**One clock domain.** Every input is sampled on the rising edge of `clk` and
every output changes only in response to a rising edge of `clk`. There are no
other clocks, no clock enables, no gated clocks, no asynchronous paths, and no
latches in any interface path. The wave memory port (§7) lives in the same
domain — the server is synchronous to the same `clk`.

`rst_n` is **active low and synchronous**: it is sampled at the rising edge and
must be held low across at least one rising edge.

Reset behaviour:

1. While `rst_n` is low, the engine is idle and accepts no commands.
2. After `rst_n` rises, the engine enters an **initialisation interval** during
   which `cmd_busy` is high and `cmd` is ignored. The interval covers whatever
   internal storage must be cleared; it is not observable other than through
   `cmd_busy`.
3. The initialisation interval **must end within 65536 `clk` cycles** of the
   rising edge of `rst_n`. A host is entitled to treat a longer interval as a
   failure.
4. When `cmd_busy` first falls after reset, the engine is in the **power-on
   state**: every host-readable register reads zero, `cycle_count` = 0,
   `samp_l0/r0/l1/r1` = 0, `samp_n` = 0, `irq_line` = 0, `wv_req` = 0,
   `state_hash` = 0, and every configuration field is zero (so, per
   `regmap.md`, oversampling off and the serviced-slot count at its
   minimum until the host programs it).

`rst_n` may be reasserted at any time, including mid-tick. The engine must
abandon any in-flight tick or fetch (dropping `wv_req`) and return to the
power-on state by the end of the next initialisation interval. A tick abandoned
this way emits nothing: `tick_done` must not pulse for it.

---

## 3. Host command port — encoding

| `cmd` | name | meaning |
|---|---|---|
| `2'd0` | IDLE | no command; the engine's state is untouched |
| `2'd1` | WRITE | write `wdata` to register `addr` |
| `2'd2` | READ | read register `addr` into `rdata` |
| `2'd3` | TICK | advance the engine by one service frame |

`addr` is the 6-bit register index the host CPU sees (`regmap.md` is the
authority on what lives where). `wdata` is the byte written. Both are qualified
by `cmd`: their values are don't-care in IDLE cycles.

---

## 4. Host command port — timing contract

**Acceptance.** A command is accepted at a rising edge of `clk` at which
`cmd != IDLE` **and** `cmd_busy` is low. `cmd`, `addr` and `wdata` must be
stable through that edge.

**One cycle per command.** The host must assert a non-IDLE `cmd` for exactly
one clock cycle per intended command, returning to IDLE afterwards. There is
no acknowledge handshake on this port and no de-duplication in the engine: a
non-IDLE `cmd` held across two accepting edges is two commands.

**`cmd_busy`** is the engine's only backpressure. It is a level, valid every
cycle, and reflects the engine's state *at the coming edge*: if `cmd_busy` is
low at a rising edge, a command presented at that edge is accepted. The host
must not present a command at an edge where `cmd_busy` is high; such a command
is ignored (not queued, not deferred).

`cmd_busy` **must not depend combinationally on `cmd`**. It is a function of the
engine's registered state only. A host that computes its command from
`cmd_busy` in the same cycle would otherwise close a combinational loop.

`cmd_busy` rises in response to:

* an accepted TICK (see §5),
* an accepted WRITE to the wave-fetch trigger address (`R[0x23]`, see §7.3),
* reset, until initialisation completes (§2).

WRITE and READ to every other address complete in the accepting cycle and do
not raise `cmd_busy`; back-to-back commands in consecutive cycles are legal.

### 4.1 WRITE

The write takes effect at the accepting edge. Any later accepted command —
including one in the very next cycle — must observe the written value. An
implementation is free to pipeline the storage update internally as long as
this is true at the pins.

### 4.2 READ

`rdata` is **registered**: it is updated at the accepting edge and therefore
valid from the *following* cycle. It holds that value until the next accepted
READ. `rdata` is not qualified by any strobe — the host knows when it issued a
READ and samples one cycle later.

Reads are **not** side-effect free. Several addresses commit pending state or
clear a latched condition as a consequence of being read (`regmap.md`
enumerates them; `irq_line` in §6 is one such case). A host or testbench must
therefore issue exactly the reads it intends, and an implementation must apply
those side effects on the accepting edge of the READ, once.

Reading an address with no defined behaviour returns zero.

### 4.3 TICK

TICK advances the engine by one **slot-tick frame**: one full pass of the
service machine over the mixer, the effect chain and the enabled voice slots.
See §5.

---

## 5. Tick execution and completion

An accepted TICK raises `cmd_busy` and starts a multi-cycle sequence. The
number of `clk` cycles it takes is unspecified and may vary with the programmed
slot count, with wave-fetch latency, and with the engine's own internal
schedule. The host must not assume any fixed number.

**Completion.** `tick_done` is asserted for **exactly one cycle** at the end of
a tick, and `cmd_busy` is low in that same cycle — the host may issue its next
command at the very edge where it observes `tick_done` high. `tick_done` never
asserts for a command other than TICK, and never asserts twice for one TICK.

**Frame outputs.** `samp_n` gives the number of stereo frames this tick
produced:

| `samp_n` | frames valid |
|---|---|
| `2'd0` | none (power-on state only, before the first completed tick) |
| `2'd1` | frame 0 only: `(samp_l0, samp_r0)` |
| `2'd2` | frame 0 then frame 1: `(samp_l0, samp_r0)`, `(samp_l1, samp_r1)` |

`samp_n` is `2'd2` exactly when the oversampling configuration bit is set
(`regmap.md`), otherwise `2'd1`.

`samp_l0/r0/l1/r1` and `samp_n` are **valid in the cycle where `tick_done` is
high**, and hold until the next tick completes. They must not be sampled while
`cmd_busy` is high — an implementation is permitted to update them at any point
inside the tick, so a mid-tick sample may catch either the old or the new value.
Frames are emitted downstream in the order given by the table above.

Sample format: each frame value is a signed 32-bit word carrying the engine's
20-bit output sample in its **upper bits, left-shifted by 12** — i.e. the
low 12 bits are always zero and the value spans the full 32-bit signed range.
`math-mixer.md` is the authority on how the 20-bit value itself is produced.

**`cycle_count`** is a free-running 64-bit count of **chip-time units**, not
`clk` cycles. It is zero after reset and increases at the same edge as
`tick_done`, by

```
    delta = (S + 1) * 25
```

where `S` is the serviced-slot count programmed in `R[0x3D][4:0]` plus one
(i.e. `S = R[0x3D][4:0] + 1`; `regmap.md` defines the field). With the value
the mk1 firmware programs in normal operation, `S = 24` and `delta = 625`;
with the value the mk2 firmware programs, `S = 28` and `delta = 725`. The law
`delta = (S+1)·25` is the same on both revisions (`mk2-deltas.md` §5, D1-I8).

`cycle_count` is the host's pacing reference: the host runs its CPU model
forward, then issues TICKs until `cycle_count` reaches the CPU's own cycle
count. It never decrements and never wraps in any realistic run.

---

## 6. Interrupt output

`irq_line` is a **level** output, asserted while an interrupt condition raised
by the engine is pending, and cleared by the acknowledging register read
defined in `regmap.md`. It changes only:

* at the completion edge of a tick (a tick may raise it), or
* at the accepting edge of a READ that acknowledges it (which clears it).

It is zero in the power-on state. The host is expected to edge-detect it and
convert a rising edge into a CPU interrupt request; the level is what the
engine drives, and the engine never pulses it on its own.

---

## 7. External wave memory fetch

The engine holds no wave data. Every wave byte it needs is fetched over this
port from a server the integration provides.

### 7.1 Handshake

```
    engine:  wv_req ────┐                    ┌────
                        └────────────────────┘
             wv_a, wv_slot  ══<   stable address   >══
    server:  wv_ack ────────────────┐   ┌────
                                    └───┘  (may be the very first cycle)
             wv_data          ══════< byte >══
```

* The engine asserts `wv_req` when it needs a byte, and drives `wv_a` and
  `wv_slot` in the same cycle. Both are **stable for the entire duration of the
  request** — they must not change between the assertion of `wv_req` and the
  accepting edge.
* The server returns the byte by asserting `wv_ack` with `wv_data` valid **in
  the same cycle**. The engine samples `wv_data` at the rising edge where
  `wv_ack` is high.
* `wv_ack` may be asserted combinationally in the same cycle as `wv_req` (a
  zero-latency server is legal and is what the verification harness uses by
  default), or after an arbitrary number of cycles. **The engine must tolerate
  unbounded ack latency**, holding the request and stalling — `cmd_busy` stays
  high — for as long as the server takes.
* The server must not assert `wv_ack` while `wv_req` is low. The engine ignores
  it if it does.
* One `wv_ack` retires exactly one byte. There is no burst mode, no pipelining
  and no out-of-order return: the engine issues at most one outstanding
  request. After an ack the engine either drops `wv_req` or presents the next
  address in the following cycle.

* `wv_req`, `wv_a` and `wv_slot` **must not depend combinationally on `wv_ack`
  or `wv_data`** — they are functions of the engine's registered state only.
  A zero-latency server drives `wv_ack` combinationally from `wv_req`, so any
  such dependency closes a combinational loop.

Implementations may not assume `wv_ack` is ever asserted in the request cycle,
and may not assume it is ever delayed. Both extremes are exercised by the
harness.

### 7.2 Address packing

`wv_a` is a flat 24-bit **byte** address formed from an internal bank select
and a byte offset:

| `MK1` | packing | note |
|---|---|---|
| `1` | `{1'b0, bank[2:0], offset[19:0]}` | every bank is 1 MB; bit 23 is always 0 |
| `0` | `{bank[2:0], offset[20:0]}` | bank 0 is 2 MB and uses the full `offset[20:0]`; banks 1 and 2 are 1 MB windows; banks 3 and above have no window — see the `MK1 = 0` notes below |

The bank select is taken from the wave address the engine is working on, keyed
by a configuration bit (`regmap.md`, `R[0x3D]` bit 5): with that bit set the
bank is address bits `[23:21]`, with it clear address bits `[21:19]`. The
mk1 packing drops offset bit 20 — a bank crossing that a 21-bit offset would
have expressed folds back into the same 1 MB bank, and that folding is
observable. It is not an approximation to be "fixed". The mk2 packing keeps it,
in bank 0 only. Both foldings are observable at the host wave probe port (§7.3)
without playing a note, which is the cheapest way to check a server's bank map.

**`MK1 = 0` notes.** Bank 0 is 2 MB and uses the full `offset[20:0]`. Banks 1
and 2 are 1 MB windows in which `offset[20]` must be **dropped by the server**,
exactly as on the mk1; banks 3 and above have no window. The 1 MB device fitted
at bank 1 therefore has no connection for `offset[20]` and its contents appear
twice inside its 21-bit offset window — `0x300000` returns the same byte as
`0x200000`, and `0x3FFFFF` the same as `0x2FFFFF`. [P] The mk2 instrument fits
no device at bank 2, so it reads zero there — that is a population fact, not a
decode fact, and a server built for a card with a bank-2 device must still
window it at 1 MB. Cross-reference `mk2-deltas.md` §4.1.

The server owns the mapping from `wv_a` to physical storage and the per-bank
size limits. Addresses outside populated storage must return zero.

### 7.3 Host-initiated peek

The host can read a single wave byte through the register file. Writing the low
byte of the wave address register (`R[0x23]`) both completes the address and
launches one fetch; `cmd_busy` is high from the following cycle until that
fetch is acked, and the byte lands in the register the host then reads
(`regmap.md`). During a peek fetch the engine drives `wv_slot = 5'd31`.

### 7.4 `wv_slot`

`wv_slot` names the requester: the voice slot index `0..27` whose service is
driving the fetch, or `5'd31` for the host peek of §7.3. It is **informational**
— a server may ignore it entirely, or use it (as the shipped integration does)
to tag a per-slot cache. It carries no protocol meaning and never gates the
handshake. An implementation must drive it with the correct requester.

---

## 8. Reserved and observability ports

### 8.1 Reserved loader port

`rom_we`, `rom_sel`, `rom_addr`, `rom_data` are a vestigial preload path from an
earlier integration in which wave storage lived inside the module. In this
contract the engine has no internal wave storage and **must ignore these
inputs entirely**. They remain in the port list so the module stays
pin-compatible. The integration ties them to zero. An implementation that
observes them is non-compliant.

### 8.2 `state_hash`

`state_hash` is a 64-bit digest of the engine's architectural state, provided so
a verification harness can compare two implementations at a granularity finer
than the audio output. It is combinational (it must be correct in any cycle
where `cmd_busy` is low, and its mid-tick value is unspecified) and it is
defined exactly as the following sum, taken modulo 2^64:

```
    state_hash = sum over ch = 0..31, i = 0..7  of zext64( W32[ch][i] )
               + sum over ch = 0..31, j = 0..15 of zext64( W16[ch][j] )
               + zext64(mix_l) + zext64(mix_r)
               + zext64(fx0)   + zext64(fx1)
               + zext64(irq_line)
               + zext64(irq_status_byte)
               + zext64(peek_addr)
               + zext64(peek_byte)
```

where `W32[ch][i]` is the 32-bit channel state word at channel `ch`, index `i`,
and `W16[ch][j]` the 16-bit word at index `j` — the same words the host reaches
through the register file, with `regmap.md` as the authority on their layout;
`mix_l`/`mix_r`/`fx0`/`fx1` are the four accumulators also exposed on
`dbg_mix_l`, `dbg_mix_r`, `dbg_fx0`, `dbg_fx1`; `irq_status_byte` is the byte
returned by the interrupt status read; `peek_addr` and `peek_byte`
are the peek address and peek data of §7.3. `zext64` zero-extends its operand
to 64 bits — signed accumulators are zero-extended from their 32-bit two's
complement pattern, **not** sign-extended.

An implementation may drive `state_hash` to zero when compiled with the
`SYNTHESIS` macro defined; it must produce the real digest in simulation.

### 8.3 Debug probe

`dbg_slot` / `dbg_idx` select a channel state word for read-back:
`dbg_state32` is `W32[dbg_slot][dbg_idx[2:0]]`, `dbg_state16` is
`W16[dbg_slot][dbg_idx]`. Both are combinational and follow the selectors with
no latency. They are valid whenever `cmd_busy` is low; their mid-tick value is
unspecified. Like `state_hash`, they may read zero under `SYNTHESIS`.
`dbg_state32` is wide enough for the mk2's filter state; on the mk1 its top 12
bits are always the sign extension of bit 19.

`dbg_mix_l`, `dbg_mix_r`, `dbg_fx0`, `dbg_fx1` expose the four accumulators
directly, combinationally, in every cycle including under `SYNTHESIS`.

`dbg_section[1:0]` is a coarse profile of what the engine is doing:
`0` = idle or output mix, `1` = effect chain, `2` = voice service,
`3` = end-of-tick writeback. It is advisory only; nothing in the integration
depends on its value, and an implementation whose internal schedule does not
decompose this way may drive the nearest equivalent.

---

## 9. Throughput budget

Nothing in this contract fixes cycles-per-tick — the host paces itself on
`cmd_busy` and `cycle_count`. The *integration* nevertheless has a hard
real-time budget, and an implementation that misses it will underrun the audio
path even though it is functionally correct:

* The chip's own time base is 20.000 MHz. In normal operation a tick is 625
  chip-time units, so ticks retire at 32000 per second, each carrying two
  frames (oversampling on) for 64000 frames per second.
* The shipped integration clocks the engine at 36.864 MHz, giving
  36.864e6 / 32000 = **1152 `clk` cycles per tick** of budget, and that budget
  must also absorb the host's register traffic and every wave-fetch stall.
* The shipped implementation uses roughly 600 cycles per tick with a
  zero-latency wave server. An implementation materially above ~900 will not
  hold real time on a busy passage.

---

## 10. Compliance checklist

A candidate implementation is contract-compliant when all of the following hold
at its pins:

1. Single `clk` domain, synchronous active-low `rst_n`, power-on state per §2,
   initialisation within 65536 cycles.
2. Commands accepted exactly at edges where `cmd_busy` is low; one command per
   asserted cycle; no queueing.
3. `rdata` registered, valid the cycle after an accepted READ, held until the
   next one; read side effects applied once, on the accepting edge.
4. `tick_done` one cycle per TICK, `cmd_busy` low in that cycle; frame outputs
   and `samp_n` valid in that cycle and held.
5. `cycle_count` zero at power-on, advancing by `(S + 1) * 25` per completed
   tick.
6. `irq_line` a level, changing only at tick completion or at an acknowledging
   READ.
7. Wave fetch: stable address for the whole request, one outstanding request,
   unbounded ack latency tolerated, `wv_slot` correct, packing per §7.2.
8. Reserved loader port ignored.
9. `state_hash` per §8.2 and the debug probe per §8.3 in simulation builds.
10. Every vector in `vectors/` reproduced exactly by the harness in `harness/`.

Item 10 is the one that decides it. Where this prose and the vectors disagree,
the vectors win, and the disagreement is a defect in this document.

---

## 11. Verification harness

`harness/` contains a self-contained Verilator testbench that drives the port
list above, serves the wave fetch port, replays the vector corpus and reports
pass/fail per case. `harness/README.md` documents the vector fields it consumes
and the command line. Build and run:

```
    make -C harness run VECTORS=../vectors DUT=<your_engine.sv> \
                        ROM_DIR=<wave dumps>
```

Cases that read wave memory are skipped unless `ROM_DIR` (or a flat `WAVE`
image) is given, and a skipped-only run exits 3 rather than 0 — a green run
means the whole corpus really ran. Repeat the run with `WV_LATENCY` set to a
nonzero value: the results must be identical, which is what proves §7.1's
"unbounded ack latency tolerated".

The harness ships with a stub DUT (`harness/pcm_engine_stub.sv`) that compiles
against this port list and deliberately fails the comparisons; it exists so the
harness plumbing can be validated before any real implementation exists.
Replace it with the implementation under test via `make DUT=<file.sv>`.

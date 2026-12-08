<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Main processor — module port contract (chunk H3)

This chunk defines the **pin-level contract** of the SC-55's main processor,
`h8532_cpu`: the CPU of `isa.md` and the on-chip device layer of `devices.md`
as one module. It is normative for any implementation that must drop into the
integration described here — an external bus on one side carrying the program
store, the work memory and the instrument's other blocks, a serial receive
line, two external interrupt inputs, a front panel, and a pacing handshake that
lets the surrounding system advance the part one quantum at a time.

Everything below is a statement about **what must happen at the pins**. It says
nothing about how the inside is built: pipeline depth, storage organisation,
state encoding and cycles-per-instruction are all free.

Companion documents: `isa.md` (what the processor does), `devices.md` (what its
device layer does), `quirks.md` (where the part departs from the published
definition of its family), `vectors/` (the authority wherever this prose could
be read two ways).

---

## 1. Module declaration

```systemverilog
module h8532_cpu (
    // ---- clock and reset ---------------------------------------------------
    input  wire         clk,
    input  wire         rst_n,

    // ---- generation strap --------------------------------------------------
    input  wire         mk2,

    // ---- external bus ------------------------------------------------------
    output logic        xb_req,
    output logic        xb_we,
    output logic [23:0] xb_addr,
    output logic [7:0]  xb_wdata,
    input  wire  [7:0]  xb_rdata,
    input  wire         xb_ack,

    // ---- quantum pacing ----------------------------------------------------
    input  wire         step,
    output logic        busy,
    output logic        retire,
    output logic        did_exec,

    // ---- serial receive line -----------------------------------------------
    input  wire         rx_valid,
    input  wire  [7:0]  rx_data,
    output logic        rx_take,
    output logic        rx_enabled,

    // ---- the sound-generation block's interrupt line -----------------------
    input  wire         irq0_wr,
    input  wire         irq0_st,

    // ---- the eight interrupt input lines -----------------------------------
    input  wire         ga_wr,
    input  wire  [2:0]  ga_line,
    input  wire         ga_st,

    // ---- the front panel ---------------------------------------------------
    input  wire  [31:0] btn,

    // ---- state preload and read-back (verification only) -------------------
    input  wire         pre_we,
    input  wire  [15:0] pre_idx,
    input  wire  [7:0]  pre_data,
    input  wire  [15:0] dbg_idx,
    output logic [7:0]  dbg_rdata
);
```

**28 ports, no parameters.** The port list, names, widths and directions above
are normative: the module is instantiated by name-based connection against
exactly this list.

### 1.1 What is inside the module and what is not

Inside: the core; the 1 KiB internal RAM at `0xFB80`–`0xFF7F` and its gate; the
whole 128-byte register field at `0xFF80`–`0xFFFF`; the three free-running
timers, the interval timer and the shared 16-bit transfer latch; the serial
channel; the analog block; the interrupt controller; and the instrument glue
that the part itself answers — the panel latch and the panel scan, the
interrupt-line enable byte and the trigger register, the mk1 display counter,
and every address in the decode that reads `0xFF` or `0x00`.

Outside: the program store, the extension store, the work memory, the
sound-generation block's register window, the companion processor's register
window and the display's two data registers. All six are reached over `xb_*`,
so that what the part runs and what the rest of the instrument answers are
properties of the integration rather than of the module.

Nothing else crosses the boundary. In particular there is no port for the
internal RAM, for the register field, or for any timer: those never leave the
module.

---

## 2. Clocking and reset

**One clock domain.** Every input is sampled on the rising edge of `clk` and
every output changes only in response to a rising edge of `clk`. There are no
other clocks, no clock enables, no gated clocks, no asynchronous paths and no
latches in any interface path. The external-bus server lives in the same
domain.

`rst_n` is **active low and synchronous**: it is sampled at the rising edge and
must be held low across at least one rising edge. The harness holds it low for
four.

`mk2` is a **strap**, not a signal: it selects the second generation when high
and the first when low, and it must be constant. An implementation is free to
tie it off, or to elaborate two instances behind it; a verification run drives
it as a pin so that one build covers both generations.

**Power-on.** Before the first `rst_n` release, and with no other stimulus,
every one of these must read zero: the internal RAM, all 128 bytes of the
register field, every timer register and counter, the transfer latch, the
serial receive holding byte, the panel latch, the interrupt-line enable byte
and trigger register, the display counter, the tick counter, `xb_req` and the
whole state read-back space.

**Reset.** A pulse on `rst_n` performs the part's reset sequence — `isa.md` §3
for the processor and `devices.md` §11 for the device layer — and **only**
that:

1. every general register, `DP`, `EP`, `TP` and `BR` are cleared; `SR` becomes
   `0x0700`; `CP` and `PC` are loaded from the four-byte quantity at `00:0000`,
   fetched over `xb_*` like any other program byte;
2. the poll inhibit, the shared exception slot, the pending trap marks and the
   pending interrupt sources are cleared — but **not the stopped state**: a
   part that was stopped is still stopped after the pulse, holding the freshly
   loaded `CP:PC` and executing nothing until a poll wakes it.
   `reset.sleep.{mk1,mk2}` is the recorded case, and an implementation that
   wakes on reset executes one instruction too many and fails it;
3. the register field is written at the indices `devices.md` §2.4 names, and
   the four timers are set to the values of `devices.md` §11;
4. on the first generation the interrupt-line enable byte becomes `0xFF`; on
   the second it becomes `0x00`.

Everything else **survives**, and two of them matter:

* **The internal RAM and the work memory keep their contents.**
  `vectors/reset.jsonl` records this and an implementation that clears memory
  on `rst_n` fails it.
* **The tick counter is not reset.** `devices.md` §3.1 numbers ticks from the
  cold start; a reset pulse does not renumber them, so the four counters keep
  their prescale phase across it. `reset.ticks.*` is the case.

The pulse-width and watchdog registers and the unassigned indices of the field
are likewise untouched by a reset, per `devices.md` §2.4.

While `rst_n` is low the module accepts no `step`. After `rst_n` rises, `busy`
must fall within **65536** `clk` cycles; a longer initialisation is a failure.

---

## 3. The external bus

The module holds no program storage and no work memory. Every byte it needs
from one of the six external regions — instruction bytes, operand bytes, vector
words, data, and the two instrument windows — is fetched or written over this
port.

### 3.1 What the module puts on it

`xb_addr` is the full 24-bit address the part formed, with the page in
`xb_addr[23:16]`. **Only the low four page bits are decoded**, by the part and
by the server alike, so a code page of `0xC0` behaves as page 0; the module
drives the whole byte and must not pre-mask it. `vectors/README.md` §4 and the header
`harness/xbus_map.h` are the statement of record for which addresses are
external; in summary:

| region | reached at |
|---|---|
| program store | page 0, `0x0000`–`0x7FFF` |
| work memory | page 0, `0x8000`–`0xDFFF`; page 5 [mk1]; pages 10 and 11 [mk2] |
| extension store | pages 1, 2, 3, 4, 8, 9, 14, 15 |
| the sound-generation block | page 0, `0xE000`–`0xE03F` [mk1] / `0xE000`–`0xE3FF` [mk2] |
| the companion processor [mk2] | page 0, `0xEC00`–`0xEFFF` |
| the display data registers | `0xF104`, `0xF105` [mk1] / `0xE404`, `0xE405` [mk2] |

**`xb_req` is asserted for exactly those addresses and for no others.** Every
other address is served inside the module, including the addresses in the decode
that answer `0xFF` or `0x00` and the generation's dead work-memory pages
(`devices.md` §9.5). An access the module answers itself must produce no
external cycle at all.

**Where inside a region an address lands is the server's business, not the
module's.** The eight extension-store pages show the store at the fixed offsets
of `isa.md` §2.2, and the store the instrument fits is smaller than the space
those offsets span — 256 KiB on the first generation and 512 KiB on the second
— so the offset folds modulo the size, and on the first generation four of the
eight pages are second views of four others. That fold is a property of the
instrument, not of the part: **the module drives the full 24-bit address it
formed and folds nothing.** `vectors/README.md` §4.2 and `harness/xbus_map.h`
carry the fold; a module that pre-folds is indistinguishable from a correct one
on the first generation and wrong on the second, which is the worst way to be
wrong.

### 3.2 Handshake

```
    module:  xb_req ────┐                    ┌────
                        └────────────────────┘
             xb_addr        ══<  stable address  >══
    server:  xb_ack ────────────────┐   ┌────
                                    └───┘  (may be the very first cycle)
             xb_rdata         ══════< byte >══
```

* The module asserts `xb_req` when it needs the bus and drives `xb_addr`,
  `xb_we` and, for a write, `xb_wdata` in the same cycle. All four are
  **stable for the whole duration of the request**.
* The server completes the cycle by asserting `xb_ack`; for a read, `xb_rdata`
  is valid **in the same cycle** and the module samples it at that rising edge.
* `xb_ack` may be asserted combinationally in the same cycle as `xb_req` — a
  zero-latency server is legal and is the harness default — or after any number
  of cycles. **The module must tolerate unbounded acknowledge latency**,
  holding the request and stalling for as long as the server takes.
* The server must not assert `xb_ack` while `xb_req` is low. The module ignores
  it if it does.
* One `xb_ack` retires exactly one byte. There is no burst mode and no
  pipelining: at most one request is outstanding.
* `xb_req`, `xb_we`, `xb_addr` and `xb_wdata` **must not depend
  combinationally on `xb_ack` or `xb_rdata`** — they are functions of
  registered state only. A zero-latency server drives `xb_ack`
  combinationally from `xb_req`, so any such dependency closes a
  combinational loop.

The number of fetches an implementation makes per instruction is **not**
constrained: prefetching, wide fetches folded into several addresses, and
re-fetching a byte are all legal, because nothing observable depends on them
(`vectors/README.md` §8, gap 1).

### 3.3 Writes the part discards

A write to the program store, to the extension store, or through the mk2's
page 11 is accepted and discarded (`isa.md` §2.1, `quirks.md` Q02). **The
module performs that itself and issues no external write cycle.** The harness
treats an external write to one of those addresses as a protocol fault, which
is what makes Q02 observable at the pins rather than hidden in the memory
model.

### 3.4 The two instrument windows

A read of the sound-generation window or the companion window is an ordinary
external read. What answers it is another part's specification; the corpus
replays a recorded transcript. A write to either, and a write to a display data
register, is an ordinary external write. The display data registers are
**write-only**: the part never reads them, and the harness faults if it does.

**The display writes leave the part**, and that is a statement about the part
rather than about any particular instrument. The first generation's write to
`0xF104`/`0xF105` also arms the display counter inside the module
(`devices.md` §9.4), and it is tempting to conclude that the byte therefore has
nowhere to go and can be swallowed with the arming. It cannot: arming and
emitting are two effects of one write, the emitted byte is part of the
external-bus transcript every session case checks through `xb_sha256`, and a
module that performs only the arming fails those cases. The transcribed
address of a display write is the **register number** of `devices.md` §9.1
and §9.2, not the address's low bit: on the first generation the two are
numbered against address order (`0xF104` is register 1, `0xF105` register 0),
so the emitted offset is the address's low bit **inverted** there and taken
as it stands on the second. `glue.write.f104.*` pins it. What is behind the two
addresses is the integration's business — an integration with no display fitted
is free to acknowledge the cycle and drop the byte — but the cycle is the
module's and must appear.

Both windows alias, and the aliasing is the module's: the sound-generation
block decodes five address bits and the companion processor eight
(`devices.md` §9.2), so `xb_addr` carries the full address and the server masks
it. An implementation must not pre-mask.

---

## 4. Quantum pacing

The surrounding system advances the part one **quantum** at a time. A quantum
is one complete pass of the part's service machine, in this order:

1. the boundary poll — `isa.md` §6.3: a pending trap mark, then the shared
   exception slot, then the nonmaskable source, then a maskable source whose
   level exceeds the mask, at most one of them;
2. one instruction, unless the part is in the stopped state, in which case
   nothing executes (§4.1);
3. the device advance — `devices.md` §3: six counter ticks, the serial
   receive and transmit checks, the analog conversion check, and on the first
   generation the display counter.

**All three steps happen in every quantum.** Only step 2 is conditional, and it
is conditional on one thing only: the stopped state. Steps 1 and 3 have no
condition at all.

**Accepting an event does not consume the instruction.** A quantum in which a
source is accepted *also* executes the first instruction of that handler.
`vectors/exc.jsonl` is the statement of record.

### 4.1 The stopped state

`SLEEP` puts the part in the **stopped state**. It is not a pin, it is not a
mode of the handshake, and it does not stop the part: it removes step 2 of the
quantum and leaves steps 1 and 3 exactly as they were. Spelled out, because a
quantum in this state is the single most common thing the part does and the
corpus pins it byte for byte:

1. **The boundary poll still runs**, unchanged and in the order of §4. The part
   is not deaf while stopped; it is the poll that gets it out.
2. **No instruction is fetched and none executes.** No program byte is read,
   `PC` does not move, and no external cycle is issued on the instruction's
   behalf.
3. **The device advance still runs, in full.** Six counter ticks, both serial
   checks, the analog check and — on the first generation — the display
   counter. This is what lets a timer, a serial byte or an interrupt line wake
   the part, and an implementation that suspends the devices with the
   instruction will hang the instrument.

**Entering.** Executing `SLEEP` sets the state. That quantum executed an
instruction — `SLEEP` itself — so `did_exec` is 1 for it. The state is visible
at byte 25 of the architectural block (`vectors/README.md` §5.1) and in each
case's `sleep` field.

**Leaving.** Any event accepted at a boundary poll clears the stopped state as
part of its entry sequence (`isa.md` §7), and the quantum that accepted it also
executes the first instruction of the handler — the ordinary rule of §4, with
no exception for this state. So the waking quantum has `did_exec` = 1, and the
part is out. **Nothing else clears it — not even a reset pulse.** A pending event that the
poll declines to take — a maskable source whose level does not exceed the mask,
or a source arriving in a quantum whose poll is inhibited — leaves the part
stopped and the state persists into the next quantum. A reset pulse reloads the
processor and leaves the part stopped (§2, `reset.sleep.*`); only an accepted
event ends the state.

**`did_exec` follows from that and nothing else.** It is 1 in a quantum in
which an instruction body executed and 0 in a quantum spent entirely in the
stopped state. The one case worth naming because it looks like an exception and
is not: a quantum that accepts an event *and* wakes the part has `did_exec` = 1,
because the handler's first instruction is an instruction body. A quantum in
which the part was stopped before the poll, the poll took nothing, and the part
is still stopped after it, has `did_exec` = 0. There is no third answer.

**This is not a corner.** Across the ten session runs of `vectors/README.md` §6
the part is in the stopped state for between **7.2% and 74.1%** of quanta —
12.1% through the first generation's boot, 74.1% through the second's — so
`executed` in those cases counts hundreds of thousands of quanta that ran no
instruction. An implementation that never enters the state, or that fails to
leave it, does not fail one field: it fails `executed`, every checkpoint and
the state digest on every long case, and it fails them by a margin no bisect is
needed to see.

### 4.2 Handshake

* `busy` is the module's only backpressure. It is a level, valid every cycle,
  and reflects registered state; it **must not depend combinationally on
  `step`**. It means one thing: *this module is not ready to start a quantum*.
  It is high while a quantum is in flight, and high after reset release for as
  long as the module needs to reach its power-on state (§2). At every other
  time it must be low, and a low `busy` is the module's statement that nothing
  is in flight and that stimulus applied now lands strictly between quanta. A
  module that completes a quantum within the cycle need never raise it at all;
  a module that takes longer must, or the surrounding system will start a
  second quantum on top of the first.
* A quantum is started by asserting `step` for exactly one cycle at a rising
  edge where `busy` is low. `step` held across two accepting edges is two
  quanta. **A `step` sampled while `busy` is high is ignored, not queued.**
  There is no depth here: the surrounding system may not run ahead.
* `retire` is asserted for **exactly one cycle** at the end of a quantum. It
  never asserts for anything other than a started quantum, never twice for one
  quantum, and never without a `step` having been accepted first. `busy` is
  low again at the next rising edge after `retire` at the latest, so `step` may
  be re-asserted immediately.
* `did_exec` is valid in the cycle where `retire` is high, and only then:
  1 if an instruction body executed in that quantum, 0 if the part was in the
  stopped state throughout it (§4.1). Outside that cycle its value means
  nothing and nothing reads it. The corpus's `executed` field counts the quanta
  where it was 1.
* A quantum may take any number of `clk` cycles, and how many is not
  observable: a slow external bus lengthens one (§3.2) and nothing in the
  corpus can tell. **A stopped quantum is a full quantum** — it still polls,
  still advances the devices, and still ends with one cycle of `retire`, with
  `did_exec` low. It may legally be the shortest quantum the module ever runs.
  The harness's watchdog is 4096 cycles from `step` to `retire`.

### 4.3 Ticks

The four counters advance on the phase rule of `devices.md` §3.2 — a counter
with period `P` advances on a tick whose number is a multiple of `P` — over a
tick counter that starts at zero at power-on, advances by six per quantum, and
is **never reset** (§2). The number of advances per quantum is therefore not
constant, and an implementation that advances by a fixed amount matches the
average and never matches the value (`quirks.md` Q25).

There is no port for the tick counter. It is a function of the quantum count,
so a design that gets it wrong fails every `timer.*` case rather than one
timing field.

---

## 5. Serial receive line

### 5.1 Handshake

* The line presents a byte by holding `rx_valid` high with `rx_data` stable.
* The module takes the byte by asserting `rx_take` for one cycle. The presenter
  advances to the next byte at that edge.
* The module must not assert `rx_take` while `rx_valid` is low.
* `rx_enabled` is a level output carrying `SCR[4]`, the bit that arms
  reception. It is informational: the integration uses it to know when the part
  is ready for traffic, and it is the first generation's readiness marker
  (`vectors/README.md` §6). Nothing in the handshake gates on it.

  Worth saying plainly, because it changes what "verified" means for this one
  pin: **no case samples `rx_enabled` directly.** It is not a field of any
  `expect` object. What *is* pinned, in every case, is `SCR` itself — index
  `0x5A` of the register field, covered by `field` and by `state_sha256` — so
  the whole of this requirement is "drive out bit 4 of that register,
  combinationally or with a fixed delay, and change nothing else." A design
  that holds `SCR` correctly and drives this pin from something else will pass
  the corpus and mislead the integration. There is no way to catch that from
  here, and the requirement is one line, so implement it as one line.

### 5.2 When a byte may be taken

On the **first generation**, a byte is taken at the tail of a quantum when all
of `devices.md` §6.2 holds: `SCR[RE]` set, a byte waiting, `SSR[RDRF]` clear,
and at least 250 quanta elapsed since `RDRF` was last cleared. Taking it lands
it in the receive holding byte, sets `RDRF`, and sets the receive request to
the current value of `RIE`.

On the **second generation** no byte is ever taken. `devices.md` §6.5: the
channel receives nothing, `rx_take` never asserts, and MIDI reaches the control
program across the companion window instead. Build one channel for both
generations and deliver into it only when `mk2` is low.

The consequence worth stating: the receive path holds exactly one byte at a
time and **cannot overrun from the part's point of view**. Presenting a
thousand bytes at once is legal and the part will take them one per interval.

---

## 6. The two external interrupt inputs

Both are **write strobes carrying a level**, not levels, so that they compose
with the drive the part performs itself.

**`irq0_wr` / `irq0_st` — the sound-generation block.** A one-cycle `irq0_wr`
sets the request level of source 1 to `irq0_st`. The block asserts it when a
voice reaches an interrupt point and withdraws it when the control program
reads the block's own status register, on both generations (`devices.md` §8.7).
There is no register in the device layer between the block and the source: the
assertion is direct, and the module holds the level until the next strobe.

**`ga_wr` / `ga_line` / `ga_st` — the eight interrupt input lines.** A one-cycle
`ga_wr` drives line `ga_line` to level `ga_st`. The module holds the eight
levels, edge-detects them, and applies the protocol of `devices.md` §8.7:

```
if the line was low, is now high, and bit n of the enable byte is set:
    trigger = n
request IRQ1  <-  (trigger != 0)
```

A strobe form rather than eight level pins is what lets the first generation's
display counter drive line 1 from **inside** the module (`devices.md` §9.4)
without contending with the pin: the counter performs the same low-then-high
pair on the same eight-bit level register, at the same quantum, and the trigger
sees the rise. An implementation that models the lines as pure inputs cannot
express that.

Line 0 can never raise the interrupt, and on the second generation the enable
byte is the byte written to the trigger address shifted left one place
(`quirks.md` Q35).

---

## 7. State preload and read-back

`pre_we` / `pre_idx` / `pre_data` write one byte of the part's state; `dbg_idx`
/ `dbg_rdata` read one back **combinationally**, with no latency and **no side
effect whatsoever**. Reading through this port must be indistinguishable from
not reading: it must not consume a serial byte, latch a timer flag, clear the
interrupt-line trigger, or acknowledge anything.

Both indices are offsets into the canonical state image of
`vectors/README.md` §5.1. The module holds the **1264 bytes from `0x8000` to
`0x84EF`** of that image — the internal RAM, the register field, the
architectural state, the pending interrupt set, the four timers and the device
tail. Bytes below `0x8000` are the work memory, which is outside the module and
which the integration holds. `dbg_rdata` is `0x00` for any index outside
`0x8000`…`0x84EF`.

A preload write takes effect at the rising edge. The harness performs every
preload after `rst_n` has been released and `busy` has fallen, and never while
a quantum is in flight.

**"Stored byte" is not "the byte a read returns."** For the register field the
port must return what a write to that index *stored*, not what a load from that
address would produce: `P1DDR` and `P7DR` return their stored bytes and not
`0xFF`; `RDR`'s index returns its stored byte and not the received one, which
is at `0x84DC`+1; `P9DR`'s index returns its stored byte and not the
direction-mixed read value. `vectors/README.md` §5.2 is the list.

An implementation may drive `dbg_rdata` to zero and ignore `pre_we` when
compiled with the `SYNTHESIS` macro defined; it must implement both in
simulation, because without them nothing here can be verified.

---

## 8. The front panel

`btn` is the 32-bit held-key mask the first generation's panel scan reads
through the window at `0xF000`–`0xF0FF`. The four columns of `devices.md` §9.3
are `btn[7:0]`, `btn[15:8]`, `btn[23:16]` and `btn[31:24]`, and **a column is
selected when its bit of the panel latch is zero** — the selection is active
low:

```
read = 0xFF
for n in 0..3:  if latch[n] == 0:  read = read AND NOT btn[8n+7 : 8n]
```

A bit set in `btn` is a key held, and it reads back as a `0`. With no key held,
or with the latch's low nibble all ones, the window reads `0xFF`.

On the second generation the panel is the companion processor's and `btn` has
no effect. It is held constant for a whole case.

---

## 9. Compliance checklist

A candidate implementation is contract-compliant when all of the following hold
at its pins:

1. Single `clk` domain; synchronous active-low `rst_n`; `mk2` a constant strap;
   the power-on state of §2; `busy` low within 65536 cycles of reset release.
2. Reset performs the sequence of §2 and **only** that: the internal RAM, the
   work memory, the tick counter, the pulse-width and watchdog registers and
   the unassigned field indices all survive it.
3. External bus: 24-bit address, the six regions of §3.1 and no others, stable
   request, one outstanding cycle, unbounded acknowledge latency tolerated, no
   combinational path from `xb_ack`/`xb_rdata` to the request side.
4. No external write cycle for an address whose write the part discards (§3.3).
5. `step` accepted exactly at edges where `busy` is low; one quantum per
   asserted cycle; no queueing; `busy` not combinationally dependent on `step`.
6. `retire` one cycle per quantum, `did_exec` valid in that cycle.
7. An accepted event does not consume the instruction, and a stopped quantum
   still advances the devices by six ticks.
8. The tick counter is never reset and the phase rule of §4.3 holds.
9. Serial line: a byte taken only under `devices.md` §6.2, never on the second
   generation, `rx_take` never asserted while `rx_valid` is low.
10. The two interrupt inputs are strobed levels per §6, and the first
    generation's display counter drives line 1 through the same register.
11. State preload and read-back per §7: side-effect free, stored bytes not
    read-side bytes, the 1264 bytes at the documented offsets.
12. Every vector in `vectors/` reproduced exactly by the harness in
    `harness/`.

**Item 12 is the one that decides it.** Where this prose and the vectors
disagree, the vectors win, and the disagreement is a defect in this document.

## 10. The acceptance bar

An implementation is accepted when, on a machine with nothing but Verilator 5.x
and a C++17 compiler:

```
make -C harness run VECTORS=../vectors DUT=<your_cpu.sv> \
     MK1_ROM1=<mk1 program store> MK1_ROM2=<mk1 extension store> \
     MK2_ROM1=<mk2 program store> MK2_ROM2=<mk2 extension store>
```

reports `TOTAL 4339 pass, 0 fail, 0 skip, 0 error` and exits 0; **and** the
same command with `XB_LATENCY=7` reports the identical line. The second run is
what proves §3.2's "unbounded acknowledge latency tolerated" — an
implementation whose results move when the bus is slower has a fetch-timing
dependence that nothing else here would catch.

A run that skips the two session cases exits 3 rather than 0. That is not a
pass: the sessions are the part of the corpus that runs the instrument, and a
green result without them means only that the part answers pointed questions
correctly.

---

## 11. Verification harness

`harness/` contains a self-contained Verilator testbench that drives the port
list above, serves the external bus, presents the serial line, drives the two
interrupt inputs, replays the corpus and reports pass or fail per case.
`harness/README.md` documents the fields it consumes and the command line, and
`harness/xbus_map.h` is the machine-readable form of §3.1.

It ships with a stub design (`harness/h8532_cpu_stub.sv`) that compiles against
this port list, honours every handshake, and deliberately fails the
comparisons; it exists so the harness plumbing can be validated before any real
implementation exists. `make selftest` exercises the PASS path with the two
cases a conforming design satisfies before executing anything — the power-on
state on each generation — and must exit 0 against any design that gets §2
right.

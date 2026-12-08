<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Sub-MCU — module port contract (chunk S2)

This chunk defines the **pin-level contract** of the MIDI sub-processor module,
`sm37450_cpu`. It is normative for any implementation that must drop into the
integration described here: a program memory on one side, a host processor on
the other, a serial receive line, an outbound request line, and a pacing
handshake that lets the surrounding system advance the part one instruction at
a time.

Everything below is a statement about **what must happen at the pins**. It says
nothing about how the inside is built: pipeline depth, storage organisation,
state encoding and cycles-per-instruction are all free.

Companion documents: `isa.md` (what the part does), `quirks.md` (where it
departs from the published definition of its family), `vectors/` (the authority
wherever this prose could be read two ways).

---

## 1. Module declaration

```systemverilog
module sm37450_cpu (
    // ---- clock and reset -------------------------------------------------
    input  wire         clk,
    input  wire         rst_n,

    // ---- program memory fetch --------------------------------------------
    output logic        pm_req,
    output logic [11:0] pm_addr,
    input  wire  [7:0]  pm_data,
    input  wire         pm_ack,

    // ---- execution pacing -------------------------------------------------
    input  wire         step,
    output logic        busy,
    output logic        retire,
    output logic        did_exec,

    // ---- host-facing window ------------------------------------------------
    input  wire         h_req,
    input  wire         h_we,
    input  wire  [7:0]  h_addr,
    input  wire  [7:0]  h_wdata,
    output logic [7:0]  h_rdata,
    output logic        h_ack,

    // ---- serial receive line ------------------------------------------------
    input  wire         rx_valid,
    input  wire  [7:0]  rx_data,
    output logic        rx_take,
    output logic        rx_enabled,

    // ---- outbound request line ----------------------------------------------
    output logic        req_out,

    // ---- parallel port latches ----------------------------------------------
    output logic [7:0]  p0_out,
    output logic [7:0]  p0_dir,
    output logic [7:0]  p1_out,
    output logic [7:0]  p1_dir,

    // ---- shared-window write strobe ------------------------------------------
    output logic        sw_valid,
    output logic [7:0]  sw_addr,
    output logic [7:0]  sw_data,

    // ---- internal clock counter ----------------------------------------------
    output logic [63:0] clk_count,

    // ---- state read-back (verification only) ---------------------------------
    input  wire  [2:0]  dbg_sel,
    input  wire  [7:0]  dbg_idx,
    output logic [7:0]  dbg_rdata
);
```

**29 ports, no parameters.** The port list, names, widths and directions above
are normative: the module is instantiated by name-based connection against
exactly this list.

### 1.1 What is inside the module and what is not

Inside: the core, the 128-byte internal RAM, the 192-byte shared window, the
24 access-flag bytes, all 32 peripheral registers, the timer chain, the serial
receive path, both mailboxes, the semaphore and both port latches. Everything
`isa.md` §2.1 lists at an address below `0x1000` of the 8 KiB image.

Outside: the 4 KiB program memory alone. It is fetched over `pm_*` so that the
program the part runs is a property of the integration rather than of the
module, and so that a verification run can change it without re-elaborating.

Nothing else crosses the boundary. In particular there is no address, data or
control bus for internal RAM or peripheral accesses: those never leave the
module, and an implementation that exposes them is free to, but the contract
does not name them.

---

## 2. Clocking and reset

**One clock domain.** Every input is sampled on the rising edge of `clk` and
every output changes only in response to a rising edge of `clk`. There are no
other clocks, no clock enables, no gated clocks, no asynchronous paths and no
latches in any interface path. The program-memory server lives in the same
domain.

`rst_n` is **active low and synchronous**: it is sampled at the rising edge and
must be held low across at least one rising edge. The harness holds it low for
four.

**Power-on.** Before the first `rst_n` release, and with no other stimulus,
every one of these must read zero: the internal RAM, the shared window, the
access flags, all 32 peripheral registers, both port latches, both port
direction registers, the timer's live counts, the serial receive holding byte
and its full flag, `clk_count`, `req_out`, `pm_req`, `sw_valid` and the whole
state read-back space. Every vector begins there.

**Reset.** A pulse on `rst_n` performs the part's reset sequence of
`isa.md` §3, and **only** that:

1. `A`, `X`, `Y`, `S` and `PS` are cleared — note `PS[I] = 0`, so interrupts
   are enabled from the first instruction (`quirks.md` Q21).
2. `PC` is loaded from the little-endian word at `[0xFFFE]`/`[0xFFFF]`, fetched
   over `pm_*` like any other program byte.
3. The stopped state is cleared.
4. `clk_count` is cleared.

Everything else **survives**: the internal RAM, the shared window, the access
flags, every peripheral register, both port latches and both direction
registers keep the values they had. `vectors/reset.jsonl` records this and an
implementation that clears memory on `rst_n` fails it.

While `rst_n` is low the module accepts no `step` and no host access. After
`rst_n` rises, `busy` must fall within **65536** `clk` cycles; a longer
initialisation is a failure.

---

## 3. Program memory fetch

The module holds no program storage. Every program byte it needs — instruction
bytes, operand bytes, vector words, and data reads that land in the program
address range — is fetched over this port.

### 3.1 The address is twelve bits, and that is the point

`pm_addr` is a **12-bit offset into a 4096-byte program image**. It is not a
truncation of a 16-bit address; it is everything of the address that reaches
the program storage.

`isa.md` §2.1 says the part decodes only the low thirteen address lines and
selects program memory with the thirteenth. This port is that statement made
structural: the three highest address bits do not exist at the pins, so
`[0x1000]`, `[0x3000]`, `[0x9000]` and `[0xF000]` cannot help but be the same
byte. An implementation cannot get `quirks.md` Q01 and Q02 wrong at this port
because there is nothing to get wrong.

`pm_req` is asserted only for an access whose address has bit 12 set. Every
other address is served inside the module.

### 3.2 Handshake

```
    module:  pm_req ────┐                    ┌────
                        └────────────────────┘
             pm_addr        ══<  stable address  >══
    server:  pm_ack ────────────────┐   ┌────
                                    └───┘  (may be the very first cycle)
             pm_data          ══════< byte >══
```

* The module asserts `pm_req` when it needs a byte and drives `pm_addr` in the
  same cycle. `pm_addr` is **stable for the whole duration of the request**.
* The server returns the byte by asserting `pm_ack` with `pm_data` valid **in
  the same cycle**. The module samples `pm_data` at the rising edge where
  `pm_ack` is high.
* `pm_ack` may be asserted combinationally in the same cycle as `pm_req` — a
  zero-latency server is legal and is the harness default — or after any number
  of cycles. **The module must tolerate unbounded acknowledge latency**,
  holding the request and stalling for as long as the server takes.
* The server must not assert `pm_ack` while `pm_req` is low. The module ignores
  it if it does.
* One `pm_ack` retires exactly one byte. There is no burst mode and no
  pipelining: at most one request is outstanding. After an acknowledge the
  module either drops `pm_req` or presents the next address in the following
  cycle.
* `pm_req` and `pm_addr` **must not depend combinationally on `pm_ack` or
  `pm_data`** — they are functions of registered state only. A zero-latency
  server drives `pm_ack` combinationally from `pm_req`, so any such dependency
  closes a combinational loop.

The number of fetches an implementation makes per instruction is **not**
constrained: prefetching, wide fetches folded into several `pm_addr` values,
and re-fetching a byte are all legal, because nothing observable depends on
them. A write to a program address is accepted and discarded inside the module
and produces no `pm_req` at all.

---

## 4. Execution pacing

The surrounding system advances the part one **service slot** at a time. A
service slot is one complete pass of the part's service machine, in this order:

1. the interrupt poll — if a source is armed, enabled, ungated and `PS[I]` is
   clear, it is accepted here (`isa.md` §7.2);
2. one instruction, unless the part is in the stopped state, in which case
   nothing executes;
3. the peripheral advance — the timer chain moves on by 48 internal clocks'
   worth, and the serial receive path takes a byte if it may.

**Accepting an interrupt does not consume the instruction.** A slot in which a
source is accepted *also* executes the first instruction of that source's
handler. `vectors/irq.jsonl`'s `irq.slot.not_consumed` is the statement of
record.

### 4.1 Handshake

* `busy` is the module's only backpressure. It is a level, valid every cycle,
  and reflects registered state; it **must not depend combinationally on
  `step`**.
* A slot is started by asserting `step` for exactly one cycle at a rising edge
  where `busy` is low. `step` held across two accepting edges is two slots.
* `retire` is asserted for **exactly one cycle** at the end of a slot. It never
  asserts for anything other than a started slot and never twice for one slot.
* `did_exec` is valid in the cycle where `retire` is high: 1 if an instruction
  body executed in that slot, 0 if the part was in the stopped state throughout
  it. The corpus's `retired` field counts the slots where it was 1.
* A slot may take any number of `clk` cycles. The harness's watchdog is 4096.

### 4.2 `clk_count`

`clk_count` is a free-running 64-bit count of **internal clocks**. It is zero
after reset and increases by exactly **48** at the same edge as each `retire`,
whether or not an instruction executed.

Forty-eight is a uniform budget, not a per-opcode duration. `isa.md` §9.4 says
why: per-instruction cycle counts are the published family values and are not
measured. The two timings that *are* observed on the emulator are built on this
counter and are normative:

* the timer's period is `16 x (SFR[0x1D] + 1) x (SFR[0x1E] + 1)` internal
  clocks (`isa.md` §8.3);
* the serial line delivers at most one byte per **12000** internal clocks
  (§6.2 below).

An implementation that advances `clk_count` by anything other than 48 per slot
will fail every case in the corpus that names `cyc`, which is all of them.

---

## 5. Host-facing window

The 256-byte window of `isa.md` §2.3, as a request/acknowledge port.

* The host asserts `h_req` with `h_we`, `h_addr` and, for a write, `h_wdata`,
  and holds them stable until it sees `h_ack`.
* `h_ack` is asserted for **exactly one cycle**. For a read, `h_rdata` is valid
  in that same cycle and carries the **pre-side-effect** byte: a read of the
  outbound mailbox returns the byte and *then* zeroes the register
  (`quirks.md` Q10), and a read that clears an access flag returns the byte and
  *then* clears it (`quirks.md` Q15). Applying a side effect a cycle early is
  the classic way to break the mailbox handshake, because the host samples the
  zero instead of the byte.
* Every side effect of the access is applied **once**, on the acknowledging
  cycle.
* **A window access is legal only at an instruction boundary.** The module may
  hold `h_ack` low for as long as it needs to reach one; the host tolerates a
  multi-cycle acknowledge. An implementation is entitled to assume that no
  window access arrives mid-instruction, and the harness never issues one.
* An access to an address the window does not decode is accepted, returns
  `0x00`, and has no effect.

---

## 6. Serial receive line

### 6.1 Handshake

* The line presents a byte by holding `rx_valid` high with `rx_data` stable.
* The module takes the byte by asserting `rx_take` for one cycle. The presenter
  advances to the next byte at that edge.
* The module must not assert `rx_take` while `rx_valid` is low.
* `rx_enabled` is a level output carrying `SFR[0x06][2]`, the bit that arms
  reception (`quirks.md` Q18). It is informational: the integration uses it to
  know when the part is ready for traffic. Nothing in the handshake gates on it.

### 6.2 When a byte may be taken

A byte is taken only when **all** of the following hold:

1. `SFR[0x06][2]` is set — reception is armed from the *channel 1* control
   register, whatever channel the byte is delivered to (`quirks.md` Q18);
2. the receive-full status bit `SFR[0x09][1]` is clear;
3. at least **12000 internal clocks** have elapsed since the previous byte was
   taken.

Taking a byte lands it in `SFR[0x08]`, sets `SFR[0x09][1]`, and raises request
bit `0x40`. `vectors/periph.jsonl` brackets the 12000-clock interval from both
sides at 240 and 260 service slots, which is where that number comes from.

The consequence worth stating: the receive path holds exactly one byte at a
time and **cannot overrun from the part's point of view**. Presenting a
thousand bytes at once is legal and the part will take them one per interval.

---

## 7. Outbound request line

`req_out` is a **level** output, and it is a pure combinational function of two
peripheral register bits (`quirks.md` Q20):

```
    req_out = SFR[0x0D][7] AND NOT SFR[0x0E][5]
```

It is re-evaluated on every write to either register and on no other event. It
is zero at power-on and is **not** cleared by `rst_n` — reset does not clear
peripheral registers (§2), so if those two bits were left asserting, the line
stays asserted across a reset.

The polarity is the trap: clearing `SFR[0x0E][5]` asserts and setting it
releases. The control program signals with a two-instruction pulse — clear,
one instruction, set — so an integration that edge-detects must not assume the
level is held.

---

## 8. Parallel port latches

`p1_out` / `p1_dir` are the port 1 data and direction latches, reachable by the
part at `SFR[0x00]` / `SFR[0x01]` and by the host at `H[0xF5]` / — . `p0_out` /
`p0_dir` are port 0's, reachable **only** from the host, at `H[0xF6]` /
`H[0xF7]` (`quirks.md` Q28).

A read of the data register returns the output latch. `SFR[0x01]` reads back the
value last written to it (`quirks.md` Q24). Driving a value onto a port pin from
outside the module is out of scope of this contract, and out of scope of the
corpus: there is no input port for it, and `vectors/README.md` §9 lists it as a
gap.

---

## 9. Shared-window write strobe

`sw_valid` is asserted for **one cycle** on each write the part makes into the
shared window, with `sw_addr` carrying the offset `0x00`…`0xBF` and `sw_data`
the byte. Writes from the *host* side do not strobe it — this port reports what
the part produced, which is what a host collects.

It is observability, not protocol: nothing gates on it and an integration may
leave it unconnected. The corpus's `sm_writes` field is a transcript of it, and
in a session case it is the substance of what the part did.

---

## 10. State read-back

`dbg_sel` and `dbg_idx` select one byte of the part's architectural state;
`dbg_rdata` returns it **combinationally**, with no latency and **no side
effect whatsoever**. Reading through this port must be indistinguishable from
not reading: it must not consume a serial byte, clear an access flag, zero a
mailbox register or acknowledge anything.

| `dbg_sel` | `dbg_idx` | returns |
|---|---|---|
| `0` | `0`…`127` | internal RAM, `[0x0000]`…`[0x007F]` |
| `1` | `0`…`191` | shared window, `[0x0200]`…`[0x02BF]` |
| `2` | `0`…`23` | access flags, `[0x00C0]`…`[0x00D7]` |
| `3` | `0`…`31` | peripheral registers, **stored bytes** |
| `4` | `0`…`7` | `A`, `X`, `Y`, `S`, `PS`, `PC[7:0]`, `PC[15:8]`, stopped |
| `5` | `0`…`7` | timer prescaler count, timer counter count, `p0_dir`, `p1_dir`, `p0_out`, `p1_out`, serial receive holding byte, receive-full flag |

Any other selector combination returns `0x00`.

**"Stored byte" is not "the byte a read returns."** For `dbg_sel = 3` the port
must return what a write to that register *stored*, not what a load from it
would produce:

* `SFR[0x05]`, `SFR[0x09]`, `SFR[0x0D]` return the channel's **mode** bits, not
  its status byte (`quirks.md` Q32);
* `SFR[0x1D]`, `SFR[0x1E]` return the timer's **reload** values, not the live
  counts — those are at `dbg_sel = 5` (`quirks.md` Q04);
* `SFR[0x00]` returns its own stored byte, which is not the port 1 latch; that
  latch is `dbg_sel = 5, dbg_idx = 5`.

The 392 bytes this port yields, read in the order of the table, are exactly the
image `vectors/README.md` §5.1 hashes. An implementation may drive `dbg_rdata`
to zero when compiled with the `SYNTHESIS` macro defined; it must produce the
real bytes in simulation.

---

## 11. Compliance checklist

A candidate implementation is contract-compliant when all of the following hold
at its pins:

1. Single `clk` domain; synchronous active-low `rst_n`; the power-on state of
   §2; `busy` low within 65536 cycles of reset release.
2. Reset clears the architectural registers, the stopped state and `clk_count`,
   loads `PC` from the vector, and clears **nothing else**.
3. Program fetch: twelve address bits, stable address for the whole request,
   one outstanding request, unbounded acknowledge latency tolerated, no
   combinational path from `pm_ack`/`pm_data` to `pm_req`/`pm_addr`.
4. `step` accepted exactly at edges where `busy` is low; one slot per asserted
   cycle; no queueing; `busy` not combinationally dependent on `step`.
5. `retire` one cycle per slot, `did_exec` valid in that cycle, `clk_count`
   advancing by 48 at that edge.
6. An accepted interrupt does not consume the instruction slot.
7. Host window: one-cycle `h_ack`, read data pre-side-effect, side effects
   applied once, acknowledge deferred to an instruction boundary if needed.
8. Serial line: byte taken only when armed, not full, and 12000 internal clocks
   after the previous one; `rx_take` never asserted while `rx_valid` is low.
9. `req_out` the combinational function of §7, re-evaluated only on a write to
   either of its two registers.
10. `sw_valid` one cycle per shared-window write by the part, host writes
    excluded.
11. State read-back per §10, side-effect free, stored bytes not read-side
    bytes.
12. Every vector in `vectors/` reproduced exactly by the harness in `harness/`.

**Item 12 is the one that decides it.** Where this prose and the vectors
disagree, the vectors win, and the disagreement is a defect in this document.

## 12. The acceptance bar

An implementation is accepted when, on a machine with nothing but Verilator 5.x
and a C++17 compiler:

```
make -C harness run VECTORS=../vectors DUT=<your_cpu.sv> ROM=<control ROM>
```

reports `TOTAL 700 pass, 0 fail, 0 skip, 0 error` and exits 0; **and** the same
command with `PM_LATENCY=7` reports the identical line. The second run is what
proves §3.2's "unbounded acknowledge latency tolerated" — an implementation
whose results move when the program memory is slower has a fetch-timing
dependence that nothing else here would catch.

A run that skips the twelve session cases exits 3 rather than 0. That is not a
pass: the sessions are the part of the corpus that runs the instrument, and a
green result without them means only that the part answers pointed questions
correctly.

---

## 13. Verification harness

`harness/` contains a self-contained Verilator testbench that drives the port
list above, serves the program-memory port, presents the serial line, issues
host accesses, replays the corpus and reports pass or fail per case.
`harness/README.md` documents the fields it consumes and the command line.

It ships with a stub design (`harness/sm37450_cpu_stub.sv`) that compiles
against this port list, honours every handshake, and deliberately fails the
comparisons; it exists so the harness plumbing can be validated before any real
implementation exists. Replace it with the implementation under test via
`make DUT=<file.sv>`.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Vector corpus — the authority (chunk S2)

This directory holds the test-vector corpus for the SC-55mkII's MIDI
sub-processor, recorded from the emulator. **Wherever the prose of any other
document is ambiguous, incomplete or wrong, these files decide.** An
implementation is correct when it reproduces every recorded `expect` object
exactly, byte for byte.

Nothing in a vector is derived, idealised or hand-authored. Each case is a
program image, a literal schedule of host-window accesses and serial bytes, and
a number of service slots to run; the recorded values are what the part did in
response to exactly that stimulus, starting from power-on reset.

| file | family | cases | needs the control ROM |
|---|---|---:|---:|
| `opcode.jsonl`  | every specified opcode, across its addressing modes | 451 | 0 |
| `flags.jsonl`   | flag rules and their boundaries | 82 | 0 |
| `addr.jsonl`    | the decode, its aliases, its holes, index arithmetic | 34 | 0 |
| `stack.jsonl`   | the unpaged stack, including where it runs off the RAM | 9 | 0 |
| `irq.jsonl`     | interrupt sources, gates, priority, entry and exit | 49 | 0 |
| `periph.jsonl`  | the peripheral register file end to end | 58 | 0 |
| `reset.jsonl`   | what reset does and does not clear | 5 | 0 |
| `session.jsonl` | whole sessions of the instrument's own control program | 12 | 12 |
| **total** | | **700** | **12** |

The harness in `../harness/` replays these files against a design under test and
reports pass or fail per case; see `../harness/README.md`.

---

## 1. The part as the corpus sees it

Only these things are touched, and they are all pins:

* **Program memory** — the part fetches program bytes over an external port,
  twelve address bits wide. The corpus supplies the contents (§3); the part
  supplies the addresses.
* **Service slots** — the corpus advances the part one slot at a time (§2).
* **The host-facing window** — 256 addresses, read and write. *Both directions
  have side effects*: several reads consume, acknowledge or clear state, and
  the corpus depends on that. A read is as much stimulus as a write.
* **The serial receive line** — bytes are presented to the part and taken by it
  at the part's own pace.
* **The outbound request line** — one level, driven by the part.
* **The shared-window write strobe** — the part's own writes into the window a
  host collects from, in order.
* **A state read-back port** — a side-effect-free view of the part's
  architectural state, so a case can be checked at a granularity finer than the
  handful of bytes a host happens to read (§5).

Register addresses and field meanings live in `../isa.md`. This file documents
only what is needed to *execute* a vector.

## 2. Slots and time

* **service slot** — one complete pass of the part's service machine: the
  interrupt poll, then one instruction (nothing at all if the part is in the
  stopped state), then the peripheral advance. All corpus timing is in these
  units, and every case's `slots` field counts them.
* **internal clock** — one period of the core clock φ. One service slot
  advances the part's internal-clock counter by **48**, whether or not an
  instruction executed.

  Forty-eight is a uniform budget, not a per-opcode duration: `../isa.md` §9.4
  says plainly that per-instruction cycle counts are published rather than
  measured, and this corpus does not pretend otherwise. What the corpus *does*
  pin down in internal clocks is the timer's period and the serial line's byte
  interval, both of which are the part's own event pacing and are recorded
  here (§6).

* Stimulus lands **strictly between slots**. An entry keyed to slot *n* is
  applied after exactly *n* slots have run and before slot *n*+1 begins.
* Within one slot boundary the order is fixed: serial bytes are presented
  first, then host-window accesses in the order listed, then a reset if the
  case asks for one, then a checkpoint if the case asks for one.

**Power-on state.** Every case begins from power-on: internal RAM, the shared
window, the access flags, every peripheral register, both port latches and the
timer's live counts are zero, and the part then performs its reset sequence
(`../isa.md` §3). The program image is the only thing that is not zero.

## 3. Case schema

One JSON object per line. Blank lines and lines beginning with `#` are skipped.
`id`, `family`, `note`, `rom`, `slots` and `expect` are always present; the
rest appear only when a case needs them.

```json
{"id":"periph.rx.armed","family":"periph","note":"...","rom":"synthetic",
 "slots":12,
 "image":{"0x100":"78a27f9a...","0xffe":"0010"},
 "serial":[[0,[145]]],
 "host":[[9,[["w",248,119],["r",249]]]],
 "expect":{ ... }}
```

| key | meaning |
|---|---|
| `id` | unique, stable. The leading dot-separated components name the sweep. |
| `family` | one of `opcode`, `flags`, `addr`, `stack`, `irq`, `periph`, `reset`, `session`. |
| `note` | human-readable one-liner. Not normative. |
| `rom` | `synthetic` = the case carries its own program image in `image`. `sm-mk2` = the case needs the instrument's own 4096-byte control ROM (§7), and is skipped without it. |
| `slots` | number of service slots to run. |
| `image` | the program image, as `{"0xNNN": "<hex bytes>"}`. The key is a **12-bit offset into the 4096-byte program image**, the value an even-length hex string laid down from that offset, wrapping at 4096. Everything not named is `0x00`. Present only when `rom` is `synthetic`. |
| `host` | `[[slot, [op, ...]], ...]` in ascending slot order. An op is `["w", addr, value]` for a host write or `["r", addr]` for a host read. Reads are side-effecting and are part of the stimulus; the byte each returns is recorded in `expect.host_reads`. |
| `serial` | `[[slot, [byte, ...]], ...]` in ascending slot order: bytes presented on the receive line at that slot. Presenting a byte does not deliver it — the part takes bytes at its own pace (§6). |
| `reset_at` | slots at which the reset input is pulsed. |
| `checkpoint_at` | slots at which the state read-back is sampled into `expect.checkpoints`. |
| `expect` | observables to compare, §5. |

Addresses and values are decimal in the file; `id` and `note` quote them in
hex. An unknown **top-level** key is ignored, so a later corpus may carry its
own metadata. An unknown key inside `expect` is **not** ignored — see §5.

### 3.1 Why a case is a program

The corpus sets up architectural state by **running instructions**, never by
writing registers through a back door. A case that needs `A = 0x80` executes
`LDA #0x80`; a case that needs a peripheral register configured executes
`LDM #nn,zz` at it; a case that needs a stack pointer executes `LDX #nn; TXS`.

That is a deliberate constraint and it costs nothing, because the states it can
reach are exactly the states the part can reach. `PS[V]`, `PS[B]` and `PS[T]`
cannot be set by any instruction `../isa.md` §5 specifies, `PS[D]` can only be
cleared, and `N`/`Z` follow the last register load — which is precisely the
reachable flag space of `../isa.md` §1.2. A corpus that could preload `PS` to
`0xFF` would be testing a part that does not exist.

Every synthetic program ends at a two-byte self-branch, so a case that runs one
slot longer than intended spins harmlessly rather than falling into undecoded
memory — and `expect.pc` records where the part actually ended, which is what
catches the mistake.

## 4. Worked example

`irq.slot.not_consumed` arms the inbound-mailbox source, executes `CLI`, and
then runs **one** slot after a host write to `H[0xF8]`. Its recorded `expect`
has `retired = 8` for `slots = 8` and `ram["0x10"] = 0x01`.

Read that carefully: in the single slot after the request appeared, the part
accepted the interrupt — three pushes and a vector fetch, visible in
`ram["0x7d"]`, `ram["0x7e"]`, `ram["0x7f"]` — **and** executed the handler's
first instruction, which incremented `[0x0010]`. Accepting an interrupt does
not consume the instruction slot. That single case is the whole statement, and
no prose is needed to make it precise.

## 5. Every `expect` field

Provenance: **B** = a pin (the host bus, the serial line, the request line, the
shared-window write strobe); **S** = the state read-back port, which is
side-effect free and exists for verification.

| field | src | meaning |
|---|---|---|
| `regs` | S | `{"a","x","y","s","ps"}`, each a hex-string byte. |
| `pc` | S | the program counter after the last slot, as `"0xNNNN"`. |
| `sleep` | S | 1 if the part is in the stopped state, else 0. |
| `cyc` | S | the internal-clock counter after the last slot. |
| `retired` | B | number of slots in which an instruction body executed. Slots spent in the stopped state do not count. |
| `state_sha256` | S | SHA-256 over the canonical state image of §5.1. **This is the strong check**: it covers every byte of every addressable space, not just the ones spelled out below. |
| `ga` | B | level of the outbound request line after the last slot, 0 or 1. |
| `ga_edges` | B | number of times that level changed during the run, counting from the released level it holds out of reset. |
| `serial_taken` | B | number of bytes the part took off the receive line. |
| `ram` | S | `{"0xNN": "0xVV"}` for every non-zero byte of the 128-byte internal RAM. **An offset the object does not name must read `0x00`** — the map is exhaustive, not a sample. |
| `shared` | S | the same, for the 192-byte shared window. |
| `flags` | S | the same, for the 24 access-flag bytes. |
| `sfr` | S | the same, for the 32 peripheral registers, as **stored bytes** (§5.2). |
| `ram_sha256`, `shared_sha256`, `flags_sha256`, `sfr_sha256` | S | replace the map above when it would name more than 64 offsets. |
| `ports` | S | `[port 0 latch, port 1 latch, port 0 direction, port 1 direction]`. |
| `timer` | S | `[prescaler live count, counter live count]`. |
| `rx` | S | `[serial receive holding byte, receive-full flag]`. |
| `host_reads` | B | the bytes the host reads returned, in the order issued. |
| `host_reads_n`, `host_reads_sha256`, `host_reads_tail` | B | replace `host_reads` when there are more than 64. The digest is over the bytes concatenated in order. |
| `sm_writes` | B | `[[slot, "0xNN", "0xVV"], ...]`: every write the part made into the shared window, with the slot it happened in. |
| `sm_writes_n`, `sm_writes_sha256`, `sm_writes_tail` | B | replace `sm_writes` when there are more than 64. The digest is over `addr, data` pairs concatenated in order, **without** the slot numbers. |
| `checkpoints` | S | present exactly when `checkpoint_at` is, §5.3. |

An implementation must match **all** present fields. An `expect` key a reader
does not recognise **fails the case** rather than being silently skipped: a
corpus that needs a new observable needs harness support, and quietly passing
would hide that.

### 5.1 The canonical state image

`state_sha256` is SHA-256 over 392 bytes, concatenated in this order with no
padding or separators:

| bytes | contents |
|---:|---|
| 0…127 | internal RAM, `[0x0000]`…`[0x007F]` |
| 128…319 | shared window, `[0x0200]`…`[0x02BF]` |
| 320…343 | access flags, `[0x00C0]`…`[0x00D7]` |
| 344…375 | peripheral registers, `SFR[0x00]`…`SFR[0x1F]`, stored bytes |
| 376…383 | `A`, `X`, `Y`, `S`, `PS`, `PC[7:0]`, `PC[15:8]`, stopped |
| 384…391 | timer prescaler count, timer counter count, port 0 direction, port 1 direction, port 0 latch, port 1 latch, serial receive holding byte, receive-full flag |

The internal-clock counter is deliberately **not** in the image: it is recorded
separately as `cyc`, so a state mismatch and a timing mismatch are two different
failures.

### 5.2 "Stored byte" is not "the byte a read returns"

Several peripheral registers read differently than they write, and the state
image records the **stored** side, which is the part's actual state:

* `SFR[0x05]`, `SFR[0x09]`, `SFR[0x0D]` store the channel's mode bits; a *read*
  of those addresses returns the channel's status byte instead
  (`../quirks.md` Q32). The image carries the mode bits.
* `SFR[0x1D]`, `SFR[0x1E]` store the timer's **reload** values; a *read*
  returns the live count (`../quirks.md` Q04). The image carries the reloads at
  344+0x1D and 344+0x1E, and the live counts separately at bytes 384 and 385.
* `SFR[0x00]` is the port 1 data path; the latch it drives is byte 389, and the
  stored byte at 344+0x00 is not it.

A case that wants to pin what a *read* returns does what the part does: it
executes a load from that address and stores the result somewhere the image
can see it. That is why so many cases end with `LDA <register>; STA 0x10`.

### 5.3 Checkpoints

A checkpoint is a long run's replayable milestone. Each entry is an object with
exactly these keys:

```json
{"slot":2400,"cyc":115200,"retired":1812,"pc":"0xf04c","s":"0x7f",
 "sleep":1,"state_sha256":"..."}
```

`slot` is the slot the checkpoint was taken at and matches `checkpoint_at`
entry for entry; the rest have the meanings of the table above, sampled at that
instant. A run that diverges at slot 900 fails at the first checkpoint past it
rather than only at the end, which is the difference between a bisectable
failure and a shrug.

## 6. What each family covers

**`opcode.jsonl`.** Every opcode `../isa.md` §5 specifies, across every
addressing mode it decodes. The three loads at all five of `0x00`, `0x01`,
`0x7F`, `0x80`, `0xFF` in immediate, zero-page and absolute form; the indexed
loads at three index values each; absolute indexing at a base where the index
carries into the high byte and lands in a different decode entirely; every
store form with `PS` preloaded so that a store which wrote `N`/`Z` would be
caught; `LDM`; the transfers and the stack pair at the same five values; both
logic operations over seven operand pairs; the three compares over eleven
register/operand pairs chosen at the borrow and sign boundaries; every
increment and decrement form at its wrap; all thirty-two bit-set and bit-clear
opcodes from both `0x00` and `0xFF`; all thirty-two bit-test-and-branch opcodes
in three bit patterns each, taken and not taken; every branch both ways; `BRA`
forwards and backwards; `JMP`; `JSR` absolute, `JSR` special page, and three
nested calls; every flag instruction; and `STP`.

**`flags.jsonl`.** The carry rule of a compare swept over a six-by-six grid of
register and operand values across the boundary in both directions. Every store
form, and `SEB`/`CLB`/`BBS`/`TXS`, with `PS` carrying a pattern the result
contradicts — the cases that catch an implementation which sets `N`/`Z` on a
store. `N`/`Z` from `PLA`, `ORA` and `AND` at the five edge values. Each of the
six flag instructions from both an all-clear and an all-set starting pattern,
checking that exactly one bit moves. `RTI` restoring four different whole
status bytes, `0xA5` among them, proving that `B`, `T` and `V` come back too.

**`addr.jsonl`.** The thirteen-line decode: a write through each of the seven
aliases of `[0x0011]` and a read back through the base, and the reverse. The
program ROM at `0x1000`, `0x9000` and `0xF000` being one and the same byte, and
the reset vector equally readable at `0x1FFE`. A write to program ROM and a
write to the access-flag array both accepted and discarded. Seven undecoded
addresses, one per hole, each written and read. Absolute indexing carrying into
the high byte from four bases, including `0xFFF0` + `0x20`. Zero-page indexed
addressing at four `(base, index)` pairs across the range the instrument uses.
A zero-page operand reaching a peripheral register directly.

**`stack.jsonl`.** Pushes from three stack-pointer values; a three-deep push and
pop sequence; the wrap from `0x00` to `0xFF`; `S = 0x00` followed by two pushes,
which lands the second in the timer control register and stops the timer; a push
that lands in the interrupt request register, where the write ANDs; the
`JSR`/`RTS` stack depth; and six nested calls that walk the stack out of the RAM
and into the undecoded hole beneath the flag array.

**`irq.jsonl`.** The inbound-mailbox source armed and taken, and refused four
different ways — peripheral gate clear, enable clear, `PS[I]` set, and by a host
*read* of the outbound mailbox rather than a write. The timer source taken and
gated off. The serial receive source taken and gated off. The collision source,
whose request cannot be raised at all. Priority: two sources armed together,
each handler recording *when* it ran, so the order is readable and not merely
plausible. Entry pushing `PC` high, `PC` low and `PS`, setting `PS[I]`, clearing
only its own request bit, and `RTI` undoing all of it. `STP` woken by an
accepted interrupt, and left stopped by an event that raises no accepted one.
Twenty-five writes to the interrupt request register over five starting patterns
and five written bytes, proving the AND rule in both directions, plus all eight
single-bit clears. And the case of §4.

**`periph.jsonl`.** Serial receive armed from the channel-1 control register and
delivered to the channel-2 data register, and not delivered with the arming bit
clear; two bytes presented at once with only the first taken; the line's byte
interval bracketed from both sides at 240 and 260 slots; a bit test of the data
register consuming the byte, and the same test on the status register not
consuming it. All three status registers written `0xFF` and read back as status,
with the neighbouring control registers reading back normally. The outbound
request line in all four combinations of its two source bits, in a five-step
sequence, and as the two-instruction pulse the control program uses. The timer:
interrupts counted over a fixed number of slots for seven reload pairs including
the one the instrument programs, the level bracketed either side of its first
appearance for two more, the live-count-versus-reload read, and the chain frozen
both by its control bit and by the stopped state. The mailbox in both
directions, including the destructive read. The semaphore's asymmetry from both
sides. The shared window's access flags in both directions of the direction
register, per block, and through a read-modify-write. Both parallel ports. The
collision register's clear-only bit. And the seven registers that are plain
storage.

**`reset.jsonl`.** Reset clearing the architectural registers and loading `PC`
from the vector; the vector honoured at a second address; reset clearing the
stopped state; `PS[I]` clear afterwards; and — the one that constrains an
implementation most — reset **not** clearing the internal RAM, the shared
window, the access flags or the peripheral registers.

**`session.jsonl`.** Twelve whole sessions of the instrument's own control
program, described in §7.

## 7. The control ROM dependency

The twelve `session.jsonl` cases carry no `image`. They run the instrument's own
4096-byte control ROM, which is **not** distributed with this corpus. Supply it
to the harness as a flat 4096-byte file (`--rom`). Identify it by content:

```
b0b5f865a403f7308b4be8d0ed3ba2ed1c22db881b8a8326769dea222f6431d8   4096 bytes
```

If your file hashes to that digest, the twelve session cases are runnable and
their recorded values apply to you unchanged. If it does not, you have a
different revision, and only the 688 `"rom": "synthetic"` cases are meaningful
— run those and skip the rest.

A session case is an ordinary case in every respect: a slot count, a literal
schedule of host accesses and serial bytes, and an `expect`. There is no host
model to implement and no policy to guess. The host's behaviour has already
happened; what the file carries is the transcript of it.

| id | slots | what it drives |
|---|---:|---|
| `session.boot` | 2 400 | power-on through initialisation to the stopped state, with no host action at all |
| `session.handshake` | 26 624 | the start handshake — a command byte left in the shared window, then an inbound mailbox write — after which the part configures its serial channels and programs its timer with the `(0x7C, 0x31)` reload pair |
| `session.handshake.alt` | 26 624 | the same, with a configuration block that takes the other branch of the channel-1 setup |
| `session.gsreset` | 29 484 | an eleven-byte general system reset exclusive, one byte per line interval |
| `session.notes` | 37 544 | live note traffic: note on with status, three notes in running status, a controller change, note offs, a program change, a pitch bend |
| `session.sysex` | 35 204 | a twenty-byte display exclusive followed by a chord on and off |
| `session.idle` | 116 736 | a long idle: the part is in the stopped state for almost all of it and is woken only by its own timer |
| `session.commands` | 43 008 | five different command bytes signalled through the inbound mailbox |
| `session.reinit` | 44 308 | the command that sends the part back through its whole initialisation, then a fresh handshake and a note |
| `session.mode.a` | 23 112 | a configuration block selecting a different receive-forwarding path, then note traffic |
| `session.mode.b` | 23 112 | a third configuration block, then note traffic |
| `session.burst` | 43 008 | a whole message presented on the line at once: the part paces itself at its own byte interval, not the presenter's |

Together they execute **441 614 instructions** and touch **75 distinct
opcodes**. Each carries sixteen or seventeen checkpoints, 198 in all.

These twelve are the corpus's trust argument. The directed families prove that
an implementation does the documented thing when asked a pointed question; the
sessions prove that it runs the instrument.

## 8. Reproducibility

**Determinism.** Every case is a closed experiment. It begins at power-on, lays
down a literal program image, applies a literal list of accesses at literal slot
numbers, runs a literal number of slots, and reads back. There is no seed, no
wall-clock time, no randomness and no hidden input: the only thing outside the
file itself is the control ROM of §7, and 688 of the 700 cases do not need even
that. Running the same case twice therefore has to produce the same `expect`
object, on the part and on any correct implementation.

**Self-checking fields.** `state_sha256` covers every byte of every addressable
space, so a case cannot be passed by matching only the handful of offsets
spelled out in `ram` or `sfr`. `cyc` fixes the elapsed internal-clock count and
`retired` the number of slots that actually executed something, which together
catch an implementation that gets the right answer at the wrong time or by
running a different number of instructions. The sparse maps and the checkpoint
ladder are redundant with those two and exist so that a failure is legible — if
the digest differs and every named offset matches, the divergence is in a byte
no case names; if `retired` differs too, it is structural.

**Ordering is part of the stimulus.** Host reads have side effects (§1), and so
does presenting a serial byte at one slot rather than another. A run that
reorders or elides them is running a different experiment.

**How to verify a case by hand.** Take a `"rom": "synthetic"` case. Lay its
`image` into a zeroed 4096-byte program memory. Reset the part. Run `slots`
service slots, applying each `serial`, `host`, `reset_at` and `checkpoint_at`
entry at the slot it names, in the order of §2. Read back the 392 bytes of
§5.1, hash them, and compare. Nothing else is required, and nothing in the case
depends on anything that is not written down in it.

## 9. Known coverage gaps

Stated plainly, because an implementer will otherwise assume the corpus is
tighter than it is.

1. **Per-opcode timing is not covered at all.** Time advances 48 internal
   clocks per slot regardless of what the slot did (§2). An implementation with
   the published per-opcode cycle counts and one with a uniform budget are
   indistinguishable by every case here. `../isa.md` §9.4 is the statement of
   record; nothing in this corpus strengthens it.

2. **The thirteen pointer-fetch opcodes are absent.** `../isa.md` §9.1 and
   `../quirks.md` Q09 leave how the two pointer bytes are fetched unresolved,
   and this corpus adds nothing: no case executes any of `01 11 21 31 81 91 A1
   B1 C1 D1 02 6C B2`. The twelve sessions confirm the premise — across 441 614
   executed instructions, not one of the thirteen runs — but confirming that
   the instrument never reaches them is not the same as measuring what they do.
   Follow the published family definition.

3. **Zero-page indexed wraparound is not covered.** Every zero-page indexed
   access in every case has `zz + index <= 0xFF`, deliberately: `../quirks.md`
   Q07 says the corner is unresolved, and a case built on it would be recording
   a guess. Mask the sum to eight bits, per Q07.

4. **`STX zz,Y` is pinned only where `X == Y`.** `../quirks.md` Q08 leaves the
   index register unresolved; the two cases that exercise the opcode set both
   registers to the same value, where the question does not arise. The sessions
   confirm the instrument never executes it.

5. **The subroutine return-address convention — withdrawn as a gap.** This
   entry originally claimed no case inspects the two stack bytes, so both
   published conventions pass. That was wrong: the popped bytes persist in RAM
   and every final `ram` map and `state_sha256` cover them, so the `JSR`/`RTS`
   cases pin the convention — the address of the following instruction, with
   no increment in `RTS`. `../quirks.md` Q23 now records it as proven. The
   entry keeps its number so cross-references to the other gaps hold.

6. **The 66 unresolved family opcodes are absent**, `BMI` included. No case
   executes any of them and no session reaches one; `../isa.md` §9.2 and §9.3
   stand unchanged. `BMI` in particular is worth a sentence: it is present in
   the control ROM on a statically traceable path, and across all twelve
   sessions it never executes. That does not license leaving it out — a
   different message, a different configuration block, or a fault path this
   corpus does not visit may reach it — it only means this corpus cannot say
   what it does.

7. **What the timer does across a reset is not covered.** The `reset.jsonl`
   cases keep the timer chain quiescent and end at or immediately after the
   reset, so the phase of the prescaler across a reset is unconstrained.

8. **Parallel port inputs are not covered.** Both port data paths are exercised
   as latches written from one side and read from the other. Nothing drives a
   value onto a pin from outside and reads it back, so an implementation is
   free to differ there without failing a case.

9. **Serial transmit is not covered**, and neither is receive on channels 1 and
   3. `../isa.md` §9.5 explains why: nothing at this level makes a transmit
   interrupt request go up, and no byte is ever delivered on either of the
   other two channels. Every transmit-side case here is about the *status bits*,
   which read ready unconditionally.

10. **Sweeps are decimated, not exhaustive.** The compare grid is six by six,
    the load edge set is five values, the bit instructions use three patterns
    per bit. There are no cross-products beyond the ones §6 spells out.

11. **The sessions are twelve, not a population.** They cover boot, the start
    handshake in three configurations, a system exclusive, note traffic with
    running status, a long idle, a re-initialisation and a burst. They execute
    75 of the 89 opcodes the control ROM contains on a statically traceable
    path. The fourteen they miss — `07 1a 1f 30 3f 84 99 9f c0 c8 e4 e6 f7 ff`
    — sit on paths these scenarios do not enter, chiefly the second receive
    channel's forwarding path, which nothing at this level can drive.

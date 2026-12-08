<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# S1 — SC-55mkII sub-MCU: anomaly ledger

Every entry states an input and the observable output it produces, with enough
context to reproduce it. These are the behaviours a reasonable implementer would
get wrong: the ones where the part departs from the published definition of its
own family, or where it does something other than the obvious thing.

Nothing here is optional. An implementation that follows `isa.md` and misses
any one of these entries will run the instrument's control program incorrectly,
usually silently.

## Confidence tags

- **[P] proven** — a directed stimulus produces the documented observable, and
  the claim is machine-asserted by this chunk's validator against the
  emulator. Every number quoted in a [P] entry was observed on the emulator.
- **[C] corroborated** — the published family definition, consistent with
  everything observed, but not isolated by a decisive experiment here.
- **[O] open** — the corner is unexercised by this instrument and unresolved by
  the emulator. Each such entry says what the implementer should do.

Register notation follows `isa.md`: `[0xNNNN]` in the part's own space,
`SFR[0xNN]` = `[0x00E0 + 0xNN]`, `H[0xNN]` in the host-facing window.

Entry numbers are stable identifiers assigned in order of discovery. They are
grouped by subject, so the numbering within a section is not always ascending.

---

## 1. Address space and the stack

### Q01 [P] Only thirteen address lines are decoded
`A15`, `A14` and `A13` do not participate at all. Write `0xA5` to `[0x0010]`,
then read `[0x2010]`, `[0x4010]`, `[0x6010]`, `[0x8010]`, `[0xA010]`,
`[0xC010]`, `[0xE010]`: every one returns `0xA5`. Writes alias equally — a write
to `[0x6011]` is visible at `[0x0011]`. An implementation that decodes sixteen
address lines and puts RAM only at `0x0000`–`0x007F` will work until the control
program addresses the same byte through a different alias, which it does.

### Q02 [P] The 4 KiB program ROM is selected by `A12` alone, and is mirrored
Within the 8 KiB image the ROM occupies `0x1000`–`0x1FFF`; combined with Q01 it
therefore appears eight times across the 64 KiB space. The control program is
addressed at `0xF000`–`0xFFFF` and its vector table at `0xFFEC`–`0xFFFF`, but
`[0x1000]` and `[0xF000]` are the same byte and the reset vector is equally
readable at `[0x1FFE]`. A write to any ROM address is accepted and discarded.

### Q03 [P] The stack is unpaged, and runs off the end of the RAM into the peripherals
`S` is the whole address, not an offset into a stack page. A push writes
`[0x0000 + S]` and then decrements `S`. There are 128 bytes of RAM, so a stack
that grows past `[0x0000]` wraps to `[0x00FF]` — which is `SFR[0x1F]`, the timer
control register.

Reproduce: with `S = 0x00` and `A = 0x5A`, two consecutive `PHA` leave
`[0x0000] = 0x5A`, `S = 0xFE`, and `SFR[0x1F] = 0x5A`. Since `0x5A` has bit 5
set, that second push has also **stopped the timer** (`isa.md` §8.3).

Two implications. First, an implementation that ANDs the stack address with
`0x7F`, or that adds a `0x0100` page offset, is wrong. Second, reset leaves
`S = 0x00`, so the control program must load `S` before pushing anything — and
it does, with `LDX #0x7F; TXS` as its second and third instructions.

### Q04 [P] The timer prescaler and counter read differently than they write
`SFR[0x1D]` and `SFR[0x1E]` are each two registers behind one address. The write
side is the **reload** value; the read side is the **live count**. From a
quiescent part, write `0x05` to `SFR[0x1D]` and read it back immediately: the
answer is `0x00`, the current count, not `0x05`. After one prescaler clock, when
the reload takes effect, the read returns `0x05`; one clock later, `0x04`.

An implementation with a single register per address will report a plausible
value and will get the timer period right, so this is invisible until the
control program polls the counter to measure an interval.

### Q05 [P] The interrupt request register is cleared by writing a ZERO
A write to `SFR[0x1C]` **ANDs** the written byte into the register. A written 0
clears that request bit; a written 1 leaves the bit as it was. No write can ever
raise a request bit.

Reproduce: with `SFR[0x1C] = 0xFF`, writing `0xF7` gives `0xF7`; with
`SFR[0x1C] = 0x08`, writing `0xFF` gives `0x08`, not `0xFF`; with
`SFR[0x1C] = 0x00`, writing `0xFF` gives `0x00`.

The write-one-to-clear convention is at least as common in this class of part
and is what an implementer will reach for by reflex. It is exactly backwards
here. The acknowledge idiom that follows from the correct rule is a single
`CLB n,SFR[0x1C]`, and that read-modify-write does clear precisely bit `n` and
nothing else — checked for all eight bits.

### Q06 [P] Two interrupt gates live in the timer control register
The inbound-mailbox source is enabled by `SFR[0x1F][7]` and the timer source by
`SFR[0x1F][6]` — both bits of the **timer control** register, not of the
interrupt enable register. `SFR[0x1B]` still carries their enable bits (`0x10`
and `0x08`) and `SFR[0x1C]` their request bits, so all three conditions must
hold. Clear `SFR[0x1F][7]` and the inbound-mailbox interrupt will not fire no
matter what the enable and request registers say — which will look, from the
host side, like a part that has stopped answering.

### Q07 [O] Zero-page indexed wraparound is unexercised
Zero-page indexed addressing forms `(zz + index) & 0xFF` in the published family
definition, wrapping inside page zero. Every zero-page indexed access this
instrument performs has `zz + index <= 0xFF`, so the wrap corner never occurs
and the emulator does not resolve it.

**Implement the published behaviour**: mask the sum to eight bits, for every
zero-page indexed mode including the stores. Do not let the sum carry into
`0x0100`, which under this part's decode is an undecoded hole — a wrapped access
reaches the RAM, an unwrapped one reads `0x00` and discards its write, and the
two are not remotely the same failure.

### Q08 [O] `STX zz,Y` — which index register is unresolved
Opcode `96` is `STX zz,Y` in the published family map: the store is indexed by
`Y`, as its counterpart `LDX zz,Y` (`B6`) is. The opcode is not reached anywhere
in this instrument's control program and the emulator does not resolve
which index register it uses. The validator pins the instruction only with
`X == Y`, where the question does not arise.

**Implement the published behaviour**: index by `Y`. `LDX`/`STX` index by `Y`
and `LDY`/`STY` index by `X` throughout the family — the index register is
always the one the transferred register is not.

### Q09 [O] Pointer-fetch addressing is unresolved
Thirteen opcodes reach their operand through a pointer in memory: `01 11 21 31
81 91 A1 B1 C1 D1` (the indexed-indirect and indirect-indexed forms of `ORA`,
`AND`, `STA`, `LDA` and `CMP`), `02` (`JSR (zz)`), `6C` (`JMP (hhll)`) and `B2`
(`JMP (zz)`). None appears on any statically reachable path in this
instrument's control program, and the emulator does not resolve how the
two pointer bytes are fetched.

**Implement the published behaviour**: the pointer's low byte comes from the
named address and its high byte from the address one higher. For `(zz,X)` the
zero-page address is `(zz + X) & 0xFF` and the pointer bytes are at that address
and the next; for `(zz),Y` the pointer is read from `zz` and `zz+1` and `Y` is
added to the resulting 16-bit value. Do not place an indirect pointer at the last
byte of a page.

`isa.md` §9.1 is the same statement at length, and `vectors/README.md` §9, gap
2, is the corpus's side of it: no case executes any of the thirteen, and the
twelve sessions confirm the instrument never reaches one.

An implementation that fetches the same byte twice, or that omits the `+1`,
produces a pointer whose high byte equals its low byte. That is not a subtle
failure and it will not be caught by anything this instrument executes — which
is precisely why it is written down here.

---

## 2. Mailbox, semaphore and shared memory

### Q10 [P] The host's read of the outbound mailbox is destructive
The part writes `SFR[0x14]`…`SFR[0x17]`; the host reads the same four bytes at
`H[0xF8]`…`H[0xFB]`. A host read returns the byte **and leaves the register at
`0x00`**. Write `0xA1 0xB2 0xC3 0xD4` from the part, read all four from the
host: `A1 B2 C3 D4`. Read any of them again: `00`.

Each outbound byte can therefore be collected exactly once. An implementation
that keeps the value on re-read will let a host that polls twice see a stale
message as a fresh one.

### Q11 [P] A host READ of outbound byte 0 raises the inbound interrupt
`H[0xF8]` is the outbound mailbox on read and the inbound mailbox on write, and
**both directions** raise request bit `0x10`, the inbound-mailbox interrupt.
From a quiescent part, a single host read of `H[0xF8]` leaves
`SFR[0x1C] = 0x10`.

So the act of collecting an outbound message interrupts the part. This is
usable — it is a collection acknowledgement — but it is not what the register's
name suggests, and an implementation that raises the request only on the write
will leave the part waiting for a handshake that never comes.

### Q12 [P] A host write to inbound byte 0 also clears semaphore bit 7
A host write to `H[0xF8]` does three things: it stores the byte in `SFR[0x10]`,
it raises request bit `0x10`, and it clears `SFR[0x19][7]`. Reproduce: set
`SFR[0x19] = 0x80` from the part, write anything to `H[0xF8]`, read `SFR[0x19]`
→ `0x00`.

Writes to `H[0xF9]`, `H[0xFA]` and `H[0xFB]` do none of the three extra things —
they only store. The discipline this creates is unambiguous: fill bytes 1…3
first, then write byte 0 to commit, signal and drop the semaphore in one access.

### Q13 [P] The semaphore is asymmetric between the two sides
`SFR[0x19]` / `H[0xFF]` is one byte with two different access rules. The part
reads and writes all eight bits. The host reads all eight bits but a host write
changes **only bits 4:0**.

Reproduce: set `SFR[0x19] = 0xFF` from the part; the host reads `0xFF`. The host
writes `0x00`; the part now reads `0xE0` — the low five bits cleared, the top
three untouched. The host writes `0x1F`; the part reads `0xFF` again.

Bits 7:5 are therefore the part's private state that the host can observe but
not disturb, except for bit 7, which Q12 lets the host clear by a different
route.

### Q14 [P] The shared-memory access flags are read-only from the part
`[0x00C0]`–`[0x00D7]` hold 192 flags, one per shared byte, eight to a byte. The
part can read them; a write is accepted and discarded. Write `0x01` to
`[0x0200]` — `[0x00C0]` becomes `0x01`. Now write `0x00` to `[0x00C0]`:
`[0x00C0]` is still `0x01`.

The flags are cleared only by a read of the shared byte itself, from the side
that owns it (Q15). An implementation that lets the part clear a flag directly
gives it a shortcut the emulator's part does not have, and the control program's
handshake will drift out of step with the host's.

### Q15 [P] Which side's read clears a flag is selected per 32-byte block, and the sense is inverted between the sides
`SFR[0x02]` has one bit per 32-byte block of the shared window: bit `b` governs
shared offsets `32b`…`32b+31`, for `b = 0`…`5`.

- **Bit set** → the **part's** read clears the flag; the host's read does not.
- **Bit clear** → the **host's** read clears the flag; the part's read does not.

Reproduce both halves. With `SFR[0x02] = 0x01`, a host write to `H[0x05]` sets
the flag (`[0x00C0] = 0x20`); a host read of `H[0x05]` leaves it at `0x20`; a
part read of `[0x0205]` clears it. With `SFR[0x02] = 0x00`, a part write to
`[0x0205]` sets the flag; a part read leaves it; a host read of `H[0x05]` clears
it. Checked for all six blocks with only block 2 selected.

A write from **either** side always sets the flag, regardless of the direction
bit. Only the clearing side is selectable.

### Q16 [P] A shared-memory read has a side effect
Following from Q15: on the owning side, reading a shared byte clears its flag.
The read is not a passive operation and cannot be replayed or elided. This is
not confined to load instructions — any instruction that reads the byte does it,
including a bit-test-and-branch and the read half of a read-modify-write.

The read-modify-write case is worth stating on its own because both halves fire:
with `SFR[0x02] = 0x01` and the host having written `0x10` to `H[0x05]`, an
`INC 0x0205` executed by the part leaves the byte at `0x11` **and the flag
still set** — the read cleared it, the write set it again.

---

## 3. Interrupts and reset

### Q17 [P] The collision request bit cannot be raised from the part's side
`SFR[0x1A][7]` is the collision source's request and `SFR[0x1A][6]` its enable.
A write from the part stores bits 6:0 normally, but bit 7 is **clear-only**:
writing a 1 there leaves the bit unchanged, writing a 0 clears it.

Reproduce: from a quiescent part, write `0x80` to `SFR[0x1A]` and read back
`0x00`; write `0xFF` and read back `0x7F`. With bit 7 raised by the peripheral
itself, writing `0x7F` clears it.

Accepting the collision interrupt clears bit 7 and leaves bit 6, so a taken
collision leaves `SFR[0x1A] = 0x40`. The source has no bit in `SFR[0x1B]` or
`SFR[0x1C]` at all — it is gated only by its own two bits and by `PS[I]`.

### Q18 [P] Serial receive is armed on one channel and delivered on another
Reception is enabled by **`SFR[0x06][2]`**, bit 2 of the *channel 1* control
register. An arriving byte is delivered to **`SFR[0x08]`**, the *channel 2* data
register, sets **`SFR[0x09][1]`**, the channel 2 receive-full status bit, and
raises request bit **`0x40`**, the *channel 2* receive interrupt.

Reproduce: with `SFR[0x06] = 0x00`, present a byte on the line and let a byte
interval pass — `SFR[0x09]` still reads `0x05`, no byte has been delivered. With
`SFR[0x06] = 0x04`, the same stimulus gives `SFR[0x09] = 0x07`,
`SFR[0x1C] = 0x40`, and `SFR[0x08] = 0x91` (the presented byte).

An implementation that arms reception from channel 2's own control register
looks tidier and is wrong: the control program clears channel 2's control
register during initialisation and would then never receive anything.

Reading `SFR[0x08]` returns the byte and clears the receive-full bit; a second
read returns the same byte with the bit clear. The next byte is withheld until
both the bit is clear and the line's byte interval has elapsed, so exactly one
byte is held at a time — present two bytes at once and only the first is
delivered until the interval passes.

### Q19 [P] The transmit status bits read as permanently ready
On all three channels, bits 0 and 2 of the mode/status register — transmit
buffer ready and transmit shift empty — read as 1 unconditionally, whatever has
been written to the data register and whenever it was written. Bit 1 is the only
status bit that varies.

A transmit readiness poll therefore never blocks and never times out. An
implementation that models a transmit shift register and drops these bits while
a byte is going out will stall the control program's transmit path — a poll that
was written on the assumption that it always passes will then loop forever.

### Q32 [P] A serial mode register is write-only; its address reads as status
`SFR[0x05]`, `SFR[0x09]` and `SFR[0x0D]` are each two registers sharing one
address. Writing sets the channel's mode bits; reading returns the channel's
status byte, which is assembled from the transmit and receive state and
contains none of the written bits.

Reproduce, on any of the three: write `0xFF`, read back `0x05`. Not `0xFF`, and
not `0xFF` with the status bits merged in — exactly `0x05`, or `0x07` on the
channel that is currently holding a received byte. Every bit above bit 2 reads
`0`.

The mode bits are live where they matter — `SFR[0x0D][7]` gates the host-facing
request output of Q20 — they simply cannot be read back. The trap is that the
neighbouring **control** registers `SFR[0x06]`, `SFR[0x0A]`, `SFR[0x0E]` *do*
read back, so an implementation that treats the whole serial register block
uniformly as storage will be right for half of it. It will then also break
every read-modify-write the control program aims at a mode register, since the
read supplies status bits where the program expects its own last write.

### Q20 [P] The host-facing request output is asserted by a CLEAR control bit
The interrupt line the part drives back to the main processor is

```
host request line = SFR[0x0D][7] AND NOT SFR[0x0E][5]
```

— channel 3's mode register bit 7 enables it, and channel 3's control register
bit 5 asserts it **while clear**. Reproduce, from a quiescent part: write `0x80`
to `SFR[0x0D]` → the line asserts. Write `0x20` to `SFR[0x0E]` → the line
releases. Write `0x00` to `SFR[0x0E]` → it asserts again. Write `0x00` to
`SFR[0x0D]` → it releases and stays released.

The polarity is the trap: `CLB 5` on `SFR[0x0E]` raises the request and `SEB 5`
drops it, so the control program's signalling sequence reads backwards to
anyone expecting an active-high enable. The line is re-evaluated on every write
to either register and on no other event.

### Q21 [P] Reset does not set the interrupt-disable flag
Reset clears `PS` entirely, so `PS[I] = 0` and interrupts are **enabled** from
the first instruction. Reproduce: set every register to `0xFF`, reset, and read
`PS` → `0x00`.

Most parts of this lineage set `I` at reset. Here the control program must — and
does — execute `SEI` as its very first instruction. An implementation that sets
`I` at reset will differ from the part for exactly one instruction, and only a
source that is already pending across the reset can expose it; an implementation
that additionally holds interrupts off past the `SEI` will look identical and
still be wrong.

### Q22 [P] The stopped state freezes the timer
`STP` stops instruction fetch and also stops the timer: neither the prescaler
nor the counter advances and no timer request is raised while the part is
stopped. Reproduce: with reloads of `0x02`/`0x02`, enter the stopped state and
let 65536 internal clocks pass — `SFR[0x1C]` is still `0x00`.

An implementation that keeps the timer running through the stopped state will
wake the part on a timer interrupt that the emulator never generates. This
matters here because the control program spends nearly all of its time stopped:
its initialisation ends with `STP` and every subsequent thing it does is
entered from an interrupt.

`SFR[0x1F][5]` freezes the same chain independently of the stopped state.

### Q23 [P] The subroutine return-address convention departs from the family definition
`JSR` pushes a two-byte return address, high byte first; `RTS` pops it, low byte
first, and resumes. The published family definition has `JSR` push the address
of the last operand byte and `RTS` add 1 after popping. **This part does not do
that**: `JSR` pushes the address of the instruction *following* the `JSR`, and
`RTS` pops it with **no** increment.

Earlier revisions of this entry called the convention unresolved, on the
reasoning that a matched `JSR`/`RTS` round trip is identical either way and
nothing in the control program inspects a return address. That reasoning missed
that the popped bytes **persist in RAM** below the stack pointer, and every
vector's final `ram` map and `state_sha256` cover them. The corpus therefore
pins the convention: in `stack.jsr.depth`, the `JSR` at `0xF109` (three bytes)
leaves `[0x7F] = 0xF1`, `[0x7E] = 0x0C` — the following instruction, `0xF10C`,
not `0xF10B`. Every `JSR` case agrees.

**Implement what the corpus records** — push the address of the following
instruction, add nothing in `RTS`. An implementation that follows the published
family convention instead passes every control-flow check and fails every
post-`JSR` state hash by one in the residue low byte.

Note the contrast with interrupt entry, which is **not** ambiguous: an accepted
interrupt pushes the address of the instruction that would have run next, with
no adjustment, and `RTI` pops it with no adjustment. That round trip is proven
byte for byte.

### Q24 [P] The port direction register reads back
`SFR[0x01]` returns the value last written to it. The published family
definition states that port direction registers cannot be read; this part's
does. Reproduce: write `0x0F` to `SFR[0x01]`, read `0x0F`.

An implementation that returns `0x00`, or the port pins, from a direction
register read is following the manual and departing from the part.

### Q25 [O] `BMI` is present in the control program and is not specified here
Opcode `30` is reached on a statically traceable path in this instrument's
control program. It is the only reachable opcode that `isa.md` does not specify,
and it is called out here because omitting it breaks the instrument while
omitting the rest of the unresolved family set does not.

**Implement the published behaviour**: a 2-byte relative branch taken when
`PS[N] = 1`, costing 2 cycles and 2 more when taken, writing no flag — the exact
mirror of `BPL`.

`isa.md` §9.3 says the same. `vectors/README.md` §9, gap 6, adds only that the
twelve sessions never execute it — which is a fact about those scenarios, not
about the opcode, and is not licence to omit it.

---

## 4. Instruction-level traps

### Q26 [P] Undecoded addresses read `0x00` and swallow writes
Every address not listed in `isa.md` §2.1 reads `0x00` and discards a write
without side effect. This includes `[0x0080]`–`[0x00BF]`, `[0x00D8]`–`[0x00DF]`,
`[0x0100]`–`[0x01FF]` and `[0x02C0]`–`[0x0FFF]`, and — combined with Q07 — is
what makes an unwrapped zero-page index a silent data loss rather than a crash.

### Q27 [P] The X-modified operation mode can be cleared but never set
`CLT` (`12`) clears `PS[T]`; `SET` (`32`), the instruction that would set it, is
not resolved by the emulator and is not reached by the control program,
which clears `T` as its third instruction and never touches it again.

Consequently every arithmetic and transfer instruction in `isa.md` §5 has
exactly one behaviour. An implementation need not carry the `T`-dependent second
form in which the operation is performed on `[0x0000 + X]` instead of on `A`.
One route CAN set `T`, and must be implemented faithfully: `RTI` restores the
whole status byte, corpus-proven with restored values whose bit 5 is set. What
keeps the second form unreachable is that no case and no session executes an
arithmetic or transfer instruction while `T = 1` — if an implementation ever
finds itself there, the behaviour is unspecified (`isa.md` §9.2), and nothing
in this instrument goes there.

### Q28 [P] The part cannot see port 0 at all
Port 0's data and direction registers exist only in the host-facing window, at
`H[0xF6]` and `H[0xF7]`. There is no address in the part's own space that
reaches them. Port 1, by contrast, is visible from both sides — `SFR[0x00]` and
`H[0xF5]` are the same latch, and a host write to `H[0xF5]` is immediately
readable by the part at `SFR[0x00]`.

### Q29 [P] Stores write no flags
`STA`, `STX`, `STY` and `LDM` leave `PS` completely untouched, `N` and `Z`
included. This is the published behaviour and it is also the single easiest
thing to get wrong when a store and a load share an implementation path: a store
that sets `N`/`Z` from the stored byte passes every test that does not branch
immediately afterwards, and this control program branches immediately afterwards
constantly.

The same holds for `SEB`, `CLB`, `BBS`, `BBC`, `TXS`, and every branch and jump.
Of the instructions this part reaches, the complete list of those that write a
flag is: the three loads, `TAX`, `TXA`, `PLA`, `ORA`, `AND`, all four
increment/decrement forms, `INX`, `INY`, the three compares, the six flag
instructions, and `RTI`.

### Q30 [P] A bit test on a peripheral register performs that register's read
`BBS i,zz` and `BBC i,zz` fetch the addressed byte, and when that byte is a
peripheral register the fetch carries the register's full read side effect. A
bit test of the serial 2 data register `SFR[0x08]` **consumes the received
byte**: after it, the receive-full status bit is clear and the next byte can be
delivered.

Reproduce: arm reception, present `0x91`, then execute `BBS 7,SFR[0x08],rel` —
`SFR[0x09]` drops from `0x07` to `0x05`. The same test applied to the *status*
register `SFR[0x09]` leaves it at `0x07`, because that register's read has no
side effect.

The same applies to the read half of `INC`/`DEC` on a peripheral address, and to
the read half of `SEB`/`CLB`. An implementation that special-cases bit
instructions into a "peek" that skips the read side effect will diverge exactly
where the control program is polling a data register.

### Q31 [C] Per-instruction cycle counts are published, not measured
The cycle counts in `isa.md` §5 are the published family values and are tagged
[C] there. The emulator advances a uniform instruction budget and cannot
distinguish one opcode's duration from another's, so no experiment at this level
confirms or refutes them.

This is a quirk of what is known, not of the part. It is listed so that no
downstream chunk quotes those numbers as measurements. The one timing figure
that **is** observed on the emulator is the timer's: the prescaler divides the
internal clock by 16 and the interrupt period is `16 x (reload_p + 1) x
(reload_c + 1)` internal clocks exactly, confirmed across six reload pairs
including the `(0x7C, 0x31)` = 100 000 clocks this instrument programs.

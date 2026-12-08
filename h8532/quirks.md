<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# H1 — SC-55 main processor: anomaly ledger

Every entry states an input and the observable output it produces, with enough
context to reproduce it. These are the behaviours a reasonable implementer
would get wrong: the ones where the part departs from the published definition
of its own architecture, or where it does something other than the obvious
thing.

Nothing here is optional. An implementation that follows `isa.md` and misses
any one of these entries will run the instrument's control program
incorrectly, usually silently.

## Confidence tags

- **[P] proven** — a directed stimulus produces the documented observable, and
  the claim is machine-asserted by this chunk's validator against the
  emulator. Every number quoted in a [P] entry was observed on the emulator.
- **[C] corroborated** — the published architecture, consistent with everything
  observed, but not isolated by a decisive experiment here.
- **[O] open** — the corner is unexercised by this instrument and unresolved by
  the emulator. Each such entry says what the implementer should do.

Notation follows `isa.md`: addresses are 24-bit and written `page:offset`;
`[0xNNNN]` is an offset within page 0. In the reproductions the program is
planted at `00:1000` and the part is reset into it, so `PC` is `0x1000` when
the instruction begins.

Entry numbers are stable identifiers assigned in order of discovery. They are
grouped by subject, so the numbering within a section is not always ascending.

**All twenty processor entries are proven.**

---

## 1. Address space and the stack

### Q01 [P] The stack ignores the stack page register
When the part uses `R7` **implicitly** — a subroutine call, a return, an
exception entry, `LDM`, `STM` — the access goes to **page 0**, whatever `TP`
holds. The stack page register applies only when `R7` is named as a pointer by
the general instruction format, where it behaves exactly like `R6`.

Reproduce: set `R7 = 0x1000` and `TP = 0x0A`, plant `0xEEEE` at `0A:0FFE`, and
execute `BSR` (`0E 02`). Afterwards `R7 = 0x0FFE`, `0A:0FFE` still reads
`EEEE`, and `00:0FFE` still reads `0000` — the push landed in page 0, where
`0x0FFE` is program store and the write was discarded. With `R7 = 0x9000` and
the same `TP`, `00:8FFE` reads `1002`, the return address.

The same part with `TP = 0x0A` and a `MOV.W R0,@R7` reaches `0A:xxxx`
normally. The two routes to the same register disagree, and an implementation
that routes both through the page register will put its entire stack in the
wrong page the moment the control program loads `TP`.

### Q02 [P] The second work-memory window answers reads and discards writes
Work memory appears three times: at `00:8000`–`00:DFFF`, and through two
higher pages that address it modulo 32 KiB. The two higher windows are **not**
equivalent. The first accepts both reads and writes. The second answers reads
with the same bytes but **discards every write**.

Reproduce: write `0x4D` to `00:8100`; read it back through the first high
window and through the second — both return `0x4D`. Write `0x2E` through the
first window and `00:8100` becomes `0x2E`. Write `0x99` through the second
window and `00:8100` is still `0x2E`.

An implementation that treats the pair symmetrically will accept writes the
part drops, and the corruption will appear as data that was never overwritten.

### Q03 [P] A word access at an odd address aligns down, completes, and also raises an address error
Both things happen, and an implementation that does only one of them is wrong.
The part clears the low address bit, performs the whole access at the aligned
address, finishes the instruction with every ordinary effect, and marks an
address error pending which is taken at the next instruction boundary (§6.2 of
`isa.md`).

Reproduce: with `R0 = 0x9001`, `DP = 0`, and `11 22 33 44` at `00:9000`,
execute `MOV.W @R0,R0` (`D8 80`). Afterwards `R0 = 0x1122` — the word at
`0x9000`, not the two bytes straddling `0x9001` — and the address-error slot is
armed.

Two failure modes this rules out: reading `0x2233` (an unaligned fetch), and
abandoning the instruction to vector immediately (a fault, not a completion).

A four-byte read — only the vector fetch performs one — clears the low **two**
address bits in the same way.

---

## 2. The stack instructions

### Q04 [P] Load-multiple pops the stack pointer and throws it away
`LDM` pops one word per set bit of its register-list byte, in ascending
register order. The word popped for `R7` is **discarded**: the pop happens,
`R7` advances by two as it does for every other register, and the value read is
not written anywhere.

Reproduce: with `R7 = 0x9000` and `AA BB CC DD` at `00:9000`, execute
`LDM {R0,R7}` (`02 81`). Afterwards `R0 = 0xAABB` and `R7 = 0x9004` — two pops
happened, the second discarded.

So a register list including `R7` does not restore the stack pointer; it just
skips two bytes. An implementation that assigns the popped word to `R7` will
set the stack pointer to whatever was saved there and diverge from that
instruction on.

### Q05 [P] Store-multiple pushes a modified stack pointer
`STM` pushes one word per set bit in descending register order. The word
pushed for `R7` is **not `R7`**: it is `R7 - 2`, which is the value the stack
pointer holds *after* that push.

Reproduce: with `R7 = 0x9010`, execute `STM {R7}` (`12 80`). Afterwards
`R7 = 0x900E` and the word at `00:900E` is `900E`, not `9010`.

The value saved is therefore self-consistent — it points at itself — which is
the same convention the part uses for a `MOV.W R7,@-R7`. It is not the value
the register held when the instruction began, and an implementation that
pushes the unmodified register will save a value two higher than the part
does.

Together Q04 and Q05 mean a `STM`/`LDM` pair including `R7` does **not** round
trip: the value goes out modified and comes back discarded.

---

## 3. The status register

### Q06 [P] The return from an exception restores the status register unmasked
Every other route that writes the status register masks the value with
`0x870F`, so bits 14:11 and 7:4 read as zero. `RTE` does not: it writes the
popped word whole.

Reproduce: with `R7 = 0x9000` and `FF FF 00 0B 22 00` at `00:9000`, execute
`RTE` (`0A`). Afterwards `SR` holds `0xFFFF` — every bit, including the eight
that do not exist. Compare with `LDC.W #0xFFFF,SR`, after which `SR` holds
`0x870F`.

The phantom bits are live: they survive until something writes the register
again, and a read of the register through `STC` masks them away, so they are
invisible from inside the program and visible only in the register itself. An
implementation that masks on the `RTE` path will match every observable the
control program can see — and will differ from the part in the register file,
which is exactly the kind of difference a state comparison catches and a
listening test does not.

### Q07 [P] Add-with-carry accumulates `Z`; subtract-with-carry does not
`ADDX` computes `Z` and then clears it again if `Z` was already clear when the
instruction began. `Z` therefore means "every word of this chain was zero", not
"this word was zero". `SUBX` has no such rule: its `Z` reflects the current
word alone.

Reproduce, byte size, adding an immediate zero to `R0 = 0x0000`:

| Instruction | `Z` before | `Z` after |
|---|---|---|
| `ADDX` (`04 00 A0`) | 1 | 1 |
| `ADDX` (`04 00 A0`) | 0 | **0** |
| `SUBX` (`04 00 B0`) | 0 | **1** |

The asymmetry is the trap. A multi-word compare built out of `SUBX` and read
through `Z` tests only its last word; a multi-word add built out of `ADDX`
tests all of them. An implementation that gives both the accumulating rule, or
neither, will pass most tests and fail a multi-word compare.

---

## 4. Flag detail that departs from the published table

### Q08 [P] An immediate operand's width is fixed by the operation byte, not by the operand size
Four operation bytes carry an immediate: two take one byte (`04`, `06`) and two
take two (`05`, `07`). Which one is used is decided by the operation byte
**alone**. The operand's size is decided by the effective-address prefix. The
two can disagree, in either direction, and the part resolves the mismatch
without complaint:

| Instruction | Bytes | Result |
|---|---|---|
| `MOV:G.B #xx:16,@R0` | `D0 07 12 34` | stores `0x34`; the high immediate byte is consumed and dropped |
| `MOV:G.W #xx:8,@R0` | `D8 06 80` | stores `0xFF80`; the byte is **sign-extended** |
| `CMP:G.B #xx:16,@R0` | `D0 05 12 34` | compares the operand byte against `0x34` |
| `CMP:G.W #xx:8,@R0` | `D8 04 80` | compares the operand word against `0xFF80` |

Reproduce the second row: with `R0 = 0x9000`, `DP = 0` and `AA BB` at
`00:9000`, `D8 06 80` leaves `FF 80` there and sets `N`. Reproduce the third:
with `12 00` at `00:9000`, `D0 05 12 34` leaves `SR = 0x0709` — `N` and `C`
set from `0x12 - 0x34`.

The instruction length follows the operation byte too, so a byte-sized
immediate compare with operation byte `05` is **four** bytes long, one longer
than it needs to be. An implementation that sizes the immediate from the
operand will mis-fetch the following instruction, which desynchronises the
whole decode.

### Q09 [P] Sign-extend takes its flags from the value before extension, and does not clear the carry
`EXTS` replaces the register's high half with copies of bit 7 of its low half.
Its `N` and `Z` are then computed from the register's **previous** contents, at
word width — not from the result — and `C` is left exactly as it was. The
published table says `N` and `Z` follow the operation and `C` is cleared.

Reproduce, both directions of the error:

| Before | Instruction | After | `SR` after |
|---|---|---|---|
| `R0 = 0x0080` | `A0 11` | `R0 = 0xFF80` | `0x0700`: `N = 0` although the result is negative |
| `R0 = 0xFF00`, `C = 1` | `A0 11` | `R0 = 0x0000` | `0x0709`: `N = 1` and `Z = 0` although the result is zero, and `C` still set |

Both rows are wrong in the way that matters: a branch on `N` or `Z` taken
immediately after a sign-extend tests the *old* value. An implementation that
computes them from the result — the obvious reading, and the published one —
will take the other branch.

`EXTU`, its counterpart, is orthodox: `N = 0`, `Z` from the extended byte,
`V = 0`, `C = 0`.

### Q10 [P] The arithmetic left shift never reports overflow; negate always can
Two departures from the published flag table, in opposite directions.

**The arithmetic left shift clears `V`.** `SHAL` and `SHLL` are the same
operation in this part: identical result, identical four flags, `V` cleared by
both. The published table gives `SHAL` a `V` that reports a change of sign.
Reproduce: `SHAL.B` on `R0 = 0x40` (`A0 18`) gives `R0 = 0x80` and
`SR = 0x0708` — `N` set, `V` clear, although the sign changed.

**Negate sets `V` on the one value that overflows.** The published table
clears `V` for `NEG`. This part computes it as an ordinary subtraction from
zero, so negating the most negative value sets it. Reproduce: `NEG.B` on
`R0 = 0x80` (`A0 14`) gives `R0 = 0x80` and `SR = 0x070B` — `N` set, `V` set,
`C` set.

An implementation that follows the published table gets both backwards.

---

## 5. Encoding anomalies

### Q11 [P] The frame-relative move reads its size bit the other way round
`MOV:F` is the short format that addresses `TP : (R6 + d)`. Bit 3 of its first
byte is the size bit, as it is in every other short format — and this
instruction acts on it **inverted**. The spelling that reads as a word
operation performs a byte-shaped transfer, and the spelling that reads as a
byte operation performs a word-shaped one.

Reproduce with `R6 = 0x9000`, `TP = 0`, `11 22` at `00:9000`:

| Bytes | Reads as | Before | After |
|---|---|---|---|
| `85 00` | `MOV:F.B @(0,R6),R5` | `R5 = 0xC3D4` | `R5 = 0x0011` — a **byte** was read and the whole register replaced |
| `8D 00` | `MOV:F.W @(0,R6),R5` | `R5 = 0xC3D4` | `R5 = 0xD322` — a **word** was read and merged into a byte destination |
| `95 00` | `MOV:F.B R5,@(0,R6)` | `R5 = 0xBEEF` | memory `BE EF` — a **word** was stored |
| `9D 00` | `MOV:F.W R5,@(0,R6)` | `R5 = 0xBEEF` | memory `EF 22` — a **byte** was stored |

The second row carries a second anomaly on top of the first. The destination's
low half is cleared and then the **whole 16-bit word** is merged in, so
`0xC3D4` with `0x1122` gives `0xD322`: `0xC300` OR `0x1122`. The high half is
neither preserved nor replaced — it is OR-ed into. Flags come from the low
byte of the datum.

This is the entry to get right for the mk2: **the mk2 control program reaches
this format and the mk1 does not** (`isa.md` §4.5). An implementation that
reads the size bit the orthodox way will run the mk1 correctly and corrupt the
mk2's frame variables.

### Q12 [P] A malformed field records the malformation and executes anyway
When an operation byte's low field names something the part does not
implement, the part does **not** raise the invalid-instruction exception. It
records the malformation internally and carries out a degenerate form of the
instruction, writing its result and its flags.

The clearest case is the quantity add. `ADD:Q` names four quantities — `08` is
`+1`, `09` is `+2`, `0C` is `-1`, `0D` is `-2`. The other four codes in the
group (`0A`, `0B`, `0E`, `0F`) name nothing, and the part **adds zero**: it
writes the operand back unchanged and recomputes all four flags from the
addition.

Reproduce: `R0 = 0x0041` with `C` set, execute `A0 0A`. Afterwards
`R0 = 0x0041` — unchanged — and `SR = 0x0700`: **the carry has been cleared**
by an instruction that did nothing else. No exception is pending.

An implementation that treats a malformed field as an invalid instruction will
vector where the part carries on; one that treats it as a no-operation will
leave the carry alone where the part clears it. The behaviour to implement is
"add zero".

The same rule — record and continue, raise nothing — covers every unimplemented
form in `isa.md` §8.1, a malformed trap vector field (Q18), and a first byte
that reaches no instruction.

### Q13 [P] A zero divisor does not take the zero-divide vector
The published architecture gives a divide by zero its own exception, at vector
3. This part does not take it. `DIVXU` with a zero divisor leaves both
destination registers untouched, records a malformation, and sets `N = 0`,
`Z = 1`, `V = 0`, `C = 0`.

Reproduce: `R0 = 0x1234`, execute `DIVXU.B #0,R0` (`04 00 B8`). Afterwards
`R0 = 0x1234`, `SR = 0x0704`, and nothing is pending — the next instruction
runs normally.

So the divide's two failure results are told apart by the flags and by nothing
else: a quotient too wide reports `V = 1, Z = 0`, and a zero divisor reports
`V = 0, Z = 1`. Vector 3 is dead in this part; its four bytes in the vector
table are never read.

### Q14 [P] A bit number above 7 on a byte operand always finds a zero
The immediate bit forms carry a number from 0 to 15 and the register forms
take the low four bits of a register, so both can name a bit that a byte
operand does not have. The part does not object. It fetches the operand as a
byte, in which bits 8 to 15 are zero, and proceeds.

Reproduce: with `00 00` at `00:9000` and `R0 = 0x9000`, `DP = 0`, execute
`BSET #8,@R0` at byte size (`D0 C8`). Afterwards `Z = 1` — the bit was found
clear — and the memory byte is **still zero**: the value written back had bit 8
set, and the byte-wide write discarded it.

So on a byte operand a test of bit 8 through 15 always sets `Z`, a set is a
no-operation, and an invert is a no-operation. The instruction completes
normally in every case.

### Q15 [P] A word transfer of an 8-bit control register duplicates on read and truncates on write
`BR`, `EP` and `DP` are 8-bit registers reachable at both operand sizes. At
word size the part **duplicates the byte into both halves** on the way out, and
takes **only the low byte** on the way in.

Reproduce: with `BR = 0x5A`, `STC.W BR,R1` (`A9 9B`) leaves `R1 = 0x5A5A`.
`LDC.W #0x1234,BR` (`0C 12 34 8B`) leaves `BR = 0x34`.

A word store followed by a word load therefore round-trips, but only because
the low byte survives; the high byte carries no information in either
direction. An implementation that zero-extends on the read will differ on
every word store of these three registers.

`TP` is reachable at byte size only, and `CP` is not reachable at all.

### Q16 [P] The page call through a register ignores bit 0 of its register field
`PJSR @Rn` takes the code page from the low byte of an **even** register and
the offset from the odd register above it. Bit 0 of the register field in the
instruction is discarded, so the odd and even spellings name the same pair.

Reproduce: with `R0 = 0x0007` and `R1 = 0x2000`, both `11 C8` (`@R0`) and
`11 C9` (`@R1`) transfer to `07:2000`.

An implementation that honours bit 0 will read the page from `R1` and the
offset from `R2` for the odd spelling, and land somewhere unrelated.

### Q17 [P] Return-and-deallocate leaves an odd stack pointer in place
`RTD` pops the return address and then adds a signed byte to `R7`. If the
result is odd the part records a malformation — and leaves the odd value in
`R7`. It does not round it, and it does not raise an address error at that
moment. The next implicit stack access will raise one (Q03).

Reproduce: with `R7 = 0x9010` and `21 00` at `00:9010`, execute `RTD #3`
(`14 03`). Afterwards `PC = 0x2100` and `R7 = 0x9015`.

### Q18 [P] A malformed trap vector field raises nothing at all
The trap instruction's second byte must have `0001` in its high half. Any other
second byte records a malformation and raises **no** trap, no invalid
instruction, and no other exception; the instruction is still two bytes long
and execution continues past it.

Reproduce: `08 20` leaves no trap mark set and no exception pending, and
advances `PC` by two.

---

## 6. Exception handling

### Q19 [P] Only an interrupt changes the interrupt mask
Every exception entry clears the trace bit. Only an interrupt entry touches
`SR[10:8]`. An address error, an invalid instruction, a trace event and the
trap instruction all leave the mask exactly as they found it — so a trap
handler runs at the mask level of the code it interrupted, and can itself be
interrupted immediately.

Reproduce: for each mask level 0 through 7, arm a trap and poll. The handler is
entered with the same mask level every time. For the same eight levels, arm a
maskable request of level `L`: the handler is entered only when the mask is
strictly less than `L`, and the mask then becomes `L`. The nonmaskable source
is entered at every level and sets the mask to 7.

An implementation that raises the mask on a trap will block interrupts through
a trap handler that the part leaves open.

### Q20 [P] An address error raised by the exception entry's own pushes is discarded
The entry sequence pushes three words. If `R7` is odd, each of those three
pushes raises an address error — and none of them is ever taken. The pending
slot is emptied **after** the entry sequence completes, so the handler is
entered with nothing pending.

Reproduce: with `R7` odd, execute an instruction that raises an address error
and then poll. The vector is taken, the frame is written at the aligned
addresses, and the pending slot is empty; a second poll vectors nothing.

The ordering is what produces this, and it is worth stating as an ordering
because an implementation that clears the pending mark *before* running the
entry sequence will re-enter the address-error handler forever the first time
the control program takes an exception on an odd stack. The part does not.

---

# H2 — device-layer entries

Entries Q21 onward are the device layer's: the register field, the timers, the
serial channel, the analog block, the interrupt controller and the instrument
glue. They continue the numbering and the conventions above without changing
anything in them. `devices.md` is the normative document for everything here.

Where an entry differs between the two generations of the instrument, both
behaviours are given; `devices.md` §1.2 carries the whole delta table.

**All sixteen device entries are proven.**

---

## 7. The register field

### Q21 [P] Two registers accept a write and always read `0xFF`
`P1DDR` at `0xFF80` and `P7DR` at `0xFF8E` store what is written to them and
then answer **every** read with `0xFF`. There is no route by which a program
can read back what it put there, on either generation.

Reproduce: after a reset, `P1DDR` holds its reset value `0x03` and a read of
`0xFF80` returns `0xFF`. Write `0x5A` to `0xFF80`; a read still returns `0xFF`.
The same for `0xFF8E`, whose reset value is `0x00`.

Both are direction and data registers of ports whose pins this part does not
model (`devices.md` §12.7), so the constant is what a floating input bus reads.
An implementation that makes them read back — the obvious thing, and what every
other port register in the field does — hands the control program a value the
part never gives it.

### Q22 [P] The receive data register reads the received byte and ignores what is written
`RDR` at `0xFFDD` is two registers behind one address, and only one of them is
reachable. A read returns the byte the serial receiver last delivered. A write
is accepted and stored where no read can reach it.

Reproduce: after a reset a read of `0xFFDD` returns `0x00`. Write `0x99` to it;
a read still returns `0x00`. Post a byte to the mk1's serial line, enable the
receiver, and let one quantum pass; the read now returns that byte, and the
`0x99` is gone for good.

### Q23 [P] Reserved bits are plain storage, not constants
The published definitions of several registers in the field mark bits as
reserved, unwritable, and always read as a fixed value: bits 7 and 3 of each of
`IPRA`–`IPRD` read as `0`, bit 7 and bits 2:0 of `P1CR` read as `1`, and bits
6:0 of `RAMCR` read as `1`. **This part stores all of them and reads them
back.**

Reproduce: write `0xFF` to `0xFFF0`; a read returns `0xFF`, not `0x77`. Write
`0x5A` to `0xFFFC`; a read returns `0x5A`, not `0xDF`. Write `0x00` to
`0xFFF9`; a read returns `0x00`, not `0x7F`.

Nothing in the part reads a reserved bit, so this is invisible to the control
program's behaviour and visible in a state comparison — which is exactly the
kind of difference a replay catches and a listening test does not. The
functional bits of all three registers behave as published.

The interval timer's `TCSR[4]` is the one reserved bit this part does implement
as a constant: it reads `1` and no write changes it (`devices.md` §5.1).

### Q24 [P] The RAM control register comes up `0x80`, not `0xFF`
The published reset value of `RAMCR` at `0xFFF9` is `0xFF` — the enable bit set
and seven reserved bits reading as ones. This part resets it to `0x80`: the
enable bit set and the other seven clear.

Reproduce: reset and read `0xFFF9`. The value is `0x80`.

The functional effect is nil, because only bit 7 has a function, and it is set
either way. It matters for one reason: a control program that arms the RAM with
a read-modify-write of the whole byte, or that tests the register against a
published constant, sees a different byte here. Combined with Q23 — the bits
being writable — an implementation that hard-codes `0xFF` will disagree with
the part from the first instruction that touches the register.

---

## 8. The timers

### Q25 [P] A prescaled counter advances an uneven number of times per instruction
Each instruction presents the devices with exactly six counter ticks, numbered
from zero at the cold start and never reset, and a counter with prescale period
`P` advances on the ticks whose number is a multiple of `P` (`devices.md` §3).
Because six is not a multiple of any period the part offers, **the number of
advances per instruction alternates.**

Reproduce: reset, write `0x00` to `0xFF90` — free-running timer 1, clock select
0, period 4 — and read the counter after each of the first twelve quanta:

```
2  3  5  6  8  9  11  12  14  15  17  18
```

Two advances, then one, then two, then one. The average is the divisor and no
individual reading is.

The trap is that both obvious implementations produce the right average and the
wrong value at every instant. Carrying a fractional accumulator gives
`1, 3, 4, 6, …`; advancing once per instruction and correcting periodically
gives something else again. The rule to implement is the phase rule: six ticks
per instruction, advance when the tick number is a multiple of the period. It
is also why **tick 0 advances every counter whatever its prescale**, so `N`
ticks carry `floor((N−1) / P) + 1` advances and not `N / P`.

### Q26 [P] The input capture register accepts a write
`ICR` is read-only in the published definition. In this part it is written
through the same 16-bit transfer latch as the counter and the two compare
registers, and the value written is read back.

Reproduce: write `0x12` to `0xFF98` and `0x34` to `0xFF99`; `ICR` of
free-running timer 1 is `0x1234`, and reading `0xFF98` then `0xFF99` returns
`12` then `34`.

Nothing ever performs a capture, so the register is a 16-bit scratchpad and
that is its only function in this part (`devices.md` §4.6).

### Q27 [P] One 16-bit transfer latch serves all three free-running timers
Every 16-bit register of a free-running timer is reached a byte at a time
through an 8-bit transfer latch: a high-byte read latches the low byte, a
low-byte read returns the latch, a high-byte write loads the latch, and a
low-byte write commits both halves. That much is the published arrangement.

**There is one latch in the part, not one per channel.** All three timers share
it, so a 16-bit access to one channel interleaved with a 16-bit access to
another crosses the two over.

Reproduce, with timer 1's counter at `0x1122` and timer 2's at `0x3344`: read
`0xFF92` — timer 1's counter high — which returns `0x11`, then read `0xFFA3` —
timer 2's counter low — which returns **`0x22`**, timer 1's low byte, not
`0x44`.

Reproduce the write direction: write `0xAA` to `0xFF92` and then `0xBB` to
`0xFFA3`. **Timer 2's counter becomes `0xAABB`**, built from a byte destined
for timer 1.

An interrupt handler that touches any timer's 16-bit register therefore
corrupts a 16-bit access the interrupted code was halfway through, on any
channel. An implementation with three latches passes every single-channel test
and fails the moment two channels are used at once.

### Q28 [P] A compare match is detected before the counter increments
On the tick at which a counter advances, the part compares the counter's value
**before** the increment against the compare registers, and then increments.
The flag therefore appears on the tick that carries the counter past the
compare value, and the counter has already moved on by the time anything can
read it.

Reproduce: reset, set free-running timer 1's `OCRA` to `0x0003` — write `0x00`
to `0xFF94` and `0x03` to `0xFF95` — and enable compare-match A with `0x20` to
`0xFF90`. Read the counter and the status after each quantum:

| quantum | `FRC` | `TCSR` | request |
|---|---|---|---|
| 1 | `0x0001` | `0x00` | none |
| 2 | `0x0002` | `0x00` | none |
| 3 | `0x0003` | `0x00` | none |
| 4 | `0x0004` | `0x20` | `OCIA` |

So a handler that reads the counter on entry sees `OCRA + 1`. The same rule
governs the interval timer, and it is what makes a counter cleared on compare
match A run `1, 2, … OCRA, 0` — a period of `OCRA + 1` advances, not `OCRA`.
An implementation that compares after the increment sets the flag one advance
early and gives every timer a period one short.

### Q29 [P] A timer flag is cleared only by a write that follows a read
Each of `OVF`, `OCFA` and `OCFB` in a free-running timer's `TCSR`, and `OVF`,
`CMFA` and `CMFB` in the interval timer's, is cleared by writing a `0` in its
position — **and only if the CPU has read that register while the flag was set,
since the flag was last cleared.** A write of zero with no preceding read
leaves the flag standing, and leaves its interrupt request standing with it.

Reproduce: run the case of Q28 to the point where `TCSR` reads `0x20` and
`OCIA` is requested. Then

| step | `TCSR` | request |
|---|---|---|
| write `0x00` to `0xFF91` | `0x20` | still `OCIA` |
| read `0xFF91` (returns `0x20`) | `0x20` | still `OCIA` |
| write `0x00` to `0xFF91` | `0x00` | none |

The latch is **per flag and sticky**: a read latches every flag that reads as
one at that moment, and each latched bit survives until that flag is cleared.
Reading with a flag clear does not un-arm a previously latched one.

This is the published protocol, stated for every one of these flags in the
words "cleared when the CPU reads the bit, then writes a 0 in this bit", and
the part implements it exactly. It is an entry here because an implementation
that treats the flag as an ordinary clear-on-write-zero bit runs, passes casual
inspection, and then fails to acknowledge an interrupt exactly once per race —
after which the handler re-enters for ever (`devices.md` §8.5).

Writing a `1` to a flag position never sets it.

### Q30 [P] The serial status register is written whole, and its flags and its requests clear by different rules
The published definition makes every flag in `SSR` at `0xFFDC` clear-only:
software may write a `0` to clear one and may not write a `1`. **This part
stores the whole byte**, flags included, and layers the clear protocol on top
of the store rather than in place of it.

Reproduce the store: after a reset `SSR` reads `0x87`. Write `0xFF`; it reads
`0xFF`, with `TDRE`, `RDRF`, `ORER`, `FER` and `PER` all set by software. Write
`0x00`; it reads `0x00`, including the three reserved low bits that nothing
else can clear.

Reproduce the split, on the mk1: post a byte, enable the receiver and the
receive interrupt with `0x50` to `0xFFDA`, and let one quantum pass — `SSR`
reads `0xC7` and `RXI` is requested. Then

| step | `SSR` | request |
|---|---|---|
| write `0x87` with no prior read | `0x87` | **still `RXI`** |
| — from the start again, read `0xFFDC` (returns `0xC7`), then write `0x87` | `0x87` | none |

So a write always removes the flag from the register, and removes the interrupt
request **only** when the register was read first. The failure this produces is
precise: clear `RDRF` without the read and the flag goes, the next byte is free
to arrive — and the request stands, so the handler is re-entered at the next
boundary with nothing to collect.

The same split governs `TDRE` and the transmit request. Unlike a timer's, this
latch is the whole byte and is replaced on every read rather than accumulated
per bit, so reading `SSR` while a flag is clear un-arms the clear for that flag.

### Q31 [P] Enabling a timer interrupt whose flag is already set raises nothing until the next tick
A timer raises its request on every tick at which that channel advances, for as
long as the flag and its enable are both set — not on the tick that set the
flag. So setting an enable bit while its flag already stands does not raise the
request at once. It is raised on the channel's **next advancing tick**, which
with a ø/32 selection is up to thirty-two ticks — more than five instructions —
later.

Reproduce: reset, set the interval timer's `TCORA` to `0x02` and start it with
`0x01` to `0xFFD0` (clock select 1, no interrupt enabled). Let the match
happen: `TCSR` reads `0x50` and nothing is requested. Now write `0x41` to
`0xFFD0`, setting `CMIEA` with the flag still set — **still nothing is
requested**. One more advancing tick, and `CMIA` is requested.

An implementation that evaluates the request when the enable is written takes
the interrupt earlier than the part, in the middle of the initialisation
sequence that is setting the enables up.

### Q32 [P] The analog block clears its flag and its request by different rules
`ADF` at `ADCSR[7]` and the `ADI` request it drives are cleared by two
independent mechanisms, and an implementation that ties them together diverges
on a very ordinary sequence.

```
write ADCSR with bit 6 (ADIE) clear
    -> the request is withdrawn, unconditionally, read or no read
write ADCSR with bit 7 (ADF) clear
    -> ADF is cleared only if ADCSR was read while ADF was set,
       and a successful clear withdraws the request too
```

The difference between the rules is the read-first guard on the flag, not
what happens to the request: **either** successful clear takes the request
down (`devices.md` §7.2; an earlier revision of this entry attached the
withdrawal only to the first rule, and the whole-instrument session cases
overrule it — the second generation's conversion handler clears `ADF` by the
read-then-write protocol and must not be re-entered).

Reproduce: give the analog block a level, start a conversion with the interrupt
enabled — `0x07` to `0xFFF3`, `0x67` to `0xFFE8` — and let 32 quanta pass;
`ADCSR` reads `0xC7` and `ADI` is requested. Then write `0x27`, which clears
`ADIE` and has bit 7 clear:

| | `ADCSR` | request |
|---|---|---|
| after the write, with no prior read | `0xA7` — **`ADF` still set** | none |
| — from the start again, read `0xFFE8` (returns `0xC7`), then write `0x27` | `0x27` | none |

A write to `ADCSR` also cannot set bit 7: writing `0xFF` leaves `ADCSR` reading
`0x7F`.

---

## 9. The interrupt controller

### Q33 [P] Priority is decided by source number, not by level; and the analog block outranks the serial channel
The published rule sorts pending requests by their priority level and breaks
ties with a fixed order. **This part ignores the level as a ranking
altogether.** It walks the pending sources in ascending source number and takes
the first whose level exceeds the mask. The level is a threshold and nothing
else.

The source order is the one tabulated in `devices.md` §8.1: `NMI`, `IRQ0`,
`IRQ1`, then the three free-running timers in turn — capture, compare A,
compare B, overflow — then the interval timer's `CMIA`, `CMIB`, `OVI`, then
`ADI`, then `RXI`, then `TXI`.

Reproduce, at mask 0 with both external gates open:

| pending | levels | taken | left pending | mask after |
|---|---|---|---|---|
| `FRT1 OCIA`, `RXI` | 1 and 7 | **`FRT1 OCIA`**, vector 37 | `RXI` | **1** |
| `FRT1 OCIA`, `RXI` | 7 and 1 | `FRT1 OCIA`, vector 37 | `RXI` | 7 |
| `ADI`, `RXI` | 1 and 7 | **`ADI`**, vector 56 | `RXI` | 1 |
| `CMIA`, `FRT1 OCIA` | 7 and 1 | **`FRT1 OCIA`**, vector 37 | `CMIA` | 1 |

The first row is the whole of it: a level-1 source is taken ahead of a level-7
one, and the mask then becomes 1 — low enough that the level-7 request it
displaced is immediately eligible again, underneath a handler that was not
expecting to be interrupted.

That source order is the published module order in every respect but one. The
published table ranks the analog converter **last**, below the serial channel;
this part places it at source 18, ahead of `RXI` at 19 and `TXI` at 20. So even
an implementation that correctly reduces the level to a threshold gets the
third row wrong if it takes its tie-break order from the published table.

Taking one source clears nothing else: every other pending request survives the
entry, at its own level, and is reconsidered at the next boundary.

### Q34 [P] The nonmaskable source is not cleared by being accepted
Accepting the nonmaskable interrupt takes vector 11 and sets the mask to 7, and
**leaves the request set**. Since nothing in this part can clear it
(`devices.md` §8.6), the part re-enters the handler at every subsequent
boundary without limit.

Reproduce: raise the nonmaskable source and poll three times. Each poll takes
vector 11, and the request is still set after each.

This is the same rule as every other source — a request is a level and
acceptance does not acknowledge it (`devices.md` §8.5) — but for every other
source there is a device register that clears it, and for this one there is
not.

### Q35 [P] Interrupt line 0 can never fire, and the second generation's enable byte is shifted
The eight interrupt lines the gate array drives are latched into a one-byte
**trigger** register that holds the number of the line that armed it, and the
`IRQ1` request is asserted while that number is **non-zero**. A rising edge on
line 0 therefore sets the trigger to 0, which is indistinguishable from no
trigger at all: **line 0 cannot raise the interrupt**, however it is enabled, on
either generation.

Reproduce: with every line enabled and both gates open, drive line 0 low then
high. The trigger reads `0x00` and no request is raised. Do the same on line 5
and the trigger reads `0x05` with `IRQ1` requested.

On the mk2 the enable byte compounds this. It is written at `0xE402` and the
part stores **the written byte shifted left one place**, so bit `n` of the
written value enables line `n + 1`:

| written to `0xE402` | enable byte |
|---|---|
| `0x01` | `0x02` — line 1 |
| `0x10` | `0x20` — line 5 |
| `0x80` | `0x00` — **nothing** |
| `0xFF` | `0xFE` — lines 1 to 7 |

So no write can enable line 0, and a write of `0x80` enables nothing at all.
The mk1 has no enable register: its enable byte comes up `0xFF` at reset, so
every line is armed before the control program has executed an instruction.

A falling edge does not withdraw the request, on either generation. The trigger
holds the last line number that armed it until the trigger register is read —
`0xF106` on the mk1, `0xE402` on the mk2 — and that read is the only thing that
clears both the trigger and the request.

---

## 10. The instrument glue

### Q36 [P] On the first generation the panel window latches the ADDRESS, not the data
On the mk1, **any** access in `0xF000`–`0xF0FF` stores the low byte of the
address into the panel latch. A read does it; a write does it; the byte written
takes no part.

Reproduce: read `0xF03C`. The latch holds `0x3C`. Write anything to `0xF07E`.
The latch holds `0x7E`.

The same read returns the front-panel scan for the columns the latch selects,
which with no key held is `0xFF`. So the instrument selects a column and reads
it back in one instruction, and the column number is carried by the address.
The mk1 also has an ordinary route: a write to `0xF107` loads the latch from
the written byte.

The mk2 has only the ordinary route, at `0xE401`.

This is worth stating because it is the one place in either address map where
**a read has a side effect determined by which address inside a range was
read**, and because it is what the mk2's analog channel-7 multiplexer selects
on (`devices.md` §7.3). An implementation that treats `0xF000`–`0xF0FF` as a
plain 256-byte read-only window scans the same column for ever.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# SC-55 PCM ASIC — anomaly ledger (chunk C7)

Every quirk below was re-checked on the mk2 revision. Those that change are
marked; the rest hold unaltered.

Every entry states an input and the observable output it produces, with enough
context to reproduce it. These are the behaviours that a "reasonable" synthesis
engine would get wrong: the ones where the part does something other than the
obvious thing. Nothing here is optional — the corpora in `vectors/` and
`vectors-mk2/` fail if any one of them is missed.

## Confidence tags

- **[P] proven** — a directed stimulus produces the documented observable, and
  the claim is machine-asserted by this chunk's validator. Every number quoted
  in a [P] entry was observed on the emulator and is reproducible from the
  stimulus described.
- **[C] corroborated** — established from the datapath and carried unchanged
  through a bit-exact implementation across the whole recorded corpus (seven
  pieces, tens of millions of frames, zero sample mismatches). Not isolated by
  a directed vector of its own.
- **[O] observed** — seen during bring-up; mechanism or extent not fully
  pinned down.

## Notation used in this file

Register names and the host address map are the register/interface chunk's
subject and are normative there; this file uses its names. The ones that appear
below, all reached through the paged window after `R[0x3E] = slot`:

| name | offset | role |
|---|---|---|
| `SPTR` | `R[0x04]` | current sample pointer (20-bit) |
| `SLOOP` | `R[0x08]` | loop / restart address (20-bit) |
| `SSTOP` | `R[0x0C]` | terminal address (20-bit) |
| `SREF` | `R[0x24]` | sample-reconstruction accumulator (20-bit) |
| `FLP` | `R[0x28]` | filter integrator node, default output tap (20-bit) |
| `FBP` | `R[0x2C]` | filter feedback node (20-bit) |
| `PITCH` | `R[0x10]` | phase increment |
| `PAN` | `R[0x12]` | left/right output level pair, signed 8-bit each |
| `FXSEND` | `R[0x14]` | reverb/chorus send pair, signed 8-bit each |
| `ENVA0/1/2` | `R[0x16]`/`R[0x18]`/`R[0x1A]` | envelope command: `TARGET` high byte, `RATE` low byte |
| `VCTL` | `R[0x1C]` | `FCOEF` [14:8], `TAP` [1], `IRQEN` [0] |
| `VCFG` | `R[0x1E]` | `NIB` [15:12], `HIADR` [11:8], `DIR` [7], `LOOPMODE` [6], `RUN` [5], `PSRC` [4:0] |
| `PHASE` | `R[0x30]` | `PPDIR` [15], `IRQLAT` [14], phase fraction [13:0] |
| `LEV0/1/2` | `R[0x32]`/`R[0x34]`/`R[0x36]` | envelope levels; `LEV2` is also the filter coefficient |

Envelope command/level pairs: `ENVA0`↔`LEV0`, `ENVA1`↔`LEV1`, `ENVA2`↔`LEV2`.
Global registers: `KEYEN` `R[0x00..0x03]`, `RDL` `R[0x39..0x3B]`, `DACCFG`
`R[0x3C]` (write), `STAT` `R[0x3C]`/`R[0x3E]` (read), `SLOTCFG` `R[0x3D]`,
`SLOTSEL` `R[0x3E]` (write), wave probe `R[0x20..0x23]`/`R[0x3F]`. Slots 0..27
are voices; slots 28..31 hold effect-engine state in the same register shapes.

"Tick" = one slot-scan of the whole engine, the unit in which every timing
count below is expressed.

---

## 1. Host register interface

### Q01 [P] The register windows read back as zero
Write anything into a slot word, then read the same address: the returned
byte is `0x00`. Every address in `0x04..0x37` reads `0x00`, always. Data leaves
the part only through `R[0x39]` (bits 19:16), `R[0x3A]` (15:8), `R[0x3B]` (7:0).
An implementation that returns the stored byte from the window addresses will
pass a naive test and fail the firmware, which reads a register *for its side
effect* and then collects the value from the readback port.

### Q02 [P] The readback latch loads on one specific byte of the group
For a 20-bit word the latch is loaded by a read of **byte 1** of the group
(`R[0x05]`, `R[0x09]`, `R[0x0D]`, `R[0x25]`, `R[0x29]`, `R[0x2D]`). For a
16-bit word it is loaded by a read of the **even** address of the pair. Reads
of any other byte of the group leave the latch untouched — including byte 0 of
a 20-bit group. So: `write R[0x3E]=slot; read R[0x0D]; read R[0x39],R[0x3A],R[0x3B]`
returns that slot's `SSTOP`.

### Q03 [P] 20-bit words: byte 0 is inert, byte 3 commits, byte 1 carries 4 bits
Writing byte 0 of a 20-bit group (`R[0x04]`, `R[0x08]`, `R[0x0C]`, `R[0x24]`,
`R[0x28]`, `R[0x2C]`) changes nothing at all. Bytes 1/2/3 fill a staging latch;
the word is transferred to the register only when byte 3 is written. Byte 1
contributes only its low 4 bits. Sequence `R[0x0D]=0xFF, R[0x0E]=0x12,
R[0x0F]=0x34` yields `SSTOP = 0xF1234`; the word is unchanged until the
`R[0x0F]` write lands.

### Q04 [P] The word index is scrambled and partly inverted; two positions are unreachable
Index bit 0 is address bit 5; index bit 1 is the **inverse** of address bit 2;
index bit 2 is the **inverse** of address bit 3. Ascending host groups
therefore hit words 4, 2, 0, 5, 3, 1 in that order. Words 6 and 7 of every
slot have no host address and no use.

### Q05 [P] Both windows share one staging latch — partial writes leak
The 20-bit and 16-bit windows fill the *same* latch. A 16-bit pair commits on
its **odd** address, taking bits 15:8 from whatever was last put in the latch.
Writing the low byte first therefore captures a byte from an unrelated earlier
write: after `R[0x0D]=0x01, R[0x0E]=0x02, R[0x0F]=0x03` (a 20-bit write) the
sequence `R[0x11]=0x77, R[0x10]=0x66` leaves `PITCH = 0x0277`, not `0x6677`
— the `R[0x10]` write only refills the latch, it does not commit. 16-bit pairs
must be written high byte first.

### Q06 [P] `R[0x38]` is not part of the readback port
It reads `0x00` and does not disturb the latch. The readback port is exactly
three bytes wide, `0x39..0x3B`.

### Q07 [P] `R[0x3E]` is a different register for reads and for writes
Written, it selects the slot for the register windows. Read, it returns the
status byte **and acknowledges the interrupt**. A read-modify-write of that
address (a natural way to "set a bit") silently re-selects a slot from
status bits and drops a pending interrupt.

### Q08 [P] `R[0x3C]` returns the same status byte but does not acknowledge
Reading `R[0x3C]` while the interrupt line is asserted leaves it asserted;
reading `R[0x3E]` clears it. The two addresses are otherwise identical
(`R[0x3C]` is also the configuration register on write).

### Q09 [P] The status byte carries only the slot number and one flag
Bits 4:0 are the slot of the last raised interrupt; bit 5 is set while a
key-word update is pending; the rest read zero. An interrupt raised by slot
0 makes the status byte read `0x00` — the host cannot distinguish it from "no
interrupt" by value, only by the interrupt line.

### Q10 [P] The slot select takes five bits
`R[0x3E] = 0xE5` selects slot 5. The upper three bits are discarded.

### Q11 [P] The wave-peek byte is captured at the `R[0x23]` write
`R[0x21]`/`R[0x22]`/`R[0x23]` hold address bits 23:16 / 15:8 / 7:0. The ROM
read happens as a side effect of the `R[0x23]` write; `R[0x3F]` merely
re-reads the captured byte and can be read any number of times with the same
result. Re-writing `R[0x21]` or `R[0x22]` does **not** re-fetch. `R[0x20]` is
inert: address bits above 23 cannot be set at all.

## 2. Key state

### Q12 [P] Key-on commits on a READ; key-off does not
The 28-bit key word written through `R[0x00..0x03]` lands in a pending word.
The engine keys a slot on the AND of the committed word and the pending
word. Committing the pending word into the committed word happens as the side
effect of a **read** of any of `R[0x00..0x03]` — a read of the status
registers does not do it. Consequence: **setting** a key bit takes effect only
after that read, while **clearing** one takes effect on the next tick, before
any read. A register replay that drops reads never sounds a note.

### Q13 [P] The key word is 28 bits wide
`R[0x00]` contributes only its low 4 bits (key bits 27:24), `R[0x01]` bits
23:16, `R[0x02]` bits 15:8, `R[0x03]` bits 7:0. Slots 28..31 have no key bit
and can never be keyed.

### Q14 [P] Every key-on costs one silent tick
A newly keyed slot is not yet "active": on its first serviced tick the
engine only arms `VCFG[5]` (`RUN`). The address does not advance, the phase does
not accumulate and the slot contributes nothing to the mix. From the next
tick on it plays. Sequence for a slot keyed at address `0x2000` with a
1-sample/tick increment: `0x2000, 0x2000, 0x2001, 0x2002, …`.

### Q15 [P] Key-off does not disarm
Clearing the key bit leaves `VCFG[5]` (`RUN`) **set**. A later key-on therefore
produces no key-on edge, and the engine's key-on behaviour (loop-point reload
of the address compare, forced use of the freshly fetched exponent nibble) does
not happen. The host must clear `RUN` itself to re-arm the slot.

### Q16 [P] Inactive slots have their phase and both TVA levels zeroed every tick
While a serviced slot is not active, `PHASE`, `LEV0` and `LEV1`
are forced to zero on every tick. There is no way to pre-load an envelope level
or a start phase before key-on: the arming tick (Q14) wipes them. `LEV2`
(the filter level/coefficient) is *not* zeroed — but see Q41 and Q45.

The filter state `FBP`/`FLP` and the reconstruction accumulator
`SREF` are cleared too, but by a *different* rule: those three clears are
suppressed on the first tick after reset while the 16-bit-register clears are not. On a
part that has just come out of reset, a slot's reconstruction accumulator
therefore holds one tick's worth of decoded delta before being zeroed on the
tick after.

### Q17 [P] Inactive slots ignore their pan and send registers
Pan and effect-send coefficients are substituted with zero while the slot is
inactive; the register contents are ignored rather than applied. A slot with
full pan and a large filter state still emits exactly zero.

### Q18 [P] Key-on does not reload the play address
`SPTR` survives key-off and key-on untouched; a re-keyed slot resumes
from wherever it stopped. Only the phase, the reconstruction accumulator and
the filter state are cleared (Q16). The host must write the start address.

## 3. Slot economy and frame rate

### Q19 [P] The slot count register also sets the frame rate
`R[0x3D][4:0] + 1` is the number of slots serviced per tick **and** the tick
period: one tick takes `25 × (slots + 1)` chip clocks. Periods observed on the
emulator: 1 slot → 50, 2 → 75, 24 → 625, 32 → 825. With the mk1's 20 MHz engine
clock and its programmed 24 slots the tick rate is exactly 32000/s, and with
frame doubling (Q54) the output rate is exactly 64000/s. Changing the slot
count changes the pitch and tempo of everything the part is playing. (For
contrast, the mk2 part programs 28 slots (`R[0x3D] = 0x7B`) on a 24 MHz clock →
24e6/(25×29) = 33103.4/s, doubling to 66206.9 Hz — not a round number.
`mk2-deltas.md` §2 is where that operating point is stated; both slot counts
are register values, not chip properties.)

### Q20 [P] Slots at or above the slot count are frozen
They are not scanned at all: address, phase, envelopes and armed bit hold
their values indefinitely, even with the key bit set. Raising the slot count
resumes them mid-state.

### Q21 [P] More than 28 slots destroys the effect engine
The per-slot "inactive" wipe of Q16 is applied to slots 28..31 too, and
those words are effect state, not voice state:
- 29 slots or more → slot 28 `R[0x30]`/`R[0x32]`/`R[0x34]` (delay-line base addresses) zeroed each tick.
- 30 slots or more → slot 29 `R[0x30]`/`R[0x32]`/`R[0x34]` zeroed.
- 31 slots or more → `LFSR` (slot 30 `R[0x34]`), the noise-generator shift register, zeroed:
  the dither source dies.
- 32 slots → slot 31's `PHASE`, the modulation phase, zeroed.
28 is therefore the hard maximum, and it is 28 for a structural reason, not a
polyphony budget. The mk2 operating point sits exactly on this boundary:
`N = 28` services slots 0…27 and leaves slot 28 alone. One more slot would
begin wiping the delay-line base pointers every pass.

### Q22 [P] Effect returns are injected at fixed positions in the slot sequence
The reverb and chorus returns are not added after the voice sum; they are
folded into the running left/right sum at six fixed points in the scan —
immediately ahead of the contributions of slots 16, 17, 20, 21 and 22, and once
more at the last slot, whichever slot that is. With
a slot count of 17 or less, the first five injection points never occur and
those returns are silently dropped: with 17 slots the effect output is
inaudible, with 18 slots only the left return appears, with 19 both. The
sixth (after the last slot) always happens, whatever the slot count.

### Q23 [P] Two slot words are engine outputs, not storage
Slot 29's `R[0x34]` and `R[0x36]` are overwritten every tick with the
modulation tap address pair taken from slot 31's address generator:
`R[0x36]` = slot 31's `SPTR`, `R[0x34]` = slot 31's
`SSTOP − (SPTR − SLOOP)`, both truncated to 16 bits. Anything the host writes
there survives less than one tick.

## 4. Address generator

### Q24 [P] A forward loop plays an inclusive segment and jumps after the end word
With loop mode off and direction forward, the address increments to `SSTOP`,
plays it, and the next tick loads `SLOOP`: `…0x2007, 0x2008, 0x2004, 0x2005…`
for `SSTOP = 0x2008`, `SLOOP = 0x2004`. The looped segment is
`[SLOOP, SSTOP]`, both endpoints included, `SSTOP − SLOOP + 1` samples long.

### Q25 [P] A ping-pong loop holds each turning point for two ticks
With loop mode on, the ping-pong direction flag `PPDIR` (`PHASE[15]`) toggles when the
address reaches the current target, and the address is *not* stepped on that
tick. Both endpoints are therefore emitted twice: `…0x2007, 0x2008, 0x2008,
0x2007…` and `…0x2005, 0x2004, 0x2004, 0x2005…`.

### Q26 [P] Reverse without loop mode runs away
The end-of-sample comparison always tests against `SSTOP`, whichever direction
the address is moving. With `DIR = 1` and `LOOPMODE = 0` the address counts
*down*, hits `SSTOP`, loads `SLOOP` — and then keeps counting down, straight
past the loop point and on through the whole ROM, because it can never reach
`SSTOP` again: `0x2009, 0x2008, 0x2004,
0x2003, 0x2002, …`. Reverse playback is only well-defined with loop mode on.

### Q27 [P] The phase increment is fetched from another slot
`PSRC` (`VCFG[4:0]`) names the slot whose `PITCH` register supplies this
slot's phase increment. A slot does not have to use its own, and nothing
stops it pointing at an effect slot. A slot whose selector is left at 0
silently plays at slot 0's pitch — with slot 0's increment at zero it
does not advance at all, while its envelopes run normally.

### Q28 [P] Four samples per tick is the ceiling, and the register cannot exceed it
The stepper resolves at most four sample advances per tick. The increment is 16
bits against a 14-bit phase, so the largest programmable increment, `0xFFFF`,
is 3.99994 samples/tick — the ceiling is never actually reached and no
wrap-around of the step count is reachable from the register file. Observed on
the emulator: increments `0x4000/0x8000/0xC000/0xFFFF` advance 8/16/24/31
samples over ten ticks (two of which are the reset and arming ticks).

### Q29 [P] At the fourth step the direction flag is the one latched at step three
The four sample steps each recompute the address and the ping-pong direction,
but the value written back to `PPDIR` is only updated for steps one,
two and three; a tick that resolves four steps writes back the address from
step four with the direction flag from step three. A ping-pong loop shorter
than the per-tick advance therefore does not fold symmetrically. Captured
vector (`SLOOP = 0x2004`, `SSTOP = 0x2008`, `PITCH = 0xFFFF`, from key-on):
`0x2000, 0x2000, 0x2003, 0x2007, 0x2006, 0x2005, 0x2008, 0x2005, 0x2006,
0x2007, 0x2004, 0x2007` — the sequence is neither monotonic nor symmetric, and
it is exactly reproducible. **[P]** for the captured sequence, **[C]** for the
step-three explanation.

### Q30 [P] The address interrupt is a level test, re-evaluated every tick
It is not an event at the loop crossing. Each tick the engine compares `SPTR`
against `SLOOP` (a 20-bit borrow test) and XORs the result with
the direction bit; if the slot is active, its `IRQEN` bit
(`VCTL[0]`) is set, its `IRQLAT` bit (`PHASE[14]`) is clear and
no interrupt is already pending, it raises. For a forward slot with `SLOOP = 0x2010` starting at `SPTR = 0x2000`, the interrupt is raised on the first tick
whose resulting address is `0x2011` — and would be raised again on every
following tick were the sticky bit not set.

## 5. Wave ROM addressing

### Q31 [P] Bank select moves, but the in-bank offset is always address[19:0] — except in mk2 bank 0
With `SLOTCFG` (`R[0x3D]`) bit 5 clear the bank is address bits 21:19; with it set, bits
23:21. The offset within the selected 1 MiB device is address[19:0] in **both**
modes. The consequences are not symmetric:
- bit 5 clear: consecutive banks are 512 KiB apart but the offset is 1 MiB
  wide, so bank *n* can only reach the half of its device that matches
  address bit 19. Only 512 KiB of each device is addressable (bank 0 →
  `[0x00000,0x7FFFF]` of ROM 1, bank 1 → `[0x80000,0xFFFFF]` of ROM 2, bank 2 →
  `[0x00000,0x7FFFF]` of ROM 3): 1.5 MiB of the 3 MiB total.
- bit 5 set: address bit 20 takes no part in either the bank or the offset and
  is simply **dropped** — each device appears twice, 1 MiB apart, and all
  3 MiB is reachable. That is the mk1. On the mk2 bit 20 is dropped in banks 1
  and 2 exactly as described, but in **bank 0 it is the top bit of a 2 MiB
  index** — that device does not alias and its second megabyte is reachable
  only with `A[20] = 1`. `mk2-deltas.md` §4. This is the mode both firmwares
  select (`0xB7` on the mk1: 24 slots, bit 5 set; `0x7B` on the mk2: 28 slots,
  bit 5 set).

### Q32 [P] Banks 3..7 read as zero
Banks 3..7 have no window on either revision and always return `0x00`. Beyond
that, population is an instrument fact: the mk1 fits devices at banks 0, 1 and
2, the mk2 at banks 0 and 1 only — so on an mk2 bank 2 also returns `0x00`,
without that being a decode property.

### Q33 [P] Address bits above the bank field are ignored
In the default mode the bank field ends at bit 21, so bits 22 and 23 have no
effect whatever: address `0x812345` reads the same byte as `0x012345`.

### Q34 [C] Five ROM byte reads per slot per tick, at any pitch
One exponent byte plus four consecutive sample bytes (the current address and
the next three step positions) are fetched every tick for every serviced
slot, regardless of how far the phase actually advances — the reads are not
gated by the step count. Budget 5 × slots reads per tick — 120 per pass at the
mk1's 24 slots, 140 per pass at the mk2's 28; the engine has no back-pressure
input and expects them served within the slot.

### Q35 [P] One exponent nibble covers 16 samples, and the exponent table shares the ROM address space
The exponent byte for the sample at address `A` lives at `A >> 5` in the same
bank; address bit 4 selects which nibble of that byte (clear → low nibble, set
→ high nibble). Sample block `[0x2000,0x200F]` uses the low nibble of byte
`0x100`, `[0x2010,0x201F]` the high nibble of `0x100`, `[0x2020,0x202F]` the
low nibble of `0x101`. Nothing separates the two regions: the exponent table
for a sample region occupies the first 1/32 of the same address space.

## 6. Sample reconstruction

### Q36 [P] The exponent nibble is a shift that wraps at 11 instead of saturating
The step applied for a stored delta byte is `delta × 2^k` where `k` = the
nibble for nibbles 0..10, and `k = nibble − 16` for nibbles 11..15. With a
constant delta byte of `0x40` the per-sample step is:

| nibble | 0 | 1 | … | 10 | 11 | 12 | 13 | 14 | 15 |
|---|---|---|---|---|---|---|---|---|---|
| step | 64 | 128 | … | 65536 | 2 | 4 | 8 | 16 | 32 |

There is no clamp at the top of the range: an exponent of 11 is 32 times
*quieter* than an exponent of 0, not 2048 times louder.

### Q37 [P] The reconstruction accumulator wraps modulo 2^20
`SREF` folds through the sign instead of clamping. A run of same-sign
deltas long enough to pass `0x7FFFF` comes out the other side as a large
negative value on the very next sample — audible as a hard fold, not as
clipping. Reproduce: exponent nibble 10, constant delta byte `0x40`, forward
playback; the accumulator climbs by 65536 per sample and folds after eight
samples.

### Q38 [P] The interpolator always reads ahead; the fourth sample has no tap
The three interpolation taps are applied unconditionally, even on a tick where
the phase does not advance at all. With an increment of 0.25 samples/tick, the
emitted sample still changes when the ROM byte at address+1 or address+2 is
changed. The byte at address+3 has **no** interpolation tap: it can only reach
the output later, through the reconstruction accumulator, and only if the phase
advances that far.

### Q39 [C] The interpolator does not reproduce the sample at phase fraction zero
The first tap's weight at fraction 0 is 3385/4096, not 1. The reconstructed
output therefore never equals the decoded sample value, at any phase — the
three-tap window is a fixed part of the device's sound, not a correction
that vanishes on sample boundaries.

### Q40 [C] The interpolation index is taken before the increment is added
Bits 13:7 of the phase accumulator *as read at the start of the tick* index the
weight tables; the increment is added afterwards. The output of a tick
therefore corresponds to the phase the slot had on entry.

## 7. Envelope generators

### Q41 [P] Bit 15 of all three level words is cleared every tick
`LEV0`, `LEV1` and `LEV2` are masked to 15 bits on every tick,
whether or not the envelope updates them that tick. A host write of `0xFFFF`
reads back as `0x7FFF` one tick later. The levels are 15-bit quantities and the
top bit cannot be held.

### Q42 [P] The filter coefficient register is an envelope output
`LEV2` is simultaneously the filter's coefficient input and the third
envelope's level accumulator. A host write survives only until the next
envelope update of that slot — and while the slot is inactive that is the
very next tick (Q45). Programming a static filter cutoff means programming the
envelope that produces it.

### Q43 [P] The envelope update divider only exists when speed bits 7 and 6 are both set
Otherwise the level is recomputed and written **every tick**. With both bits
set, speed bits 5:4 select the divider, gated on the free-running counter:

| speed[5:4] | 00 | 01 | 10 | 11 |
|---|---|---|---|---|
| update period (ticks) | 4 | 16 | 64 | 128 |

Observed on the emulator for speeds `0x40`/`0x80` → 1, `0xC0` → 4, `0xD0` → 16,
`0xE0` → 64, `0xF0` → 128 (and `0xC5`, `0xF5` identical to `0xC0`, `0xF0`: bits
3:0 do not touch the rate divider, only the step size).

### Q44 [P] The divider counter is the effect delay-line pointer
There is one 14-bit free-running counter. It gates the envelope updates *and*
supplies the offset added to every effect delay-line base address. Envelope
phase and reverb delay phase are locked together; an implementation that gives
the envelopes their own counter will drift the reverb.

### Q45 [P] An inactive slot's envelopes bypass the divider
While a slot is not active the level write is unconditional, so the filter
level tracks its target at full speed, once per tick, whatever the programmed
rate — including on the arming tick of every key-on.

### Q46 [P] The envelope's dither bits are the counter's low nibble, reversed
Four bits are added at the bottom of the level accumulator to dither the
fractional rate. They are the counter's bits 3:0 in **reversed** order: added
bit 0 is counter bit 3, added bit 1 is counter bit 2, added bit 2 is counter
bit 1, added bit 3 is counter bit 0. Directly observable: with a fast
downward envelope whose per-tick step is −13/16 of a level unit, the level
fails to move on exactly those ticks where the counter's low nibble is 7, 11 or
15 — the reversals of 14, 13 and 15. Without the reversal the stalls would fall
on 13, 14, 15.

### Q47 [C] The envelope output drops its LSB and is applied as a coarse/fine pair
The value handed to the multiplier chain is the level with bit 0 forced to zero
(14 effective bits). It is applied as two signed 8-bit multiplies — bits 14:8
coarse, bits 7:1 fine — whose partial products are right-shifted by 6 and 13
and summed with a carry-in formed by ORing the two bits shifted out. The same
coarse/fine split is used for the filter coefficient (`LEV2` bits 15:8 and
7:1, bit 0 unused) and for the third filter coefficient in `VCTL` bits
14:8.

### Q48 [C] The filter coefficient's sign bit is unreachable in normal operation
Because the coefficient register is the envelope's level word (Q42) and level
words are masked to 15 bits every tick (Q41), the coefficient's coarse field
(bits 15:8, interpreted signed) can never be negative in operation. A host
write can set bit 15 but it is cleared before the next tick's filter pass.

## 8. Filter datapath — the mk1/mk2 delta

### Q49 [P] Every filter product and sum is truncated to 20 bits, and it wraps
The mk1 part sign-extends its operands from 20 bits *before* every multiply and
every add in the filter, so the filter state folds through the sign under
overdrive instead of limiting. The mk2 part carries the same values at the
wider width of `mk2-deltas.md` §3.5. Driven from identical state (filter state
`0x40000`, coefficient `0x7F7F`, full envelope), the two parts agree on the
first tick and diverge from the second, and the mk1 output alternates sign
between adjacent frames where the mk2 output does not. Which pass first
diverges depends on the stimulus: with a host-written state of `0x80000` the
two revisions differ on pass 1, not pass 2, because that word is negative on
the mk1 and positive on the mk2.

This is the single largest mk1/mk2 behavioural difference, but it is **not**
reachable at either instrument's own operating point: over 417 million
voice-slot services on the mk2 and 351 million on the mk1, the filter state
read-backs never came within a factor of 6.7 of the 20-bit rails, and the mk1's
reduction never changed a node. Two parts given identical programming and
identical wave data emit identical samples for anything a Roland instrument
actually plays. The difference is real, normative and host-reachable — a host
that programs a large filter state or an unstable `(F, Q)` separates the
revisions on the second pass — but it is not what makes an mk2 sound like an
mk2. `mk2-deltas.md` §3.6.

### Q50 [P] A zero filter coefficient freezes the default output tap
The default output tap (`TAP` = `VCTL[1]` clear) is the filter's integrator
state, not the interpolator output. With a zero coefficient that state never
moves and the slot is **silent at full envelope**. Setting `TAP` selects the
other tap, which passes the interpolator output and sounds normally. A voice
programmed with everything right except the filter envelope produces nothing at
all.

## 9. Mixer and DAC word

### Q51 [P] The truncated LSBs are carried into the next tick
The DAC word is the 20-bit sum with its low bits masked off (4 bits in the
mk1's configuration, **2 in the mk2's**). The masked-off remainder is not discarded: it is stored
and added back into the sum at the start of the next tick — a first-order error
feedback loop. A sum of 6 with a 2-bit mask emits 4 and retains 2. An
implementation that simply truncates loses the mk1's low-level detail.

### Q52 [P] A constant is added before the mask, and noise is added as dither
The configuration byte selects a constant that is **added** to the sum ahead of
the mask, and a number of noise-generator bits that are also added. The mk1
firmware programs `R[0x3C] = 0xF8`: constant `+4096` in 20-bit units, three
bits of noise dither, a 4-bit output mask, frame doubling on. The part
therefore idles at a non-zero DC output of `4096 << 12`, and its quietest
signals reach the DAC only through dither carries. The mk2 firmware programs
`R[0x3C] = 0xC3`: **no constant, no dither**, a 2-bit output mask, frame
doubling on. That part idles at exact zero and its quietest signals reach the
DAC only through the error-feedback carry of Q51. The decode is identical on
both revisions; only the code written differs.

### Q53 [P] The noise generator's rate depends on the frame-doubling bit
The 16-bit generator (taps 0, 1, 7, 12 fed into bit 15, shifting right)
advances **twice** per tick with frame doubling enabled and **once** with it
disabled. The dither sequence is not a property of the generator alone; it
changes when the output-rate configuration changes. This holds on both
revisions. At the mk2 operating point the dither mask is zero, so the generator
still runs but never reaches the DAC word.

### Q54 [P] The doubled frame is not an interpolation
Both frames of a tick carry the same voice content. The second differs from the
first only by one more noise step and by the re-added remainder; with the mask
and dither disabled the two frames are bit-identical. There is no filtering,
averaging or phase offset between them.

### Q55 [P] One tick of output latency
The mixer runs at the *start* of a tick, before any slot is scanned, so the
sum accumulated during tick *N* is emitted in the frame(s) at the start of tick
*N+1*.

### Q56 [P] The output sum wraps modulo 2^20
There is no saturation anywhere in the mix. A sum of `0x7FFFF` plus the
constant `4096` emits `−520193` (in 20-bit units) — full-scale positive folds
straight to full-scale negative. Loud material with many voices folds rather
than clips.

### Q57 [P] The DC-constant and frame-doubling configuration bits are one-way
Writing `R[0x3C]` re-assigns the output mask and the noise width, but the DC
constant and the frame-doubling flag are only ever **set**; a later write with
those bits clear leaves them in force. After `R[0x3C]=0xF8` then `R[0x3C]=0x03`
the part still has constant `4096`, 3-bit dither and frame doubling, with only
the mask cleared. The mk1 firmware writes this register exactly once at
start-up, so the difference is invisible in normal operation — but it matters
for any implementation that expects a clean re-configuration.

## 10. Effect engine

### Q58 [P] The delay memory is companded: 14-bit mantissa + 2-bit exponent
Every word written to the 16384-word delay memory is stored as a mantissa plus
a 2-bit shift chosen from bits 19:13 of the value, folded for sign
(`top ^= 0x7F` when bit 6 of that field is set): shift 3 when the folded field
is ≥ 16, 2 when ≥ 4, 1 when ≥ 1, else 0. The stored mantissa is the value
shifted right by twice the shift. Loud words therefore lose their bottom six
bits, quiet words are exact. Round trip verified for the whole range, e.g.
`0x01FFF → 0x1FFF`, `0x02000 → 0x4800`, `0x20000 → 0xC800`, `0xFFFFF → 0x3FFF`,
`0x80000 → 0xE000`.

### Q59 [C] Each all-pass stage reads the same delay word twice
Once with the plain unpack, and once with **half** the gain — one place *more*
right-shift. The two copies go to different places: the **half-gain copy is
the feed-forward term, subtracted from the stage input**, and the **plain copy
is added to the stage output**. An implementation that reads once and scales
afterwards gets a different value at every shift boundary, because the extra
shift is applied to the mantissa *before* the stored scale shift, not after —
the two orders differ whenever the stored scale is 0.
(`math-effects.md` §3.3.2, §3.3.3 and §6.1 are the normative statement.)

### Q60 [P] The delay pointer counts *down* and wraps at 14 bits
The shared counter decrements once per tick and wraps `0x0000 → 0x3FFF`. Delay
taps are therefore programmed as positive offsets *added* to the descending
pointer, and the delay memory is 16384 words — 0.512 s at the mk1's 32000
ticks/s, 0.495 s at the mk2's 33103.4.

### Q61 [P] The modulation depth pair can be left stale
The two modulation depth words (slot 31 `R[0x32]`, slot 31 `R[0x34]`) are written by two
independent sign tests on slot 31's `PHASE` — one on the phase value,
one on `0x4000 − phase`. For phases in `[0x4001,0x7FFF]` both tests select the
*same* target: the second word is written twice and the first keeps whatever it
held before, indefinitely. Symmetrically for `[0xC001,0xFFFF]`. Only in
`[0x0000,0x4000]` and `[0x8000,0xC000]` is the pair coherent.

### Q62 [C] Effect sends are one tick late
The per-slot reverb and chorus sends accumulated during the voice scan of
tick *N* are consumed by the effect engine at the start of tick *N+1*, which is
also where its returns for that tick are computed — so a note's send takes one
tick to reach the reverb and its return arrives in the tick after that.

## 11. Interrupts

### Q63 [P] One interrupt per tick, lowest slot first, losers retry
Several slots can satisfy the interrupt condition in the same tick. Only the
lowest-numbered one raises; the others do **not** get their `IRQLAT` bit set
and simply try again on the following tick. Three slots armed identically
raise on three consecutive ticks, in slot order, one acknowledge apart.

### Q64 [P] An unacknowledged interrupt blocks every other slot
While the interrupt line is asserted no slot can raise — including slots
whose condition is satisfied continuously. Nothing is queued and nothing is
lost; the condition is re-tested every tick, so a slow host only delays
interrupts, it does not miss them.

### Q65 [P] The sticky done bit is host-cleared
Once a slot raises, `IRQLAT` (`PHASE[14]`) stays set and suppresses further
interrupts from that slot even after the line is acknowledged. The host must
clear the bit through the register window to re-arm it.

## 12. Reset and first tick

### Q66 [P] The first tick after reset commits no slot state
The very first tick runs the whole engine — it emits a frame, scans every slot
and computes everything — but every slot writeback is suppressed: the armed
bit, the play address, the phase, the exponent cache and the envelope
generators' level writebacks are all left as they were. (The *clearing* of an
inactive slot's phase and TVA levels is not part of that suppression and
still happens — see Q16.) A slot keyed before the first tick therefore
needs *two* ticks before it advances (one suppressed, one arming), not one.

### Q67 [P] The rate counter is seeded from slot 31's `PHASE` on that first tick
On the first tick only, the free-running 14-bit counter is loaded from the
modulation phase word and then decremented; on every later tick it just
decrements. Seed `0x1000` → counter `0x0FFF` after the first tick; seed
`0xA000` → `0x1FFF` (the load takes 14 bits). A reset with a non-zero
modulation phase word starts the envelope divider and the delay-line pointer
at an arbitrary offset.

### Q68 [P] A frame is emitted before any slot has ever been scanned
Because the mixer runs first (Q55), the first frame after reset is produced
from the reset accumulator: the configured DC constant alone. The part outputs
its DC offset from the first frame, before any voice can possibly sound.

## 13. Traps for the implementer

### Q69 [O] Register reads carry side effects and cannot be skipped
Two of the part's most important state transitions — the key-word commit (Q12)
and the interrupt acknowledge (Q08) — are *read* side effects. A capture or
replay that records only writes will drive an engine that never sounds a note
and latches its first interrupt forever. This cost us a full debugging session:
a write-only replay of the real firmware stream produced perfect silence with
every register correct.

### Q70 [O] Write-versus-tick ordering is observable
A register write that lands on the other side of a tick boundary shifts the
affected slot's phase by one increment and changes the output stream from
that point on. The part's behaviour is defined at slot granularity, so an
implementation that batches host writes to tick boundaries — or that services
its slots in a different order relative to the bus — will match for a while and
then diverge. The vector corpus fixes the ordering; treat it as normative.

### Q71 [P] The engine rewrites fields of a host-writable control word every tick
`VCFG` holds both host configuration (phase source, loop mode, direction,
ROM page) and engine state (`NIB` bits 15:12 the exponent cache, `RUN` bit 5). On every
tick of a keyed slot the engine clears bits 15:12 and 5 and rewrites them.
A host write to that word therefore has part of its payload replaced within one
tick, and a read-modify-write of it races the engine.

## 14. Envelope datapath addenda

### Q72 [P] There is no companding table anywhere in the amplitude path
The level registers are **linear** amplitude fractions and they reach the
sample by a straight multiply. There is no exponential/logarithmic conversion
ROM, no µ-law or A-law stage and no constant table of any kind in the TVA
path. `LEV0` is `u1.13` once the gain field is extracted: `0x4000` is exactly
unity gain and `0x7FFE` is 1.99988. The perceptually exponential decay of a
note comes from the *approach* rate class — a first-order recurrence toward
the target — and from the host's choice of segment targets, not from a table.
An implementer needs no ROM dump for this datapath, and one that inserts a dB
curve "because envelopes are exponential" is wrong at every sample.
(`math-envelope.md` §1.2 and §7 own this.)

### Q73 [P] The two amplitude envelopes disagree at the end of a ramp, and one of them can wrap
When a ramp reaches its target the level register snaps to `TARGET × 128` in
both generators, but the **gain word** they present does not match. Envelope 1
substitutes the clean target; envelope 0 presents the *overshot* accumulator
masked to 14 bits, so it settles permanently **one full ramp step above the
target**:

```
GAIN(envelope 0) steady = ((TARGET << 7) + step) AND 0x7FFE
```

Because the level register is snapped back to the target while the ramp step
stays positive, the overshoot condition re-triggers on every following tick —
this is a steady state, not a transient. When `(TARGET << 7) + step` exceeds
`0x7FFF` the mask **wraps**: envelope 0 parked at `TARGET = 0xFF` with a fast
ramp settles at a gain of about 0.045 instead of 1.99, permanently, while
envelope 1 under identical settings delivers 1.99. Two generators, same
registers, same rate word, ~44x apart in output.
(`math-envelope.md` §4.6 and §9 own this.)

### Q74 [P] The slowest envelope divider is 128 ticks, not the 256 the pattern predicts
The four gated rate classes take their dither window from counter bit pairs
that climb two places per class, so the divider "should" run 4 / 16 / 64 /
**256**. It does not. The slowest class qualifies its write enable on **seven**
counter bits, not eight, so it updates every **128** ticks while its dither
window sits where a 256-tick divider's would. An implementation that masks
with 255 tracks the part for the first 128 ticks and then diverges. See also
Q43, which tabulates the observed periods. (`math-envelope.md` §4.3 owns
this.)

### Q75 [P] A rate word of `0x00` freezes an ascending envelope but not a descending one
Ascending, `RATE = 0x00` holds the level perfectly still. Descending, the same
word still **creeps down one level LSB every 16 ticks**. The cause is the sign
negation: it is not a clean two's complement but an XOR bank that covers bits
19:6 only, so a downward step is `-(magnitude + 64)` rather than `-magnitude`.
With a zero magnitude that leaves `-(0 + 64) >>> 9 = -1`, and the sub-LSB
injection masks it on only 15 ticks out of 16. Every downward ramp is likewise
faster than the upward ramp at the same rate code, by `64 >>> S` in the
envelope's `u15.4` units. An implementation that treats `RATE = 0x00` as a
symmetric freeze will hold notes the part lets decay.
(`math-envelope.md` §4.5 and §5.1 own this.)

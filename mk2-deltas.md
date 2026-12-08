<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# D1 — SC-55mkII revision: deltas from the mk1 PCM/synthesis ASIC

## 1. Scope and how to use this document

The instrument documented by the rest of this bundle went through a second
production generation. The later instrument — the **mk2** — carries a **later
revision of the same PCM/synthesis ASIC**: same 64-byte host register window,
same paged slot file, same rotating service pass, same 20-bit voice datapath,
same envelope generators, same interpolator, same effect engine, same output
stage, same interrupt protocol, same power-up behaviour.

This document is a **diff**, not a second specification. To implement the mk2:

1. Implement the mk1 exactly as `regmap.md`, `math-pitch.md`,
   `math-filter.md`, `math-envelope.md`, `math-mixer.md`, `math-effects.md`,
   `quirks.md` and `port-contract.md` describe it.
2. Apply §3 and §4 below. They are the only two places where the two
   revisions' **datapaths** differ.
3. Read §5 — the list of areas checked and found bit-identical. Absence of a
   delta is a claim, and §5 says how far each one is proven.
4. Run `vectors-mk2/` against the resulting build. The bundle carries **two**
   corpora, one per revision; this document is the prose, that corpus is the
   authority, and where the two disagree the corpus is right. Neither corpus
   is a substitute for the other: the mk1 corpus cannot separate the
   revisions, and the mk2 corpus is recorded only at mk2 straps.

§2 is **informative**: it records the operating point each instrument's own
firmware programs. Nothing in §2 is a property of the silicon — every entry is
either a register value the host writes or an oscillator on the board, and
either part will do either thing if told to. It is here because an implementer
who wants to *sound like* an mk2 has to get §2 right as well as §3 and §4.

Notation, register names and confidence tags are `BUNDLE-README.md`'s.
Throughout, `sx20(v)` is the 20-bit sign extension of `math-filter.md` §3, and
`>>>` is an arithmetic (sign-replicating, flooring) shift.

---

## 2. Operating point (informative)

Both revisions' firmware writes `DACCFG` (`R[0x3C]`) and `SLOTCFG` (`R[0x3D]`)
exactly once, at the start of initialisation, and never again. The values
differ: [P] (D1-OP1)

| | mk1 | mk2 |
|---|---|---|
| `SLOTCFG` `R[0x3D]` | `0xB7` | `0x7B` |
| — `N`, voice slots per pass | 24 | **28** |
| — `SLOTCFG[5]`, bank granularity | 1 (wide, `A[23:21]`) | 1 (wide, `A[23:21]`) |
| `DACCFG` `R[0x3C]` | `0xF8` | `0xC3` |
| — `TRUNC_EN` / truncation mask | 1 / `0xF` | 1 / **`0x3`** |
| — `OVS`, frame doubling | 1 | 1 |
| — `WIDE` | 11 (wide DAC) | **00 (narrow DAC)** |
| — dither mask | 7 | **0** |
| — output DC offset | `0x1000` (4096) | **0** |
| engine clock | 20 MHz [C] | **24 MHz** [C] |
| service passes per second | 32000 exactly | **24·10⁶ / 725 = 33103.4482…** |
| output frames per second | 64000 exactly | **66206.8965…** |
| delay memory | 16384 × 16 bit | 16384 × 16 bit |
| one lap of the delay memory | 0.51200 s | **0.49493 s** |
| wave memory devices | three 1 MiB, banks 0/1/2 | **one 2 MiB at bank 0, one 1 MiB at bank 1; bank 2 unpopulated** |

Consequences worth stating plainly:

* **The slot count is a register value, not a chip property.** `R[0x3D][4:0]`
  works over its full `1…32` range on both revisions, with the same
  `25 × (N+1)` chip-clock pass period (`quirks.md` Q19). An mk1 part told to
  service 28 slots does so; an mk2 part told to service 24 slots does so.
* **The mk2's frame rate is not a round number.** Its engine clock is
  **24 MHz** and its firmware programs 28 slots, so the part runs at
  `24·10⁶ / (25·29) = 33103.448…` service passes per second and emits
  **66206.897 Hz** of output frames. Both are board facts — an oscillator and
  a register value — and **this section is where the bundle states them**;
  every other mention (`quirks.md` Q19, `math-pitch.md` S3.5,
  `math-mixer.md` §8.3) quotes them from here. Note that no tick-based corpus
  can observe either figure: a vector fixes what the part does *per tick*, not
  how many ticks a second a board runs it at, so `vectors-mk2/` neither
  confirms nor contradicts this bullet. `quirks.md` Q19's warning that the slot
  count sets the pitch and tempo of everything applies with more force here: a
  design that assumes 32000 passes per second will play an mk2 wave set 3.4 %
  sharp.
* **The mk2's output stage idles at zero.** With no DC offset and no dither,
  the mk1's non-zero idle level (`quirks.md` Q52) and its dither-carry
  behaviour are absent at the mk2 operating point, and only two sub-LSBs go
  round the error-feedback loop of Q51 instead of four. All of this is
  `DACCFG` decode, which is identical on the two parts (§5, D1-I4).
* The two revisions' wave memories hold **3 MiB either way**; the mk2 packs it
  into two devices instead of three, which is what §4 is about.

---

## 3. Delta 1 — the filter datapath is not reduced to 20 bits

### 3.1 Statement

`math-filter.md` §3 specifies three mk1 primitives: an adder cell that reduces
**both** operands with `sx20` before adding, a multiplier that reduces its
multiplicand with `sx20`, and a shifted-product input that is itself reduced by
the consuming adder's `sx20`. Every node of the mk1 TVF therefore lives in a
20-bit box and wraps modulo 2²⁰.

**On the mk2 those reductions are absent inside the filter.** The two
integrator states `FLP` (`R[0x28]`) and `FBP` (`R[0x2C]`) are carried at their
full accumulated width from pass to pass; no operand is narrowed on the way
into a multiplier or an adder. The topology, the shift amounts, the carry
injections, the operand ages and the output tap are all unchanged. [P]
(D1-W1, D1-W2)

Exactly two 20-bit boundaries survive, and they are the filter's two ports:

* the **input**: `XIN` is reduced with `sx20` before it reaches the difference
  node, on both revisions. [P] (D1-W5)
* the **output**: the word handed to the amplitude stage is reduced with
  `sx20`, on both revisions. The extra width is therefore invisible in the
  audio of any single pass; it only ever reaches the output through the
  *recurrence*. [P] (D1-W6)

### 3.2 The mk2 recurrence

One service pass. Compare with `math-filter.md` §5 line for line: the only
change is that `add(...)` and `mul(...)` have become plain wide operations.

```
  Phi = FBP · FC_H                                  ; FBP not reduced
  Plo = FBP · FC_L
  Pq  = FBP · FCOEF

  t     = FLP  + (Phi >>> 6)  + ((Phi >>> 5)  & 1)
  FLP'  = t    + (Plo >>> 13) + ((Plo >>> 12) & 1)     ; state, and R[0x28]
  D     = FLP' + (Pq  >>> 6)  + ((Pq  >>> 5)  & 1)

  FDIF  = sx20(XIN) − D                               ; the one input reduction

  Qhi   = FDIF · FC_H
  Qlo   = FDIF · FC_L
  u     = FBP  + (Qhi >>> 6)  + ((Qhi >>> 5)  & 1)
  FBP'  = u    + (Qlo >>> 13) + ((Qlo >>> 12) & 1)     ; state, and R[0x2C]

  y     = sx20( TAP ? FDIF : FLP' )                    ; -> amplitude stage
```

`FC_H`, `FC_L`, `FCOEF` and `TAP` are decoded from `R[0x36]` and `R[0x1C]`
exactly as `math-filter.md` §4 specifies; that decode is identical on the two
revisions. So is the coefficient register's own envelope generator
(`math-filter.md` §6), including the unconditional bit-15 mask and the
suppressed level feedback on an inactive voice. [P] (D1-I1)

### 3.3 Where the wide state meets the outside world

Four boundary rules, all [P], and all of them things a careless implementation
gets wrong:

1. **Host read-back returns the low 20 bits.** `R[0x28]` and `R[0x2C]` read
   back as `FLP mod 2²⁰` and `FBP mod 2²⁰`. The wide part of the state is not
   host-readable on either revision. (D1-W6)
2. **A host write loads a non-negative word.** The write path delivers an
   unsigned 20-bit value into the state register. On the mk1 every subsequent
   use sign-extends it from bit 19; **on the mk2 nothing does**, so a host
   write of `0x80000` is `+524288` on the mk2 and `−524288` on the mk1. This
   is the sharpest single-pass discriminator between the revisions — see the
   worked value in §3.4. (D1-W4)
3. **The inactive-slot clear wipes the whole width.** The clear that
   `math-filter.md` §7 applies to `FLP`, `FBP` and `SREF` at the end of every
   inactive pass zeroes the mk2's state completely, not just its low 20 bits.
   A note therefore still begins from exact zero, and no residue survives a
   key-off. (D1-W8)
4. **The output tap is still 20 bits.** Nothing downstream of the filter — the
   amplitude multiplies, the pan legs, the effect sends, the accumulators —
   sees anything wider than the mk1 does. The whole of `math-mixer.md`
   applies unchanged. (D1-W6, D1-I3)

### 3.4 Worked values

Rig for both tables: `N = 1` (one voice slot), `DACCFG = 0x00` (no offset, no
dither, no truncation, one frame per pass), blank wave memory and `PITCH = 0`
so that `XIN = sx20(SREF)`, both amplitude stages at exact unity
(`ENVA0 = ENVA1 = 0x80CA`), the left pan leg at `0x40` and the right muted, and
`ENVA2 = 0x0000`. The state registers are host-written immediately before the
first recorded pass. All numbers are the 20-bit read-backs; `pin` is the word
at the left output.

One rig detail matters for table B and not for table A. `ENVA2 = 0x0000` does
**not** hold the coefficient word perfectly still: the generator's sign test
makes its shifted term `−1`, so the word loses one count on each pass where the
shared counter's reversed low nibble is zero — once every sixteen passes. Table
B was taken with slot 31's counter word (`R[0x30]`) seeded to `0x2AAA` and one
pass run before the sequence, which places no such pass inside it. A run at a
different counter phase will diverge from table B from whichever pass first
takes the decrement. This is not a generation difference — it bites both
revisions identically — but it will bite a reproduction that ignores it.

**A. `FBP = 0x80000`, `FLP = 0`, `SREF = 0`, `LEV2 = 0x7F7E`, `VCTL = 0x0000`.**
The two revisions disagree on the *first* pass, because rule 2 of §3.3 gives
them operands of opposite sign:

| | `FBP'` | `FLP'` | pin |
|---|---|---|---|
| mk1 | `0x7DFA1` | `0x01040` | `+17039360` |
| mk2 | `0x840DF` | `0xFEFC0` | `−17039360` |

The two output words are **exact negations** of one another. [P] (D1-W4)

**B. `FBP = 0x40000`, `FLP = 0`, `SREF = 0`, `LEV2 = 0x7F7F`, `VCTL = 0x0000`.**
Here the host-written state is positive in both readings, so the parts agree
on pass 1 and part company on pass 2, when the mk1's first wrap bites:

| pass | mk1 `FBP'`/`FLP'` | mk2 `FBP'`/`FLP'` |
|---:|---|---|
| 1 | `0x42070` / `0x7F7E0` | `0x42070` / `0x7F7E0` |
| 2 | `0x3C016` / `0x0305E` | `0x35ED8` / `0x050DE` |
| 3 | `0x47DCD` / `0x7A8EC` | `0x5BEF2` / `0x6E736` |
| 4 | `0x3483B` / `0x09B67` | `0x04E60` / `0x29A6E` |
| 5 | `0x50C5B` / `0x72532` | `0xAAA45` / `0x2F58F` |
| 6 | `0x2A77E` / `0x133A7` | `0x92E58` / `0x895EF` |

[P] (D1-W3). The mk1's low-pass read-back alternates side of the 20-bit rail
from pass to pass; the mk2's does not.

### 3.5 How wide is "full width"?

The mk2's state behaves as a **32-bit two's-complement accumulator**:
implement it as a 32-bit signed accumulator and the emulator is
matched bit for bit everywhere it has been driven, including deliberately
overdriven states eight passes deep. [C] (D1-W3, D1-W6)

The **exact wrap point** is **[O]**. Nothing in either corpus, and nothing any
programming of the part is known to do, brings a filter node within many
octaves of 2³¹; a narrower state — anything from about 26 bits up — is
indistinguishable from a 32-bit one over every stimulus tried. Pick 32 bits:
it is what has been checked, and it costs nothing.

`vectors-mk2/README.md` §10 gap 1 states the same limit from the corpus side
and puts a number on it: nothing in the corpus pins the state's behaviour once
it passes about 2²⁴, and a 26-bit implementation passes every recorded case
exactly as a 32-bit one does. The two statements are the same fact seen from
two directions, and neither is stronger than the other: **32 bits is a
recommendation, not a measurement.**

### 3.6 How far is this reachable in practice?

Honestly: **not at all, at either instrument's own operating point.** [C]
(D1-OP2)

`FLP` and `FBP` were read back through the host window throughout a session,
captured in the emulator, of each instrument's own firmware playing three
different programme sources — 417 million voice-slot services on the mk2 and
351 million on the mk1. Over all of them the read-backs never came near either
20-bit rail: the largest magnitudes seen were `|FLP| = 53403` and `|FBP| =
77903`, a factor of 6.7 below `2¹⁹`. A part whose filter state never leaves the
20-bit box cannot tell the two revisions apart, and over the same captures the
mk1's reduction never changed a single node.

What follows:

* Two parts given **identical register programming and identical wave data**
  emit **identical samples** for any programming a Roland instrument actually
  performs. The audible mk1/mk2 difference is the §2 operating point and the
  wave data, not §3.
* §3 is nevertheless **normative and host-reachable**: any host that programs
  a large filter state, or a resonant `(F, Q)` past the stability edge of
  `math-filter.md` §9, separates the revisions immediately and audibly, and
  `vectors-mk2/`'s wide-state cases are exactly that.
* An implementation that gets §3 wrong will pass a listening test and fail the
  corpus.

---

## 4. Delta 2 — bank 0 of the wave memory is a 2 MiB device

### 4.1 Statement

`regmap.md` §2.2 gives the mk1 decode: a bank field, and a byte index that is
`A[19:0]` in every bank, addressing three 1 MiB devices. On the mk2 the bank
field and the bank selection are **unchanged**, but the **byte index in bank 0
is one bit wider**: [P] (D1-A1, D1-A2, D1-A3)

```
bank  = (R[0x3D][5] == 0) ? A[21:19] : A[23:21]        ; unchanged

bank 0 -> wave memory device 0, byte index A[20:0]     ; 2 MiB   <-- the delta
bank 1 -> wave memory device 1, byte index A[19:0]     ; 1 MiB
bank 2 -> wave memory device 2, byte index A[19:0]     ; 1 MiB
bank >= 3 -> reads as 0x00
```

Banks 1 and 2 are unchanged: they remain 1 MiB windows and `A[20]` is dropped
there on both revisions, so each of those devices still appears twice, 1 MiB
apart, exactly as `quirks.md` Q31 describes. Banks 3 and above still read
`0x00`. [P] (D1-A2, D1-A3)

The decode is shared between the voice engine's sample fetch and the host wave
probe port (`R[0x21]`–`R[0x23]`, read at `R[0x3F]`), on both revisions, so the
delta is directly measurable from the host bus without playing a note. [P]

### 4.2 When the delta is live

**Only in wide-bank mode.** With `SLOTCFG[5] = 0` the bank field is `A[21:19]`,
which already contains `A[20]`; selecting bank 0 forces `A[20] = 0`, so the
wider index has nothing to select and the two revisions decode **bit-for-bit
identically** over the whole 24-bit address space. [P] (D1-A4)

With `SLOTCFG[5] = 1` — what both instruments' firmware programs (§2) —
`A[20]` takes no part in bank selection, and:

* on the **mk1** it is dropped: bank 0's device appears twice, 1 MiB apart
  (`quirks.md` Q31);
* on the **mk2** it is the top address bit of a 2 MiB device: there is no
  aliasing in bank 0, and the second megabyte is only reachable with
  `A[20] = 1`.

Address bits above the bank field are ignored on both revisions, so
`quirks.md` Q33 stands unchanged. [P] (D1-A5)

### 4.3 What this means for a voice

`math-pitch.md` S6.1 forms a voice's fetch address as
`A = {HIADR[3:0], SPTR[19:0]}`, and observes that with `SLOTCFG[5] = 1` the
bank is `A[23:21] = HIADR[3:1]`, so **`HIADR[0]` is a don't-care**. That last
clause is mk1-only. On the mk2:

```
bank      = HIADR[3:1]
index     = { HIADR[0], SPTR[19:0] }   in bank 0     (21 bits)
index     = SPTR[19:0]                 in banks 1, 2 (20 bits)
```

so `HIADR[0]` selects which megabyte of the bank-0 device a voice plays from.
It is a live control bit on the mk2 and a don't-care on the mk1. [P] (D1-A1)

Everything else in `math-pitch.md` S6 and S7 — the delta-byte format, the
16-address blocks, the block-exponent byte at `A >>> 5`, the "bank 3 and above
read `0x00`, which the delta decoder treats as no change" rule, the
loop/ping-pong address arithmetic — is unchanged. [P] (D1-I2)

### 4.4 Worked values

Wave memory filled with a per-device pattern; `SLOTCFG[5] = 1`; addresses
driven at the host wave probe port.

| address | bank | mk1 reads | mk2 reads |
|---|---|---|---|
| `0x0ABCDE` | 0 | device 0 byte `0x0ABCDE` | device 0 byte `0x0ABCDE` |
| `0x1ABCDE` | 0 | device 0 byte `0x0ABCDE` (**aliased**) | device 0 byte `0x1ABCDE` |
| `0x200000` | 1 | device 1 byte `0x00000` | device 1 byte `0x00000` |
| `0x300000` | 1 | device 1 byte `0x00000` (aliased) | device 1 byte `0x00000` (aliased) |
| `0x400000` | 2 | device 2 byte `0x00000` | device 2 byte `0x00000` |
| `0x500000` | 2 | device 2 byte `0x00000` (aliased) | device 2 byte `0x00000` (aliased) |
| `0x600000` | 3 | `0x00` | `0x00` |
| `0xE00000` | 7 | `0x00` | `0x00` |

The single row that differs is the second one. [P] (D1-A1)

### 4.5 Operating-point note (informative)

The mk2's firmware uses the wider index heavily: over the captured sessions of
§3.6, **41 % of all wave fetches carried `A[20] = 1` with bank 0 selected**
(860 million of 2085 million). Over the mk1 captures the same count was
**exactly zero** — with three 1 MiB devices there is nothing up there to fetch.
An mk2 implementation that drops `A[20]` does not degrade gracefully; it plays
the wrong half of the wave memory for two fetches in five. [C] (D1-OP3)

---

## 5. Verified identical

Everything below was checked by driving **both revisions with the same host
command stream** and comparing every response byte for byte: register
read-backs, status bytes, and the output frames themselves. An entry says what
was covered and how far it is proven; an entry that is [C] is one where the
stimulus was broad but not exhaustive.

| id | area | evidence | tag |
|---|---|---|---|
| D1-I1 | Envelope / TVA datapath: all three generator instances, the shared counter, rate classes, ramp and approach recurrences, the overshoot detector, key transitions | 8 slots, random target/rate words, 220 passes with two key changes mid-flight; all three level accumulators read back every fourth pass | P |
| D1-I2 | Phase accumulator, wave address generator, loop and ping-pong arithmetic, delta-PCM reconstruction, block exponents, the three-tap interpolator | 8 slots, random pitch/loop/end addresses over a patterned wave memory, 200 passes; play address, reconstruction accumulator, phase word and nibble latch read back every fourth pass | P |
| D1-I3 | Amplitude multiplies, pan legs, effect sends, stereo accumulation, the injection points of the effect returns | 20 voices, 300 passes, every emitted frame compared | P |
| D1-I4 | Output stage: the whole `DACCFG` decode — offset table, dither select, DAC width, truncation mask, error feedback, frame doubling | **all 256 configuration codes**, 12 frames each, with four voices sounding | P |
| D1-I5 | Effect engine: delay-memory codec, rotation-counter addressing, per-slot-time transaction schedule, all-pass and damping recurrences, modulated taps | effect engine live with 20 voices for 300 passes; every frame plus the effect state words compared | P |
| D1-I6 | Interrupt logic: the per-voice interrupt condition, the sticky bit, `IRQSLOT`, and the differing side effects of the two status offsets | 6 voices crossing their end addresses, 240 passes, both status offsets read every pass; 476 of the 480 status reads returned a live interrupt, with `IRQSLOT` taking every one of the six slot numbers, so the comparison is not vacuous | P |
| D1-I7 | Power-up: reset state of every host-readable word, and the first-pass write-back suppressions | every readable word of all 32 slots over the first three passes, from a blank window and from a fully loaded one | P |
| D1-I8 | Service-pass schedule: 25 chip clocks per slot-time, `N+1` slot-times per pass, frame doubling from `DACCFG[6]` | 6 slot counts (1, 2, 4, 24, 28, 32) × 4 configuration codes; frame counts and frame values compared | P |
| D1-I9 | Whole engine at the mk2 operating point | 28 slots, effect engine live, 600 passes, key changes mid-flight, every frame compared | P |
| D1-I10 | Host register window: address decode, the shared write latch and read-back latch, the paged slot window, the scrambled 20-bit word order, the key-enable commit protocol, the wave probe port | every experiment above reaches the emulator only through this window; a decode difference would have shown up in all of them | C |
| D1-I11 | Wave memory decode outside bank 0 | `quirks.md` Q31–Q33 hold unchanged: banks 1 and 2 alias at 1 MiB and banks 3–7 read `0x00` on both revisions, over 970 addresses spanning all eight bank codes plus 608 narrow-mode addresses | P |

Two honest caveats about this table:

* **D1-I3, D1-I5 and D1-I9 were run with the filter in its transparent
  configuration.** They have to be: with the filter overdriven, §3 makes the
  two revisions differ *by design*, and the comparison would be meaningless.
  What they establish is that the mixer, the effect engine and the output
  stage introduce **no second, independent** width difference — not that the
  filter agrees, which §3 says it does not.
* **D1-I10 is [C], not [P].** No experiment isolates the register window on
  its own; the claim rests on every other experiment having reached the emulator
  through it and got the expected answer.

Areas deliberately **not** covered by this document, because they are not part
of the ASIC: the host CPU's memory map (the window sits at a different place
in the mk2 instrument's address space, and aliases over a wider region there),
the front panel, the sub-processor, and the contents of the wave memory.

---

## 6. Claim ledger

| id | claim | tag |
|----|-------|-----|
| D1-W1 | mk2 filter: no operand reduced to 20 bits at any multiplier or adder input | P |
| D1-W2 | mk1 filter still reduces, from the identical stimulus — the delta is real and directional | P |
| D1-W3 | mk2 filter state accumulates across passes at full width; the mk1 folds it back every pass | P |
| D1-W4 | a host-written filter state enters the mk2 as a non-negative 20-bit integer | P |
| D1-W5 | `XIN` is reduced with `sx20` before the difference node on both revisions | P |
| D1-W6 | the filter output, and the host read-back, are reduced to 20 bits on both revisions | P |
| D1-W7 | mutation: each revision's width model rejects the other revision's device | P |
| D1-W8 | the inactive-slot clear wipes the mk2 state over its whole width | P |
| §3.5 | the mk2 state is 32 bits wide, two's complement | C — matches everywhere it has been driven; narrower widths are indistinguishable over every stimulus tried |
| §3.5 | the exact width at which the mk2 state wraps | **O** — nothing reaches it |
| D1-A1 | mk2 bank 0 is a 2 MiB device indexed by `A[20:0]`; mk1 bank 0 is 1 MiB and drops `A[20]` | P |
| D1-A2 | banks 1 and 2 are 1 MiB on both revisions and drop `A[20]` | P |
| D1-A3 | banks 3–7 read `0x00` on both revisions | P |
| D1-A4 | with `SLOTCFG[5] = 0` the decode is bit-identical between the revisions | P |
| D1-A5 | address bits above the bank field are ignored on both revisions | P |
| D1-A6 | mutation: the bank-0 extent applied to the wrong revision is rejected | P |
| D1-I1…I9, I11 | the areas of §5 tagged P | P |
| D1-I10 | host register window unchanged | C — not isolated; carried by every other experiment |
| D1-OP1 | the `DACCFG` / `SLOTCFG` values each firmware writes, and that each is written once | P |
| D1-OP2 | neither firmware's operating envelope reaches the §3 divergence region | C — sampled over 768 million voice-slot services, not exhaustive |
| D1-OP3 | 41 % of mk2 wave fetches use `A[20] = 1` in bank 0; 0 % on the mk1 | C — three programme sources, not a survey of the wave set |
| §2 | engine clock frequencies, and every rate derived from them | C — inferred from the frame rate and the pass period of `quirks.md` Q19 |

### Verification method

Both revisions were driven through nothing but the 64-byte host register
window, the wave-memory devices, and the service-pass clock; the bus adapter
between the two carries no arithmetic of its own. Only externally observable
words were compared: register read-backs through the window, the byte at the
wave probe port, and the frames at the output pins.

Every claim in the table was checked in **both** revisions from the same
stimulus, so each delta is proved to exist *and* proved to run in the stated
direction. The width claims and the bank claim are additionally
mutation-checked: a model with the delta inverted — the mk1's reduction
applied to the mk2, the mk2's bank extent applied to the mk1 — is rejected on
every stimulus, so the tests discriminate rather than passing vacuously.

The captured operating-point figures of §2, §3.6 and §4.5 come from watching
each instrument's own firmware run in the emulator: the host bus for the
register writes, the register window for the filter-state read-backs, and the
wave-memory address lines for the fetch statistics.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# C10 — Delay / reverb / chorus datapath

Behavioural specification of the SC-55 mk1 PCM ASIC's **effect engine**: the
16384-word external delay memory, its block-floating-point codec, the
addressing arithmetic that couples every delay tap to the chip's free-running
rotation counter, the per-slot-time schedule of memory transactions, the
all-pass / comb / damping recurrences built on them, the modulated taps and
their interpolation, and the reset state of the whole block.

The engine's boundary is fixed by math-mixer.md §5.4 and is not re-specified
here: two `s20.0` input samples arrive in `RF20[29][0]` and `RF20[29][1]`
before the engine runs, six node values leave it, and math-mixer.md §4.3 turns
those into twelve products at six fixed scan positions. This chunk documents
everything between those two interfaces.

Confidence tags, as in regmap.md and quirks.md:

| tag | meaning |
| --- | --- |
| `[P]` | proven: reproduced bit-exactly against observations of the datapath captured from the emulator |
| `[C]` | correlated: follows structurally from a `[P]` claim, but the stated operating point was not reached by the corpus |
| `[O]` | open: the observation that would settle it is named with the claim |

---

## 1. Position in the service pass

The chip runs one **service pass** per sample-tick. A pass is `N + 1`
slot-times: one extra slot-time followed by `N` voice slot-times
(math-mixer.md §8). The effect engine occupies **one memory transaction group
per slot-time**, keyed by the same scan-position index `p` that keys the
return taps:

```
    p(slot) = 31            if slot == N-1
            = slot + 1      otherwise
```

Work in the extra slot-time:

1. the output stage (math-mixer.md §7);
2. the rotation counter advances (§4.1);
3. the modulation depth pair is recomputed from the modulation phase word
   (§7.2);
4. the bus-1 intake one-pole (§8), the engine's swept-coefficient envelope
   (§6.6), and the bus-0 intake one-pole;
5. nothing touches the delay memory.

**1.0 [P]** Every item of that list completes before scan position 1: the
schedule of §5 consumes the *new* rotation counter, the *new* depth pair, the
*new* input nodes and the *new* swept coefficient, all produced in the same
pass. **[C]** for the relative order of items 2, 3 and 4 among themselves —
they share no operand and no result, so no observation distinguishes them.
The order *within* item 4 is bus 1, then the envelope, then bus 0
(math-mixer.md §5.2.5).

Work at scan position `p`, for `p = 1 … 23` and `p = 31`: the transaction group
of §5. Positions 24 … 30 are idle in every respect.

**1.1 [P]** The engine's own schedule is driven by `p`, not by voice state. No
part of §5 is conditioned on key state, on a voice being active, or on the
send buses being non-zero.

**1.2 [C]** The mk1 firmware runs `N = 24`, so `p` takes the values `1 … 23`
and `31` and every position of §5 is reached exactly once per pass; the mk2
firmware runs `N = 28`, so `p` takes `1 … 27` and `31`. Positions 24 … 27,
idle in every respect, are therefore reached on the mk2 and not on the mk1,
with no observable difference. At a shorter scan the positions above `N` are
never reached: their delay-memory transactions do not happen and the
corresponding return taps are silently dropped (math-mixer.md §4.3.4). `N` has
now been varied over 1, 2, 4, 24, 28 and 32 on both revisions
(`mk2-deltas.md` §5, D1-I8); the truncated schedule remains `[C]` because
those runs compared the two revisions with each other rather than against a
schedule model.

**1.3 [P]** At `N ≥ 29` the voice scan services slot 28 (and at `N ≥ 30`
slot 29) as an ordinary voice, which overwrites the working registers of §4.4
and the base pointers with envelope and address-generator results. The engine
is destroyed, not merely detuned (quirks.md Q21).

**1.4 [P]** Peak delay-memory traffic is **three accesses in one slot-time**
(`p = 3, 4, 6, 11, 16, 20`); the pass totals **28 reads and 13 writes**.

---

## 2. Arithmetic primitives

Identical to math-mixer.md §2; restated so this chunk stands alone.

```
    ADD(a, b, c) = ⟨a⟩ + ⟨b⟩ + c              c ∈ {0,1}, result 21 bits
    MUL(v, k)    = ⟨v⟩ · s8(k)                exact, 28 bits
    x >> n       = floor(x / 2^n)             arithmetic
```

`⟨x⟩` reinterprets the low 20 bits of `x` as `s20.0`. There is no saturation
anywhere in this block: every register write-back is modulo 2^20 with
two's-complement wrap at ±2^19. [P]

**2.1** Two rounding idioms, not interchangeable (math-mixer.md §2.4):

* *carry-round* — `ADD(a, p >> 1, bit(p, 0))`;
* *OR-round* — `ADD(p >> 1, q >> 1, bit(p,0) | bit(q,0))`, one shared carry
  formed as the **OR** of the two dropped bits. Where both would round up only
  one increment is applied.

**2.2** **Negation.** The engine subtracts by feeding the adder the bitwise
complement of the low 20 bits of the subtrahend with carry-in 1:

```
    SUB(a, b) = ADD(a, b XOR 0xFFFFF, 1)
```

This is exact two's-complement negation modulo 2^20 and consumes the adder's
only carry input, so a subtraction can never also carry a rounding bit. [P]

**2.3** Every coefficient in this chunk is a **signed 8-bit** value taken from
one half of a 16-bit register word, and every product is post-shifted so that
the effective gain is `s8(byte) / 64`. The coefficient range is therefore
`[-2, +1.984]` in steps of `1/64`; a magnitude of 64 is unity gain and
magnitudes above 64 are reachable and unstable. [P]

**2.4** **Register widths.** The 20-bit register file is written with the
adder's untruncated 21-bit result. Every consumer re-interprets the low 20
bits (`⟨·⟩`), and the delay-memory encoder (§3.2) looks only at bits 19:0, so
the extra bit is not observable. [P]

---

## 3. The delay memory

**3.0 Geometry.** One external memory of **16384 words × 16 bits**, private to
the engine. The host has no path to it: it is neither in the paged register
window nor behind the wave-ROM probe port. Its only address source is §4. [P]

At the mk1 firmware's 32000 sample-ticks per second one lap of the memory is
**16384 ticks = 512.0 ms**. [P] At the mk2 firmware's 33103.448 sample-ticks
per second the same lap is **494.93 ms**. The memory is 16384 × 16 bit on both
revisions and the codec is bit-identical (`mk2-deltas.md` §5, D1-I5).

### 3.1 Word format

```
    bit  15 14 | 13                                     0
         SCALE | MANTISSA (two's complement, s14.0)
```

**3.1.1 [P]** `SCALE` is a 2-bit binary exponent applied as a **left shift of
two bits per count**: the value a word represents is
`sx14(MANTISSA) · 2^(2·SCALE)`. The four scales therefore cover shifts of 0,
2, 4 and 6 places, and the representable range is exactly `s20.0`
(`-524288 … +524224`).

### 3.2 Encoder (write)

```
    pack(v):                                  v is a datapath word, bits 19:0
        top = (v >> 13) AND 0x7F
        if top AND 0x40:  top = top XOR 0x7F          fold for sign
        SCALE = 3 if top ≥ 16
                2 if top ≥ 4
                1 if top ≥ 1
                0 otherwise
        MANTISSA = (v >> (2·SCALE)) AND 0x3FFF
        word = MANTISSA OR (SCALE << 14)
```

**3.2.1 [P]** Exact for all 2^20 input values. The scale is chosen from bits
19:13 alone, folded by `XOR 0x7F` when the value is negative, so the selection
is symmetric about zero and depends on nothing else.

**3.2.2 [P]** The mantissa is a **truncation, not a rounding**: the low
`2·SCALE` bits are discarded toward −∞ (they are simply not stored). A word of
magnitude below 2^13 is stored exactly; above 2^19-ish the bottom **six** bits
are lost. Precision as a function of magnitude:

| `|v|` range | `SCALE` | bits lost |
| --- | --- | --- |
| `< 2^13` | 0 | none |
| `2^13 … 2^15 - 1` | 1 | 2 |
| `2^15 … 2^17 - 1` | 2 | 4 |
| `≥ 2^17` | 3 | 6 |

**3.2.3 [P]** Round trip: `unpack(pack(v)) == v` with the low `2·SCALE` bits
cleared, for every one of the 2^20 values. There is no encoder saturation and
no encoder overflow — a value that needs more than 14 significant bits loses
LSBs, never MSBs.

### 3.3 Decoder (read), and its asymmetric second form

```
    unpack(word, g):                          g ∈ {0, 1}
        m  = word AND 0x3FFF
        sh = (word >> 14) AND 3
        return (m << 18) >> (18 - 2·sh + g)   arithmetic shift, m at bits 31:18
```

**3.3.1 [P]** With `g = 0` this is the plain decode of §3.1.1: the mantissa is
sign-extended from bit 13 and shifted left by `2·SCALE`.

**3.3.2 [P]** With `g = 1` the decode is shifted **one place further right** —
a half-gain read. It is not a separate stored value: **the same memory word is
decoded twice, at two different gains, in the same slot-time.** An
implementation that reads once and halves the result afterwards is wrong at
`SCALE = 0`, because the half-gain path shifts the *mantissa* and therefore
floors:

```
    g = 1, SCALE = 0:  result = floor(sx14(m) / 2)      one LSB lost
    g = 1, SCALE ≥ 1:  result = sx14(m) · 2^(2·SCALE-1) exact
```

**3.3.3 [P]** The half-gain read is used **only** by the four diffuser stages
(§6.1), and always paired with a plain read of the same address. Every other
read in the schedule is plain.

**3.3.4** Precision is therefore lost in exactly two places in the whole
engine: the encoder's `2·SCALE` truncated LSBs (§3.2.2) and the `SCALE = 0`
half-gain read's single truncated LSB. Nothing else in this block discards a
bit without a rounding carry.

**3.3.5** The delay-memory codec was re-checked on the mk2 and is bit-identical
(`mk2-deltas.md` §5, D1-I5).

### 3.4 Power-up

**3.4.1 [P]** Every one of the 16384 words reads `0x0000` before the first
service pass, which decodes to zero at both gains. An implementation that
clears the memory at reset is consistent with every observation available.

**3.4.2 [O]** Whether the physical part clears the memory or merely powers up
with indeterminate contents is not established from the host side; nothing
zeroes it during the firmware's initialisation sequence, so a part that
powered up with garbage would ring for up to 512 ms and then be overwritten
lap by lap. The observation that would settle it is a decap or a cold-start
capture of the analogue output before the firmware enables the output stage.

---

## 4. Addressing

### 4.1 The rotation counter

One free-running **14-bit down counter**, `ROT`, shared with the envelope rate
divider (quirks.md Q44 — envelope phase and delay phase cannot be given
separate counters without drifting the reverb).

**4.1.1 [P]** `ROT` decrements by one at the start of every service pass and
wraps `0x0000 → 0x3FFF`. One decrement per pass, never more, at any scan
length.

**4.1.2 [P]** On the **first** pass after reset only, `ROT` is loaded from the
modulation phase word `RF16[31][8]` (regmap.md slot 31 `R[0x30]`) and then
decremented; on every later pass it only decrements. This resolves regmap.md
§4's `[O]` on the counter's initial value: the emulator sources it
there (quirks.md Q67 records seed `0x1000 → 0x0FFF` and `0xA000 → 0x1FFF`,
the load taking 14 bits).

### 4.2 Base pointers and the address sum

**4.2.1 [P]** Every delay-memory access forms its address as

```
    A(B)      = (B + ROT)     mod 16384
    A_lead(B) = (B + ROT + 1) mod 16384
```

where `B` is a 16-bit **base pointer** register. Only the low 14 bits of the
sum matter; the upper bits of `B` are discarded, so a base pointer is
effectively `u14`.

**4.2.2 [P]** Because `ROT` decrements once per pass, a base pointer is not a
memory address but a **fixed lag in a single shared circular buffer**. A word
written through base `Bw` at pass `n` is read through base `Br` at pass
`n + ((Br - Bw) mod 16384)`, and by no other pass:

```
    delay(Bw → Br) = (Br - Bw) mod 16384   sample-ticks
```

Two different base pointers never collide; the same base pointer used for a
read and a write in the same pass gives a lag of a full lap (16384 ticks),
with the read taking the previous lap's content because the read precedes the
write in the schedule.

**4.2.3** Consequences an implementer must reproduce:

* delay lengths are **differences of base pointers**, not the pointers
  themselves;
* a signal is passed from one stage to the next by writing it at one base and
  reading it at a larger base — the whole engine is one chain around the
  buffer, and inserting or moving a base changes every downstream lag;
* the total of all lags around the buffer is exactly 16384 ticks.

**4.2.4 [P]** Base pointers live in the 16-bit files of slots 28 and 29:
`RF16[28][0…11]` (twelve) and `RF16[29][0…9]` (ten). Two more,
`RF16[29][10]` and `RF16[29][11]`, are **written by the device** every pass
(§7.1) and are the modulated taps.

### 4.3 Register index ↔ host offset

The host aperture is regmap.md's. For reference, the index used throughout
this chunk maps to the paged offsets as:

| `RF16` index | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| offset | `0x10` | `0x12` | `0x14` | `0x16` | `0x18` | `0x1A` | `0x1C` | `0x1E` | `0x30` | `0x32` | `0x34` | `0x36` |

| `RF20` index | 0 | 1 | 2 | 3 | 4 | 5 |
| --- | --- | --- | --- | --- | --- | --- |
| offset | `0x0C` | `0x2C` | `0x08` | `0x28` | `0x04` | `0x24` |

### 4.4 Working registers

The 20-bit files of slots 28 and 29 are the engine's own pipeline registers.
They are host-readable through the paged window but are rewritten several
times per pass; a host read returns whatever the schedule left there.

| register | role |
| --- | --- |
| `RF20[29][0]` | bus-0 input node (§8) — reverb input |
| `RF20[29][1]` | bus-1 input node (§8) — chorus input |
| `RF20[29][2]` | left damping one-pole state (§6.3) |
| `RF20[29][3]` | right damping one-pole state (§6.3) |
| `RF20[29][4]` | diffuser stage-1 delay node, then right tank all-pass node |
| `RF20[29][5]` | diffuser stage-2 delay node, then left tank all-pass output, then modulated tap 0 |
| `RF20[28][0]` | diffuser stage-3 delay node, then right tank all-pass output |
| `RF20[28][1]` | diffuser stage-4 delay node, then left tank all-pass node, then modulated tap 1 |
| `RF20[28][2]` | left tank all-pass A state, then the right output tap sum |
| `RF20[28][3]` | left tank signal, then scratch for the right tap sum |
| `RF20[28][4]` | right tank all-pass A state |
| `RF20[28][5]` | right tank signal, then the left output tap sum |

**4.4.1 [P]** Each of these registers is reused for two or three unrelated
signals within one pass. The reuse is observable: a host read between two
scan positions returns the current occupant, not a stable node value.

---

## 5. The transaction schedule

One line per scan position. `RD(B)` is a plain read at `A(B)`, `RDH(B)` the
half-gain read at the same address, `WR(B, x)` a write of `x` at `A(B)`, and
`RD⁺(B)` a plain read at `A_lead(B)`. Order within a line is the order in
which the memory is accessed. [P] — every access, its address and its data
reproduced bit-exactly for every pass of the corpus.

| `p` | delay-memory accesses | stage (§6) |
| --- | --- | --- |
| 1 | `RDH(B28[1])`, `RD(B28[1])` | diffuser 1 |
| 2 | `RDH(B28[2])`, `RD(B28[2])` | diffuser 2 |
| 3 | `RDH(B28[3])`, `RD(B28[3])`, `RD(B28[5])` | diffuser 3; load left tank all-pass A |
| 4 | `RDH(B28[4])`, `RD(B28[4])`, `RD(B29[1])` | diffuser 4; load right tank all-pass A |
| 5 | `RD(B29[0])`, `WR(B28[0])` | left damping one-pole; store diffuser 1 node |
| 6 | `RD(B29[8])`, `WR(B28[1])`, `WR(B28[2])` | right damping one-pole; store diffuser 2, 3 nodes |
| 7 | `WR(B28[3])` | recirculation split; store diffuser 4 node |
| 8 | `RD(B28[9])` | left tank all-pass A; load left all-pass B |
| 9 | `RD(B29[5])` | right tank all-pass A; load right all-pass B |
| 10 | `RD(B28[8])`, `WR(B28[4])` | left tank all-pass B; store left tank signal |
| 11 | `RD(B29[4])`, `WR(B28[5])`, `WR(B29[0])` | right tank all-pass B; store left all-pass A, right tank signal |
| 12 | `RD(B28[6])` | left output tap 1 |
| 13 | `RD(B28[10])`, `RD(B29[2])` | left output taps 2, 4 |
| 14 | `RD(B29[6])`, `RD(B28[7])` | left output tap 3; right output tap 1 |
| 15 | `RD(B28[11])`, `RD(B29[3])` | right output taps 2, 4 |
| 16 | `RD(B29[7])`, `WR(B29[1])`, `WR(B28[8])` | right output tap 3; store right all-pass A, left all-pass B node |
| 17 | `RD⁺(MT0)`, `WR(B28[9])` | return tap; lead sample of modulated tap 0 |
| 18 | `RD⁺(MT1)` | return tap; lead sample of modulated tap 1 |
| 19 | `RD(MT0)`, `WR(B29[4])` | modulated tap 0 interpolation |
| 20 | `RD(MT1)`, `WR(B29[5])`, `WR(B29[9])` | modulated tap 1 interpolation; store chorus input |
| 21 | — | return tap |
| 22 | — | return tap |
| 23 | — | return tap |
| 24 … 30 | — | idle |
| 31 | — | return tap; modulation sweep step |

`B28[i]` abbreviates `RF16[28][i]`, `B29[i]` `RF16[29][i]`, `MT0`
`RF16[29][10]` and `MT1` `RF16[29][11]`.

**5.1 [P]** The six positions that carry a return tap into the mixer are
`p = 17, 18, 21, 22, 23, 31`, matching math-mixer.md §4.3.1 exactly. Their
node sources are:

| `p` | node handed to the mixer | coefficient word |
| --- | --- | --- |
| 17 | `RF20[28][5]` — left reverb tap sum | `RF16[30][2]` |
| 18 | `RF20[28][2]` — right reverb tap sum | `RF16[30][3]` |
| 21 | `RF20[29][5]` — modulated tap 0 | `RF16[31][2]` |
| 22 | `RF20[29][5]` — modulated tap 0 | `RF16[31][3]` |
| 23 | `RF20[28][1]` — modulated tap 1 | `RF16[31][4]` |
| 31 | `RF20[28][1]` — modulated tap 1 | `RF16[31][5]` |

**5.1.1 [P]** Positions 21 and 22 read the **same** node, as do 23 and 31.
The two chorus taps therefore reach the mixer through two coefficient words
each: one pair feeds the stereo mix, the other the send buses.

**5.1.2 [C]** The node value is sampled at the scan position, and the
schedule leaves it undisturbed from the position that produces it until the
position that consumes it. The corpus never wrote a base pointer mid-pass, so
"undisturbed" was not tested against a hostile host.

---

## 6. Stage equations

Signal flow, in one sentence per path: the bus-0 input runs through four
all-pass diffusers into a pair of recirculating tanks whose sum of eight taps
becomes the two reverb returns; the bus-1 input is written straight into the
buffer and read back through two swept, linearly interpolated taps that become
the two chorus returns.

### 6.1 Diffuser — four all-pass stages, `p = 1 … 4`

Stages 1 – 3 share the coefficient word `KD_A = RF16[30][4]`; stage 4 uses
`KD_B = RF16[30][5]`. With `u` the stage input, `B` its read base and `Bz` the
base its node is stored at:

```
    s_h = RDH(B)                                     half-gain read
    s   = RD(B)                                      plain read, same address
    f   = (KD AND 0x30) ≠ 0 ? s_h : 0
    z   = SUB(u, f)                                  the stage node
    m   = MUL(z, s8(KD AND 0xFF)) >> 5
    y   = ADD(m >> 1, s, bit(m, 0))                  the stage output
    later in the pass:  WR(Bz, z)
```

**6.1.1 [P]** Stage 1 alone applies an input gain, and it is the engine's
**only** scaling of the bus-0 signal:

```
    u₁ = MUL(RF20[29][0], s8(KD_A >> 8)) >> 6
```

Note the single `>> 6` — no rounding carry, a plain truncation, unlike every
other `/64` gain in the block, which is `>> 5` followed by a carry-rounded
`>> 1`. Stages 2, 3 and 4 take the previous stage's `y` as `u` with no gain.
**[C]** that `KD_B[15:8]` is read by nothing: the corpus held it at `0x00`
throughout, so an unnoticed use of it would have been invisible. Every other
"unused" byte named in this chunk — `RF16[30][9][7:0]` and the low bytes of
the depth pair — was non-zero in the corpus and is `[P]` unread.

**6.1.2 [P]** `f` is the half-gain decode of the same word `s` is decoded
from. With the low coefficient byte at its observed value 0x20 the stage is an
exact Schroeder all-pass of coefficient `a = -1/2`:

```
    z[n] = u[n] - z[n-N]/2
    y[n] = z[n]/2 + z[n-N]
```

with `N = delay(Bz → B)` from §4.2.2. The half-gain read is how the chip forms
`a·z[n-N]` for `a = -1/2` without spending a multiply.

**6.1.3 [P]** The feed-forward term is gated by **bits [5:4] of the whole
coefficient word**, which lie inside the low coefficient byte. The gate is
therefore *not* independently programmable: it is asserted exactly when the
all-pass coefficient byte has bit 4 or bit 5 set, i.e. for
`s8(lo) ∈ [16,63] ∪ [-64,-17] ∪ …`. The nominal 0x20 satisfies it. [C] for
the disabled path: the corpus never cleared those bits, in which case `z = u`
and the stage degenerates to `y = (lo/64)·u + z[n-N]`, a plain FIR comb.

**6.1.4** Stage nodes and read bases:

| stage | `u` | read base `B` | node stored at `Bz` (position) |
| --- | --- | --- | --- |
| 1 | gained bus-0 node | `B28[1]` | `RF20[29][4]` → `B28[0]` (p=5) |
| 2 | stage 1 `y` | `B28[2]` | `RF20[29][5]` → `B28[1]` (p=6) |
| 3 | stage 2 `y` | `B28[3]` | `RF20[28][0]` → `B28[2]` (p=6) |
| 4 | stage 3 `y` | `B28[4]` | `RF20[28][1]` → `B28[3]` (p=7) |

### 6.2 Recirculation split, `p = 7`

```
    x  = RF20[28][3]                                 diffuser 4 output
    g  = s8(RF16[30][9] >> 8)                        the swept coefficient
    mL = MUL(RF20[29][2], g) >> 5
    mR = MUL(RF20[29][3], g) >> 5
    RF20[28][3] = ADD(x, mL >> 1, bit(mL, 0))        left tank input
    RF20[28][5] = ADD(x, mR >> 1, bit(mR, 0))        right tank input
```

**6.2.1 [P]** Both tanks are fed the **same** diffuser output; only the
recirculation term differs. Each tank's recirculation comes from its own loop,
so the two tanks do not cross-feed.

**6.2.2 [P]** Only the **high** byte of `RF16[30][9]` reaches the datapath, in
both products; the low byte is never read. The gain is `g / 64`, and
`RF16[30][9]` is an envelope output (§6.6), so the reverb feedback is swept,
not static.

### 6.3 Damping one-pole, `p = 5` and `p = 6`

```
    K = RF16[30][7]  (left, p=5)   /  RF16[30][8]  (right, p=6)
    s = RD(B29[0])   (left)        /  RD(B29[8])   (right)
    F = MUL(state, s8(K >> 8))  >> 5
    G = MUL(s,     s8(K AND 0xFF)) >> 5
    state = ADD(F >> 1, G >> 1, bit(F,0) OR bit(G,0))
```

with `state` = `RF20[29][2]` (left) or `RF20[29][3]` (right).

**6.3.1 [P]** Exact for both. Note the OR-round of §2.1 — this is the same
one-pole structure, arithmetic and rounding as the intake filter of §8, with
independent pole and input gain:

```
    state[n] = α·state[n-1] + β·s[n]
    α = s8(K >> 8) / 64        β = s8(K AND 0xFF) / 64
```

**6.3.2 [P]** `β` may be negative, and at the observed operating point it is:
the damping filter inverts. Its DC gain is `β / (1 - α)`, and that product
with §6.2's `g/64` is the per-lap loop gain of the tank.

**6.3.3 [C]** `|α| ≥ 1` (coefficient magnitude ≥ 64) makes the section
unstable; combined with §2's absence of saturation it runs away into the
20-bit wrap rather than clipping. Not exercised.

### 6.4 Tank all-pass sections, `p = 8 … 11`

Both tanks run two all-pass sections in series. All four share one coefficient
word `KT = RF16[30][6]`.

Section A (`p = 8` left, `p = 9` right) — the delayed term arrives as a
register loaded at `p = 3` / `p = 4`, the direct term is the tank input:

```
    d  = RF20[28][2]   (left, loaded RD(B28[5]) at p=3)
       / RF20[28][4]   (right, loaded RD(B29[1]) at p=4)
    x  = RF20[28][3]   (left)  /  RF20[28][5]  (right)
    m1 = MUL(d, s8(KT >> 8)) >> 5
    z  = ADD(x, m1 >> 1, bit(m1, 0))
    RF20[28][3] (left) / RF20[28][5] (right) = z
    m2 = MUL(z, s8(KT AND 0xFF)) >> 5
    d' = ADD(d, m2 >> 1, bit(m2, 0))
    later:  WR(B28[5], d')  (p=11, left)  /  WR(B29[1], d')  (p=16, right)
```

Section B (`p = 10` left, `p = 11` right) — the roles of the two operands are
the other way round: the section's *own* delayed node arrives as a register
loaded at `p = 8` / `p = 9`, and the term read here is the section's input,
i.e. section A's output after the pure delay of §6.4.4:

```
    v  = RF20[28][1]   (left, loaded RD(B28[9]) at p=8)
       / RF20[29][4]   (right, loaded RD(B29[5]) at p=9)
    s  = RD(B28[8])    (left)  /  RD(B29[4])   (right)
    m1 = MUL(v, s8(KT >> 8)) >> 5
    z  = ADD(m1 >> 1, s, bit(m1, 0))
    RF20[28][1] (left) / RF20[29][4] (right) = z
    m2 = MUL(z, s8(KT AND 0xFF)) >> 5
    y  = ADD(m2 >> 1, v, bit(m2, 0))
    later:  WR(B28[8], z) and WR(B28[9], y)      (left,  p=16 / p=17)
            WR(B29[4], z) and WR(B29[5], y)      (right, p=19 / p=20)
```

**6.4.1 [P]** With `KT`'s two bytes negatives of each other — the observed
`hi = -32`, `lo = +32` — each section is an exact Schroeder all-pass of
coefficient `a = hi/64 = -1/2` over the delay `N` implied by its two bases:

```
    z[n] = x[n] + a·z[n-N]
    y[n] = -a·z[n] + z[n-N]
```

**6.4.2 [P]** One coefficient word serves all four sections. There is no way
to give the left and right tanks different all-pass coefficients, only
different delays.

**6.4.3 [C]** With `hi ≠ -lo` the sections are no longer all-pass and the
tanks colour; the corpus held the anti-symmetric pair throughout.

**6.4.4 [P] Loop structure.** Each tank is one recirculating loop containing
two all-pass sections separated and followed by **pure delays**, and closed
through the damping one-pole and the swept gain. Writing `Δ(Bw→Br)` for the
lag of §4.2.2, the loop is

```
    x[n]  = diffuser4_out[n] + (g/64)·damp[n]                     (§6.2)
    z_A[n] = x[n] + a·z_A[n-N_A]                                  N_A = Δ(B_A_in → B_A_out)
    y_A[n] = -a·z_A[n] + z_A[n-N_A]
    w[n]   = y_A[n-N_1]                            pure delay     N_1 = Δ(B_A_out → B_B_in)
    z_B[n] = w[n] + a·z_B[n-N_B]                                  N_B = Δ(B_B_in → B_B_out)
    y_B[n] = -a·z_B[n] + z_B[n-N_B]
    r[n]   = y_B[n-N_2]                            pure delay     N_2 = Δ(B_B_out → B_damp)
    damp[n] = α·damp[n-1] + β·r[n]                                (§6.3)
```

and the loop period is `N_A + N_1 + N_B + N_2` sample-ticks, because the
recirculation closes within one pass. Base assignment:

| | `B_A_in` | `B_A_out` | `B_B_in` | `B_B_out` | `B_damp` |
| --- | --- | --- | --- | --- | --- |
| left | `B28[4]` | `B28[5]` | `B28[8]` | `B28[9]` | `B29[0]` |
| right | `B29[0]` | `B29[1]` | `B29[4]` | `B29[5]` | `B29[8]` |

Note that `B29[0]` is the left loop's damping read **and** the right loop's
all-pass A input write: the two loops are laid end to end in the shared
buffer, so the right tank's storage begins exactly where the left tank's ends.

### 6.5 Output taps, `p = 12 … 16`

```
    L = RD(B28[6]) + RD(B28[10]) + RD(B29[6]) + RD(B29[2])   → RF20[28][5]
    R = RD(B28[7]) + RD(B28[11]) + RD(B29[7]) + RD(B29[3])   → RF20[28][2]
```

**6.5.1 [P]** Eight taps, four per channel, summed with **no coefficient and
no rounding**: every one of the six additions is `ADD(a, b, 0)` at unity gain,
so the tap sum is four times a single tap's amplitude before the return
coefficient scales it. The evaluation order is fixed by the schedule and is
observable only through the 20-bit wrap (math-mixer.md §4.2.3).

**6.5.2 [P]** The exact association of adds to positions is

```
    p=12: L  = RD(B28[6])
    p=13: L  = L + RD(B28[10]) ;  t = RD(B29[2])
    p=14: L  = (RD(B29[6]) + t) + L ;  R = RD(B28[7])
    p=15: R  = R + RD(B28[11]) ;  u = RD(B29[3])
    p=16: R  = (RD(B29[7]) + R) + u
```

`t` and `u` occupy `RF20[28][2]` and `RF20[28][3]` transiently.

**6.5.3 [P]** The eight taps read **four** signals, two taps each: the two
all-pass outputs `y_A` and `y_B` of both tanks (§6.4.4). The left sum takes
the *earlier* tap of each pair and the right sum the *later* one:

| signal | tap into `L` | tap into `R` |
| --- | --- | --- |
| left `y_A` | `B28[6]` | `B28[7]` |
| left `y_B` | `B28[10]` | `B28[11]` |
| right `y_A` | `B29[2]` | `B29[3]` |
| right `y_B` | `B29[6]` | `B29[7]` |

Both returns therefore carry both loops; the stereo image comes from the lag
difference between the two taps of each pair, not from routing.

### 6.6 The swept coefficient

`RF16[30][9]` is not a host-set constant: it is a **level register driven by
an envelope generator** whose command word is `RF16[30][0]`, in the
`TARGET`/`RATE` layout of regmap.md §3.7 and with the update law of
math-envelope.md.

**6.6.1 [P]** The generator runs once per pass, in the extra slot-time, and
its `active` input is `RF16[31][7][5]` — a bit the device forces set at the
end of every pass, so from the third pass after reset the envelope is
permanently in its active (rate-divided) mode.

**6.6.2 [P]** The rate divider is gated by `ROT` (quirks.md Q43, Q44), the
same counter that generates the delay addresses. Reverb feedback sweeps and
delay-line phase are locked.

**6.6.3 [P]** The level register is masked to 15 bits on entry and only bits
[14:8] reach §6.2, as `g = s8(RF16[30][9] >> 8)`. `g` is therefore always
non-negative in normal operation and covers `0 … 127`, i.e. a feedback gain of
`0 … 1.984`. Values at or above 64 make the tank diverge; the firmware's
observed `TARGET` keeps `g` below that.

### 6.7 Modulated taps, `p = 17 … 20`

Each of the two chorus taps reads the buffer **twice at adjacent addresses**
and interpolates linearly between them.

```
    tap 0:  lead = RD⁺(MT0)   at p=17,  s = RD(MT0)   at p=19,  c = MIX0
    tap 1:  lead = RD⁺(MT1)   at p=18,  s = RD(MT1)   at p=20,  c = MIX1

    a  = s8(c >> 8)
    m1 = MUL(s,    a) >> 5
    m2 = MUL(lead, a) >> 5
    t  = SUB(s, m1 >> 1)                        s - (a/64)·s
    y  = ADD(t, m2 >> 1, bit(m2, 0))            + (a/64)·lead
```

**6.7.1 [P]** `y = s + (a/64)·(lead - s)` — linear interpolation with fraction
`a/64` between the sample at lag `delay(B29[9] → MT)` and the sample one tick
older. The two products are formed from the **high** byte of the depth word
only; the low byte is never read.

**6.7.2 [P]** The subtraction consumes the adder's carry (§2.2), so the `-a·s`
term is **truncated** while the `+a·lead` term is carry-rounded. The
interpolator is asymmetric by one LSB and must be reproduced that way.

**6.7.3 [P]** The lead read is issued **two scan positions before** the main
read (`p = 17` → `p = 19`, `p = 18` → `p = 20`). The writes that fall between
them — `WR(B28[9])` at `p = 17` and `WR(B29[4])` at `p = 19` — land far from
the sweep's address range, and the chorus input write `WR(B29[9])` is placed
at `p = 20` *after* the last tap read, so no read of an interpolation pair can
straddle a write to the same cell. Moving any of those three writes earlier in
the schedule would corrupt one of the pairs.

**6.7.4 [P]** Tap 0's result lands in `RF20[29][5]`, tap 1's in
`RF20[28][1]`; §5.1 routes them to the returns.

### 6.8 Chorus input

**6.8.1 [P]** At `p = 20` the bus-1 input node is written into the buffer
unfiltered and ungained: `WR(B29[9], RF20[29][1])`. There is no diffusion, no
feedback path inside the engine and no damping on the chorus line — the only
chorus feedback available is through a return tap's send-bus byte
(math-mixer.md §5.3).

**6.9 [P]** The whole of §6, together with the rotation-counter addressing of
§4 and the per-slot-time transaction schedule of §5 — the all-pass and damping
recurrences and the modulated taps included — was re-checked on the mk2 and is
bit-identical (`mk2-deltas.md` §5, D1-I5).

---

## 7. The modulation generator

### 7.1 Sweep and tap bases

The sweep itself is the auxiliary address generator of math-pitch.md §S12 and
is not re-specified here. What matters to this chunk:

**7.1.1 [P]** Once per pass, at `p = 31`, the generator takes **one** step of
the voice address engine on slot 31's `SPTR` / `SLOOP` / `SSTOP` /
`VCFG` / `PHASE`, with no wave fetch, and then writes the two modulated tap
bases:

```
    RF16[29][10] = (SSTOP31 - (SPTR31 - SLOOP31)) mod 2^16     = MT0
    RF16[29][11] =  SPTR31                        mod 2^16     = MT1
```

**7.1.2 [P]** The two bases move in **opposite** directions by construction:
`MT1` follows the sweep, `MT0` is its reflection about `SSTOP31 + SLOOP31`.
They sweep the same interval of lags, in antiphase.

**7.1.3 [P]** The bases written at `p = 31` of pass `n` are the ones used by
the reads at `p = 17 … 20` of pass `n + 1`. The modulation is one pass behind
the sweep.

**7.1.4 [P]** The waveform is the address engine's, so with `LOOPMODE = 1` it
is a **linear triangle** between `SLOOP31` and `SSTOP31`, each turning point
held one extra step (math-pitch.md §S7.3). The sweep advances by at most one
address per pass regardless of `PITCH`, so the LFO rate is

```
    f_LFO = f_tick · PITCH31 / (2^14 · 2 · (SSTOP31 - SLOOP31))
```

for a full triangle period, saturating at one address per pass when
`PITCH31 ≥ 2^14`.

**7.1.5 [P]** The sweep's phase increment is fetched from `RF16[PSRC][0]`
where `PSRC = RF16[31][7][4:0]` — the same cross-slot pitch source as a voice
(quirks.md Q27). [C] for `PSRC ≠ 31`: the corpus always pointed slot 31 at its
own `PITCH`.

### 7.2 The depth pair

At the start of every pass, before the sweep steps, the device recomputes two
15-bit words from the modulation phase word `P = RF16[31][8]` as it stands at
that moment:

```
    D = (0x4000 - P) mod 2^16
    if P[15]:  MIX0 = P AND 0x7FFF   else:  MIX1 = P AND 0x7FFF
    if D[15]:  MIX1 = D AND 0x7FFF   else:  MIX0 = D AND 0x7FFF
```

with `MIX0 = RF16[31][9]` and `MIX1 = RF16[31][10]`.

**7.2.1 [P]** Exact, including the case where both assignments target the same
register: the second wins and the other register **keeps its previous value
indefinitely**. This happens for `P ∈ [0x4001, 0x7FFF]` (`MIX0` goes stale)
and `P ∈ [0xC001, 0xFFFF]` (`MIX1` goes stale) — quirks.md Q61.

**7.2.2 [P]** In normal operation `P[14]` (the address generator's sticky
end-of-wave latch) is clear, so `P` lies in `[0x0000, 0x3FFF]` or
`[0x8000, 0xBFFF]` and the pair is always coherent:

```
    MIX1 = P AND 0x3FFF                 the fractional sweep position
    MIX0 = 0x4000 - (P AND 0x3FFF)      its complement
```

The sweep direction bit `P[15]` does not change the pair's values, only which
test selects which register.

**7.2.3 [P]** Only bits [14:8] of each word are used, as the interpolation
fraction `a/64` of §6.7 with `a = MIX >> 8`. The pair is therefore two
complementary fractions summing to `63/64` or `64/64`, one per tap. `MIX0`
pairs with `MT0`, `MIX1` with `MT1`: as `MT1` walks forward its fraction rises
0 → 1 while `MT0` walks backward and its fraction falls 1 → 0, so both taps
trace a continuous fractional position through the buffer.

**7.2.4** The modulation **depth** is not a coefficient. It is
`SSTOP31 - SLOOP31`, the sweep's address span, in whole sample-ticks of delay;
`MIX0`/`MIX1` only interpolate within one tick. Depth and rate are therefore
set by slot 31's address triple and `PITCH`, not by any dedicated register.

---

## 8. The intake one-pole

math-mixer.md §5.2 gives the recurrence and proves it; this section gives its
coefficient semantics, which belong to the effect side.

```
    IN_b[n] = α_b·IN_b[n-1] + β_b·BUS_b[n-1]

    α_0 = s8(RF16[30][1] >> 8) / 64      β_0 = s8(RF16[30][1] AND 0xFF) / 64
    α_1 = s8(RF16[31][1] >> 8) / 64      β_1 = s8(RF16[31][1] AND 0xFF) / 64
```

**8.1 [P]** Pole and input gain are independent, both signed, both in steps of
`1/64`. `α = 0` degenerates the section to a plain scaler of `β`, which is how
the mk1 firmware runs it (`0x003F`: `α = 0`, `β = 63/64`); the mk2 firmware's
value was not captured, so that reading is mk1-only. This is a **unity
input scaler and nothing else** at the observed operating point — the engine's
inputs are unfiltered.

**8.2** DC gain is `β / (1 - α)`. A negative `α` gives a high-pass tilt; a
positive one a low-pass tilt with corner
`f_c ≈ f_tick·(1-α)/(2π)` for small `1-α`.

**8.3 [C]** `|α| ≥ 1` is unstable and, with no saturation anywhere (§2), wraps
rather than clips. Not exercised.

**8.4 [P]** The two intakes are evaluated in the order bus 1, then bus 0
(math-mixer.md §5.2.5), with the swept-coefficient envelope of §6.6 between
them. The swept coefficient the schedule uses at `p = 7` is the value produced
by **this** pass's envelope update, not the previous pass's.

**8.5 [P]** The engine's structural asymmetry — bus 0 driving the diffuser and
tanks, bus 1 driving only the modulated taps — identifies **bus 0 as the
reverb send and bus 1 as the chorus send**, resolving math-mixer.md §5.4.2.

---

## 9. Observed operating point

The mk1 firmware programmed one configuration and held it for every pass of
every corpus run; the values below are facts about that configuration, not
about the silicon. Every base pointer, every coefficient and slot 31's address
triple were bit-identical across two independent musical corpora and across
six unrelated MIDI files sampled at two points each.

No equivalent survey exists for the mk2 firmware. §9 is mk1-only; the *engine*
it programs is bit-identical on both revisions (`mk2-deltas.md` §5, D1-I5).

### 9.1 Base pointers, in buffer order

Lag is the delay in sample-ticks from the previous write to this access
(`f_tick = 32000 Hz`).

| base | value | access | lag | ms | carries |
| --- | --- | --- | --- | --- | --- |
| `B28[0]` | 0 | W | — | — | diffuser 1 node |
| `B28[1]` | 926 | R, W | 926 | 28.94 | diffuser 1 delay / diffuser 2 node |
| `B28[2]` | 1307 | R, W | 381 | 11.91 | diffuser 2 delay / diffuser 3 node |
| `B28[3]` | 1419 | R, W | 112 | 3.50 | diffuser 3 delay / diffuser 4 node |
| `B28[4]` | 1420 | R, W | 1 | 0.03 | diffuser 4 delay / left tank input |
| `B28[5]` | 2194 | R, W | 774 | 24.19 | reads left `z_A` delayed (`N_A`) / writes left `y_A` |
| `B28[6]` | 2750 | R | 556 | 17.38 | left `y_A` → `L` |
| `B28[7]` | 3997 | R | 1803 | 56.34 | left `y_A` → `R` |
| `B28[8]` | 4421 | R, W | 2227 | 69.59 | reads left `y_A` (`N_1`) / writes left `z_B` |
| `B28[9]` | 5371 | R, W | 950 | 29.69 | reads left `z_B` delayed (`N_B`) / writes left `y_B` |
| `B28[10]` | 6053 | R | 682 | 21.31 | left `y_B` → `L` |
| `B28[11]` | 7583 | R | 2212 | 69.13 | left `y_B` → `R` |
| `B29[0]` | 8102 | R, W | 2731 | 85.34 | reads left `y_B` (`N_2`, damping) / writes right `z_A` |
| `B29[1]` | 8962 | R, W | 860 | 26.88 | reads right `z_A` delayed (`N_A`) / writes right `y_A` |
| `B29[2]` | 9580 | R | 618 | 19.31 | right `y_A` → `L` |
| `B29[3]` | 10965 | R | 2003 | 62.59 | right `y_A` → `R` |
| `B29[4]` | 11436 | R, W | 2474 | 77.31 | reads right `y_A` (`N_1`) / writes right `z_B` |
| `B29[5]` | 12345 | R, W | 909 | 28.41 | reads right `z_B` delayed (`N_B`) / writes right `y_B` |
| `B29[6]` | 12729 | R | 384 | 12.00 | right `y_B` → `L` |
| `B29[7]` | 14079 | R | 1734 | 54.19 | right `y_B` → `R` |
| `B29[8]` | 14334 | R | 1989 | 62.16 | reads right `y_B` (`N_2`, damping) |
| `B29[9]` | 14336 | W | — | — | chorus input |
| `MT0` | 14817 … 15017 | R, R⁺ | 481 … 681 | 15.03 … 21.28 | chorus tap 0 |
| `MT1` | 14817 … 15017 | R, R⁺ | 481 … 681 | 15.03 … 21.28 | chorus tap 1 |

Derived, in the terms of §6.4.4:

| | `N_A` | `N_1` | `N_B` | `N_2` | loop |
| --- | --- | --- | --- | --- | --- |
| left | 774 | 2227 | 950 | 2731 | 6682 ticks = 208.8 ms |
| right | 860 | 2474 | 909 | 1989 | 6232 ticks = 194.8 ms |

The diffuser chain totals 1420 ticks (44.4 ms) of all-pass delay
(926 + 381 + 112 + 1). The chorus line occupies the 2048 ticks between
`B29[9]` and the wrap back to `B28[0]`, of which the sweep uses 481 … 681.
The two loop lengths share no factor above 2, and the whole 16384-tick lap is
accounted for with none of it unused.

### 9.2 Coefficients

| word | value | interpretation |
| --- | --- | --- |
| `RF16[30][0]` | `0x71BA` | swept-coefficient envelope command: `TARGET = 0x71`, `RATE = 0xBA` |
| `RF16[30][1]` | `0x003F` | bus-0 intake: `α = 0`, `β = 63/64` |
| `RF16[30][2]` | `0x4000` | return `p=17`: mix `+1`, bus `0` |
| `RF16[30][3]` | `0x4000` | return `p=18`: mix `+1`, bus `0` |
| `RF16[30][4]` | `0x0820` | diffuser 1–3: input gain `8/64`, all-pass `a = -1/2`, feed enabled |
| `RF16[30][5]` | `0x0020` | diffuser 4: all-pass `a = -1/2`, feed enabled |
| `RF16[30][6]` | `0xE020` | tank all-pass ×4: `a = -32/64`, `-a = +32/64` |
| `RF16[30][7]` | `0x1FEE` | left damping: `α = 31/64`, `β = -18/64` (DC gain −0.545) |
| `RF16[30][8]` | `0x1FEE` | right damping: identical |
| `RF16[30][9]` | `0x3880` | swept coefficient at its target: `g = 56/64 = 0.875` |
| `RF16[31][1]` | `0x003F` | bus-1 intake: `α = 0`, `β = 63/64` |
| `RF16[31][2]` | `0x4000` | return `p=21`: mix `+1`, bus `0` |
| `RF16[31][3]` | `0x0004` | return `p=22`: mix `0`, bus 1 `4/64` — the chorus's only feedback |
| `RF16[31][4]` | `0x0000` | return `p=23`: silent |
| `RF16[31][5]` | `0x4000` | return `p=31`: mix `+1`, bus `0` |
| `RF16[31][7]` | `0x007F` | sweep `VCFG`: `PSRC = 31`, `RUN`, `LOOPMODE = 1`, `DIR = 0` |
| `RF16[31][0]` | `0x0047` | sweep `PITCH = 71` |
| slot 31 `SLOOP`/`SSTOP` | 14817 / 15017 | 200-tick sweep span = 6.25 ms of delay modulation |

Derived: per-lap tank gain `0.875 × (-0.545) = -0.477` (−6.4 dB), giving an
RT60 near 2.0 s on the left loop. LFO period
`2 × 200 × 2^14 / 71 = 92304` ticks = 2.88 s, i.e. **0.347 Hz**.

**9.3** The return coefficients put the reverb and both chorus taps into the
stereo mix at unity and route only a `4/64` chorus-tap-0 signal back into the
chorus send bus. Positions 17/21 land in `ACC_L`, 18/22/31 in `ACC_R` and the
bus destinations are math-mixer.md §4.3.1's — note that `p = 22` and `p = 31`
both target `ACC_R`, so the right channel receives chorus tap 0 through
`p = 22`'s mix byte (zero here) and chorus tap 1 through `p = 31`.

---

## 10. Reset and first pass

**10.1 [P]** The delay memory reads zero everywhere before the first pass
(§3.4.1); `ROT` is loaded from the modulation phase word on that pass and
decremented (§4.1.2).

**10.2 [C]** Unlike the voice slots, the effect engine's write-backs appear
**not** to be suppressed on the first pass — quirks.md Q66's suppression
covers per-slot voice state, and the schedule of §5 issues its full set of 13
delay-memory writes on pass 0. This is not directly observable from a cold
start, because every source register is zero and the writes are therefore
writes of zero; the observation that would settle it is a first pass entered
with the working registers pre-loaded through the host window.

**10.2.1 [P]** What *is* suppressed on the first pass is the modulation
sweep's own pointer and phase write-back (math-pitch.md §S12), so the tap
bases written at `p = 31` of the first pass are formed from the unadvanced
pointer. The two tap-base writes themselves are not suppressed.

**10.3 [P]** With every register cleared, the first passes address the memory
at `A(0) = ROT` for every base, write zeros, and produce zero returns. The
engine only becomes distinguishable once the firmware writes the base
pointers, and its output only becomes non-zero once a voice's send is
non-zero.

**10.4 [C]** Because the base pointers arrive one at a time during
initialisation, and each write changes a lag rather than an address, the
engine passes through arbitrary intermediate topologies while being
programmed. The corpus's initialisation happens before the output stage is
enabled, so this is inaudible; a host that reprograms a pointer at runtime
would splice the buffer mid-flight and hear it.

---

## 11. Register words this chunk touches

| word | meaning |
| --- | --- |
| `RF16[28][0…11]` | delay base pointers, `u14`, host-written (§4.2) |
| `RF16[29][0…9]` | delay base pointers, `u14`, host-written |
| `RF16[29][10]`, `RF16[29][11]` | modulated tap bases, device-written every pass (§7.1) |
| `RF20[28][0…5]`, `RF20[29][2…5]` | engine working registers (§4.4) |
| `RF20[29][0]`, `RF20[29][1]` | effect-section input nodes (math-mixer.md §5.4) |
| `RF16[30][0]` | swept-coefficient envelope command (§6.6) |
| `RF16[30][1]`, `RF16[31][1]` | bus-0 / bus-1 intake coefficients (§8) |
| `RF16[30][2…3]`, `RF16[31][2…5]` | the six return-tap coefficient words (math-mixer.md §4.3) |
| `RF16[30][4]`, `RF16[30][5]` | diffuser all-pass coefficients + input gain (§6.1) |
| `RF16[30][6]` | tank all-pass coefficient pair, all four sections (§6.4) |
| `RF16[30][7]`, `RF16[30][8]` | damping one-pole coefficient pairs (§6.3) |
| `RF16[30][9]` | swept coefficient level; only `[14:8]` reach the datapath (§6.2) |
| `RF16[31][7]`, `RF16[31][8]`, `RF20[31][0]`, `RF20[31][2]`, `RF20[31][4]`, `RF16[31][0]` | modulation sweep configuration and state (§7.1, math-pitch.md §S12) |
| `RF16[31][9]`, `RF16[31][10]` | modulation depth pair, device-written (§7.2) |

Not host-visible: the 16384-word delay memory, and `ROT`.

**11.1 [O]** `RF16[30][11]` and `RF16[31][11]` (`R[0x36]` of slots 30 and 31)
and `RF16[31][6]` (`R[0x1C]`) are read by nothing in this chunk and written by
nothing in the device. They remain open in regmap.md.

---

## 12. Claim ledger

Every `[P]` claim above is machine-checked against observations, captured from
the emulator, of the engine's inputs, its complete delay-memory transaction
stream and its outputs. The model keeps its **own** 16384-word delay memory and
its own working registers, seeded once at the start of the window and never
resynchronised, so any error in a base pointer, a shift, a rounding carry or a
schedule position diverges and stays diverged.

| id | claim | method |
| --- | --- | --- |
| EFX-1 | §3.3 decoder, both gains | all 65536 stored words × both gains |
| EFX-2 | §3.2 encoder | all 1048576 20-bit values |
| EFX-3 | §3.2.3 round trip | all 1048576 values |
| EFX-4 | §4.2.1 address fold | base/rotation sweep |
| EFX-5 | §4.1 rotation counter | modelled across the window, never resynced |
| EFX-6 | §7.2 depth pair | both words, every pass |
| EFX-7 | §7.1.1 tap bases | both words, every pass |
| EFX-8 | §5 transaction schedule | every read and write, in order, with address and data |
| EFX-9 | §4.4, §6 recirculation state | all twelve working registers, every pass |
| EFX-10 | §5.1, §6 return products | twelve products, every pass |
| EFX-11 | §7.1 sweep | pointer and phase word, every pass |
| EFX-12 | §4.1.1 count direction | monotonic decrement across the window |
| EFX-17 | §3.4.1 power-up | all 16384 words before the first pass |
| EFX-18 | §4.1.2 first-pass load | first pass of a cold start |
| EFX-M | non-vacuity | twelve independent model perturbations, each caught |

The script additionally reports four operating points the corpus never
reached, and they are the `[C]` entries below: EFX-13 (§7.1.5, cross-slot
pitch source), EFX-14 (§1.2, scan length), EFX-15 (§12.1, the `p = 23`
coefficient), EFX-16 (§6.1.3, the diffuser feed-forward disable).

Corpora: two musical sources, 4000 and 3000 consecutive sample-ticks in the
steady state with the effect engine excited, plus a 64-pass cold-start window.

### Open and correlated items

| where | tag | what would settle it |
| --- | --- | --- |
| §1.0 | `[C]` | relative order of the extra slot-time's independent items |
| §1.2 | `[C]` | run the engine at `N ≠ 24` and observe which taps stop |
| §3.4.2 | `[O]` | cold-start capture before the output stage is enabled, or a decap |
| §5.1.2 | `[C]` | rewrite a base pointer between two scan positions of one pass |
| §6.1.3 | `[C]` | clear bits [5:4] of a diffuser coefficient word |
| §6.3.3, §8.3 | `[C]` | drive a one-pole pole coefficient to magnitude ≥ 64 |
| §6.4.3 | `[C]` | break the anti-symmetry of the tank all-pass byte pair |
| §7.1.5 | `[C]` | point `PSRC` at a voice slot |
| §10.2 | `[C]` | enter the first pass with non-zero working registers |
| §9 | — | the whole operating point is one firmware configuration; another effect program would change every pointer |

**12.1** The return tap at `p = 23` has its arithmetic verified as part of the
schedule, but its coefficient word held `0x0000` for the whole corpus, so its
product was always zero — the same `[C]` math-mixer.md §4.3.3 carries.

**12.2** With the effect section stubbed to zero an implementation is
bit-exact on the dry path and silent on the wet path (math-mixer.md §11); with
§3 through §7 implemented it is bit-exact on both.

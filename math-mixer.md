<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# math-mixer.md — mixer / pan / level / accumulation / effect-send datapath (C6)

Behavioural specification of the SC-55 mk1 PCM ASIC's **post-voice signal
path**: everything between a voice's filtered sample and the words the chip
hands its stereo DAC.

Covered here: the per-voice level (TVA gain) application, the pan multiply,
the effect-send multiplies, the stereo accumulation across the voice scan,
the injection of effect returns into that accumulation, the output stage
(offset, dither, truncation, error feedback, oversampling) and the frame
format at the DAC.

**Not** covered here: how a voice's sample is produced (math-pitch.md,
math-filter.md), how the gain word itself is generated (math-envelope.md),
and the internals of the effect section — this chunk documents only its
input/output contract. See §11.

Every numbered claim carries a tag:

| tag | meaning |
| --- | --- |
| `[V]` | reproduced bit-exactly against observations of the datapath captured from the emulator |
| `[C]` | correlated: follows structurally from a `[V]` claim, but the stated operating point was not reached by the corpus |
| `[O]` | open: the observation that would settle it is named with the claim |

---

## 1. Position in the datapath

The chip runs a **voice scan** once per sample-tick. A scan is a fixed
sequence of *slot-times*; each slot-time services one voice, and one extra
slot-time is spent on non-voice work. The mixer is not a block at the end of
the scan — it is distributed across it:

```
   sample-tick boundary
   |
   |  output stage      : consumes the PREVIOUS scan's stereo sum,
   |                      emits 1 or 2 DAC frames                        (§7)
   |  effect-bus intake : consumes the PREVIOUS scan's send-bus sums     (§5.2)
   |  effect section    : produces 6 return products for THIS scan   (out of scope)
   |
   |  slot 0 .. slot N-1, one voice each:
   |      level  -> pan -> accumulate into the stereo sum               (§3, §4)
   |             -> sends -> accumulate into the two send buses         (§5)
   |      at fixed scan positions, an effect return is injected first   (§4.3)
   |
   |  the last slot's stereo sum is latched for the next scan's
   |  output stage                                                      (§4.4)
   v
```

Consequences that an implementer must reproduce:

**1.1 `[V]`** (OUT-9) The stereo sum a scan produces is emitted by the output
stage **one sample-tick later**. There is exactly one sample-tick of latency
between a voice's contribution and the DAC.

**1.2 `[V]`** (BUS-2) The same holds for the effect sends: the bus sums a scan
accumulates are consumed by the effect-bus intake filter at the start of the
*next* scan.

---

## 2. Arithmetic primitives and fixed-point conventions

The whole post-voice path is built from exactly three operators. Every
equation below is expressed in them; there is nothing else.

Notation: `s20.0` is a 20-bit two's-complement integer sample; `s8.0` a
signed 8-bit coefficient; `⟨x⟩` means "reinterpret the low 20 bits of `x` as
`s20.0`" (sign extension from bit 19).

**2.1 `[V]`** (ADD-1) **Adder.** The only adder in the path is

```
    ADD(a, b, c) = ⟨a⟩ + ⟨b⟩ + c            c ∈ {0,1}
```

Both operands are reinterpreted as `s20.0` *before* the addition; the result
is a 21-bit signed value. **The adder does not saturate.** When the result is
written back to a 20-bit register the 21st bit is discarded, i.e. the
accumulation is modulo 2^20 with two's-complement wrap-around at ±2^19. The
carry-in `c` is the datapath's rounding input.

**2.2 `[V]`** (MUL-1) **Multiplier.** The only multiplier is a 20×8 signed
product

```
    MUL(v, k) = ⟨v⟩ · s8(k)
```

exact, 28 bits, never rounded or clipped at its output. Every gain in this
chunk is a coefficient fed to this one multiplier; wider gains are built by
summing two `MUL` results with different post-shifts (§3.2).

**2.3** **Shifts.** All right shifts in this document are arithmetic (sign
replicating) on the exact product/sum, i.e. `x >> n = floor(x / 2^n)`.

**2.4** **Rounding.** The path uses two rounding idioms and they are not
interchangeable:

* *carry-round*: `ADD(a, p >> n, bit(p, n-1))` — round-half-up of `p / 2^n`.
* *OR-round*: when two shifted partial products are summed there is only one
  carry-in, and it is the **OR** of the two dropped MSBs, not their sum:
  `ADD(p >> m, q >> n, (bit(p, m-1) | bit(q, n-1)))`.
  When both terms would have rounded up, only one increment is applied — the
  result is one LSB below independent round-half-up of each term. This is not
  an approximation to be improved on; it must be reproduced exactly.

**2.5** **Register files.** Two on-die files hold the datapath state, indexed
by channel `c ∈ 0..31`:

| file | width | index range | role in this chunk |
| --- | --- | --- | --- |
| `RF20[c][i]` | 20 bits | `i = 0..5` | samples, accumulators, output-stage words |
| `RF16[c][i]` | 16 bits | `i = 0..15` | coefficient words and small state |

Channels `0..N-1` are voice slots. Channels 28 and 29 hold effect working
state, 30 and 31 hold mixer/effect coefficients and output-stage state. The
host aperture that reads and writes these files is regmap.md's; this chunk
names only the words the mixer touches (§9).

---

## 3. Per-voice level, pan and send stage

Executed once per voice slot-time, on the voice's own sample.

### 3.1 Stage input

**3.1** The stage input `x` is the voice's `s20.0` sample selected by the
voice's filter-bypass bit; which of the filter's two nodes is selected is
math-filter.md's. This chunk takes `x` as given.

### 3.2 Level (TVA gain) application — two cascaded stages

Each of the two gain words `g1`, `g2` is a 15-bit unsigned value with bit 0
forced to zero (`g = level & 0x7FFE`); math-envelope.md generates them. The
gain is applied by splitting `g` into two 7-bit coefficients and summing two
differently-shifted products:

```
    hi(g) = s8( g >> 8 )                    (bits 14..8)
    lo(g) = s8( (g >> 1) & 0x7F )           (bits  7..1)

    P  = MUL(x, hi(g))
    Q  = MUL(x, lo(g))
    LVL(x, g) = ADD( P >> 6, Q >> 13, (bit(Q,12) | bit(P,5)) )
```

Both coefficients pass through the same signed `s8` port as every other
coefficient in the path; they are non-negative only because bit 15 of a gain
word is always zero. A gain word with bit 15 set would drive `hi(g)` negative
and invert the voice — the datapath does not prevent it.

**3.2.1 `[V]`** (VOI-1, VOI-2) This is the exact stage-1 and stage-2 recurrence:
`x1 = LVL(x, g1)`, `x2 = LVL(x1, g2)`. Stage 2 consumes stage 1's 21-bit
result directly (`⟨·⟩` inside `MUL` takes its low 20 bits).

**3.2.2** Because `hi(g)·2^7 + lo(g) = g >> 1` exactly, the ideal gain is

```
    LVL(x, g) ≈ x · g / 2^14
```

so **`g = 0x4000` is unity gain** and the stage's maximum gain is
`32766/16384 = 1.99988` (≈ +6.02 dB). Two cascaded stages give a nominal
range of 0 … ≈ +12 dB. The realised gain differs from the ideal by the
truncation of the two partial products and the OR-round of §2.4.

**3.2.3 `[V]`** `g = 0` gives an exactly zero output for every `x`
(both partial products are zero, both round bits are zero).

### 3.3 Pan

One 16-bit coefficient word per voice supplies both channels as **signed 8-bit
values**:

```
    cL = s8(pan_word >> 8)          left
    cR = s8(pan_word & 0xFF)        right

    SL = MUL(x2, cL)
    SR = MUL(x2, cR)
```

**3.3.1 `[V]`** (VOI-3) The products are *not* rounded here; they are carried
at full width into the accumulation step (§4.2), which supplies the shift and
the round bit. The effective pan gain per channel is `c / 64`, i.e.

* `c = 64` → unity, `c = 0` → channel muted,
* range `-128 … +127` → `-2.000 … +1.984`,
* **negative coefficients invert the channel's polarity.**

**3.3.2 `[C]`** Negative pan coefficients are structurally supported (the
multiplier is signed and `MUL-1` sweeps the full `-128 … +127` coefficient
range `[V]`), but the mk1 firmware drove only positive coefficients in the
validation corpus (observed span `+26 … +115`). The polarity-inversion
behaviour is therefore correlated, not observed end-to-end. Not surveyed on the
mk2.

**3.3.3** There is **no pan-law table in the ASIC.** The chip applies the two
coefficients literally. Any pan law (constant-power, linear, the GS
`CC#10` mapping) is computed by the control firmware and written as raw
coefficients. Nothing in this chunk needs a ROM table.

### 3.4 Effect sends

A second 16-bit coefficient word per voice supplies two send levels, again as
signed 8-bit values, and here the product **is** pre-shifted:

```
    D0 = MUL(x2, s8(send_word >> 8))   >> 5      -> send bus 0
    D1 = MUL(x2, s8(send_word & 0xFF)) >> 5      -> send bus 1
```

**3.4.1 `[V]`** (VOI-4) The bus accumulation (§5.1) then applies a further
`>>1` with a carry-round, so the effective send gain is also `c / 64` — but
the **rounding differs from pan**: the send path truncates to a 1/32 LSB grid
*first* and rounds *after*, whereas pan rounds once at 1/64. The two paths are
therefore not bit-identical even when `cL = c_send`. An implementation must
keep the two shifts separate.

### 3.5 Sounding gate

Let `key` be the voice's enable bit (the host-written voice-enable mask,
qualified by its pending/applied handshake) and `okey` the voice's sustained
key state.

**3.5.1 `[V]`** (VOI-9) The voice's stage output is gated by
`active = key AND okey`.

**3.5.2 `[V]`** (VOI-5) When `active` is false the **pan word and the send
word are both replaced by zero**, not the sample. Consequently:

* `SL = SR = D0 = D1 = 0` exactly;
* the voice's contribution to the stereo sum and to both send buses is
  exactly zero — the accumulators pass through unchanged (modulo 2^20);
* the voice's *sample* datapath still runs, and its level stages still
  execute; only the contribution is suppressed.

**3.5.3 `[V]`** (VOI-9) Because `okey` is set at the end of the slot-time in
which `key` is first seen, a voice contributes **nothing on the scan in which
it is keyed on**: there is a one-sample-tick silent lead-in. Its first audible
contribution is the following scan.

**3.5.4 `[V]`** (VOI-9) A voice whose `key` drops likewise contributes zero
from that scan onward — the release is not run by the mixer; it is the
envelope's business whether `key` is held.

**3.5.5** Voice slots at index ≥ `N` (the scan length, §8.1) are never
serviced and contribute nothing regardless of their enable bit or their
register contents.

---

## 4. Stereo accumulation

### 4.1 Accumulator registers

Two 20-bit registers hold the running stereo sum across a scan:
`ACC_L = RF20[31][1]`, `ACC_R = RF20[31][3]`. They live in the register file
and are therefore host-readable mid-scan.

**4.1.1 `[V]`** (VOI-7) Both are cleared to zero at the start of every scan,
before the first voice slot. The two send-bus accumulators (§5) are cleared at
the same instant.

### 4.2 Per-voice accumulation

At each voice slot-time, after any effect-return injection (§4.3):

```
    ACC_L <- ADD( ACC_L, SL >> 6, bit(SL, 5) )
    ACC_R <- ADD( ACC_R, SR >> 6, bit(SR, 5) )
```

**4.2.1 `[V]`** (VOI-3) Carry-round of `SL / 64`, into a 20-bit register.

**4.2.2 `[V]`** (ADD-1) / **`[C]`** No saturation anywhere. If the running sum
leaves `[-2^19, 2^19)` it wraps two's-complement and the wrapped value
propagates to the DAC — the chip produces a full-scale polarity inversion, not
a clipped waveform. The adder's wrap behaviour is verified over the full
operand space `[V]`; that the *mix* accumulator reaches it is `[C]` — the
validation corpus never came close (the check prints the peak
excursion against full scale; it reached 10.5% of ±2^19, i.e. about
19.6 dB of headroom).
**Observation that would settle it end-to-end:** key the full scan of voices
on the same loud sample
with identical positive pan and watch the DAC word fold from +full-scale to
−full-scale.

**4.2.3 `[C]`** Because each accumulation step re-interprets its operand as
`s20.0`, the **order of accumulation is observable only through that wrap**.
Below the wrap point the sum is order-independent; at or beyond it, a
different slot order gives a different result. An implementation must
therefore accumulate in slot order, not in a tree.

### 4.3 Effect-return injection

Effect returns are injected into the *same* accumulators at fixed positions in
the scan. Define the scan position index

```
    p(slot) = 31              if slot == N-1        (the last slot)
            = slot + 1        otherwise
```

**4.3.1 `[V]`** (VOI-6) At six values of `p` an effect return is added to one
stereo accumulator **before** that slot's voice contribution:

| `p` | coefficient word | main-mix destination | send-bus destination (§5.3) |
| --- | --- | --- | --- |
| 17 | `RF16[30][2]` | `ACC_L` | bus 1 |
| 18 | `RF16[30][3]` | `ACC_R` | bus 1 |
| 21 | `RF16[31][2]` | `ACC_L` | bus 0 |
| 22 | `RF16[31][3]` | `ACC_R` | bus 1 |
| 23 | `RF16[31][4]` | `ACC_L` | bus 0 |
| 31 | `RF16[31][5]` | `ACC_R` | bus 1 |

**4.3.2 `[V]`** Each tap forms two products from one coefficient word and one
effect-section node value `t`:

```
    R_main = MUL(t, s8(coeff >> 8))   >> 5
    R_bus  = MUL(t, s8(coeff & 0xFF)) >> 5
```

and injects them with the same law as the sends:

```
    ACC_x <- ADD( ACC_x, R_main >> 1, bit(R_main, 0) )
```

so the effective return gain is `coeff_byte / 64`, signed.

**4.3.3 `[V]`/`[C]`** Taps at `p ∈ {17,18,21,22,31}` were exercised with a
non-zero return `[V]`; `p = 23` requires the corresponding effect node to be
non-zero and did not occur in the corpus `[C]` — its law is identical to the
other five and shares the same verified arithmetic.

**4.3.4 `[C]`** The tap positions are absolute scan positions, not voice
indices. With a scan shorter than 24 slots the high-numbered taps are never
reached (`p` never takes those values) and the corresponding effect returns
are silently dropped, while `p = 31` always fires on the last slot. The mk1
firmware's scan length of 24 makes `p` run `1..23` then `31`; the mk2
firmware's 28 makes it run `1..27` then `31`. All six taps fire at both. The
dropped-tap behaviour follows from **4.3.1**; scan lengths of 1, 2, 4, 24, 28
and 32 have now been exercised on both revisions and behave identically
(`mk2-deltas.md` §5, D1-I8), so the **`[C]`** may be upgraded for the
*identity* of the two revisions, though not for the dropped-tap behaviour
itself.

### 4.4 End of scan

**4.4.1 `[V]`** (VOI-8) At every slot except the last, the accumulation result
is written back to `ACC_L`/`ACC_R` and read by the next slot.

**4.4.2 `[V]`** (VOI-8, OUT-9) At the **last** slot the result is written to a
separate pair of hold registers (`SUM_L`, `SUM_R`) instead, and `ACC_L`/`ACC_R`
retain the second-to-last slot's partial sum. Two observable consequences:

* a host read of `RF20[31][1]` / `[3]` between scans returns the partial sum
  **excluding the last voice slot**, not the scan total;
* only `SUM_L`/`SUM_R` reach the output stage.

`SUM_L`/`SUM_R` are not in the host-readable register files.

### 4.5 Master gain

**4.5** There is **no global gain, master volume or output attenuator in the
ASIC's digital path.** Between the last voice accumulation and the DAC word
the only global controls are the output-stage offset, dither width, DAC word
length and oversampling enable of §7 — none of which is a level control. Level
scaling for master volume is applied ahead of this stage, in the
per-voice gain words.

---

## 5. Effect send buses

### 5.1 Bus accumulation

Two further 20-bit accumulators, `BUS0` and `BUS1`, run alongside the stereo
pair. At each voice slot-time, after any return injection (§5.3):

```
    BUS0 <- ADD( BUS0, D0 >> 1, bit(D0, 0) )
    BUS1 <- ADD( BUS1, D1 >> 1, bit(D1, 0) )
```

**5.1.1 `[V]`** (VOI-4) with `D0`, `D1` from §3.4. Same 20-bit modulo
accumulation and same no-saturation rule as §4.2.

**5.1.2** `BUS0` and `BUS1` are cleared with the stereo pair at the start of
every scan (§4.1.1) and are not host-readable.

### 5.2 Intake filter — the interface *into* the effect section

At the start of the next scan each bus sum passes through a one-pole stage
into the effect section's input node. For bus `b` with input node
`IN_b = RF20[29][b]` and coefficient word `K_b`
(`K_0 = RF16[30][1]`, `K_1 = RF16[31][1]`):

```
    F = MUL(IN_b, s8(K_b >> 8))    >> 5        feedback term
    G = MUL(BUS_b, s8(K_b & 0xFF)) >> 5        input term
    IN_b <- ADD( F >> 1, G >> 1, (bit(F,0) | bit(G,0)) )
```

**5.2.1 `[V]`** (BUS-1) Exact for both buses. Note the OR-round of §2.4.

**5.2.2** Ideal transfer: `IN_b[n] = a·IN_b[n-1] + β·BUS_b[n-1]` with
`a = s8(K_b >> 8)/64` and `β = s8(K_b & 0xFF)/64` — a one-pole section whose
pole and input gain are set independently, and whose pole may be negative.
With `a = 0` it degenerates to a plain scaler; `|a| ≥ 1` (coefficient magnitude
≥ 64) makes it unstable and it will run away into the accumulator wrap of
§2.1.

**5.2.3 `[V]`** (BUS-2) The bus sum consumed is the previous scan's, per §1.2.

**5.2.4** Observed operating point, **mk1 only**: the mk1 firmware drove
`K_0 = K_1 = 0x003F` throughout the corpus — `a = 0`, `β = 63/64`. Other
coefficients are `[C]`. The mk2 firmware's effect-coefficient bank was not
captured, so no mk2 counterpart is offered here; the engine those coefficients
drive is bit-identical on both revisions (`mk2-deltas.md` §5, D1-I5).

**5.2.5** Bus order is fixed and matters only through the shared multiplier:
bus 1's intake is evaluated before bus 0's within the same slot-time.

### 5.3 Return path — the interface *out of* the effect section

**5.3.1 `[V]`** (VOI-4, VOI-6) Each of the six return taps of §4.3 also feeds
one send bus, using the *low* byte of the same coefficient word, with the same
law:

```
    BUS_b <- ADD( BUS_b, R_bus >> 1, bit(R_bus, 0) )
```

with the bus assignment in the §4.3.1 table. This is what closes the
effect-to-effect routing (returns re-entering a send bus) without passing
through the stereo mix.

### 5.4 Contract summary (what a reverb-section implementation must satisfy)

Per sample-tick the effect section:

* **consumes** two `s20.0` input samples, `RF20[29][0]` and `RF20[29][1]`,
  written by §5.2 before the section runs;
* **produces** six node values `t_0..t_5`, one per tap, from which §4.3.2
  forms twelve products using six 16-bit coefficient words;
* runs once per sample-tick; from the mixer's point of view all six return
  products are settled before the scan reaches its first tap position, and the
  returns are injected during that *same* scan;
* has one sample-tick of latency from send-bus sum to input node.

**5.4.1** The high byte of the per-voice send word feeds **bus 0** and the low
byte **bus 1**.

**5.4.2 `[V]`** Which bus is "reverb" and which "chorus" is a property of the
effect section, not the mixer — the mixer sees two anonymous buses. The
identification is settled: **bus 0 is the reverb bus and bus 1 the chorus
bus**. Bus 0's node feeds the diffuser / tank all-pass chain and bus 1's the
modulated-delay chain; `math-effects.md` §6.1, §6.8 and §8 give both intake
one-poles and the chains behind them. The §5.4 contract stated here held
unchanged under that work.

---

## 6. Output-stage configuration

One host register (`R[0x3C]`, regmap.md) selects the output stage's four
parameters. The decode is a pure function of the byte:

**6.1 `[V]`** (CFG-1) For all 256 values, with `b = R[0x3C]`:

```
    if (b & 0x30) != 0:
        dither_mask = { 0:0, 1:3, 2:7, 3:15 } [ (b >> 2) & 3 ]
        offset      = { 0:0, 1:2^8, 2:2^10, 3:0 } [ b & 3 ]
        trunc_mask  = 15
    else:
        dither_mask = { 0:0, 1:0, 2:1, 3:3 } [ (b >> 2) & 3 ]
        offset      = { 0:0, 1:2^6, 2:2^8, 3:0 } [ b & 3 ]
        trunc_mask  = 3

    if (b & 0x80) == 0:      trunc_mask  = 0
    if (b & 0x30) == 0x30:   offset     |= 2^12
    oversample = (b & 0x40) != 0
```

**6.2** `trunc_mask` selects the DAC word length: `0 → 20 bits`,
`3 → 18 bits`, `15 → 16 bits`.

**6.3 `[O]`** The decode's sub-code `0` cases select "no field value". The
emulator leaves the corresponding field at whatever it previously
held; a purely combinational decode would clear it. Both firmwares write
`R[0x3C]` exactly once — the mk1 `0xF8` (→ offset `2^12`, dither_mask 7,
trunc_mask 15, oversample on), the mk2 `0xC3` (→ offset 0, dither_mask 0,
trunc_mask 3, oversample on) — so the two behaviours are indistinguishable in
normal operation on either revision. The **`[O]`** stands. **Observation that would settle it:** write `0x3C` twice with
different sub-codes and measure the DAC's DC offset and idle dither floor
after the second write.

---

## 7. Output stage

Runs once per sample-tick, before the voice scan, on `SUM_L`/`SUM_R` latched
by the previous scan. `RES_L`, `RES_R` are two small truncation-residue
registers (`RF20[30][0]`, `RF20[30][1]`); `LFSR` is `RF16[30][10]`.

### 7.1 Dither generator

**7.1 `[V]`** (OUT-1) A 16-bit right-shifting LFSR, advanced once per emitted
frame:

```
    LFSR <- (LFSR >> 1) | ( (bit(LFSR,0) ^ bit(LFSR,1)
                             ^ bit(LFSR,7) ^ bit(LFSR,12)) << 15 )
```

**7.1.1** The all-zero state is absorbing — the generator never starts on its
own. `RF16[30][10]` is host-writable, and the firmware must seed it; until it
does, the dither term is identically zero.

### 7.2 Frame 0

```
    accL = ADD( SUM_L, RES_L, 0 )                       (7.2a)
    accR = ADD( SUM_R, RES_R, 0 )
    LFSR <- lfsr_step(LFSR)                             (7.2b)
    n    = offset OR (LFSR AND dither_mask)             (7.2c)
    mixL = ADD( accL, n, 0 )                            (7.2d)
    mixR = ADD( accR, n, 0 )
    RES_L <- accL AND trunc_mask                        (7.2e)
    RES_R <- accR AND trunc_mask
    frame0 = ( DACWORD(mixL), DACWORD(mixR) )           (7.2f)
```

**7.2.1 `[V]`** (OUT-2) (7.2a): the previous frame's truncation residue is
added back into the sum. This is a **first-order error-feedback
requantiser** — the bits the DAC cannot carry are not discarded, they are
returned to the next conversion, which shapes the truncation error away from
DC.

**7.2.2 `[V]`** (OUT-3) (7.2c): the offset is a **DC bias added before
truncation**, and the dither is the low `dither_mask` bits of the LFSR. The
two are `OR`-combined, not added, so the offset's set bits mask the dither
where they overlap.

Whenever bit 7 of `R[0x3C]` is set, `dither_mask ≤ trunc_mask`: the dither
sits entirely *below* the truncation point and reaches the DAC word only
through the carry it produces into the retained bits — classic sub-LSB dither.
When bit 7 is clear, `trunc_mask` is forced to 0 while `dither_mask` keeps its
decoded width, so the dither is added directly into the emitted 20-bit word
and is audible as a noise floor rather than a randomiser.

At the mk1 operating point (`offset = 2^12`, `dither_mask = 7`,
`trunc_mask = 15`) offset and dither do not overlap, and the offset appears as
a constant **+256** in the 16-bit DAC word.

At the mk2 operating point (`offset = 0`, `dither_mask = 0`, `trunc_mask = 3`)
there is no offset and no dither at all: the part idles at exact zero, the DAC
word is 18 bits, and only two sub-LSBs go round the error-feedback loop. The
*decode* producing all of this is identical on both revisions (`mk2-deltas.md`
§5, D1-I4).

**7.2.3 `[V]`** (OUT-4) (7.2e): the residue is taken from `accL` — **before**
the offset and dither are added. Only the signal's own truncation error is fed
back, not the dither.

**7.2.4 `[V]`** (TRC-1, OUT-8) (7.2f): `DACWORD` truncates and presents the
word. With `N = 20 - k` the word length and `trunc_mask = 2^k - 1`:

```
    DACWORD(m) = the N-bit two's-complement value  ⟨m⟩ >> k
               = bits [19 : k] of m, taken as signed
```

The truncation is a **floor**, not a round (the error-feedback loop of 7.2.1
is what removes the resulting DC bias), and the conversion **wraps** — a
`⟨m⟩` outside the DAC's range folds rather than clips.

**7.2.5** **Frame packing.** Vectors and the port contract present each DAC
word left-justified in a 32-bit signed container, `DACWORD(m) << (32 - N)`,
with the low `32 - N` bits zero. This is a presentation convention chosen so
that all three word lengths share one container; the chip's own output is the
`N`-bit word.

### 7.3 Frame 1 (oversampling)

The second frame **re-converts the same voice sum**. No new voice data is
produced between the two frames:

```
    LFSR <- lfsr_step(LFSR)                             (7.3a)
    accL <- ADD( accL, RES_L, 0 )                       (7.3b)
    accR <- ADD( accR, RES_R, 0 )
    n    = offset OR (LFSR AND dither_mask)
    mix2L = ADD( accL, n, 0 )
    mix2R = ADD( accR, n, 0 )
    if oversample:
        RES_L <- accL AND trunc_mask                    (7.3c)
        RES_R <- accR AND trunc_mask
        frame1 = ( DACWORD(mix2L), DACWORD(mix2R) )
```

**7.3.1 `[V]`** (OUT-5, OUT-7) Exactly two frames per sample-tick when
`oversample` is set, one otherwise.

**7.3.2 `[V]`** (OUT-5) The oversampled pair is therefore a **zero-order hold
at 2× with two independent requantisations**: the same 20-bit sum is converted
twice, the second time with the first conversion's residue folded in
(7.3b/7.3c). The two DAC words generally differ by one LSB; the pair carries
one extra bit of average resolution, not new signal bandwidth. Any
reconstruction filtering is external to the chip.

**7.3.3 `[V]`** (OUT-1, OUT-4, OUT-6) When `oversample` is clear, the second
conversion is still computed and its results are still written to the
readback words (§7.4) — but **neither the residue registers nor the LFSR are
updated by it.** In non-oversampled operation the LFSR advances once per
sample-tick, not twice, and the residue carried forward is the first
conversion's.

### 7.4 Readback words

**7.4 `[V]`** (OUT-6) The four conversion results are written to the register
file where the host can read them:

| word | content |
| --- | --- |
| `RF20[30][2]` | `mixL` — left, frame 0 |
| `RF20[30][4]` | `mixR` — right, frame 0 |
| `RF20[30][3]` | `mix2L` — left, frame 1 |
| `RF20[30][5]` | `mix2R` — right, frame 1 |

These are the pre-truncation 20-bit values, offset and dither included. They
are written unconditionally, whether or not frame 1 is emitted.

**7.4.1** The adder's 21st bit is discarded on write; it is never observable —
every consumer of these words either re-interprets them as `s20.0` or shifts
the bit out.

---

## 8. Rates and framing

**8.1** The scan length is `N = (R[0x3D] AND 0x1F) + 1` voice slots
(regmap.md). A scan occupies `N + 1` slot-times.

**8.2** One slot-time is 25 master-clock periods, so

```
    t_scan = 25 · (N + 1)  master clocks
    f_frame = f_clk / t_scan · (2 if oversample else 1)
```

**8.3** The mk1 firmware writes `R[0x3D] = 0xB7` → `N = 24`, so
`t_scan = 625` clocks. With the emulator's 64 000 Hz frame rate this fixes
`f_clk = 20.000 MHz`, a sample-tick rate of 32 000 Hz, and 64 000 stereo
frames per second. With oversampling disabled the same scan emits one frame
per tick: 32 000 Hz. The mk2 firmware writes `R[0x3D] = 0x7B` → `N = 28`,
`t_scan = 725` clocks; with the emulator's mk2 frame rate that fixes
`f_clk = 24.000 MHz` and a sample-tick rate of 33 103.448 Hz
(`mk2-deltas.md` §2 states that operating point and is the source of these
figures). `t_scan = 25·(N+1)` is the same law on both revisions
(`mk2-deltas.md` §5, D1-I8).

**8.4** The scan length register therefore **sets the sample rate**. Shortening
the scan to gain polyphony headroom raises the output rate and detunes every
voice; the two are not independent.

**8.5** The two frames of an oversampled scan are emitted back-to-back within
the scan; the DAC interface clocks them out at a uniform `f_frame`.

---

## 9. Register words this chunk touches

Coefficients are supplied by the control firmware; this chunk gives their
datapath meaning only. Host addressing is regmap.md's.

### Per voice (channel = voice slot)

| word | field | meaning |
| --- | --- | --- |
| `RF16[v][1]` | `[15:8]` `s8` | pan coefficient, left (`/64`) |
|              | `[7:0]` `s8`  | pan coefficient, right (`/64`) |
| `RF16[v][2]` | `[15:8]` `s8` | send level to bus 0 (`/64`) |
|              | `[7:0]` `s8`  | send level to bus 1 (`/64`) |
| `RF16[v][7]` | `[5]`         | sustained key state (`okey`) |

### Mixer / effect channels

| word | meaning |
| --- | --- |
| `RF20[29][0]`, `RF20[29][1]` | effect-section input nodes, buses 0 and 1 |
| `RF16[30][1]`, `RF16[31][1]` | bus-0 / bus-1 intake coefficients (`[15:8]` pole, `[7:0]` input gain) |
| `RF16[30][2..3]`, `RF16[31][2..5]` | the six return-tap coefficient words (`[15:8]` to the stereo mix, `[7:0]` to a send bus) |
| `RF20[31][1]`, `RF20[31][3]` | running stereo accumulators `ACC_L`, `ACC_R` |
| `RF20[30][0]`, `RF20[30][1]` | truncation residues `RES_L`, `RES_R` |
| `RF20[30][2..5]` | conversion readback words (§7.4) |
| `RF16[30][10]` | dither LFSR state |

Not in any host-readable file: `SUM_L`, `SUM_R`, `BUS0`, `BUS1`.

---

## 10. Claim ledger

Every `[V]` claim is machine-checked against observations of the
datapath's inputs and outputs captured from the emulator. Method per group:

| id | claim | method |
| --- | --- | --- |
| ADD-1 | §2.1 adder, wrap, no clamp | full operand sweep across the wrap boundaries |
| MUL-1 | §2.2 multiplier | full `-128…+127` coefficient sweep × operand set |
| TRC-1 | §7.2.4 truncation + §7.2.3 residue, all three word lengths | operand sweep at `trunc_mask ∈ {0,3,15}` |
| CFG-1 | §6.1 decode | all 256 values of `R[0x3C]` |
| OUT-1 | §7.1 LFSR | per-tick state comparison, both oversampling settings |
| OUT-2 | §7.2.1 residue feedback | per-tick, cross-checked against the previous tick's stored residue |
| OUT-3 | §7.2.2 offset/dither + frame 0 | per-tick, against emitted frames |
| OUT-4 | §7.2.3 residue capture | per-tick |
| OUT-5 | §7.3 frame 1 | per-tick, oversampling on |
| OUT-6 | §7.4 readback words + §7.3.3 branch | per-tick, both settings |
| OUT-7 | §7.3.1 frames per tick | per-tick, both settings |
| OUT-8 | §7.2.4 DAC word identity | per-tick; only the 16-bit length reached end-to-end |
| OUT-9 | §1.1 latency | per-tick, against the previous scan's last-slot sum |
| VOI-1/2 | §3.2 gain stages | per voice slot-time |
| VOI-3 | §3.3 + §4.2 pan and accumulation | per voice slot-time |
| VOI-4 | §3.4 + §5.1 + §5.3 sends | per voice slot-time |
| VOI-5 | §3.5.2 silent voice | every non-sounding slot-time |
| VOI-6 | §4.3 return injection | counterfactual: removing the tap must change the result |
| VOI-7 | §4.1.1 accumulator clear | first slot of every scan |
| VOI-8 | §4.4 hand-off | every slot boundary |
| VOI-9 | §3.5.1/3.5.3 sounding gate | per voice slot-time |
| BUS-1 | §5.2 intake recurrence | per tick, both buses |
| BUS-2 | §1.2 bus latency | per tick |

Corpus: two multi-timbral pieces, one replayed with oversampling disabled, a
window inside sounding passages; plus the closed-form primitive sweeps.
Coverage actually reached is printed by the script — read it before trusting a
`[C]`.

### Open and correlated items

| id | status | what is unresolved |
| --- | --- | --- |
| §3.3.2 | `[C]` | negative pan/send coefficients: signed multiply verified, end-to-end polarity inversion not observed |
| §4.2.2 | `[C]` | accumulator wrap at full scale not reached (about 19.6 dB of headroom in the corpus) |
| §4.3.3 | `[C]` | return tap at `p = 23` never carried a non-zero value |
| §4.3.4 | `[C]` | tap dropping at scan lengths other than 24 |
| §5.2.4 | `[C]` | intake filter with a non-zero pole (`a ≠ 0`) |
| §6.3 | `[O]` | whether `R[0x3C]` sub-code `0` holds or clears its field |
| §7.2.4 | `[C]` | 18-bit and 20-bit DAC word lengths verified as a conversion (TRC-1) but never exercised end-to-end |

The whole of this chunk was re-checked on the mk2: pan legs, both amplitude
multiplies, the effect sends, the stereo accumulators, the return injection
points and the entire output stage are bit-identical, over 300 passes of 20
voices and over all 256 output-stage codes (`mk2-deltas.md` §5, D1-I3, D1-I4).

---

## 11. Why the effect section is specified separately

The delay/effect section has its own document, `math-effects.md`. The reason
is that this chunk's §5.4 contract is small — two input samples in, six node
values out, twelve products, one sample-tick of latency — but everything
behind it is not:

* the section runs its own multi-stage schedule of delay-line reads and
  writes, one operation per slot-time, indexed by the same scan-position
  counter that keys the return taps;
* it owns a 16 384-word delay memory with a **block-floating-point codec**
  (a 14-bit mantissa plus a 2-bit shared exponent per word, with an
  asymmetric unpack shift), which is a fixed-point format in its own right and
  needs the same treatment §2 gives the mixer's primitives;
* its delay-line addresses are generated by adding a free-running
  down-counter to per-tap base registers, so its timing is coupled to the
  envelope counter;
* it contains at least one LFO-driven modulated delay whose phase generator is
  shared with the voice address generator.

None of that fits in a mixer chunk, and none of it is needed to implement the
mixer correctly — the mixer is complete against §5.4. `math-effects.md`
covers the delay memory codec, the tap schedule, the all-pass topology and the
modulation generator, and it takes the §5.4 contract above as its fixed
boundary; that contract held unchanged under that work. An implementation that
stubs the effect section to `t_0..t_5 = 0` is bit-exact for the dry path and
silent on the wet path.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# C3 — Envelope / TVA datapath (SC-55 PCM ASIC)

Normative. Every equation below is bit-exact and is machine-checked against
the emulator — 21 of 21 claims, ~135 000 compared observations, each
one a host read-back byte, an output sample or a frame count. Claim tags
`[E-nn]` name the check that covers each statement; `§11` is the ledger.

Notation follows `BUNDLE-README.md`. Additionally:

- `x[b:a]` is a bit slice; `x >>> n` is an **arithmetic** right shift
  (floor rounding, sign replicated); `x >> n` on an unsigned quantity is the
  plain logical shift.
- **sample-tick** — one complete voice scan. The envelope machinery advances
  exactly once per sample-tick, *not* once per slot-tick: every voice slot in
  a scan is evaluated against the same counter value. `[E-17]`
- All arithmetic is two's complement. **Nothing in this datapath saturates.**
  Every accumulator is 20 bits wide and wraps. `[E-9]`
- `sext20(v)` — keep bits 19..0 and sign-extend from bit 19. It appears
  wherever a wider intermediate is committed to a 20-bit node, and it is a
  *truncation*, not a clamp.

Names used here (`ENV0`, `LVL`, `ECNT`, …) are local to this chunk;
`regmap.md` is the authority for register naming and for everything about
the host interface beyond the addresses quoted below.

---

## 1. Structure

Three envelope instances are evaluated per voice slot per sample-tick, plus
one more against a global register slot:

| instance | rate/target reg | level reg | consumer |
|---|---|---|---|
| `ENV0` | per-voice | per-voice | first TVA gain stage |
| `ENV1` | per-voice | per-voice | second TVA gain stage |
| `ENV2` | per-voice | per-voice | filter coefficient word (see `math-filter.md`) |
| `ENVG` | global slot | global slot | the effect engine's swept recirculation coefficient (see `math-effects.md` §6.6) |

All four execute the **same recurrence** (§4). The only per-instance
differences are three multiplexer settings, all of which matter only while
the voice is not sounding (§4.7) or on an overshoot tick (§4.6). `ENVG` differs
further in that its gain output is not wired anywhere — only its level
register update is observable.

`ENV0`, `ENV1` and `ENV2` are mutually independent: no ordering between them
is observable. One ordering **is**: within a voice slot the filter stage
consumes the coefficient word `ENV2` produced on the **previous**
sample-tick, so `ENV2`'s write lands after the filter has read the
register. `[E-16]`

Whether the silicon shares one physical datapath between the instances is not
determinable from the emulator and is not asserted here.

### 1.1 Registers

Reached through the channel-select register `R[0x3E]`; the 16-bit word
registers are written high byte first and commit on the odd (low-byte)
address, and are read by touching the even address to load the read latch and
then reading `R[0x3A]` (bits 15:8) and `R[0x3B]` (bits 7:0).

| quantity | host bytes | width |
|---|---|---|
| `RATE0` | `R[0x16]` : `R[0x17]` | u16 |
| `RATE1` | `R[0x18]` : `R[0x19]` | u16 |
| `RATE2` | `R[0x1A]` : `R[0x1B]` | u16 |
| `LVL0`  | `R[0x32]` : `R[0x33]` | u16, bit 15 cleared every tick (§4.1) |
| `LVL1`  | `R[0x34]` : `R[0x35]` | u16, ditto |
| `LVL2`  | `R[0x36]` : `R[0x37]` | u16, ditto |
| sounding latch `SND` | `R[0x1E][5]` | 1 |

`RATEn` splits as

```
TGT = RATEn[15:8]      u8   segment target
SPD = RATEn[7:0]       u8   rate word
EXP = SPD[7:4]         u4   rate exponent / mode select
MAN = SPD[3:0]         u4   rate mantissa (ramp) or time constant (approach)
```

`LVLn[14:0]` is the envelope state. Its natural interpretation is a **linear
amplitude fraction**, `u1.13` after the gain field is extracted (§7): full
scale `0x7FFE` is a gain of 1.99988, and `0x4000` is exactly 1.0. `TGT`
addresses the same axis at 1/128 resolution:

```
level equivalent of TGT  =  TGT << 7          [E-13]
```

so `TGT = 0x80` is unity gain and `TGT = 0xFF` is 1.9922.

### 1.2 There is no companding table

**The TVA path contains no exponential/logarithmic conversion ROM and no
companding of any kind.** The level register is a linear amplitude and it is
applied to the sample by a straight multiply (§7). The perceptually
exponential decay of a note is produced by the *approach* recurrence (§4.5),
which is a first-order IIR toward the target, plus the host's choice of
segment targets. **No constant table of any kind is involved in this
chunk**, so nothing here needs a ROM dump to reimplement.

---

## 2. The global envelope counter `ECNT`

`ECNT` is a free-running **14-bit down-counter**, decremented once per
sample-tick, at the top of the tick, before any instance is evaluated.
`[E-8]`

```
ECNT <= (ECNT - 1) mod 2^14
```

Out of reset the counter is not zeroed: on the **first** sample-tick after
reset it is loaded from the slot-31 phase register (`R[0x30]:R[0x31]` with
`R[0x3E] = 31`) and the decrement is applied to that loaded value. From the
second tick onward there is no load path and the counter free-runs
forever. `[E-20]`

`ECNT` is the *only* time base of the envelope machinery. It supplies both

- the sub-LSB injection `DTH` (§4.2), and
- the update-enable divider (§4.3).

The absolute period of one sample-tick is

```
1 sample-tick = 25 * (SLOTS + 1) master clocks          [E-18]
```

where `SLOTS = R[0x3D][4:0] + 1` is the configured voice-slot count. Changing
the slot count therefore rescales every envelope time in this document.
With the oversampling bit `R[0x3C][6]` set the part emits **two** output
frames per sample-tick, so the envelope tick rate is then half the output
frame rate. `[E-19]`

---

## 3. Key state

Three signals gate the recurrence. All three are per voice slot.

```
KEY     = (committed voice mask AND pending voice mask)[slot]
SND     = R[0x1E][5]                    (the sounding latch)
ACTIVE  = KEY AND SND
START   = KEY AND NOT SND
```

`KEY` deserves care: host writes to `R[0x00..0x03]` load the *pending* mask;
the committed mask copies the pending mask only when the host **reads** any
of `R[0x00..0x03]`. Because `KEY` is the AND of the two, **clearing** a key
bit takes effect at the next sample-tick with no commit read, while
**setting** one requires the commit read. `[E-11]`

`SND` is set by the part at the end of any sample-tick in which `KEY = 1`.
It is **not** cleared when `KEY` goes low; the only thing that clears it is a
host write to `R[0x1E]`. Consequently `START` is asserted only on the first
sounding tick after the host has rewritten that control register. `[E-11]`

### 3.1 Key-on / key-off effect on the envelopes

At the end of every sample-tick in which `ACTIVE = 0`:

- `LVL0` and `LVL1` are forced to `0x0000`;
- `LVL2` is **not** cleared and keeps running (§4.7);
- the voice's pan and effect-send coefficients are forced to zero for that
  tick, so the voice contributes exactly zero to every mix bus.

Therefore:

- **Key-on always attacks from digital silence.** The first sounding tick
  begins with `LVL0 = LVL1 = 0` regardless of what the host left there.
  Writing a level register while a voice is not sounding is futile. `[E-11]`
- **Key-off is a hard mute on the same tick**, not a release. Any release
  shaping is the host's job, performed before the key bit is dropped.
- Re-raising `KEY` without a host rewrite of `R[0x1E]` resumes the voice on
  the very next tick with `SND` still set, so `START` is never asserted and
  the two TVA envelopes simply restart from zero. `[E-11]`

---

## 4. The per-tick recurrence

Evaluated once per sample-tick per instance. Inputs: `TGT`, `SPD`, the
current `LVL`, `ACTIVE`, `ECNT`. Outputs: the next `LVL` and a 15-bit gain
word `GAIN`.

### 4.1 Level register conditioning

```
L = LVL[14:0]
```

Bit 15 of the level register is **cleared in the register itself** at the top
of every tick, unconditionally — this happens even when the §4.3 write enable
is false and the recurrence's result is discarded. A host-written `0x8000`
therefore reads back as `0x8000` until the next sample-tick and as `0x0000`
after it, whatever the rate class. `[E-10]`

### 4.2 Sub-LSB injection `DTH`

There is **no fractional accumulator** in the envelope integrator. The four
bits below the level LSB are re-supplied every tick from a **bit-reversed
4-bit window of `ECNT`**:

```
DTH[i] = ECNT[MSB - i]   for i = 0..3
```

`MSB` depends on the rate class (§4.3). This is what lets a rate whose
nominal step is a fraction of one level LSB still advance: the injection
sweeps the whole 0..15 range as the counter runs, and the carry out of the
low four bits lands in the level. `[E-7]`

### 4.3 Rate class, tap window and update divider

The rate exponent selects one of five classes, which fixes both the `DTH` tap
window and how often the level register is allowed to update:

| class | `EXP` | `DTH` window (`MSB`..`MSB-3`) | level write enabled when |
|---|---|---|---|
| `FAST` | 0..11 | `ECNT[3:0]` | every tick |
| `D0` | 12 | `ECNT[5:2]` | `ECNT[1:0] == 0` (every 4 ticks) |
| `D1` | 13 | `ECNT[7:4]` | `ECNT[3:0] == 0` (every 16 ticks) |
| `D2` | 14 | `ECNT[9:6]` | `ECNT[5:0] == 0` (every 64 ticks) |
| `D3` | 15 | `ECNT[11:8]` | `ECNT[6:0] == 0` (every 128 ticks) |

`[E-6]`

The tap window climbs two bits per class, so the divider "should" be
4/16/64/**256**. It is not: `D3`'s enable is qualified on seven counter bits,
not eight, so **`D3` updates every 128 ticks while its dither window sits
where a 256-tick divider's would.** This is a property of the part, not
a rounding of the description; an implementation that uses 255 as the mask
diverges from the chip within the first 256 ticks. `[E-6]`

Independently of the class, **the write enable is forced true whenever
`ACTIVE = 0`.** For `ENV0`/`ENV1` this is invisible (their level registers
are cleared at the end of such a tick anyway); for `ENV2` it is the whole
mechanism of §4.7. `[E-14]`

Finally, the level write is inhibited altogether on the first sample-tick
after reset (§8).

### 4.4 Mode select

```
ramp mode      when EXP <= 10
approach mode  when EXP >= 11
```

`[E-1] [E-5]`

(On the first tick after reset the mode select is forced to *approach* for
every `SPD`; see §8.)

### 4.5 The two recurrences

Common terms — note the instance-2 gating, which is the only place the
instance index enters the arithmetic:

```
BASE = ((instance != 2) OR ACTIVE) ? (L << 4) : 0
ERR  = (TGT << 11) - BASE                       20-bit signed
N    = ERR[19]                                  sign of the error
```

`ERR` is the distance to the target expressed in **u15.4** units — the level
axis with four fractional bits. `(TGT << 11)` is `TGT << 7` (the level
equivalent of the target) shifted a further 4 places into that format. Both
operands stay inside the 20-bit signed range for every legal `TGT`, `L`.

**Approach mode** (`EXP >= 11`) — a first-order IIR toward the target:

```
S = (10 - MAN) mod 16
A = BASE + DTH + (ERR >>> S)                    20-bit
```

Ignoring the injection this is `L <- L + (TGT*128 - L) / 2^S`: an
exponential approach with a time constant of `2^S` *enabled* ticks per
e-fold (see §4.3 for how often a tick is enabled).
`MAN = 10` gives `S = 0`, i.e. an immediate jump to the target on every
enabled tick.

`MAN > 10` wraps the shift instead of clamping it:

| `MAN` | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `S` | 10 | 9 | 8 | 7 | 6 | 5 | 4 | 3 | 2 | 1 | **0** | **15** | **14** | **13** | **12** | **11** |

so the fastest and the slowest settings are adjacent codes. `[E-5]`

**Ramp mode** (`EXP <= 10`) — a linear ramp at a floating-point rate:

```
S    = 10 - max(EXP, 1)                                  0..9
MAG  = (MAN << 9) | (EXP != 0 ? 0x2000 : 0)              14-bit magnitude
STEP = N ? -(MAG + 64) : MAG
A    = (STEP >>> S) + ( ((instance != 2) OR ACTIVE) ? ((L << 4) + DTH) : 0 )
```

`MAG` is a 4-bit mantissa with an implicit leading one that is present for
every `EXP` except 0, and `EXP = 0` and `EXP = 1` share the same shift — the
classic denormal arrangement, giving a continuous rate scale across the
exponent-zero boundary.

The negation is *not* a clean two's complement: the sign flips the magnitude
through a bank of XOR gates that covers bits 19..6 only, leaving bits 5..0
untouched. Since `MAG` has zeros below bit 9, the result is exactly
`-(MAG + 64)`. A downward ramp is therefore faster than an upward ramp at the
same rate code by `64 >>> S` in u15.4 units: `[E-2]`

| `EXP` | 0..3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
|---|---|---|---|---|---|---|---|---|
| extra downward step (level LSB/tick) | 0 | 1/16 | 1/8 | 1/4 | 1/2 | 1 | 2 | 4 |

This is why `SPD = 0x00` is asymmetric: ascending it is exactly frozen, but
descending it still creeps down one level LSB every 16 sample-ticks, because
`-(0 + 64) >>> 9 = -1` and the injection only masks that on 15 ticks out of
16. `[E-1]`

Note that in ramp mode `DTH` is gated together with `BASE`; in approach mode
it is not. This asymmetry is only reachable on `ENV2` while the voice is
silent. `[E-14]`

### 4.6 Commit, overshoot and the gain word

Both modes converge to a single 20-bit accumulator `A`. The level-domain
result is

```
Q = A >>> 4                     16-bit signed
```

Ramp mode additionally recomputes the error *after* the step and compares
signs — this is the ramp's arrival detector:

```
ERR2 = (TGT << 11) - (Q << 4)
OVR  = ERR2[19] != N            (ramp mode only; OVR = 0 in approach mode)
```

Commit (only when the §4.3 write enable is true and §8 does not inhibit it):

```
LVL <- OVR ? (TGT << 7) : (Q AND 0x7FFF)
```

`[E-3]`

Gain word:

```
GAIN(ENV0) = Q AND 0x7FFE                       i.e. { Q[14:1], 0 }
GAIN(ENV1) = OVR ? (TGT << 7) : (Q AND 0x7FFE)
GAIN(ENV2)   not wired to the amplitude path
```

Bit 0 of the gain word is always zero: the least significant bit of the level
register does not reach the multiplier. `[E-10]`

**`ENV0` does not get the overshoot substitution that `ENV1` gets.** On an
overshoot tick, `ENV1` presents the clean target while `ENV0` presents the
overshot accumulator masked to 14 bits. When a ramp overshoots past full
scale this masking wraps, and because the level register is snapped back to
the target while the ramp step stays positive, **the overshoot condition then
repeats on every subsequent tick**: an `ENV0` parked at `TGT = 0xFF` with a
nonzero ramp rate settles at a *wrapped* gain of about 0.045x instead of
1.99x, permanently, while `ENV1` under identical settings delivers 1.99x.
`[E-4]`

### 4.7 Instance 2 while the voice is silent

For `ENV2` with `ACTIVE = 0` the level feedback is removed from the error
term (`BASE = 0`), so the recurrence becomes **memoryless** — the stored
level no longer depends on its previous value:

```
approach:  LVL <- ( DTH + ((TGT << 11) >>> S) ) >>> 4
ramp:      LVL <- ( STEP >>> S ) >>> 4          (STEP is positive: N = 0)
```

With `MAN = 10` (`S = 0`) the approach form lands exactly on `TGT << 7`. For
any other setting the register holds `target / 2^S`, not the target. Because
the write enable is also forced true when silent, this happens on **every**
tick a voice is idle, so a silent voice's filter coefficient word is pinned
to this value rather than frozen. `[E-14]`

---

## 5. Rate tables

### 5.1 Ramp mode — level LSB per sample-tick

```
step = MAN / 16                        for EXP = 0
step = (16 + MAN) * 2^(EXP - 5)        for EXP = 1..10
```

| `EXP` | `MAN=0` | `MAN=8` | `MAN=15` | ticks 0 -> full scale (`MAN=8`) |
|---|---|---|---|---|
| 0 | 0 (see §4.5) | 0.5 | 0.9375 | 65 534 |
| 1 | 1.0 | 1.5 | 1.9375 | 21 845 |
| 2 | 2.0 | 3.0 | 3.875 | 10 922 |
| 3 | 4.0 | 6.0 | 7.75 | 5 461 |
| 4 | 8.0 | 12.0 | 15.5 | 2 731 |
| 5 | 16 | 24 | 31 | 1 365 |
| 6 | 32 | 48 | 62 | 683 |
| 7 | 64 | 96 | 124 | 341 |
| 8 | 128 | 192 | 248 | 171 |
| 9 | 256 | 384 | 496 | 85 |
| 10 | 512 | 768 | 992 | 43 |

`SPD = 0x00` holds an ascending envelope perfectly still, but is **not** a
freeze in the descending direction — see the note in §4.5.

### 5.2 Approach mode — e-folding time

An e-fold takes `2^S` **enabled** ticks, with `S` from the table in §4.5,
and enabled ticks arrive at the class rate of §4.3: every tick for
`EXP = 11`, then every 4 / 16 / 64 / 128 ticks for `EXP = 12..15`. So

```
e-fold in sample-ticks = 2^S * class_divider
```

The fastest approach is `EXP = 11, MAN = 10` (immediate, every tick); the
slowest is `EXP = 15, MAN = 11` (`S = 15`, one enabled tick in 128) — an
e-fold every 2^15 * 128 = 4 194 304 sample-ticks.

---

## 6. Host writes to a running envelope

- **Rate/target register.** The new `TGT`/`SPD` take effect on the next
  sample-tick. Nothing is restarted or re-latched; the level register is
  untouched, so the envelope continues from wherever it is toward the new
  target at the new rate. If the write flips the sign of the error, a ramp
  reverses direction on that same next tick. This is how the host walks a
  note through attack/decay/sustain/release segments. `[E-13]`
- **Level register.** The write forces the level. It is visible to read-back
  immediately; bit 15 is cleared at the top of the next tick, and that tick's
  update then overwrites it per §4.5 — *unless* the class divider inhibits
  the write, in which case the poked value survives for up to 127 ticks.
  `[E-12]`
- **Atomicity.** Both bytes of a 16-bit register share one staging latch and
  commit together on the odd-address byte, so no tick ever sees a half-written
  register.
- A write that lands between two sample-ticks is seen in full by the later
  tick; there is no partial-tick effect.

---

## 7. Applying the gain to the sample path

The two TVA stages are applied in series to the per-voice sample `x` (a
20-bit signed value; `math-filter.md` specifies which tap supplies it):

```
TVA(x, GAIN):
    Ph = sext20(x) * GAIN[14:8]                 s20 x s8 -> 27-bit signed
    Pl = sext20(x) * GAIN[7:1]                  s20 x s8 -> 27-bit signed
    -- both coefficient operands occupy an 8-bit signed port whose top bit
    -- is always 0 here, so they behave as u7
    return sext20(Ph >>> 6) + sext20(Pl >>> 13) + ( Ph[5] OR Pl[12] )

y1 = TVA(x,  GAIN(ENV0))
y2 = TVA(y1, GAIN(ENV1))
```

`y2` is what the pan/mix stage receives (`math-mixer.md`).

Points that an implementation gets wrong if it simplifies:

- The 14-bit gain field is **split into two 7-bit halves** fed to two
  separate multiplies with different post-shifts (`>>> 6` for the high half,
  `>>> 13` for the low half). Recombining them into a single 20x14 product
  gives different bits, because each partial is post-shifted and truncated
  on its own before the two are added.
- **Each shifted partial is truncated to 20 bits and sign-extended before the
  add.** With a gain above 1.0 and a large `x` this wraps, and the wrap is
  audible; there is no saturation anywhere.
- The rounding is **one shared carry-in**, `Ph[5] OR Pl[12]` — the
  most-significant dropped bit of each partial, OR-ed. The correction is
  therefore at most +1 LSB, never +2, and it is not independent per partial.
  `[E-9]`

Informative closed form (not normative — do not implement from it):

```
y  ~=  x * GAIN[14:1] / 8192          | error | < 1 LSB   (measured max 0.985)
```

so each stage is a linear gain in `u1.13` covering 0 .. 1.99988, and the two
stages in series cover 0 .. 3.9995.

---

## 8. Reset behaviour

On the **first** sample-tick after reset the part produces output but commits
no state: level registers, phase registers and sample-path registers keep
whatever the host wrote into them, and the sounding latch is not set. From
the second tick onward everything commits normally. `[E-15]`

Two second-order consequences of that first tick are observable and must be
reproduced:

1. The mode select is qualified by the same first-tick inhibit, so on that
   one tick **every rate code takes the approach recurrence**, including
   `EXP <= 10`. Nothing is stored, but the gain word computed from the
   pre-loaded level is the approach-mode value, and it is applied to that
   tick's sample. `[E-15]`
2. `ECNT` is loaded from the slot-31 phase register on that tick (§2), which
   sets the phase of every class divider for the rest of time. `[E-20]`

---

## 9. Worked micro-vectors

Single voice, one slot per scan, sample presented to the TVA held at
`0x01000`, `ENV1` pinned at unity (`TGT = 0x80`, level `0x4000`).

Attack ramp, `TGT = 0xC0`, `SPD = 0x85` (`EXP = 8`, `MAN = 5`, +168 level LSB
per tick, target level `0x6000`):

```
tick :  LVL0     GAIN0
   1 :  0x00A8   0x00A8
   2 :  0x0150   0x0150
   3 :  0x01F8   0x01F8
 ...
 146 :  0x5FD0   0x5FD0
 147 :  0x6000   0x6078   <- arrival: LVL0 snapped to TGT<<7
 148 :  0x6000   0x60A8   <- and the ENV0 gain word settles one full step
 149 :  0x6000   0x60A8      above the target, permanently
```

`ENV1` under the same settings presents `0x6000` from tick 147 onward.

In general, once a ramp has arrived, `ENV0`'s gain word settles at

```
GAIN(ENV0)_steady = ( (TGT << 7) + step ) AND 0x7FFE
```

which is a small positive gain error for most targets and a catastrophic
wrap when `(TGT << 7) + step` exceeds `0x7FFF`. `[E-21]`

Gain wrap, `TGT = 0xFF`, `SPD = 0xAF` (`EXP = 10`, `MAN = 15`, +992 per
tick), `LVL0` pre-loaded with `0x7F00`:

```
tick :  LVL0     GAIN0    (GAIN1 for the same settings)
   1 :  0x7F80   0x02E0    0x7F80
   2 :  0x7F80   0x0360    0x7F80
   3 :  0x7F80   0x0360    0x7F80     ... indefinitely
```

Both blocks are the §4.6 asymmetry, and both are driven directly on the
emulator under `[E-4]`.

---

## 10. Reproducing the observations

These observations were taken on the emulator with the part parked so that the
amplitude trajectory is recoverable bit-exactly from the output frames.
Reproduce the setup and you can re-derive every number above:

- `R[0x3C] = 0x00` — output stage pass-through: no dither feedback, no noise
  injection, no oversampling, so the posted left sample is exactly
  `mix_accumulator * 4096`.
- `R[0x3D] = 0x00` — one voice slot per scan.
- voice pan high byte `0x40` — the pan multiply becomes an exact identity on
  the left channel.
- all effect coefficient registers at their reset value — the reverb/chorus
  network contributes zero.
- wave ROM reads returning `0x00` — the interpolator contributes zero, so the
  sample presented to the TVA is whatever the host poked into the voice's
  bank-1 word 3 (`R[0x29]`/`R[0x2A]`/`R[0x2B]`).

Under that setup, `left_sample >>> 12` **is** `y2`, and the level registers
are read back directly over the host bus. Both are observables at
the module boundary; no internal probe is used.

---

## 11. Claim ledger

All twenty-one claims are **bit-exact verified**. None are correlated-only
`[C]` and none are open `[O]`.

| tag | claim | status |
|---|---|---|
| E-1 | ramp step: mantissa, implicit bit, exponent shift, `EXP=0/1` sharing | bit-exact |
| E-2 | downward ramp: `-(MAG+64)` negation | bit-exact |
| E-3 | overshoot detector snaps `LVL` to `TGT << 7` | bit-exact |
| E-4 | `ENV1` substitutes the target into the gain on overshoot, `ENV0` does not (incl. the permanent gain wrap) | bit-exact |
| E-5 | approach recurrence and the `MAN > 10` shift wrap | bit-exact |
| E-6 | tap windows and dividers 1/4/16/64/**128** | bit-exact |
| E-7 | `DTH` is a bit-reversed counter window injected below the level LSB | bit-exact |
| E-8 | `ECNT` is a shared 14-bit down-counter, one decrement per sample-tick | bit-exact |
| E-9 | two 20x7 partials, `>>> 6` / `>>> 13`, shared round carry, 20-bit wrap | bit-exact |
| E-10 | gain field is `LVL[14:1]`; bit 0 dropped, bit 15 cleared each tick even when the update is inhibited | bit-exact |
| E-11 | key-on/key-off level forcing, `SND` latch semantics, mask AND | bit-exact |
| E-12 | host level write: immediate, overwritten by the next enabled update | bit-exact |
| E-13 | host rate/target write: next tick, no restart | bit-exact |
| E-14 | `ENV2` memoryless while silent; forced write enable | bit-exact |
| E-15 | nothing commits on the first tick after reset; mode forced to approach | bit-exact |
| E-16 | randomised cross-check of the whole envelope + amplitude datapath | bit-exact |
| E-17 | one counter value per scan, one advance per scan, independent per voice | bit-exact |
| E-18 | `25 * (SLOTS + 1)` master clocks per sample-tick | bit-exact |
| E-19 | oversampling bit doubles output frames, not envelope ticks | bit-exact |
| E-20 | `ECNT` preload out of reset from the slot-31 phase register | bit-exact |
| E-21 | every rate table and worked vector printed above reproduces | bit-exact |

Re-checked in full on the mk2: no delta (`mk2-deltas.md` §5, D1-I1).

### Not covered here

- Which sample tap feeds the TVA (`R[0x1C][1]`) — `math-filter.md`.
- What `ENV2`'s level word means once it reaches the filter — `math-filter.md`.
- What `ENVG`'s level word modulates — `math-effects.md` §6.2 and §6.6.
- Pan, effect sends, mix accumulation and the output stage — `math-mixer.md`.
- The mk2 revision is covered by `mk2-deltas.md`. This chunk needs **no** mk2
  amendment: all three generator instances, the shared counter, the rate
  classes and dividers, the ramp and approach recurrences, the overshoot
  detector and the two-partial gain multiply are bit-identical on both
  revisions, checked over 220 passes of eight slots with random target/rate
  words and key changes mid-flight (`mk2-deltas.md` §5, D1-I1).

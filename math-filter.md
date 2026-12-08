<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# C5 — TVF (time-variant filter) datapath, SC-55 mk1 PCM/synthesis ASIC (mk1 baseline; `mk2-deltas.md` §3 gives the mk2 form of §3 and §5)

Every voice slot carries one two-pole time-variant filter between the
pitch/interpolation stage and the amplitude stage. This chunk specifies its
arithmetic exactly: node widths, the order of the multiplies and adds, where
each product is truncated and where a round bit is injected, how the register
fields become coefficients, how the filter's own envelope drives the
coefficient word, what the state does across key transitions, and how the
datapath behaves when a node overflows.

Register names, field names and the "service pass" unit are C1's
(`regmap.md`); one pass is one slot-tick in `BUNDLE-README.md`'s notation.
Confidence tags are C1's as well:

- **[P] proven** — machine-checked against the emulator: a documented
  stimulus on the host port produces the documented observable.
- **[C] correlated** — derived analytically from [P] facts, or requiring a
  quantity another chunk owns.
- **[O] open** — not resolved.

---

## 1. Position in the voice datapath

Per voice slot, once per service pass:

```
   interpolator output  XIN ──►  TVF  ──►  amplitude stage ──►  pan / mix
                                  │
                     LEV2         coefficient word   (R[0x36])
                     VCTL[14:8]   FCOEF, damping     (R[0x1C])
                     VCTL[1]      TAP, output select (R[0x1C])
```

`XIN` is the 20-bit interpolator output of that pass, described in
`math-pitch.md`. It is a datapath node, not a register: the delta-PCM
reference `SREF` plus that pass's three interpolation terms, reduced to 20 bits
(§3) on entry to the filter.

The filter runs for **every** serviced slot on **every** pass, active or not —
there is no per-voice filter enable. On an inactive slot the result is normally
wiped by the inactive-clear of §7 before anything can read it. [P] (C5-N2)

The filter is evaluated **before** that pass's envelope generators run, so the
coefficients it uses are the register contents left by the previous pass or by
an intervening host write — never the values the generators produce in the same
pass. [P] (C5-O1)

---

## 2. Registers this chunk uses

| Register | Offset | Role in the TVF |
|---|---|---|
| `FLP`  | `R[0x28]` | low-pass integrator state, 20-bit; also the `TAP`=0 output node |
| `FBP`  | `R[0x2C]` | band-pass integrator state, 20-bit (C1's "feedback node") |
| `LEV2` | `R[0x36]` | cutoff coefficient word, 16-bit |
| `VCTL` | `R[0x1C]` | damping coefficient `FCOEF`, output select `TAP` |
| `ENVA2`| `R[0x1A]` | target/rate word of the generator that drives `LEV2` |

`FLP` and `FBP` read back through the host port at their full 20-bit
architectural width.

**`LEV2` as a coefficient word:**

| bits | name | meaning |
|---|---|---|
| `[15:8]` | `FC_H` | coarse cutoff coefficient, **signed** 8-bit, weight 2⁻⁶ |
| `[7:1]`  | `FC_L` | fine cutoff coefficient, unsigned 7-bit, weight 2⁻¹³ |
| `[0]`    | — | ignored by the filter [P] |

**`VCTL` as a filter word:**

| bits | name | meaning |
|---|---|---|
| `[15]`   | — | no effect on the filter [P] |
| `[14:8]` | `FCOEF` | damping coefficient, unsigned 7-bit, weight 2⁻⁶ |
| `[7:2]`  | — | no effect on the filter [P] |
| `[1]`    | `TAP` | 0 = low-pass node `FLP`, 1 = difference node `FDIF` |
| `[0]`    | `IRQEN` | not a filter field |

There are **no lookup tables in the TVF datapath**. `LEV2` is used directly as
a linear coefficient; no exponential or table conversion happens inside the
chip. Any exponential cutoff scaling in a Roland instrument is done by firmware
before the word is written. [P] — an exhaustive sweep of both coefficient
fields reproduces bit-exactly against a table-free model (C5-F1, C5-F2). This
upgrades C1 §3.8's [C] on `FCOEF`'s role to [P], with the weight pinned.

---

## 3. Arithmetic primitives

The whole voice datapath is 20-bit two's complement. Three primitives account
for all of it.

That is the mk1. **On the mk2 the three primitives of this section do not apply
inside the TVF**: the reductions are absent and the integrator state is carried
wider. Everything else in this chunk — the coefficient decode, the recurrence
topology, the shift amounts, the carry injections, the operand ages, the tap
select, the key-transition rules — is unchanged. `mk2-deltas.md` §3 is the
normative statement.

**`sx20(v)`** — reduce to 20 bits, sign-extended:
`sx20(v) = ((v mod 2²⁰) xor 2¹⁹) − 2¹⁹`.

**Adder cell** `add(a, b, cin) = sx20(a) + sx20(b) + cin`. Both operands are
reduced to 20 bits *before* the add. The sum is not reduced at the adder
output, but every consumer applies `sx20` again, so the visible node width is
20 bits and the visible behaviour is modulo-2²⁰ wraparound.

**Multiplier** `mul(a, k) = sx20(a) · k`, with `k` an 8-bit signed coefficient.
The full-width product is kept intact until it reaches an adder input, where it
is right-shifted and then reduced by that adder's `sx20`.

**Rounding.** A product is never rounded by adding a constant. It enters the
adder as `product >> s` (arithmetic, floor) with the discarded MSB
`(product >> (s−1)) & 1` injected into that adder's carry-in — round-half-up at
weight 2⁻ˢ of the product. Two products landing on the same adder chain are
rounded **independently**, each with its own carry injection; they are not
summed at full precision first. [P]

**There is no saturation anywhere in the TVF.** Neither the adders nor the
shifted product inputs clamp: a value that leaves the box wraps. The box is 20
bits on the mk1 and the wider state width of `mk2-deltas.md` §3.5 on the mk2;
neither revision clamps. This is
audible — a saturating datapath produces different samples on every one of the
408 overflow points tested. [P] (C5-S1)

---

## 4. Coefficients

```
FC_H  = sign_extend_8(LEV2[15:8])     range -128 .. +127
FC_L  = LEV2[7:1]                     range    0 .. +127
FCOEF = VCTL[14:8]                    range    0 .. +127
```

With datapath weights 2⁻⁶ for `FC_H` and `FCOEF`, and 2⁻¹³ for `FC_L`, the real
coefficients are

```
F = FC_H/2^6 + FC_L/2^13 = (FC_H·128 + FC_L) / 2^13
Q = FCOEF/2^6
```

Because `FC_L` occupies exactly the seven bits below `FC_H`, this collapses to
a single s1.14 reading of the register word with bit 0 masked off: [C]

```
F = sign_extend_16(LEV2 & 0xFFFE) / 2^14
```

Normal operating range (bit 15 held clear by the driving generator, §6):

```
F ∈ [0, 16383/8192]  = [0, 1.99988],  step 1/8192
Q ∈ [0, 127/64]      = [0, 1.984375], step 1/64
```

`FCOEF` is a **damping** coefficient, not a resonance amount: `FCOEF = 0` is
the undamped (maximum resonance, self-oscillating) setting and `FCOEF = 127`
the most damped. [C]

---

## 5. The per-pass recurrence

One service pass, all values 20-bit two's complement:

```
  Phi = mul(FBP, FC_H)                        ; 20 x s8
  Plo = mul(FBP, FC_L)                        ; 20 x u7
  Pq  = mul(FBP, FCOEF)                       ; 20 x u7

  t     = add(FLP,  Phi >> 6,  (Phi >> 5)  & 1)
  FLP'  = add(t,    Plo >> 13, (Plo >> 12) & 1)     ; -> R[0x28]
  D     = add(FLP', Pq  >> 6,  (Pq  >> 5)  & 1)

  FDIF  = add(XIN, D xor 0xFFFFF, 1)                ; = XIN - D, 20-bit wrapping

  Qhi   = mul(FDIF, FC_H)
  Qlo   = mul(FDIF, FC_L)
  u     = add(FBP,  Qhi >> 6,  (Qhi >> 5)  & 1)
  FBP'  = add(u,    Qlo >> 13, (Qlo >> 12) & 1)     ; -> R[0x2C]

  y     = sx20( TAP ? FDIF : FLP' )                 ; -> amplitude stage
```

`mk2-deltas.md` §3.2 prints the same block with the mk2's reductions removed;
the two differ in no other respect.

In ordinary notation:

```
  FLP[n]  = FLP[n-1] + rnd(FBP[n-1]·F)
  FDIF[n] = XIN[n] - FLP[n] - rnd(FBP[n-1]·Q)
  FBP[n]  = FBP[n-1] + rnd(FDIF[n]·F)
```

— a Chamberlin state-variable filter whose low-pass integrator is updated
*before* the difference node is formed, and whose damping term is taken from
the **previous** pass's band-pass state. [P] (C5-R1..R4)

`rnd(v·F)` above is shorthand for the pair of independently rounded partial
products written out in the block, **not** a single rounding of the full
product: the coarse and fine terms are separately floored and separately
carry-injected, and the coarse term is additionally reduced to 20 bits before
its add. The compact form is a description; the block is the specification.

Points a re-derivation gets wrong if it is not careful, all [P]:

* the subtrahend `D` uses `FLP'`, the value written this pass, not `FLP[n-1]`.
* the damping product uses `FBP[n-1]`, not `FBP'`.
* both integrators use the *same* pair of coefficient shifts (`>>6` coarse with
  round bit 5, `>>13` fine with round bit 12); they are not scaled differently.
* the subtraction forming `FDIF` is a one's-complement add with carry-in 1, so
  it wraps at 20 bits exactly like every other node — it does not clamp.
* `XIN` is reduced by `sx20` at the adder, so the interpolator may hand over a
  wider intermediate without changing the result.
* the word written to `R[0x28]` is `FLP'`; the word written to `R[0x2C]` is
  `FBP'`. `FDIF` has no register.

### 5.1 Output tap

`TAP` selects which node feeds the amplitude stage: `0` → `FLP'` (low-pass),
`1` → `FDIF` (the difference node, high-pass in the transfer-function sense of
§9). The band-pass state `FBP'` is never routed out; it is internal state only.
[P] (C5-R4)

---

## 6. `LEV2`: coefficient register and envelope accumulator in one

`LEV2` is simultaneously the filter's coefficient register and the level
accumulator of the third TV envelope generator — the same generator structure
`math-envelope.md` documents for the two amplitude envelopes, instantiated once
more with `ENVA2` as its target/rate word. There is no separate "filter
envelope depth" or "cutoff base" register: the generator writes the coefficient
in place. [P] (C5-E1)

This instance differs from the two amplitude instances in three ways, all [P]:

1. **Bit 15 is masked off unconditionally every pass** — `LEV2 ← LEV2 & 0x7FFF`,
   applied by the generator whether or not it goes on to write a new level, and
   applied *after* the filter has already sampled the word (§1). In steady
   state the coefficient is therefore non-negative.
2. **On an inactive voice the level feedback term is suppressed.** The
   generator's error term normally computes `TARGET − level`; for this instance
   with the voice inactive the `level` term is dropped from both the linear and
   the exponential rate branch, and the accumulate-back of `level` in the
   exponential branch is dropped too. The word therefore converges to a pure
   function of the `TARGET` and `RATE` fields instead of tracking from its own
   previous value. (This is the mechanism behind C1 §3.9's observation that the
   word settles near zero on an inactive voice regardless of `TARGET`: with the
   feedback removed, the settled value is the *rate-attenuated* target, not the
   target.)
3. **It emits no multiplier word.** The amplitude instances also drive the gain
   stages; this one drives nothing but its own register.

The complete recurrence for this instance — both rate branches and the mode
decode — is `math-envelope.md` §4 taken at instance index 2, and it is checked
bit-exactly over 3000 random `(TARGET, RATE, level, key state, counter)`
points. [P] (C5-E1, C5-E2)

### 6.1 Host writes to `LEV2`

A host write lands on the coefficient register itself, so it takes effect on
the *next* pass's filter evaluation and is then subject to the generator's
update at the end of that pass.

A host write with bit 15 set therefore gives **exactly one pass of negative
`FC_H`** (`F` down to −2.0) before the mask of §6(1) clears it. The datapath
does not special-case it: it is an ordinary signed multiply, and the resulting
state is bit-exact against the model. [P] (C5-S2)

---

## 7. Key transitions and state initialisation

C1 §3.8 defines the terms: a slot is **active** on a pass only if it is
key-enabled *and* `VCFG[5]` (`RUN`) was already set; the pass on which `RUN`
goes 0→1 is the **key-on pass** and is not active.

* While a voice is **not active**, at the end of every pass the device clears
  `FBP`, `FLP` and `SREF` (and the amplitude levels `LEV0`, `LEV1`) to zero.
  The filter still runs on those passes and still writes its results into
  `FLP`/`FBP`; the clear then overwrites them. The sole exception is the first
  pass out of reset, where the clear is suppressed and the filter's own results
  survive — see §7.1. [P] (C5-K1, C5-N2)
* **`LEV2` is not in that clear list.** Its generator keeps running through
  key-off in the suppressed-feedback mode of §6(2), so the coefficient a note
  finds at key-on is whatever `ENVA2` had driven it to — neither zero nor the
  previous note's value. [P] (C5-K2)
* The key-on pass is itself inactive, so it too ends with the integrators
  cleared. **Every note therefore begins with `FLP = FBP = 0`; filter state is
  never carried across notes, and a preloaded state written before key-on is
  destroyed.** [P] (C5-K3) On the mk2 the clear wipes the wider state
  completely, not merely its low 20 bits, so C5-K3 holds unchanged on both
  revisions.
* The first fully active pass runs the recurrence of §5 from zero state with
  that pass's `XIN`. [P]

### 7.1 First service pass out of reset

On the device's first pass after reset the envelope level write-backs and the
inactive-clear are both suppressed, but **the filter's own state writes are
not**: `FLP` and `FBP` advance by exactly the recurrence of §5, whether the
voice is key-enabled or not. The only effect on `LEV2` is the unconditional
bit-15 mask. [P] (C5-N1, C5-N2)

---

## 8. Bypass and degenerate settings

There is no filter-enable bit. Bypass is a configuration, not a control:

* **Transparent bypass** — `LEV2 = 0x0000` with `TAP = 1` and zero state passes
  the input through **bit-exactly**, `y = sx20(XIN)`, for every 20-bit `XIN`
  including both extremes and for any `FCOEF`. With `F = 0` both integrators
  are frozen, so the zero state that key-on guarantees (§7) persists and the
  identity holds for the whole note. [P] (C5-B1)
* **Frozen / DC** — `LEV2 = 0x0000` with `TAP = 0` holds `FLP` at its current
  value forever and emits it as a constant. A note keyed on into this setting
  is silent; a host-written `FLP` is emitted as a DC level. [P] (C5-B2)
* `FCOEF = 0` does **not** disable resonance — it removes damping and makes the
  section lossless (§9).
* `FC_L` alone (`FC_H = 0`) covers `F` from `1/8192` to `127/8192` in `1/8192`
  steps; the coarse field is not needed for the lowest cutoffs.

---

## 9. Stability, ringing and overflow

With the rounding and the wrap removed, the recurrence of §5 has the
characteristic polynomial [C]

```
z² + (F² + QF − 2)·z + (1 − QF) = 0
```

and the transfer functions

```
FLP(z)/XIN(z)  = F² z⁻¹ / D(z)        FDIF(z)/XIN(z) = (1 − z⁻¹)² / D(z)
D(z) = 1 + (F² + QF − 2) z⁻¹ + (1 − QF) z⁻²
```

so `TAP = 0` is a two-pole low-pass and `TAP = 1` a two-pole high-pass sharing
one pole pair. Consequences, all [C] (analytic; the underlying arithmetic is
[P]):

* For complex-conjugate poles the radius is `sqrt(1 − QF)`: the decay of a ring
  is set by the *product* `Q·F`, not by `FCOEF` alone. Cutoff and resonance are
  not independent controls.
* Small-`F` corner frequency `f_c ≈ F·f_pass / 2π`, with `f_pass` the voice
  service rate from `regmap.md`. At `F = 1.99988` the resonant angle reaches
  0.4965 cycles/pass, i.e. essentially Nyquist.
* The stability region is `F² + 2QF < 4` together with `0 < QF < 2`. Both
  bounds are **reachable with legal register values**, so an implementer must
  not assume the loop is always stable:

  | `FCOEF` | `Q` | largest stable `F` | equivalent `LEV2` |
  |---:|---:|---:|---:|
  | `0x00` | 0.000 | 2.000 — marginal for every `F` | — |
  | `0x10` | 0.250 | 1.766 | `0x70FF` |
  | `0x20` | 0.500 | 1.562 | `0x63F0` |
  | `0x40` | 1.000 | 1.236 | `0x4F1B` |
  | `0x7F` | 1.984 | 0.833 | `0x3550` |

* With `FCOEF = 0` the poles sit exactly on the unit circle for every `F` in
  range: a lossless oscillator ringing forever at `F/2π` cycles/pass. A note
  left in that state does not decay through the filter — only the amplitude
  stage silences it.
* `F = 1, Q = 1` places both poles at the origin: a dead-beat response that
  settles in two passes.

**Past the stability edge the behaviour is wraparound, not clipping.** Because
§3 has no saturation, an unstable `(F, Q)` grows until a node crosses ±2¹⁹ and
folds through the opposite rail, producing a hard wrap-buzz rather than a
clipped square. Exercised deliberately: of 68 free-running configurations
spanning the whole `F` range and held for 48 passes each, 64 wrapped, and the
model reproduced every pass of every one of them bit-exactly. [P] (C5-T1,
C5-T2)

On the mk2 the same instability grows for many more passes before it folds,
because the fold happens at the wider state width instead of at 2¹⁹ — so an
unstable setting that buzzes immediately on the mk1 first sweeps the whole
20-bit output range on the mk2. Both eventually wrap; neither clips.

The same is true of transient overflow at otherwise stable settings: with a
large `FBP` and a large `FC_H`, the term `Phi >> 6` exceeds 20 bits before it
ever reaches the adder, and it is the *shifted product* that wraps, not just
the sum. [P] (C5-S1)

---

## 10. Claim ledger

Every claim below is machine-checked against the emulator.

| id | claim | tag |
|----|-------|-----|
| C5-R1 | `FLP` recurrence, including the split coarse/fine rounding | P |
| C5-R2 | `FBP` recurrence | P |
| C5-R3 | `FDIF` node, its operand ages, and the wrapping subtract | P |
| C5-R4 | output tap selection by `VCTL[1]` | P |
| C5-F1 | `LEV2` field split, signedness of `FC_H`, ignored bit 0 | P |
| C5-F2 | `FCOEF` field position and 2⁻⁶ weight | P |
| C5-F3 | `VCTL[15]` and `VCTL[7:2]` do not reach the filter | P |
| C5-S1 | no saturation: every node and every shifted product wraps at 2²⁰ | P |
| C5-S2 | host-written `LEV2[15]` gives one pass of negative `FC_H` | P |
| C5-B1 | `LEV2 = 0` with `TAP = 1` is a bit-exact bypass | P |
| C5-B2 | `LEV2 = 0` with `TAP = 0` freezes both integrators | P |
| C5-K1 | inactive passes clear `FBP`, `FLP`, `SREF`, `LEV0`, `LEV1` | P |
| C5-K2 | `LEV2` survives key-off; its generator keeps running | P |
| C5-K3 | the key-on pass leaves both integrators at zero | P |
| C5-N1 | the first pass out of reset still advances the integrators | P |
| C5-N2 | the filter also runs on inactive slots | P |
| C5-O1 | coefficients sampled before the same pass's generator update | P |
| C5-O2 | per-voice private filter state and coefficients | P |
| C5-E1 | `LEV2` generator recurrence, voice active | P |
| C5-E2 | `LEV2` generator drops the level feedback when inactive | P |
| C5-T1 | multi-pass chaining introduces no extra rounding | P |
| C5-T2 | unstable settings wrap rather than clip | P |
| §4 | single s1.14 reading of `LEV2 & 0xFFFE` | C — algebraic identity over the two [P] fields |
| §9 | transfer functions, pole radius, stability region | C — z-transform of the [P] recurrence with rounding and wrap removed |
| §9 | `f_c` in Hz | C — needs the voice service rate from `regmap.md` |

Nothing in this chunk is [O].

Every claim in this ledger was re-checked on the mk2 revision. All of them hold
there except C5-S1's *20-bit* qualifier and the three primitives of §3, which
`mk2-deltas.md` §3 replaces; the tap select, the field decode, the bypass
identities, the key-transition rules and the coefficient generator are
bit-identical on both. [P]

### Verification method

The emulator's PCM chip was driven through nothing but its 64-byte host register
window and its service-pass clock — the bus adapter between the two carries no
arithmetic of its own — and only externally observable words were compared:

* `FLP` and `FBP` read back through the window;
* the selected filter output `y`, read at the **left output pin**. Setting both
  amplitude multipliers to exactly `0x4000` and the left `PAN` leg to `0x40`
  makes the whole post-filter chain a bit-exact identity, and the configuration
  byte disables the dither/noise injection and the accumulator feedback, so the
  pin carries `sx20(y) << 12` one pass later;
* `LEV2` read back through the window.

Direct control of the filter input `XIN` is obtained by holding the wave ROM
blank and `PITCH` at zero, which degenerates the interpolator to
`XIN = sx20(SREF)` — a host-writable word. That is a property of the rig, not
of the chip: in normal operation `XIN` is the full interpolator output of
`math-pitch.md`, and §5 applies to it unchanged because the filter reduces its
input with `sx20` at the adder in any case.

The suite is mutation-checked: perturbing any single operand age, shift amount
or round bit in the model turns claims red rather than passing silently.

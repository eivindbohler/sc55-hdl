<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# C4 — Pitch, phase, sample fetch and interpolation datapath

Roland SC-55 mk1 PCM/synthesis ASIC. Behavioural specification of everything
between a voice's `PITCH` register and the s20 word it hands to the filter
(C5): phase accumulation, wave ROM address generation, block-exponent
expansion of the stored delta stream, and the fractional-phase interpolator.

Register names, offsets, field layouts and ownership are C1's (`regmap.md`);
this chunk uses them unchanged and specifies what the device *computes* with
them. Every recurrence below has been executed as a bit-exact model against
the emulator and asserted to reproduce its host-readable state, pass
for pass. Verification status per claim is tabulated in S13.

---

## S1 Scope and conventions

Notation follows `BUNDLE-README.md`. In addition:

- `x ≫ n` is an arithmetic (sign-propagating) right shift; `x[b:a]` is a bit
  field; `⊕` is XOR.
- A **service pass** (C1 §2.5) is one sample-tick: `N` voice slot-ticks plus
  one mix/effect slot-tick.
- `REG(s)` names slot `s`'s copy of a paged register; a bare `REG` means the
  slot currently being serviced.
- Every register survives a slot-tick unchanged unless a write-back is named
  here.

### S1.1 The registers this chunk touches

| register | offsets | width | role in C4 |
|---|---|---|---|
| `SPTR` | `R[0x04]`–`R[0x07]` | 20 | current wave ROM sample pointer |
| `SSTOP` | `R[0x0C]`–`R[0x0F]` | 20 | terminal address (the compare target) |
| `SLOOP` | `R[0x08]`–`R[0x0B]` | 20 | loop / turn address |
| `SREF` | `R[0x24]`–`R[0x27]` | 20 | delta accumulator |
| `PITCH` | `R[0x10]`–`R[0x11]` | 16 | phase increment |
| `VCFG` | `R[0x1E]`–`R[0x1F]` | 16 | `NIB`, `HIADR`, `DIR`, `LOOPMODE`, `RUN`, `PSRC` |
| `PHASE` | `R[0x30]`–`R[0x31]` | 16 | `PPDIR`, `IRQLAT`, phase fraction |
| `VCTL` | `R[0x1C]`–`R[0x1D]` | 16 | C4 uses bit 0 (IRQ enable) and bit 1 (output tap) |
| `SLOTCFG` | `R[0x3D]` | 8 | slot count `N`, wave ROM bank granularity |

`FRAC` is written for `PHASE[13:0]`, the phase fraction. C1 §3.8 and §3.9
give the field tables; nothing here contradicts them.

---

## S2 State inventory

Per voice slot, the C4 datapath owns exactly this state:

| state | width | held in | written by |
|---|---|---|---|
| sample pointer | u20 | `SPTR` | S7.4 |
| delta accumulator | s20 | `SREF` | S8.3 |
| phase fraction | u0.14 | `PHASE[13:0]` | S5.2 |
| ping-pong leg | 1 | `PHASE[15]` (`PPDIR`) | S7.4 |
| end-of-wave latch | 1 | `PHASE[14]` (`IRQLAT`) | S7.6 |
| block-exponent cache | u4 | `VCFG[15:12]` (`NIB`) | S6.4 |
| running flag | 1 | `VCFG[5]` (`RUN`) | S6.4 |

Everything else the datapath consumes (`SSTOP`, `SLOOP`, `PITCH`, `HIADR`,
`LOOPMODE`, `DIR`, `PSRC`) is host-owned and never modified by the device.

There is **no per-voice pipeline register beyond this list**: the four fetched
deltas, the four block comparisons, the interpolation products and the
prefetched exponent nibble are all consumed inside the slot-tick that produces
them. A voice can therefore be stopped and resumed with nothing but the seven
words above.

---

## S3 Slot service

**S3.1** A service pass is `(N+1)·25` chip clocks, `N = SLOTCFG[4:0] + 1`
(C1 §2.5). Voice slots are serviced in ascending order, `0 … N−1`. This
chunk verifies the timing relation directly: the emulator's pass rate at
`N` = 1, 2, 4, 8, 12, 16, 24 and 32 matches `1/((N+1)·25)` chip clocks
exactly.

**S3.2** Write `KEY` for the slot's bit of the committed key-enable mask
ANDed with the pending one (C1 §2.1).

**S3.3** Derived qualifiers, evaluated at the top of each slot-tick:

```
ACTIVE = KEY & RUN           voice is sounding: state advances
KON    = KEY & ~RUN          key-on pass: state initialises, pointer frozen
```

**S3.4 First-pass suppression.** On the first service pass after reset the
device's state write-back strobe is masked: every register write named in this
chunk is suppressed for that one pass, *except* the unconditional write of
`SREF` (S8.3) and the inactive-voice clear (S11.1). From the second pass on,
write-back is permanently enabled. A host that reads the register file after
exactly one pass sees pre-pass values.

**S3.5** With the mk1 firmware's `SLOTCFG = 0xB7` (`N = 24`, wide bank
granularity) and `DACCFG = 0xF8` (`OVS = 1`), the device runs at 32000
service passes per second and emits 64000 frames per second. Together with
S3.1 that puts the chip clock at `32000 · 25 · 25 = 20.00 MHz` [C].
The mk2 firmware's `SLOTCFG = 0x7B` (`N = 28`) and `DACCFG = 0xC3` (`OVS = 1`)
give `24·10⁶ / (25·29) = 33103.448…` passes per second and `66206.897…` frames
per second, putting that instrument's chip clock at 24.00 MHz [C]. Neither
number is a property of the ASIC; `mk2-deltas.md` §2 is where both operating
points are stated and is the source these figures are quoted from.

---

## S4 Datapath arithmetic

**S4.1** Every voice-datapath node is a **20-bit two's-complement** value,
written `s20`; signed range `−524288 … +524287`. That holds on the mk1. The
mk2's two filter integrators are the sole exception (`mk2-deltas.md` §3); every
other node, including the filter's own input and output, is 20 bits on both
revisions.

**S4.2** Two primitives are used throughout. `sx20(v)` sign-extends bit 19.

```
add20(a, b, cin) = sx20(a) + sx20(b) + cin    (mod 2^20)
mul20x8(a, b)    = sx20(a) · b                (b is s8, result s28)
```

**There is no saturation anywhere in the voice datapath**: sums wrap modulo
2^20. This is directly observable — drive a voice's accumulator past `+2^19`
and the output folds to the negative end rather than clipping.

**S4.3** The half-up rounding idiom appears at every scaling point: a value
`v` is halved as `(v ≫ 1) + v[0]`, realised by feeding `v[0]` into the adder's
carry-in. Where this document writes `rnd(v/2)` it means exactly that.

---

## S5 Phase accumulation

**S5.1** Each voice carries a u0.14 phase fraction `FRAC = PHASE[13:0]`, in
units of 1/16384 of a wave ROM sample.

**S5.2** Once per slot-tick:

```
r      = FRAC[13:7]                     (u7, the interpolation fraction)
P      = PITCH(PSRC)                    (u16, read fresh every slot-tick)
sum    = FRAC + P                       (17 bits unsigned, no truncation)
STEPS  = sum[16:14]                     (0 … 4)
FRAC'  = sum[13:0]
```

`FRAC'` is written back to `PHASE[13:0]`; `PHASE[14]` and `PHASE[15]` are
untouched by that write. `STEPS` is the number of wave ROM samples the voice
advances this pass. Because `FRAC < 2^14` and `P < 2^16`,
`STEPS ∈ {0,1,2,3,4}` and the three-bit carry field never truncates — the
"up to four per pass" ceiling of C1 §3.4 is exactly this.

**S5.3 The increment is linear.** The ASIC applies **no** exponential or
table conversion to the pitch parameter: `P` is used exactly as written. The
playback rate of a voice is

```
f_wave = f_pass · P / 16384
```

so `P = 0x4000` plays the wave at the pass rate (32000/s at the mk1 operating
point, 33103.448…/s at the mk2's),
`P = 0x8000` is one octave up, and `P = 0xFFFF` gives the ceiling of
3.99994×. The note-number-to-`PITCH` exponential mapping lives entirely in
the host firmware; the PCM ASIC contains no pitch table.

**S5.4 Pitch source indirection.** A voice reads `PITCH(PSRC)`, not its own
(C1 §3.4). The read happens every slot-tick, so a change to a shared `PITCH`
word reaches every voice pointing at it on the next pass, and a voice may
point at a slot that is not itself sounding.

**S5.5** `r` is the fraction **before** this pass's increment. The
interpolator (S9) therefore reconstructs the wave at position
`SPTR + 1 + r/128` — one wave sample of group delay behind the accumulator,
constant at every playback rate.

---

## S6 Wave ROM

### S6.1 Address formation

A voice fetch presents `A = {HIADR[3:0], SPTR[19:0]}` to the bank decode of
C1 §2.2. Two consequences matter here:

- With `SLOTCFG[5] = 1` (what both firmwares program) the bank is
  `A[23:21] = HIADR[3:1]`, so `HIADR[0]` takes no part in device selection.
  What it does with the byte index differs by revision: on the mk1 it is
  dropped entirely and the index is the full `SPTR`; **on the mk2 it is the top
  bit of the bank-0 index**, `{HIADR[0], SPTR[19:0]}`, selecting which megabyte
  of a 2 MiB device the voice plays from. In banks 1 and 2 it is dropped on
  both. `mk2-deltas.md` §4.3.
- With `SLOTCFG[5] = 0` the bank is `A[21:19] = {HIADR[1:0], SPTR[19]}`, so
  the top bit of the sample pointer participates in device selection and a
  voice can walk off one device into the next mid-wave.

Banks 3 and above read as `0x00` on both revisions, which the delta decoder
treats as "no change": an unpopulated bank is silence, not noise. The mk1
instrument fits devices at banks 0, 1 and 2; the mk2 instrument at banks 0 and
1 only, so bank 2 also reads `0x00` there.

### S6.2 What the wave ROM stores

Wave ROM holds two interleaved things in one flat address space:

- **Delta bytes.** The byte at sample address `A` is a **signed 8-bit
  difference**, not a sample. The waveform is the running sum (S8).
- **Block exponents.** Samples are grouped into **blocks of 16 consecutive
  addresses**. Block `B` (addresses `16B … 16B+15`) has a 4-bit exponent at

  ```
  byte address = B ≫ 1                  (= A ≫ 5)
  nibble       = B[0] ? [7:4] : [3:0]   (= A[4])
  ```

  in the *same* bank as the samples. The exponent table for a 1 MiB bank
  therefore occupies the low 32 KiB of that bank, and delta bytes and exponent
  nibbles share one address space.

The stored format is a **block-floating-point delta stream**: 16 signed 8-bit
deltas per shared 4-bit exponent, 16.5 bytes per 16 samples.

### S6.3 Exponent prefetch

Once per slot-tick, one exponent nibble is fetched. With `A0 = SPTR` at the
top of the pass and `TGT = PPDIR ? SLOOP : SSTOP`:

```
BCMP  = (TGT[19:4] == A0[19:4])                 same 16-sample block
NA    = (~LOOPMODE & BCMP) ? SLOOP : A0
n4    = NA[4]
x2    = n4 ⊕ DIR
chk   = x2 & ACTIVE
x1    = PPDIR ⊕ ~BCMP
nadd  = LOOPMODE ? (chk & x1) : (~BCMP & chk)
nsub  = LOOPMODE & ~x1 & ACTIVE & ~x2
NB    = (DIR ? (NA≫5) − (nadd−nsub) : (NA≫5) + (nadd−nsub)) mod 2^20
byte  = WaveRead({HIADR, NB})
nsel  = n4 ⊕ ((LOOPMODE | ~BCMP) & RUN)
XNEW  = nsel ? byte[7:4] : byte[3:0]
```

The net effect of those equations:

- While the voice is sounding, `XNEW` is the exponent of the block **adjacent
  in the direction of travel** — the block the walk is about to enter.
- On a key-on pass (`RUN = 0`), and while a one-way loop is standing inside
  its `SSTOP` block, `XNEW` is the exponent of the **current** block instead,
  so a voice can start (or restart at `SLOOP`) with a valid exponent
  immediately.

**S6.3.1** For a walk that only counts (no loop reload, no ping-pong turn) one
prefetch per pass is always sufficient: `STEPS ≤ 4` and blocks are 16 samples,
so such a walk crosses at most one block boundary per pass. Under every
configuration the mk1 firmware programs, every accumulated delta is scaled by
the exponent stored for its own block — 818943 of 818943 in the corpus
recorded from the emulator, no exceptions.

**S6.3.2 (limitation).** Exactly **one** exponent entry is fetched per pass. A
walk that changes address *discontinuously* — a one-way reload to `SLOOP` or a
ping-pong turn — can touch three blocks in one pass, and only two exponents
are available. The deltas fetched after the discontinuity are then scaled with
the exponent belonging to the block **before** it, and the cache can stay
wrong for as long as the voice remains in that block. This needs a loop short
enough (or a `PITCH` large enough) that the discontinuity lands inside a
four-step walk whose two sides sit in non-adjacent blocks. In a synthetic
sweep of zero- to 512-address loops it affected 3.7 % of accumulated deltas;
in the firmware corpus it never occurred. The exact boundary of the condition
is **open** (S13).

### S6.4 Exponent cache and the running flag

`NIB` = `VCFG[15:12]` holds the exponent of the block the voice is in. At the
end of the slot-tick, if the voice is key-enabled:

```
NIB' = (LEFTBLK | KON) ? XNEW : NIB
RUN' = 1
```

where `LEFTBLK` is the block comparison taken at the committed pointer (S7.4).
The whole write is suppressed when `KEY = 0` — which is why the device never
clears `RUN` (C1 §3.8).

---

## S7 Address generation

### S7.1 Inputs

`SPTR`, `SSTOP`, `SLOOP` (u20 each), `LOOPMODE`, `DIR`, `PPDIR`.
`PPDIR` selects which address the counter is currently walking toward:
`PPDIR = 0` → `SSTOP`, `PPDIR = 1` → `SLOOP`.

### S7.2 Address space

The counter is 20 bits and wraps modulo 2^20. Target comparisons use all 20
bits; the block comparisons of S6 and S8 use bits [19:4] only.

### S7.3 One counter step

```
step(A, PPDIR):
    TGT  = PPDIR ? SLOOP : SSTOP
    HIT  = (TGT == A)
    BASE = (~LOOPMODE & HIT) ? SLOOP : A
    inc  = (~HIT & ~LOOPMODE) | (~HIT & LOOPMODE & ~PPDIR)
    dec  =  ~HIT &  LOOPMODE &  PPDIR
    A'   = (DIR ? BASE − (inc − dec) : BASE + (inc − dec)) mod 2^20
    PPDIR' = LOOPMODE & (PPDIR ⊕ HIT)
```

This is the arithmetic behind the four pointer behaviours listed in C1 §3.2:

| `LOOPMODE` | `DIR` | behaviour |
|---|---|---|
| 0 | 0 | `SPTR` counts up; on reaching `SSTOP` the next pointer is `SLOOP` |
| 0 | 1 | `SPTR` counts down; on reaching `SSTOP` the next pointer is `SLOOP` |
| 1 | 0 | ping-pong: `+1` while `PPDIR = 0`, `−1` while `PPDIR = 1`; the turn addresses are each **held for one extra step** as `PPDIR` flips |
| 1 | 1 | ping-pong with both legs mirrored in the physical address |

In the one-way modes `SLOOP` is the *destination* of the reload and `SSTOP`
the *trigger*: the sample at `SSTOP` is fetched before the reload, the sample
at `SLOOP` after it, and neither is skipped or doubled.

**S7.3.1** The step is *not* qualified by key-on. A key-on pass reaches
`step()` with the same result it would produce while sounding; the pointer is
held still purely by the write-back gate of S7.4.

### S7.4 The four-step walk

Every slot-tick the engine walks the counter **four times and fetches four
delta bytes**, regardless of `STEPS`. With `A(0) = SPTR`, `D(0) = PPDIR`:

```
for k = 0 … 4:
    if k < 4:  SAMP[k] = signext8( WaveRead({HIADR, A(k)}) )
    BLK[k]  = (A(k)[19:4] == A(0)[19:4])
    if k == 0 or STEPS ≥ k:
        A_next  = A(k)
        LEFTBLK = ~BLK[k]
        if k < 4: D_next = D(k)                  ← note the exclusion
    if k < 4:  (A(k+1), D(k+1)) = step(A(k), D(k))
```

Write-back:

```
if ACTIVE:  SPTR' = A_next
PPDIR' = D_next                    (not gated by ACTIVE)
```

`PPDIR` is written for a voice that is not sounding too — but S11.1 then
clears the whole `PHASE` word anyway.

**S7.4.1 (asymmetry).** The `D_next` capture is absent at `k = 4`. When
`STEPS = 4` the committed pointer is the one after four steps but the
committed `PPDIR` is the one after **three**. A ping-pong turn taken on the
fourth step is therefore not recorded, and the following pass walks one more
step in the old direction before turning. `STEPS = 4` needs `FRAC + P ≥ 2^16`,
hence `P ≥ 0xC001`: only the top quarter of the pitch range can reach it.

**S7.4.2** Five wave ROM reads are needed per voice slot-tick — one exponent,
four deltas — whatever `STEPS` is, so the wave ROM bus load does not vary with
pitch. Their placement inside the 25-clock slot is not established here
(S13, open).

### S7.5 Loop-boundary behaviour

- The delta stream is what loops, not a waveform. A one-way loop whose deltas
  over `SLOOP … SSTOP` do **not** sum to zero shifts the reconstructed level
  by that sum every lap — a per-lap DC staircase, not a click.
- A ping-pong turn re-adds the same deltas with the same sign while walking
  back, so the reverse leg is **not** the time-reverse of the forward leg: it
  is the forward leg's delta sequence replayed in reverse order, which
  integrates to a different waveform.
- The interpolator's four taps are taken along the walk, so at a loop point
  the blend spans the seam using post-reload addresses. No special case.
- `SSTOP == SLOOP` leaves `HIT` permanently true, so the pointer never
  advances and the voice holds a constant reconstructed level.

### S7.6 End-of-wave flag

Evaluated from the pre-walk state, with `TGT = PPDIR ? SLOOP : SSTOP`:

```
EF = KON ? ((TGT  + SLOOP)[20])
         : ((SPTR + ((−SLOOP) mod 2^20))[20])
EF = EF ⊕ DIR
```

i.e. the carry out of a 20-bit add — for a sounding voice, the borrow of
`SPTR − SLOOP`. After the S7.4 write-back, if

```
ACTIVE & VCTL[0] & ~IRQLAT & ~IRQ_PENDING & EF
```

then `IRQLAT` is set, the interrupt line asserts, and the reporting channel
number readable in `STAT` is loaded with this slot. Only one interrupt can be
pending at a time; a host read of `SLOTSEL` releases it (C1 §2.4). The latch
lives in the `PHASE` word, so the inactive-voice clear takes it down whenever
the voice stops.

---

## S8 Delta decoding

### S8.1 Exponent selection per fetch

Fetch `k` is decoded with the cached exponent if it came from the same block
as the pass's starting pointer, and with the freshly prefetched one otherwise:

```
E[k] = BLK[k] ? NIB : XNEW                     k = 0 … 3
```

`BLK[k]` from S7.4, `XNEW` from S6.3. Under the conditions of S6.3.1 this is
the exponent stored for `A(k)`'s own block; S6.3.2 names the case where it is
not.

### S8.2 Exponent → gain

The stored nibble is a **wrapped signed exponent**. With
`sh[k] = (10 − E[k]) mod 16`, the expander produces

```
T[k] = (SAMP[k] · 2^11) ≫ sh[k]
```

`T[k]` is twice the delta; the halving is folded into the accumulator's
carry-in (S4.3, S8.3), so the applied delta is `rnd(T[k]/2)`, which is exactly
`SAMP[k] · 2^e` with

```
e = ((E + 5) mod 16) − 5        →  e ∈ { −5 … +10 }
```

| `E` | 0 … 10 | 11 | 12 | 13 | 14 | 15 |
|---|---|---|---|---|---|---|
| `e` | 0 … +10 | −5 | −4 | −3 | −2 | −1 |

For `e ≥ 0` the expansion is exact (a left shift); for `e < 0` it is a
half-up-rounded right shift. The gain span is 2^−5 … 2^+10 — 16 steps of
6.02 dB, 96 dB of block-exponent range.

### S8.3 The accumulator recurrence

```
SREF(0)   = SREF
SREF(k+1) = (STEPS ≥ k+1) ? add20(SREF(k), T[k] ≫ 1, T[k][0])
                          : SREF(k)                     k = 0 … 3
SREF' = SREF(4)
```

Only the first `STEPS` deltas are accumulated; the other fetches are
discarded. `SREF` is `s20` and **wraps** — a delta stream whose partial sums
leave `±2^19` folds around rather than clipping.

The write to `SREF` is unconditional: it happens even during the suppressed
first pass (S3.4) and even when the voice is not sounding, and the
inactive-voice clear then overwrites it with zero (C1 §3.9).

**S8.3.1** `SREF` after the write is the reconstructed wave level at address
`SPTR'`. `SREF` is cleared to zero whenever the voice is not active, so
playback always starts from level zero: the stored stream carries only
differences, and the host's choice of `SPTR` at note setup is what fixes the
DC reference of a note.

**S8.4** The delta-PCM reconstruction is bit-identical on the mk2, checked over
200 passes of eight voices against a patterned wave memory (`mk2-deltas.md` §5,
D1-I2).

---

## S9 Fractional-phase interpolation

### S9.1 The coefficient table

The device carries a constant table of 3 columns × 128 entries, unsigned,
12 bits (0 … 4095), indexed by the interpolation fraction `r = FRAC[13:7]`
taken *before* this pass's increment (S5.5).

<!-- interp-lut:begin -->
```interp-lut
# column A  (tap applied to fetch 0)
  3385 3401 3417 3432 3448 3463 3478 3492
  3506 3521 3534 3548 3562 3575 3588 3601
  3614 3626 3638 3650 3662 3673 3685 3696
  3707 3718 3728 3739 3749 3759 3768 3778
  3787 3796 3805 3814 3823 3831 3839 3847
  3855 3863 3870 3878 3885 3892 3899 3905
  3912 3918 3924 3930 3936 3942 3948 3953
  3958 3963 3968 3973 3978 3983 3987 3991
  3995 4000 4004 4007 4011 4015 4018 4022
  4025 4028 4031 4034 4037 4040 4042 4045
  4047 4050 4052 4054 4057 4059 4061 4063
  4064 4066 4068 4070 4071 4073 4074 4076
  4077 4078 4079 4081 4082 4083 4084 4085
  4086 4086 4087 4088 4089 4089 4090 4091
  4091 4092 4092 4093 4093 4094 4094 4094
  4094 4095 4095 4095 4095 4095 4095 4095
--
# column B  (tap applied to fetch 1)
   710  726  742  758  775  792  809  826
   844  861  879  897  915  933  952  971
   990 1009 1028 1047 1067 1087 1106 1126
  1147 1167 1188 1208 1229 1250 1271 1292
  1314 1335 1357 1379 1400 1423 1445 1467
  1489 1512 1534 1557 1580 1602 1625 1648
  1671 1695 1718 1741 1764 1788 1811 1835
  1858 1882 1906 1929 1953 1977 2000 2024
  2048 2069 2095 2119 2143 2166 2190 2214
  2237 2261 2284 2308 2331 2355 2378 2401
  2425 2448 2471 2494 2517 2539 2562 2585
  2607 2630 2652 2674 2696 2718 2740 2762
  2783 2805 2826 2847 2868 2889 2910 2931
  2951 2971 2991 3011 3031 3051 3070 3089
  3108 3127 3146 3164 3182 3200 3218 3236
  3253 3271 3288 3304 3321 3338 3354 3370
--
# column C  (tap applied to fetch 2)
     0    0    0    1    1    1    2    2
     3    3    3    4    4    5    5    6
     6    7    8    8    9   10   10   11
    12   13   14   15   16   17   18   19
    20   22   23   24   26   27   29   30
    32   34   36   38   40   42   44   46
    49   51   53   56   59   62   65   68
    71   74   77   81   84   88   92   96
   100  104  109  113  118  122  127  132
   137  143  148  154  160  165  171  178
   184  191  197  204  211  219  226  234
   241  249  257  266  274  283  292  301
   310  319  329  339  349  359  369  380
   391  402  413  424  436  448  460  472
   484  497  510  523  536  549  563  577
   591  605  619  634  648  663  679  694
```
<!-- interp-lut:end -->

Entries are row-major, 8 per line, `r = 0 … 127`. This block is the normative
copy: it is the table in the emulator's source, and it is the one
that was checked against the emulator.

### S9.2 The interpolator

The interpolator runs in parallel with S8, from the *same* four fetches and
the *same* per-fetch exponents, but uses only the first three and starts from
the **pre-update** accumulator:

```
Y(0) = SREF                                          (the value before S8.3)
for k = 0 … 2:
    u      = mul20x8(LUT[k][r] · 2^6, SAMP[k]) ≫ 8        (floor)
    v      = (u · 2) ≫ sh[k]                              (floor)
    Y(k+1) = add20(Y(k), v ≫ 1, v[0])
Y = Y(3)
```

The multiplier's 20-bit input port sign-extends bit 19, but
`LUT · 2^6 ≤ 0x3FFC0` never reaches it, so the coefficient is always taken as
positive.

`Y` is this voice's interpolated wave value, `s20`, and is the C4 datapath's
single output. It leaves the block through the filter (C5); with the filter
coefficients configured trivially, `Y` reappears in `FBP` and is directly
host-readable (S10.3).

The three products are *not* gated by `STEPS`: every pass applies all three
taps, even when `STEPS = 0` and the voice has not moved.

### S9.3 What the table means

Write `a_k = LUT[k][r] / 4096`. Substituting the delta definitions of S8 into
S9.2 gives, in terms of the reconstructed wave samples `y_j = wave(A(j))`
(exactly, up to the two truncations of S9.4):

```
Y = (1 − a0)·y0 + (a0 − a1)·y1 + (a1 − a2)·y2 + a2·y3
```

so the three stored columns are one **4-tap fractional-delay FIR**:

- Its coefficients sum to exactly 1 for every `r` (the expression telescopes),
  so the interpolator has **exact unity DC gain** independent of the table.
- Its centroid is `1 + r/128` samples to within 2^−10 of a sample, matching
  S5.5 — the reconstruction point moves linearly with the fraction.
- The kernel is symmetric to within 3 counts in 4096:
  `LUT[0][r] + LUT[2][128−r] ≈ 4096` and
  `LUT[0][r] − LUT[1][r] = LUT[1][128−r] − LUT[2][128−r]`.
- Support is 4 samples and the outermost tap vanishes at the ends of the
  fraction range: `LUT[2][0] = 0`, and `1 − LUT[0][127]/4096 = 1/4096`.
- The kernel is *not* interpolating: at `r = 0` the weights are
  `(0.1736, 0.6531, 0.1733, 0)`, so the device lowpasses even at unity pitch.
  It is close to, but not equal to, a cubic B-spline (which would give
  `(1/6, 2/3, 1/6, 0)`), and it does not fit the Mitchell–Netravali family to
  better than 4 counts.

### S9.4 Rounding

Two truncations sit inside S9.2 — the `≫ 8` after the product and the `≫ sh`
after doubling — followed by one half-up round. They are not equivalent to a
single rounded multiply, and an implementation that folds them will differ by
one count on roughly half of all inputs.

**S9.5** The interpolator is bit-identical on the mk2, checked over the same
200 passes of eight voices as S8.4 (`mk2-deltas.md` §5, D1-I2).

---

## S10 Output and observability

**S10.1** The C4 output for a slot is `Y` (S9.2). It is consumed by C5 in the
same slot-tick; the C4 block holds no output register.

**S10.2** `SREF` and `Y` differ: `SREF` advances by `STEPS` deltas, `Y` is
three fixed weighted taps added to the *old* `SREF`. `SREF` is state; `Y` is
not.

**S10.3 Making `Y` visible.** With the filter's coefficient word `LEV2` held
at `0x4000` and its fine coefficient field at zero, C5's two nodes collapse to

```
FLP' = FLP + FBP
FBP' = FBP + (Y − FLP')
```

both `s20`. `Y` is therefore recoverable exactly from two host-readable words,
which is how S9 is checked end to end. (Holding `LEV2` there takes a matching
`ENVA2`; the envelope's fixed point is `math-envelope.md`'s subject.)

---

## S11 Edge cases

### S11.1 Not sounding

When `ACTIVE = 0`, at the end of the slot-tick the inactive-voice clear of
C1 §3.9 applies. For C4 that means:

```
PHASE = 0x0000        (unconditional — clears FRAC, IRQLAT and PPDIR)
SREF  = 0             (write-back-enabled passes only)
```

`SPTR` is **not** cleared and not advanced: a silent voice keeps whatever
pointer the host last wrote, which is what makes a re-key resume rather than
restart.

### S11.2 Key-on and key-off

- **Key-on pass** (`KEY = 1`, `RUN = 0`): the pointer is frozen, `PHASE` and
  `SREF` end the pass at zero, `NIB` loads the *current* block's exponent
  (S6.3), and `RUN` is set. One pass of latency, as C1 §3.8 states.
- **First sounding pass**: the walk starts from the `SPTR` the host wrote,
  with `FRAC = 0`, so the first `STEPS` is `P ≫ 14`.
- **Key-off** (`KEY = 0`, `RUN = 1`): S11.1 applies, and `RUN` stays set
  because the S6.4 write is gated on `KEY`.
- Consequently, re-enabling a voice whose `VCFG` the host has not rewritten
  skips the key-on pass entirely: it is `ACTIVE` on its first pass, with
  `FRAC = 0`, `SREF = 0`, and a **stale** `NIB` from the previous note — so
  the first block of the new note is scaled by the old note's exponent until
  the walk leaves that block. Writing `VCFG` with bit 5 clear at note-on (what
  the device's firmware does) avoids it.

### S11.3 Mid-note pitch change

`PITCH` is re-read every slot-tick (S5.4) and only ever added to the phase. A
write to `PITCH(PSRC)` therefore:

- takes effect on the next service pass,
- produces **no phase discontinuity** — `FRAC` and `SPTR` are untouched,
- and needs no re-key. After `n0` passes at `P0` followed by `n1` at `P1`,
  `FRAC = (n0·P0 + n1·P1) mod 2^14` and the pointer has advanced by
  `⌊(n0·P0 + n1·P1)/2^14⌋` steps.

There is no portamento, glide or increment slew anywhere in the ASIC: every
pitch envelope the instrument produces is the host rewriting `PITCH`.

### S11.4 Pathological configurations

| configuration | behaviour |
|---|---|
| `PITCH = 0` | `STEPS = 0` forever, `SREF` frozen; `Y` is still recomputed each pass from three taps of the same three deltas, i.e. a constant non-zero offset from `SREF` |
| `SSTOP = SLOOP` | pointer frozen (S7.5) |
| `SPTR` outside `[SLOOP, SSTOP]`, one-way | the counter runs until it happens to hit `SSTOP`, wrapping the full 2^20 space if it never does |
| `HIADR` selecting an unpopulated bank | all deltas and the exponent read `0x00`; `SREF` holds at 0 — silence |
| `PSRC` naming slot 28 … 31 | legal; those `PITCH` words are effect parameters (C6), so the voice's pitch tracks an effect register |

---

## S12 The auxiliary address generator

Once per service pass, **before** the voice slots are serviced, the device
runs a cut-down copy of the same address engine on slot 31's registers:

```
KEY = 1, RUN31 = VCFG(31)[5], ACTIVE = RUN31, KON = ~RUN31
sum      = PHASE(31)[13:0] + PITCH(VCFG(31)[4:0])
FRAC31'  = sum[13:0]
STEPS31  = sum[16:14]
(A1, D1) = step(SPTR(31), PPDIR(31))
if STEPS31 ≥ 1:  A_next = A1        ; D_next = D1
else:            A_next = SPTR(31)  ; D_next = PPDIR(31)
if ACTIVE: SPTR(31) = A_next
PPDIR(31) = D_next
R[0x34] of slot 29 = (SSTOP(31) − (SPTR(31) − SLOOP(31))) mod 2^16
R[0x36] of slot 29 =  SPTR(31)                            mod 2^16
```

and at the end of the pass `VCFG(31)[5]` is forced set, so slot 31 is always
running from the third pass after reset onward with no key-enable bit involved
(C1 §4).

**S12.1** This instance performs **exactly one** step per pass, not four, and
no wave fetch. An increment of `2^14` or more therefore does **not** advance
it faster: it saturates at one address per pass and the excess is lost. This
is measurable — 98 addresses in 100 passes at both `PITCH = 0x4000` and
`PITCH = 0xFFFF`.

**S12.2** The two 16-bit results are the effect block's delay-line pointers
(C6): an end-relative offset and an absolute position. `PHASE(31)[13:0]` is
additionally the modulation phase read by the chorus/reverb depth split, and
is read there *before* this generator updates it, i.e. delayed by one pass.

**S12.3** The two results live in slot 29's register file. If the host sets
`N = 32`, slot 29 is also serviced as an ordinary voice later in the same
pass, and that pass overwrites `R[0x36]` of slot 29 through the envelope path;
the auxiliary results then do not survive. Any `N ≤ 29` leaves them intact.

---

## S13 Verification status

A bit-exact model of every recurrence above was driven against the
emulator, comparing host-readable register words **every service pass**. Two
corpora:

- **Firmware corpus** — a complete capture of one mk1 session in the emulator:
  reset, GS reset, patch setup and note playback. 866076 passes × 24 voice
  slots, 37292 host accesses, 1029822 sounding slot-ticks, against the real
  wave ROMs. The equivalent mk2 sessions were captured too, but for the
  operating-point figures of `mk2-deltas.md` §2, §3.6 and §4.5 only; they are
  not a vector corpus. The mk2's vector corpus is `vectors-mk2/`, recorded
  separately from either corpus named here.
- **Directed corpus** — randomised voice configurations covering all six
  reachable `(LOOPMODE, DIR, PPDIR)` states, `PITCH` 0 … `0xFFFF`, loop
  lengths 0 … 512 addresses, and `HIADR` 0 … 15 under both `SLOTCFG[5]`
  settings. Slot counts: `N` = 4 for the directed runs, 24 for the firmware
  corpus, 4 and 32 for the auxiliary generator, and 1 … 32 for the pass-timing
  check. Every `STEPS` value 0 … 4 is exercised (the script prints the
  histogram), together with 54703 loop reloads and ping-pong turns and 5494
  `s20` accumulator overflows.

The model reproduces the emulator's state exactly across both corpora.
Mutating any single documented equation — the `STEPS = 4` `PPDIR` exclusion,
the pre-increment interpolation fraction, the 16-sample block comparison, the
bank decode — breaks two to six claims, so the checks are not vacuous.

| tag | claim | method / result |
|---|---|---|
| P | S1.1 host decode of the C4 registers | 37292 firmware host accesses replayed; state matches |
| P | S3.1 pass period `(N+1)·25` chip clocks | cadence observed on the emulator at `N` = 1, 2, 4, 8, 12, 16, 24, 32 |
| P | S4.2 wrapping, not saturating | 5494 accumulator overflows reproduced |
| P | S5.2 phase recurrence and `STEPS` extraction | pass-by-pass state hash, both corpora |
| P | S5.3 linearity of the increment | phase after `n` passes `== n·P mod 2^14`, 10 increments |
| P | S5.4 pitch-source indirection | exercised in both corpora |
| P | S6.1 address formation and bank decode | both `SLOTCFG[5]` settings, `HIADR` 0 … 15 |
| P | S6.3 exponent prefetch equations | state hash (`NIB` is host-readable) |
| P | S6.3.1 every delta scaled by its own block's exponent | 818943/818943 in the firmware corpus |
| P | S6.4 exponent cache and `RUN` write-back | state hash |
| P | S7.3 counter step, all four modes | 24 directed configurations × 700 passes |
| P | S7.4 four-step walk and commit point | state hash |
| P | S7.4.1 `PPDIR` not captured at `STEPS = 4` | 12364 `STEPS = 4` slot-ticks reproduced |
| P | S7.6 end-of-wave flag and latch | state hash (`IRQLAT` is host-readable) |
| P | S8.1–S8.3 exponent selection, gain, accumulation | state hash on `SREF` |
| P | S8.2 gain table `e ∈ [−5,+10]` | exhaustive over all 16 exponents |
| P | S9.1 coefficient table | the table in this document compared against the emulator |
| P | S9.2 interpolator arithmetic | recovered through S10.3 and hashed, 12 configurations |
| P | S11.1/S11.2 key-on, key-off, idle clears, sticky `RUN` | directed sequences |
| P | S11.3 mid-note pitch change | directed sequence, phase closed form checked |
| P | S12 auxiliary generator | state hash on `SPTR(31)`, `PHASE(31)` and the two derived words, including `N = 32` |
| P | S12.1 one address per pass regardless of increment | 98 addresses in 100 passes at `PITCH = 0x4000` and `0xFFFF` |
| C | S3.5 20 MHz chip clock | inferred from `(N+1)·25` and the emulator's 64 kHz frame rate |
| C | S9.3 4-tap kernel: unity gain, symmetry, centroid | derived from the table; gain exact, centroid within 2^−10 sample, symmetry within 3/4096 |
| C | S7.5 delta-stream loop / ping-pong consequences | consequences of verified arithmetic; not measured acoustically |
| O | S6.3.2 exact condition under which one prefetch is insufficient | reproduced bit-exactly, and 3.7 % of synthetic-corpus deltas hit it, but no closed-form predicate is established |
| O | S6.2 which wave ROM regions the factory image reserves for exponents | a property of the ROM contents, not of the ASIC; the addressing rule is verified, the layout is not asserted |
| O | S7.4.2 placement of the five wave reads inside the 25-clock slot | the count is required by the datapath; the schedule is not established |
| O | S9.1 closed-form generator for the coefficient table | no formula reproduces the table exactly (the Mitchell–Netravali family misses by ≥ 4 counts); shipped as data |
| O | any effect of `HIADR[0]` | it does not reach the bank decode when `SLOTCFG[5] = 1`; no other use found |

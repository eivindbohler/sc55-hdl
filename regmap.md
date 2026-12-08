<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# C1 — Host-visible register map, SC-55 PCM/synthesis ASIC (mk1 baseline)

Normative register and interface contract. Every statement here describes the
device. Confidence tags:

- **[P] proven** — machine-checked against the emulator: a documented
  stimulus produces the documented observable.
- **[C] correlated** — inferred from consistent observation (device
  initialisation streams, structural symmetry, datapath role) but not
  isolated by a single decisive experiment at this chunk's level.
- **[O] open** — not resolved. Stated as a question, not a fact.

Field notation follows `BUNDLE-README.md`: `R[0xNN]` is the byte the host
CPU sees at window offset `0xNN`; `R[0xNN][b:a]` is a bit field of it. Where a
logical register spans several bytes the byte lanes are named explicitly.

---

## 1. Bus interface

### 1.1 Window

The device presents **64 byte-wide locations**, `R[0x00] … R[0x3F]`; every one
of them is exercised by the validator. [P] Only the low six address lines
participate in the internal decode, higher address lines being chip-select
only. Where the window sits in the host's address space is a property of the
instrument, not of this device: on the mk1 it occupies `0xE000`–`0xE03F`; on
the mk2 the surrounding decode is coarser and the same 64 locations alias
sixteen times over `0xE000`–`0xE3FF`. [C]

All accesses are 8 bits wide. There is no wait-state or busy handshake: every
read returns data in the access cycle, and every write is accepted
unconditionally. [C]

### 1.2 Access classes

Three access classes exist in the window:

| Class | Offsets | Behaviour |
|---|---|---|
| Direct | `0x00`–`0x03`, `0x21`–`0x23`, `0x39`–`0x3F` | Fixed function, always the same register |
| Paged | `0x04`–`0x37` | Selects a register of the slot named by `R[0x3E]` |
| Unmapped | `0x20`, `0x38` | Write ignored, read returns `0x00` |

Several direct locations have different meanings for read and for write
(`0x3C`, `0x3E`), and several are write-only (`0x21`–`0x23`, `0x3D`) or
read-only (`0x39`–`0x3B`, `0x3F`). §5 is the complete per-offset table.

### 1.3 Reads with no defined data

Every location that is not listed in §2–§4 as returning data returns `0x00` on
read. This includes `R[0x00]`–`R[0x03]`, `R[0x20]`–`R[0x23]`, `R[0x38]`,
`R[0x3D]`, and every paged offset (`0x04`–`0x37`) — a paged read is a *load
command* for the read-back latch (§2.7), not a data path. [P]

### 1.4 Writes with no effect

Writes to `R[0x20]`, `R[0x38]`–`R[0x3B]`, `R[0x3F]`, and to the `+0` byte lane
of every 20-bit paged register (`R[0x04]`, `R[0x08]`, `R[0x0C]`, `R[0x24]`,
`R[0x28]`, `R[0x2C]`) are accepted and discarded. They do not disturb the
write latch, the read-back latch, or any register. [P]

---

## 2. Global registers

### 2.1 `KEYEN` — key-enable mask. `R[0x00]`–`R[0x03]`, write

A 28-bit mask, one bit per voice slot 0…27.

| Offset | Field | Mask bits |
|---|---|---|
| `R[0x00][3:0]` | `KEYEN[27:24]` | slots 27…24 |
| `R[0x01][7:0]` | `KEYEN[23:16]` | slots 23…16 |
| `R[0x02][7:0]` | `KEYEN[15:8]`  | slots 15…8 |
| `R[0x03][7:0]` | `KEYEN[7:0]`   | slots 7…0 |

`R[0x00][7:4]` are dropped: there are no enable bits for slots 28–31. [P]

The mask is **double-buffered**. A write lands in a pending mask and sets the
`UPD` status flag (§2.4). The pending mask is copied into the active mask by a
**read of any of `R[0x00]`–`R[0x03]`**, which also clears `UPD`. [P]

A slot's voice runs only while the bit is set in *both* the active and the
pending mask. The consequences are asymmetric and are the device's key-on /
key-off protocol: [P]

- **Key-on** requires write-then-read. Writing the bit alone changes nothing
  audible; the voice starts at the commit read.
- **Key-off** is immediate on the write. The pending mask clears the bit, the
  AND drops, and the voice stops on the next service pass without any read.

Side effects on the voice at key-on are in §3.9.

### 2.2 `WAVADR` / `WAVDAT` — wave ROM probe port

`R[0x21]`–`R[0x23]`, write; `R[0x3F]`, read.

| Offset | Field |
|---|---|
| `R[0x21][7:0]` | probe address `A[23:16]` |
| `R[0x22][7:0]` | probe address `A[15:8]` |
| `R[0x23][7:0]` | probe address `A[7:0]` |

Writing `R[0x23]` is the trigger: it completes the address and latches the
addressed wave ROM byte. `R[0x3F]` returns that byte and holds it, unchanged
and re-readable, until the next `R[0x23]` write. Writing `R[0x21]` or
`R[0x22]` alone does not re-fetch. `R[0x20]` is not part of the port. [P]

The address decode is shared with the voice engine's sample fetch: [P]

```
bank  = (R[0x3D][5] == 0) ? A[21:19] : A[23:21]
index = A[19:0]        ; banks 1 and 2 on both revisions, and bank 0 on the mk1
index = A[20:0]        ; bank 0 on the mk2 only

bank 0 -> wave ROM device 0, byte index
bank 1 -> wave ROM device 1, byte index
bank 2 -> wave ROM device 2, byte index
bank >= 3 -> reads as 0x00
```

The two index widths are the whole of the difference; cross-reference
`mk2-deltas.md` §4.1.

On the mk1 all three devices are 1 MiB and the byte index is the full
`A[19:0]`. On the mk2 the bank-0 device is 2 MiB and its index is `A[20:0]`;
banks 1 and 2 remain 1 MiB windows and the mk2 instrument fits a device only at
bank 1. Banks 3 and above have no window on either revision. [P] —
`mk2-deltas.md` §4.

### 2.3 `DACCFG` — output stage configuration. `R[0x3C]`, write

| Field | Name | Meaning |
|---|---|---|
| `R[0x3C][7]` | `TRUNC_EN` | 0 = DAC word is taken full width; 1 = the low bits selected by `WIDE` are truncated away |
| `R[0x3C][6]` | `OVS` | 1 = two output frames per service pass; 0 = one |
| `R[0x3C][5:4]` | `WIDE` | 00 = narrow DAC (2 sub-LSBs); 01/10/11 = wide DAC (4 sub-LSBs) |
| `R[0x3C][3:2]` | `DITH` | dither amplitude select, see table |
| `R[0x3C][1:0]` | `OFFS` | output DC offset select, see table |

Derived quantities, all [P] (verified over all 256 codes):

```
wide      = (R[0x3C][5:4] != 0)
trunc     = R[0x3C][7] ? (wide ? 0xF : 0x3) : 0x0
dither    = wide ? {00:0, 01:3, 10:7, 11:15}[DITH]
                 : {00:0, 01:0, 10:1, 11: 3}[DITH]
offset    = wide ? {00:0, 01:0x100, 10:0x400, 11:0}[OFFS]
                 : {00:0, 01:0x040, 10:0x100, 11:0}[OFFS]
offset   |= (R[0x3C][5:4] == 11) ? 0x1000 : 0
```

The decode is identical on both revisions, verified over all 256 codes
(`mk2-deltas.md` §5, D1-I4). The two firmwares select very different points in
it — see `mk2-deltas.md` §2.

The per-frame DAC word is the 20-bit two's-complement value
`(mix_accumulator + offset + (lfsr & dither)) & ~trunc`. With all voices
silent and the dither generator at rest the output is therefore the constant
`(offset & ~trunc)`, which is what the 256-code sweep checks. [P] (The 20-bit
DAC word appears at the sample sink left-aligned in 32 bits, i.e. shifted left
by 12; every recorded sample value carries that shift.)

Because `dither <= trunc` in every code where `TRUNC_EN = 1`, the dither term
is entirely below the truncation point in all such configurations and never
reaches the sample sink; it is observable only when `TRUNC_EN = 0`. [P]

`OVS = 1` emits two frames per pass and steps the dither generator twice per
pass; `OVS = 0` emits one frame and steps it once. [P]

**[O]** Repeated writes to `R[0x3C]` are observed to accumulate the `offset`
term rather than replace it (writing `0x01` then `0x02` yields `0x140`, not
`0x100`). Whether the device latches the offset cumulatively or recomputes it
from the current code is unresolved; the device's own initialisation writes
`R[0x3C]` exactly once, so the case does not arise in normal operation. The
emulator's behaviour is recorded here so that a future measurement can settle
it.

### 2.4 `STAT` — status. `R[0x3C]` and `R[0x3E]`, read

| Field | Meaning |
|---|---|
| `STAT[7:6]` | always 0 |
| `STAT[5]` | `UPD` — a `KEYEN` write is pending commit (§2.1) |
| `STAT[4:0]` | `IRQSLOT` — slot number of the voice that last raised the interrupt |

Both offsets return the same byte. They differ in their side effect: **a read
of `R[0x3E]` releases the interrupt request line; a read of `R[0x3C]` does
not.** `IRQSLOT` is not cleared by either read; it holds the last value until
another voice raises an interrupt. [P]

### 2.5 `SLOTCFG` — slot count and ROM banking. `R[0x3D]`, write

| Field | Meaning |
|---|---|
| `R[0x3D][7:6]` | no observable effect **[O]** — still open on both revisions: the two firmwares happen to write opposite values in these two bits (`0xB7` vs `0x7B`) with no observable difference, which is weak evidence that they are unused rather than mode bits |
| `R[0x3D][5]` | wave ROM bank granularity: 0 = 512 KiB (`A[21:19]`), 1 = 2 MiB (`A[23:21]`) [P] |
| `R[0x3D][4:0]` | `N-1`, where `N` = number of voice slots serviced per pass, 1…32 [P] |

Both revisions' firmware sets bit 5. The mk1 writes `0xB7` (`N = 24`), the mk2
`0x7B` (`N = 28`); the field's full `1…32` range works on both.

A **service pass** is `N+1` slot-ticks: `N` voice slots plus one mix/effect
tick. One slot-tick is 25 chip clocks, so a pass is `(N+1) x 25` chip clocks
and the pass rate is the device's frame rate (doubled at the sample sink when
`OVS = 1`). [P]

`R[0x3D]` reads as `0x00`. [P]

**Hazard.** Slots 28–31 hold the effect engine's registers (§4). Setting
`N > 28` makes the voice engine service them as voices; since they have no
`KEYEN` bits they can never be active, and the inactive-voice clear (§3.9)
zeroes their `R[0x30]`, `R[0x32]`, `R[0x34]` every pass, destroying effect
state. [P]

### 2.6 `SLOTSEL` — paged-window slot select. `R[0x3E]`, write

`R[0x3E][4:0]` selects which of the 32 slots the paged offsets `0x04`–`0x37`
address. `R[0x3E][7:5]` are ignored. The selection persists until rewritten
and applies to both paged writes and paged reads. [P]

### 2.7 `RDL` — read-back latch. `R[0x39]`–`R[0x3B]`, read

| Offset | Returns |
|---|---|
| `R[0x39]` | `RDL[19:16]` in bits `[3:0]`, bits `[7:4]` zero |
| `R[0x3A]` | `RDL[15:8]` |
| `R[0x3B]` | `RDL[7:0]` |

`RDL` is 20 bits and is loaded by a paged read (§3.1). Loading it from a
16-bit paged register clears `RDL[19:16]`. Reading `R[0x39]`–`R[0x3B]` does
not disturb it, so the three bytes may be read in any order and any number of
times. [P]

---

## 3. Paged slot registers — voice slots

The paged window addresses one slot at a time (`R[0x3E]`, §2.6). Every slot,
voice or effect, carries the same physical register set:

- **six 20-bit words**, reached at `R[0x04]`, `R[0x08]`, `R[0x0C]`, `R[0x24]`,
  `R[0x28]`, `R[0x2C]`;
- **twelve 16-bit words**, reached at `R[0x10]`, `R[0x12]`, `R[0x14]`,
  `R[0x16]`, `R[0x18]`, `R[0x1A]`, `R[0x1C]`, `R[0x1E]`, `R[0x30]`, `R[0x32]`,
  `R[0x34]`, `R[0x36]`.

All eighteen are physically distinct: writing one never disturbs another. [P]
This section gives their meaning for slots 0–27 (voices); §4 gives their
meaning for slots 28–31 (effects).

### 3.1 Paged access protocol

**20-bit registers** occupy four consecutive offsets `B`, `B+1`, `B+2`, `B+3`:

| Offset | Write | Read |
|---|---|---|
| `B+0` | ignored | returns 0, no side effect |
| `B+1` | `WRL[19:16] <= data[3:0]` (`data[7:4]` dropped) | loads `RDL` from the register; returns 0 |
| `B+2` | `WRL[15:8] <= data` | returns 0, no side effect |
| `B+3` | `WRL[7:0] <= data`, **then commits `WRL` to the register** | returns 0, no side effect |

**16-bit registers** occupy two consecutive offsets `B`, `B+1`:

| Offset | Write | Read |
|---|---|---|
| `B+0` (even) | `WRL[15:8] <= data` | loads `RDL` from the register; returns 0 |
| `B+1` (odd) | `WRL[7:0] <= data`, **then commits `WRL[15:0]` to the register** | returns 0, no side effect |

Two consequences are normative and are exercised by the validator: [P]

- **One shared write latch.** `WRL` is a single 20-bit staging register shared
  by every paged register of every slot. A partial write followed by a commit
  to a *different* register writes whatever `WRL` currently holds. Writing
  only `B+3` of a 20-bit register therefore stores
  `{previous WRL[19:8], new byte}`, not `{register[19:8], new byte}`.
- **Commit is on the last byte only.** Until the `B+3` (or odd) byte is
  written, the target register is unchanged and reads back its old value.

`RDL` is likewise a single 20-bit latch shared by all slots.

### 3.2 Sample-address registers (20-bit)

| Offset | Name | Meaning |
|---|---|---|
| `R[0x04]` | `SPTR` | current sample pointer, `A[19:0]` of the wave ROM fetch |
| `R[0x08]` | `SLOOP` | loop / restart address |
| `R[0x0C]` | `SSTOP` | terminal address |

The host writes all three at note setup; the device then advances `SPTR`
itself while the voice is active, and the host can read the live value back.
The behaviour of the pointer under the `VCFG` direction and loop bits is
directly observable and is [P]:

- `LOOPMODE = 0`, `DIR = 0`: `SPTR` counts up; on reaching `SSTOP` it reloads
  `SLOOP` and continues up.
- `LOOPMODE = 0`, `DIR = 1`: `SPTR` counts down; on reaching `SSTOP` it
  reloads `SLOOP` and continues down.
- `LOOPMODE = 1`: `SPTR` ping-pongs, reversing at `SSTOP` and again at
  `SLOOP`, dwelling one extra pass at each turning point.

The full wave ROM address of a fetch is `{VCFG[11:8], SPTR[19:0]}` decoded by
the bank rule of §2.2. [P]

Advance rate is set by `PITCH` (§3.4) and is described in `math-pitch.md`.

### 3.3 Datapath state registers (20-bit)

| Offset | Name | Meaning |
|---|---|---|
| `R[0x24]` | `SREF` | delta-PCM reference accumulator (running decoded sample) |
| `R[0x28]` | `FLP` | filter integrator node, also the tap-0 output node |
| `R[0x2C]` | `FBP` | filter feedback node |

These are working state of the voice datapath, writable by the host and
rewritten by the device on every service pass of an active voice. They are
forced to zero while the voice is inactive (§3.9). Their exact update
equations are `math-filter.md`'s subject. Role assignment: [C]; addressing, host writability
and the inactive-clear: [P].

On the mk2 `FLP` and `FBP` are the visible low 20 bits of a wider state —
`mk2-deltas.md` §3.3.

### 3.4 `PITCH` — phase increment. `R[0x10]`, 16-bit

The value added to the voice's `PHASE[13:0]` accumulator once per service
pass. [P] The number of source samples consumed in a pass is the carry out of
that 14-bit accumulator, and the datapath can absorb up to four per pass. [C]
— the carry ceiling and the fractional interpolation weight taken from the
accumulator are `math-pitch.md`'s subject.

**The increment is not necessarily this slot's own.** The adder's source is
the `PITCH` register of the slot named by `VCFG[4:0]` (§3.8). A voice using
its own pitch sets `VCFG[4:0]` to its own slot number, which is what the
device's firmware does. [P]

### 3.5 `PAN` — output level pair. `R[0x12]`, 16-bit

| Field | Meaning |
|---|---|
| `R[0x12][15:8]` | left output level, **signed 8-bit** |
| `R[0x12][7:0]`  | right output level, **signed 8-bit** |

Each byte scales the post-envelope voice sample into its own mix accumulator.
`0x00` mutes that side; a value with bit 7 set inverts the phase on that side.
Both halves are independent. [P]

`PAN` is forced to zero for the pass while the voice is inactive; the value in
the register is not disturbed. [C]

### 3.6 `FXSEND` — effect send pair. `R[0x14]`, 16-bit

| Field | Meaning |
|---|---|
| `R[0x14][15:8]` | reverb send level, signed 8-bit |
| `R[0x14][7:0]`  | chorus send level, signed 8-bit |

Two independent send levels into the two effect summing nodes of the mix/effect
tick. Like `PAN`, both are forced to zero for the pass while the voice is
inactive. [C] — the summing nodes are only observable through the effect
configuration of §4, which `math-mixer.md` §5.4 and `math-effects.md` §8
cover; this chunk proves the addressing and the
byte lanes only.

### 3.7 `ENVA0` / `ENVA1` / `ENVA2` — envelope command words. `R[0x16]`, `R[0x18]`, `R[0x1A]`, 16-bit

| Field | Meaning |
|---|---|
| `R[0x1x][15:8]` | `TARGET` — destination level code |
| `R[0x1x][7:0]`  | `RATE` — rate/mode word |

Three independent envelope generators per voice drive, respectively, `LEV0`
(§3.10), `LEV1` and `LEV2`. `ENVA0`/`ENVA1` produce the two cascaded amplitude
multipliers; `ENVA2` drives the filter coefficient word.

Proven at this level: [P]

- `RATE = 0x00` freezes the corresponding level register at its current value
  — this is the mechanism by which the host can preload a level directly.
- For `TARGET <= 0x7C` a non-zero `RATE` drives the level register to exactly
  `TARGET * 128` and holds it there — so the useful level range is
  `0x0000`…`0x3E00`, not the full 15 bits of the level register.
- From `TARGET = 0x7D` upward the level does **not** reach `TARGET * 128`. It
  settles at a fixed ceiling — `0x3E78` at `RATE = 0x30` — identically for
  `0x7D`, `0x7F`, `0xC0` and `0xFF`. The target word is sign-significant in
  the 20-bit envelope datapath, so high codes stop behaving as levels.
  The device's own firmware issues `TARGET = 0xFF` at note-on, so this is a
  used operating point, not a corner case. Whether the ceiling moves with
  `RATE` is `math-envelope.md`'s question; the anomaly is logged in
  `quirks.md`.

The `RATE` sub-fields (step magnitude, range/shift selection, and the
counter-tap selection that sets the update interval) are `math-envelope.md`'s
subject and are
not decoded here.

### 3.8 `VCTL` and `VCFG` — voice control words

**`VCTL` — `R[0x1C]`, 16-bit**

| Field | Meaning |
|---|---|
| `R[0x1C][15]` | no observable effect [P] |
| `R[0x1C][14:8]` | `FCOEF` — filter **damping** coefficient, unsigned 7-bit, datapath weight 2⁻⁶ [P] |
| `R[0x1C][7:2]` | no observable effect [P] |
| `R[0x1C][1]` | `TAP` — output node select: 0 = integrator node (`FLP`), 1 = difference node [P] |
| `R[0x1C][0]` | `IRQEN` — enable the address-crossing interrupt for this voice [P] |

`TAP` selects which node of the state-variable filter feeds the amplitude
stage. Both settings are audible and distinct; the tap-0 node carries the
low-passed signal and tap 1 the difference (high/band) node. [P] for the bit,
[C] for the filter-topology names.

`FCOEF`'s role and its 2⁻⁶ datapath weight were [C] at this chunk's level and
are now [P]: an exhaustive sweep of the field reproduces bit-exactly against a
table-free model, verified by the filter datapath validator. Note the sense —
`FCOEF = 0` is *undamped* (maximum resonance), `FCOEF = 0x7F` is maximally
damped. `math-filter.md` §2 and §4 are the normative statement.

**`VCFG` — `R[0x1E]`, 16-bit**

| Field | Owner | Meaning |
|---|---|---|
| `R[0x1E][15:12]` | **device** | `NIB` — delta-PCM step-scale nibble carried between passes |
| `R[0x1E][11:8]` | host | `HIADR` — wave ROM address `A[23:20]` for this voice's fetches |
| `R[0x1E][7]` | host | `DIR` — 0 = ascending, 1 = descending |
| `R[0x1E][6]` | host | `LOOPMODE` — 0 = one-way with reload, 1 = ping-pong |
| `R[0x1E][5]` | **device sets, host clears** | `RUN` — set by the device on every pass on which the slot is key-enabled; never cleared by the device |
| `R[0x1E][4:0]` | host | `PSRC` — slot number whose `PITCH` register supplies this voice's phase increment |

Ownership is enforced by the device: on every pass of a key-enabled slot it
rewrites bits `[15:12]` and bit `[5]` and preserves bits `[11:6]` and `[4:0]`
exactly as the host left them. A host write of `0x0000` to a running voice is
observed to read back as `NIB<<12 | 0x0020` on the next pass, with the host's
other bits intact. On a slot that is not key-enabled, all sixteen bits are
host-owned and survive indefinitely. [P]

`RUN` is the device's record of "this voice was already running last pass". A
voice is **active** only when it is key-enabled *and* `RUN` was already set;
the pass on which `RUN` transitions from 0 to 1 is the **key-on pass** and is
not an active pass. This is why a key-on takes effect one pass late and why
the level registers must be preloaded *after* the key-on pass, not before
(§3.9). [P]

The device only ever **sets** `RUN`; key-off leaves it set. A slot that has
run before and is keyed again is therefore active on its very first pass, with
no key-on pass and no clear of its state registers. The only way to get a
key-on pass is for the host to write `VCFG` with bit 5 clear — which is
precisely what the device's own firmware does as the first write of every
note-on. An implementation must not "helpfully" clear `RUN` on key-off. [P]

### 3.9 `PHASE` and the inactive-voice clear. `R[0x30]`, 16-bit

| Field | Owner | Meaning |
|---|---|---|
| `R[0x30][15]` | device | `PPDIR` — ping-pong direction state (only meaningful with `LOOPMODE = 1`) |
| `R[0x30][14]` | device | `IRQLAT` — interrupt already raised for this voice; blocks re-raise |
| `R[0x30][13:0]` | device | phase accumulator fraction |

Host-writable, device-maintained. The phase fraction advances by the `PITCH`
of the slot named by `PSRC` on every pass, active or not; the register as a
whole is then forced to zero at the end of any pass on which the voice is not
active. [P]

**Inactive-voice clear.** At the end of every service pass on which a voice is
not active, the device forces `R[0x30]`, `R[0x32]`, `R[0x34]` (`PHASE`,
`LEV0`, `LEV1`) and `R[0x24]`, `R[0x28]`, `R[0x2C]` (`SREF`, `FLP`, `FBP`) to
zero. [P]

`R[0x36]` (`LEV2`) is **not** part of that clear, but it does not survive
either: its envelope generator switches mode while the voice is inactive — the
current-level feedback term is dropped from the update — and the register
converges within a few passes to a near-zero residual (`0x0000` or `0x0004` in
the cases run on the emulator) regardless of the target programmed in `ENVA2`.
[P] The suppressed-feedback update law is `math-envelope.md` §4.7's subject.

Because the key-on pass is itself not active, a level preloaded before key-on
is destroyed by this clear. The working sequence is: write `KEYEN`, read
`R[0x00]` to commit, allow at least one service pass, then write `LEV0` /
`LEV1`. [P]

### 3.10 `LEV0` / `LEV1` / `LEV2` — envelope level registers. `R[0x32]`, `R[0x34]`, `R[0x36]`, 16-bit

| Offset | Name | Meaning |
|---|---|---|
| `R[0x32]` | `LEV0` | level of envelope 0; feeds the first amplitude multiplier |
| `R[0x34]` | `LEV1` | level of envelope 1; feeds the second amplitude multiplier |
| `R[0x36]` | `LEV2` | level of envelope 2 **and** the filter's coefficient word |

All three are 15-bit values in bits `[14:0]`; bit 15 is not retained by the
envelope writeback. [C]

`LEV2` is dual-purpose and this is not an aliasing accident: the same word the
envelope integrates is the word the filter consumes, `LEV2[15:8]` as the
coarse coefficient and `LEV2[7:1]` as the fine coefficient. The host preloads
it directly at note-on and then hands it to the envelope, which is exactly
what the device's firmware does — a note-on writes `ENVA2` with `RATE = 0x00`,
writes `LEV2` with the initial cutoff, then writes the real `ENVA2`. [P] for
host writability, live readback and the freeze-at-`RATE=0` handover.

The coefficient field split is now [P] as well, verified by the filter
datapath validator: `LEV2[15:8]` is the **signed** coarse cutoff coefficient
at weight 2⁻⁶, `LEV2[7:1]` the unsigned fine coefficient at weight 2⁻¹³, and
`LEV2[0]` is ignored by the filter. `math-filter.md` §2 is the normative
statement.

### 3.11 Interrupt

A voice raises the interrupt request line on a pass where all of the
following hold: the voice is active; `VCTL[0]` (`IRQEN`) is set; `PHASE[14]`
(`IRQLAT`) is clear; the request line is not already asserted; and the sample
pointer has crossed the loop boundary. On raising it, the device sets that
voice's `IRQLAT`, loads `STAT[4:0]` with the slot number, and asserts the
request line. [P] for every clause except the crossing condition itself, which
is [C] (it is a borrow/carry out of `SPTR - SLOOP`, sense inverted by `DIR`).

The line is released by a read of `R[0x3E]` and by nothing else. `IRQLAT`
stays set, so that voice will not raise again until `IRQLAT` is cleared —
which happens either by a host write to `R[0x30]` or by the voice going
inactive. Only one voice's interrupt is pending at a time: while the line is
asserted, no other voice can raise. [P]

---

## 4. Paged slot registers — effect slots 28–31

Slots 28–31 are not voices. They are the register bank of the mix and effect
engine, which runs in the extra slot-tick of every service pass (§2.5). They
are reached through the same paged window and the same 20-bit / 16-bit access
protocol as voice slots; only the meaning of each word differs. They have no
`KEYEN` bits and are never key-enabled.

The effect engine works against an external **delay RAM of 16384 x 16 bits**,
addressed as `(base + ROT) & 0x3FFF` where `ROT` is a free-running 14-bit
counter that decrements by one every service pass. [P] The host never
addresses the delay RAM directly; it only writes the `base` pointers below.
The 16-bit delay RAM word is a packed 14-bit mantissa with a 2-bit scale in
bits `[15:14]`. [P] The pack/unpack law is specified in `math-effects.md`
§3.1–3.3, and the addressing law in §4.1–4.2 of the same file.

The initial value of `ROT` **is** loaded once, at the first service pass after
power-up, from slot 31 `R[0x30]`, and the decrement is then applied to the
loaded value. [P] — a non-zero seed in that register moves the counter, so the
two are not merely starting from the same cleared state (`math-effects.md`
§4.1.2; `quirks.md` Q67 records the seeded sequence). Because `ROT` is also
the envelope update divider's counter, that one word sets the phase of both.

### 4.1 Slot 28 and slot 29 — delay-line base pointers and engine working registers

The sixteen 16-bit words that the host writes here are **delay-line base
pointers**, 14 bits used, each one the `base` of the addressing law above. The
assignment of an individual pointer to an individual delay tap is resolved:
`math-effects.md` §5 gives the tap order and §9.1 the full transaction
schedule of one pass. Every row below is [P].

**Slot 28 — 16-bit words**

| Offset | Delay-line tap |
|---|---|
| `R[0x10]` | diffuser 1 node store |
| `R[0x12]` | diffuser 1 read / diffuser 2 node store |
| `R[0x14]` | diffuser 2 read / diffuser 3 node store |
| `R[0x16]` | diffuser 3 read / diffuser 4 node store |
| `R[0x18]` | diffuser 4 read / left tank all-pass A node store |
| `R[0x1A]` | left all-pass A delayed read / its output store |
| `R[0x1C]` | left `y_A` output tap into the left return |
| `R[0x1E]` | left `y_A` output tap into the right return |
| `R[0x30]` | left all-pass B input read / its node store |
| `R[0x32]` | left all-pass B delayed read / its output store |
| `R[0x34]` | left `y_B` output tap into the left return |
| `R[0x36]` | left `y_B` output tap into the right return |

**Slot 28 — 20-bit words** (engine working registers, not host configuration;
each is reused within a pass, hence the two roles)

| Offset | Role |
|---|---|
| `R[0x04]` | right all-pass A delayed term |
| `R[0x08]` | left all-pass A delayed term, then the right tap sum |
| `R[0x0C]` | diffuser 3 node, then right tank all-pass B output |
| `R[0x24]` | right tank signal, then the left tap sum |
| `R[0x28]` | left tank signal, then scratch for the right tap sum |
| `R[0x2C]` | diffuser 4 node, then left all-pass B node, then modulated tap 1 |

**Slot 29 — 16-bit words**

| Offset | Delay-line tap |
|---|---|
| `R[0x10]` | left loop damping read / right tank all-pass A node store |
| `R[0x12]` | right all-pass A delayed read / its output store |
| `R[0x14]` | right `y_A` output tap into the left return |
| `R[0x16]` | right `y_A` output tap into the right return |
| `R[0x18]` | right all-pass B input read / its node store |
| `R[0x1A]` | right all-pass B delayed read / its output store |
| `R[0x1C]` | right `y_B` output tap into the left return |
| `R[0x1E]` | right `y_B` output tap into the right return |
| `R[0x30]` | right loop damping read |
| `R[0x32]` | chorus input store (write-only tap) |
| `R[0x34]` | **device-written**: modulated tap offset, `SSTOP31 - (SPTR31 - SLOOP31)` |
| `R[0x36]` | **device-written**: modulated tap offset, `SPTR31` |

**Slot 29 — 20-bit words**

| Offset | Role |
|---|---|
| `R[0x04]` | diffuser 1 node, then right all-pass B node |
| `R[0x08]` | left damping one-pole state |
| `R[0x0C]` | bus-0 (reverb) input node |
| `R[0x24]` | diffuser 2 node, then left all-pass B output, then modulated tap 0 |
| `R[0x28]` | right damping one-pole state |
| `R[0x2C]` | bus-1 (chorus) input node |

Slot 28 therefore carries twelve host-written base pointers and slot 29 ten.
Slot 29 `R[0x34]` and `R[0x36]` are recomputed by the device on every pass
from slot 31's address triple, truncated to 16 bits; both formulas are
verified exactly. [P] The device's own initialisation writes the base pointers
small ascending constants and later real offsets such as `0x039E`, `0x051B`,
`0x2000`, `0x3800`.

Nothing in either slot needs the host to touch a 20-bit word: they are engine
state and the engine rewrites them within every pass. [P]

### 4.2 Slot 30 — coefficient bank and dither generator

| Offset | Meaning |
|---|---|
| `R[0x10]` | envelope command word for the swept recirculation gain (same `TARGET`/`RATE` layout as §3.7) [P] |
| `R[0x12]` | bus-0 (reverb) intake one-pole coefficient pair: `[15:8]` pole, `[7:0]` input gain, both weighted `/64` [P] |
| `R[0x14]` | return coefficient, scan position 17 — left reverb tap sum [P] |
| `R[0x16]` | return coefficient, scan position 18 — right reverb tap sum [P] |
| `R[0x18]` | diffuser stages 1–3: `[15:8]` section input gain, `[7:0]` all-pass coefficient, of which `[5:4]` enable the feed-forward tap [P] |
| `R[0x1A]` | diffuser stage 4 alone: `[7:0]` all-pass coefficient, of which `[5:4]` enable the feed-forward tap [P]; `[15:8]` believed unused, but held `0x00` throughout every recorded stream, so that half stays [C] |
| `R[0x1C]` | tank all-pass coefficient pair, shared by all four all-pass sections: `[15:8]` = `a`, `[7:0]` = `-a` [P] |
| `R[0x1E]` | **left** tank damping one-pole: `[15:8]` pole, `[7:0]` input gain [P] |
| `R[0x30]` | **right** tank damping one-pole: `[15:8]` pole, `[7:0]` input gain [P] |
| `R[0x32]` | swept recirculation gain level, driven by `R[0x10]`; only `[14:8]` reach the datapath [P] |
| `R[0x34]` | **`LFSR`** — 16-bit dither and noise shift register [P] |
| `R[0x36]` | unused **[O]** — never read and never written by the effect engine |

The six 20-bit words of slot 30 belong to the output stage and are
`math-mixer.md` §7's subject; they remain [C] at this chunk's level.

Every coefficient word above is a **pair of signed 8-bit coefficients**, the
high byte and the low byte used at different points of the same stage. [P]
Note the consequence for `R[0x18]` and `R[0x1A]`: their feed-forward enables
lie *inside* the low coefficient byte and are therefore not independently
programmable. `math-effects.md` §6 is the normative statement for every
coefficient's use.

**`LFSR` — slot 30 `R[0x34]`.** A 16-bit maximal-ish LFSR clocked once per
output frame (so once per pass at `OVS = 0`, twice at `OVS = 1`): [P]

```
xr    = LFSR[0] ^ LFSR[1] ^ LFSR[7] ^ LFSR[12]
LFSR' = (LFSR >> 1) | (xr << 15)
```

All-zero is a lock-up state: the device's firmware seeds it with `0xFFFF`
during initialisation, before enabling the output stage. Its low bits are
masked by `DACCFG[3:2]` (§2.3) and added to the DAC word. [P]

### 4.3 Slot 31 — modulation generator and mix accumulators

| Offset | Meaning |
|---|---|
| `R[0x04]` | `SPTR` of the modulation sweep — same address generator as a voice [P] |
| `R[0x08]` | `SLOOP` of the modulation sweep [P] |
| `R[0x0C]` | `SSTOP` of the modulation sweep [P] |
| `R[0x2C]` | left mix accumulator — every voice's left contribution sums here [C] |
| `R[0x28]` | right mix accumulator [C] |
| `R[0x24]` | unused **[O]** — never read and never written by the effect engine |
| `R[0x10]` | `PITCH` of the modulation sweep [P] |
| `R[0x12]` | bus-1 (chorus) intake one-pole coefficient pair: `[15:8]` pole, `[7:0]` input gain [P] |
| `R[0x14]` | return coefficient, scan position 21 — modulated tap 0 [P] |
| `R[0x16]` | return coefficient, scan position 22 — modulated tap 0 [P] |
| `R[0x18]` | return coefficient, scan position 23 — modulated tap 1 [P]; the node routing is proven, but the product is zero throughout every recorded stream |
| `R[0x1A]` | return coefficient, scan position 31 — modulated tap 1 [P] |
| `R[0x1C]` | unused **[O]** — never read and never written by the effect engine |
| `R[0x1E]` | `VCFG` of the modulation sweep; same field layout as §3.8. Bit 5 is forced set by the device every pass, so the sweep is permanently "running" [P] |
| `R[0x30]` | `PHASE` of the modulation sweep; same field layout as §3.9 [P] |
| `R[0x32]`, `R[0x34]` | **device-written** triangle pair derived from `R[0x30]`, see below [P] |
| `R[0x36]` | unused **[O]** — never read and never written by the effect engine |

Slot 31 runs a cut-down copy of the voice address generator with no ROM fetch,
no envelope and no output. Its purpose is delay-line modulation: its `SPTR`
sweeps between `SLOOP` and `SSTOP` at the rate set by its `PITCH`, and the two
device-written words of slot 29 (§4.1) carry the resulting tap offsets into
the delay-line address arithmetic.

The triangle pair at slot 31 `R[0x32]` / `R[0x34]` is recomputed at the start
of every pass from `P = R[0x30]` as it stood at the start of that pass, before
the sweep advances: [P]

```
D = (0x4000 - P) & 0xFFFF
if P[15]: R[0x32] = P & 0x7FFF   else: R[0x34] = P & 0x7FFF
if D[15]: R[0x34] = D & 0x7FFF   else: R[0x32] = D & 0x7FFF
```

Note that both assignments can target the same register, in which case the
second wins and the other register retains its previous value — this is
observable and is not a documentation simplification.

---

## 5. Offset summary

Complete per-offset map. "P" marks a paged offset, whose target depends on
`R[0x3E]`; the names given for paged offsets are their voice-slot meanings
(slots 0–27). For slots 28–31 read §4 instead.

| Offset | W | R | Name |
|---|---|---|---|
| `0x00`–`0x03` | `KEYEN` bytes | commit pending mask, returns 0 | key enable |
| `0x04`–`0x07` | P `SPTR` (20b) | `0x05` loads `RDL` | sample pointer |
| `0x08`–`0x0B` | P `SLOOP` (20b) | `0x09` loads `RDL` | loop address |
| `0x0C`–`0x0F` | P `SSTOP` (20b) | `0x0D` loads `RDL` | terminal address |
| `0x10`–`0x11` | P `PITCH` | `0x10` loads `RDL` | phase increment |
| `0x12`–`0x13` | P `PAN` | `0x12` loads `RDL` | L/R level pair |
| `0x14`–`0x15` | P `FXSEND` | `0x14` loads `RDL` | reverb/chorus send pair |
| `0x16`–`0x17` | P `ENVA0` | `0x16` loads `RDL` | envelope 0 command |
| `0x18`–`0x19` | P `ENVA1` | `0x18` loads `RDL` | envelope 1 command |
| `0x1A`–`0x1B` | P `ENVA2` | `0x1A` loads `RDL` | envelope 2 command |
| `0x1C`–`0x1D` | P `VCTL` | `0x1C` loads `RDL` | filter coefficient, tap, IRQ enable |
| `0x1E`–`0x1F` | P `VCFG` | `0x1E` loads `RDL` | ROM bank, direction, loop, run, pitch source |
| `0x20` | ignored | 0 | — |
| `0x21`–`0x23` | `WAVADR` bytes | 0 | wave ROM probe address; `0x23` triggers |
| `0x24`–`0x27` | P `SREF` (20b) | `0x25` loads `RDL` | DPCM reference |
| `0x28`–`0x2B` | P `FLP` (20b) | `0x29` loads `RDL` | filter integrator node |
| `0x2C`–`0x2F` | P `FBP` (20b) | `0x2D` loads `RDL` | filter feedback node |
| `0x30`–`0x31` | P `PHASE` | `0x30` loads `RDL` | phase accumulator + flags |
| `0x32`–`0x33` | P `LEV0` | `0x32` loads `RDL` | envelope 0 level |
| `0x34`–`0x35` | P `LEV1` | `0x34` loads `RDL` | envelope 1 level |
| `0x36`–`0x37` | P `LEV2` | `0x36` loads `RDL` | envelope 2 level / filter word |
| `0x38` | ignored | 0 | — |
| `0x39`–`0x3B` | ignored | `RDL` bytes | read-back latch |
| `0x3C` | `DACCFG` | `STAT` | output config / status |
| `0x3D` | `SLOTCFG` | 0 | slot count, ROM bank granularity |
| `0x3E` | `SLOTSEL` | `STAT`, releases IRQ | slot select / status+ack |
| `0x3F` | ignored | `WAVDAT` | wave ROM probe data |

---

## 6. Power-up and initialisation

**[O] — the physical power-up state of the register files is not established.**
No reset input is visible from the host side, and every register the device
uses is written by firmware before the output stage is enabled. The emulator
is observed, out of reset, with every location cleared to zero, which
yields a derived slot count of 1 (`SLOTCFG[4:0] = 0` means `N = 1`), a cleared
key mask, a cleared slot select, a silent output stage and a locked-up dither
generator. An implementation that clears everything at reset is consistent
with every observation available at this chunk. [P] for the observed
power-up state; **[O]** for whether the silicon guarantees it.

**The first service pass after power-up commits no state.** On that pass the
device produces an output frame but writes back none of the per-slot state it
computes; all writebacks begin on the second pass. This is directly observable
on slot 31 `R[0x1E][5]`, which the device sets unconditionally at the end of
every pass and which is still clear after exactly one pass. [P]

**Observed device initialisation order.** The mk1 firmware's opening sequence
against this window is: [P]

1. `R[0x3C] <= 0xF8` — wide DAC, truncation on, oversampling on, dither mask 7,
   no offset beyond the `WIDE = 11` term.
2. `R[0x3D] <= 0xB7` — 24 voice slots, 2 MiB wave ROM bank granularity.
3. `KEYEN <= 0`, then a status read.
4. For slot `0x17` down to `0x00`: `PAN <= 0`, `FXSEND <= 0`,
   `ENVA0 = ENVA1 = ENVA2 <= 0x00BA` (target 0, fast rate).
5. Slots `0x1E` and `0x1F`: clear the coefficient words.
6. `KEYEN <= 0x0FFFFFFF`, commit read, `KEYEN <= 0`, status read — a forced
   all-voices-off cycle. The second `KEYEN` write needs no commit read,
   because key-off is immediate (§2.1).
7. Slot 30 `R[0x34] <= 0xFFFF` — seed the dither generator.
8. Delay-line base pointers into slots 28 and 29; effect coefficients into
   slots 30 and 31; slot 31 address triple and `PITCH` for the modulation
   sweep.

The mk2 firmware's opening sequence is step for step the same, with three
differences: `R[0x3C] <= 0xC3` (narrow DAC, truncation on, oversampling on,
**no dither, no offset**) instead of `0xF8`; `R[0x3D] <= 0x7B` (28 voice slots,
2 MiB bank granularity) instead of `0xB7`; and the per-slot clear of step 4
runs from slot `0x1B` down to `0x00` instead of from `0x17`, writing the same
`PAN <= 0`, `FXSEND <= 0`, `ENVA0 = ENVA1 = ENVA2 <= 0x00BA`. Steps 5 through 8
— the slot `0x1E`/`0x1F` coefficient clears, the forced all-voices-off cycle,
the `0xFFFF` dither seed into slot 30 `R[0x34]`, and the delay-pointer /
effect-coefficient / slot-31 programming — are byte-for-byte the same order.
[P]

**Observed note-on order** on a voice slot: `VCFG`, `SPTR`, `SLOOP`, `SSTOP`,
`PAN`, `FXSEND`, `VCTL`, `ENVA2`, `ENVA0`, `ENVA1`, `PITCH`, then the `KEYEN`
write and the commit read. Immediately afterwards the firmware writes `ENVA2`
with `RATE = 0x00`, `LEV2` with the initial filter word, and then the real
`ENVA2` — the preload-and-hand-over pattern of §3.10. [P]

Two details of that order are load-bearing rather than arbitrary. `VCFG` is
written **first**, with `RUN` clear, which is what forces a key-on pass and
therefore a clean restart of the voice's state (§3.8). And every voice
register is in place before the `KEYEN` write, because the commit read makes
the voice active on the pass after next, with no further host involvement.

---

## 7. Confidence tally

Counted by addressable register group. Each slot exposes exactly 18 groups —
six 20-bit words and twelve 16-bit words — and a group is counted once per
slot class that gives it a different meaning.

| Slot class | groups | [P] | [C] | [O] |
|---|---|---|---|---|
| Global (§2): `KEYEN`, `WAVADR`, `WAVDAT`, `DACCFG`, `STAT`, `SLOTCFG`, `SLOTSEL`, `RDL`, unmapped | 9 | 9 | 0 | 0 |
| Voice slots 0–27 (§3) | 18 | 14 | 4 | 0 |
| Effect slot 28 (§4.1) | 18 | 18 | 0 | 0 |
| Effect slot 29 (§4.1) | 18 | 18 | 0 | 0 |
| Effect slot 30 (§4.2) | 18 | 11 | 6 | 1 |
| Effect slot 31 (§4.3) | 18 | 13 | 2 | 3 |
| **Total** | **99** | **83** | **12** | **4** |

The twelve remaining [C] groups are the four voice-slot entries of §3 (`SREF`,
`FLP`, `FBP`, `FXSEND` — their addressing and lanes are [P], only their
datapath *role* is inferred) and the eight output-stage / accumulator groups
of slots 30 and 31, which are `math-mixer.md`'s subject rather than this
chunk's. The host-visible *mechanics* of every bank — window paging, byte
lanes, commit rules, 20-bit vs 16-bit width — are [P] for every slot, because
they are the same mechanism proven on the voice slots.

Three in-group tags were also upgraded from [C] to [P] without changing any
group count. Two are in §3, both verified by the filter datapath validator:
`FCOEF`'s role and weight (§3.8) and the `LEV2` coefficient field split
(§3.10). The third is §2.2's statement of each wave-ROM bank's extent, now
observed on the emulator in both revisions at the wave probe port
(`mk2-deltas.md` §4). The
`WAVADR`/`WAVDAT` group was already [P] in the table above, so the totals
**83 / 12 / 4 are unchanged** by that upgrade; what changed is that the extent
of each bank is now an observation of the emulator rather than an inference.

Open items called out in the body, beyond the four unused-word groups:

- `R[0x3D][7:6]` — no observable effect found.
- `R[0x3C]` offset-term accumulation across repeated writes (§2.3).
- Physical power-up state of the register files (§6).

The initial value of the delay-RAM rotation counter, formerly listed here, is
resolved: see §4.

Every [P] claim in this document is re-checked against the emulator by
this chunk's validation suite.

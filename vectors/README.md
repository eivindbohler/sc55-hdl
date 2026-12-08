<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Vector corpus — the authority (chunk C2)

This directory holds the test-vector corpus for the SC-55 mk1 PCM/synthesis
ASIC, recorded from the emulator. **Wherever the prose of any other chunk is
ambiguous, incomplete or wrong, these files decide.** An implementation is
correct when it reproduces every recorded `expect` object exactly, bit for bit.

Nothing in a vector is derived, idealised or hand-authored. Each case is a
sequence of host-bus accesses and a tick count; the recorded values are what
the emulator's PCM chip put on its audio output, on its interrupt line, and on
the host data bus when read, in response to exactly that stimulus, starting
from power-on reset.

The two revisions are carried as two corpora in two directories, not as a field
inside a case; a reader must nevertheless **ignore any `expect` key it does not
recognise** rather than fail on it, so that a later corpus can add one.

| file | family | cases | wave-ROM-dependent |
|---|---|---:|---:|
| `env.jsonl`    | envelope / gain behaviour            | 400 | 18 |
| `pitch.jsonl`  | phase, address generation, interpolation | 244 | 212 |
| `filter.jsonl` | filter datapath                       | 232 | 0 |
| `mix.jsonl`    | pan, sends, output stage, dither      | 292 | 0 |
| `multi.jsonl`  | multi-voice interaction               | 142 | 84 |
| `edge.jsonl`   | boundaries, saturation, interface corners | 194 | 82 |
| **total** | | **1504** | **396** |

The harness in `../harness/` replays these files against a design under test
and reports pass or fail per case; see `../harness/README.md`.

---

## 1. The part as the corpus sees it

Only four things are touched:

* **Host bus** — 6 address bits, 8 data bits, read and write. *Both directions
  have side effects*: several reads latch, transfer or acknowledge state, and
  the corpus depends on that. A read is as much stimulus as a write.
* **Engine clock** — free running; the corpus advances it in whole ticks
  (§2).
* **Audio out** — one signed 32-bit frame pair (left, right) per emission.
* **Interrupt request pin** — one level, driven by the voice interrupt logic.

There is no other channel. No `expect` field in this corpus is an internal
peek: every recorded number is one the emulator's PCM chip put on its audio
output, on its interrupt line, or on the host data bus in response to a read a
host can issue. §5 says
which is which for each field.

Register addresses and field meanings live in `../regmap.md`. This file
documents only what is needed to *execute* a vector.

## 2. Ticks and timing

* **tick** — one complete pass of the engine: the effects block, then every
  serviced voice slot in turn. One pass emits **one** audio frame, or **two**
  when the mode register's oversampling strap is set. All corpus tick counts
  are in these units.
* One tick advances the host-cycle counter by `25 × (serviced_slots + 1)`.
  With the standing configuration below that is 625 host cycles per tick.
  Advancing the clock by a single host cycle always completes exactly one whole
  pass, so tick stepping is unambiguous.
* **slot-tick** — one voice-slot service, `serviced_slots` of them per tick.
  The corpus never observes the part mid-tick: all stimulus lands strictly
  between ticks (see §9, gaps).
* Frames are recorded in emission order across the whole run of a case. A case
  with `ticks: 0` produces no frames and is a pure interface case.

**Standing configuration.** Unless a case says otherwise it writes mode
register `0x3C = 0xF8` and slot register `0x3D = 0xB7` before anything else —
24 serviced voice slots, the high bank-shift, oversampling on (two frames per
tick), 4-bit output truncation, the dither field enabled and the constant
output offset bit set. These are the values a production host programs into an
mk1 part, so the bulk of the corpus is captured in the configuration the part
actually runs in. The `mix.mode.*`, `edge.mode.*`, `multi.slots.*` and
`edge.slots.*` cases sweep these two registers instead.

**Power-on state.** Every case begins from reset: all voice words, all effects
words and the whole delay memory zero; both mode registers zero; the live
voice-enable mask zero; the first-pass flag clear. The wave ROM is mask ROM and
is not part of the reset state.

**The first tick is not like the others.** Out of reset the part completes one
pass without committing any state write-back, and loads its envelope timebase
once from word 8 of voice window 31. Every case sees this, because every case
starts from reset — it is part of what the vectors pin down, not an artefact.

## 3. Case schema

One JSON object per line. `writes`, `ticks` and `expect` are always present;
the rest appear only when a case needs them.

```json
{"id":"mix.panl.00","family":"mix","note":"pan left field 0x00, right 0x40",
 "rom":"none",
 "writes":[[60,248],[61,183], ... ,[3,1],[0,-1]],
 "ticks":32,
 "peek":{"rdl20":[[30,0],[30,2]],"rdl16":[[30,10]]},
 "expect":{ ... }}
```

| key | meaning |
|---|---|
| `id` | unique, stable. The leading two dot-separated components name the sweep. |
| `family` | one of `envelope`, `pitch`, `filter`, `mix`, `multi`, `edge`. |
| `note` | human-readable one-liner. Not normative. |
| `rom` | `none` = the case never reads wave data; `wave-mk1` = it does, and the wave contents of §7 are required. |
| `writes` | stimulus applied after reset, in order, **before** any tick. Each element is `[address, value]`. `value` in `0..255` is a **host write**. `value == -1` is a **host read** — issued for its side effect, with the byte returned recorded in `expect.reads`. |
| `ticks` | number of ticks to run. |
| `at` | optional mid-run stimulus: `[[tick, [[addr,val], ...]], ...]`. The listed accesses are applied **immediately before** that tick index (0-based), i.e. `at` tick 0 lands after `writes` and before the first tick. Entries are in ascending tick order; reads inside `at` append to `expect.reads` in the order they occur. |
| `peek` | optional read-back requests, resolved after the last tick: `rdl20` lists `[voice, word]` pairs of 20-bit words, `rdl16` lists `[voice, word]` pairs of 16-bit words. Both are named for the read-back latch `RDL` they come out through. |

Addresses are 0..0x3F. Values are decimal in the file; the `note` and `id`
quote them in hex.

### The read-back sequence (`peek`)

`peek` is not a back door — it is a scripted sequence of ordinary host reads,
and an implementation must produce these bytes on the bus. After the last tick,
in this exact order:

1. `read R[0x3C]` → recorded as `expect.status`.
2. For each `rdl20` entry `[ch, ix]`:
   `write R[0x3E] = ch`; `read R[A1(ix)]` (transfers the word into the read
   latch; the byte returned is not recorded); `read R[0x39]`, `read R[0x3A]`,
   `read R[0x3B]`. The value is `(R39 & 0x0F) << 16 | R3A << 8 | R3B`.
   `A1 = {0:0x0D, 1:0x2D, 2:0x09, 3:0x29, 4:0x05, 5:0x25}`.
3. For each `rdl16` entry `[ch, ix]`:
   `write R[0x3E] = ch`; `read R[A2(ix)]`; `read R[0x3A]`, `read R[0x3B]`.
   The value is `R3A << 8 | R3B`.
   `A2(ix) = 0x10 + 2·ix` for `ix < 8`, `0x30 + 2·(ix-8)` for `ix` 8..11.

`R[0x3C]` is used for the status read rather than `R[0x3E]` because the latter
acknowledges a pending interrupt and would perturb the very state being read.
Read-back leaves the voice-window select pointing at the last voice peeked.

### Access patterns used to load a voice

The corpus writes a 20-bit word as three bytes (`[19:16]`, `[15:8]`, `[7:0]`)
at `A1(ix)`, `A1(ix)+1`, `A1(ix)+2`, and a 16-bit word as two bytes
(`[15:8]`, `[7:0]`) at `A2(ix)`, `A2(ix)+1`, having first selected the voice
window through `R[0x3E]`. Words whose value is zero are simply not written,
because reset already left them zero — so the absence of a write is itself part
of the case. The voice-enable mask is written as four bytes at `0x00..0x03`
followed by a read of `0x00`; the `multi.mask.*` and `multi.remask.*` cases
show what that read is for.

## 4. Worked example

`edge.latch.only-low` sets up a voice normally, then issues a single byte write
to `0x0F` — the low byte of one 20-bit word — with no ticks, and reads every
word of the voice back. The recorded `rdl20["0.0"]` is `1689` (`0x00699`): the
committed word carries the written `0x99` in its low byte and the residue of
the *previous, unrelated* 16-bit window write in its middle byte. That single
number is the whole statement about the shared write latch, and no prose is
needed to make it precise.

## 5. Every `expect` field

Provenance: **A** = audio output, **B** = host data bus (a read), **P** = the
interrupt line.

| field | src | meaning |
|---|---|---|
| `frames` | A | number of audio frames emitted during the run. `ticks`, or `2 × ticks` with oversampling. |
| `audio_sha256` | A | SHA-256 over all emitted frames, in emission order, each frame encoded as **two little-endian signed 32-bit integers, left then right**, concatenated with no padding or separators. This is the strong check: it covers every frame, not just the ones spelled out. |
| `audio_nonzero` | A | frames where either channel is non-zero. Diagnostic. |
| `audio_peak` | A | `[max abs left, max abs right]` over the run. Diagnostic. Note the output carries a constant offset in the standing configuration, so a "silent" voice still shows a large peak. |
| `audio_tail` | A | the last up-to-8 frames, `[[l,r], ...]`. For eyeballing a failure. |
| `audio` | A | present only when `frames <= 16`: every frame, same encoding. |
| `irq_line` | P | level of the interrupt request pin after the last tick, 0 or 1. |
| `irq_rises` | P | count of 0→1 transitions of that pin during the run. |
| `reads` | B | bytes returned by the reads in `writes` and `at`, in the order those reads were issued. Absent when the case issues none. |
| `status` | B | the byte returned by `read R[0x3C]` after the last tick. |
| `rdl20` | B | `{"<voice>.<word>": value}`, 20-bit words read back per §3. Absent when nothing was requested. |
| `rdl16` | B | `{"<voice>.<word>": value}`, 16-bit words read back per §3. Absent when nothing was requested. |

An implementation must match **all** present fields. `audio_sha256` and the
`rdl20`/`rdl16`/`reads`/`status` values are the load-bearing ones; `audio_nonzero`,
`audio_peak` and `audio_tail` are redundant with the hash and exist so that a
failure is legible without re-deriving the stream.

## 6. What each family covers

**`env.jsonl` — envelope / gain.** Both gain envelopes and the envelope that
drives the filter coefficient. Full 256-value rate-field sweep on the first
envelope at step 2, target-field sweeps, level-accumulator preloads under both
the ungated and the gated rate classes (`env.hold.*`), a 76-case sweep of the
envelope timebase seed that shows which rate classes are gated on which
divider, key release and key strike at a spread of tick offsets, strike/
release/strike cycles, mid-flight parameter rewrites, and six 2000-tick
settling runs for the slow rate classes.

**`pitch.jsonl` — phase, address, interpolation.** Phase-increment sweep across
its whole range (step 0x400), fractional-phase preloads that select the
interpolation weight set, increment sourced from another voice's window,
loop-enable × direction × loop-phase in all eight combinations against three
window lengths, approach to and arrival at the window end pointer, the
wave-address bank field against both settings of the bank-shift strap, address
pointers at the ends of the address space, and mid-note increment and phase
rewrites. The phase and address read-backs in these cases are wave-ROM
independent even where the audio is not.

**`filter.jsonl` — filter datapath.** Coefficient preload sweep, the driving
envelope's rate and target fields, the feedback field over its whole 7-bit
range, both output taps against a spread of coefficients, state-variable
preloads (the step response of the section), excitation-level sweep, and
coefficient byte fields at their signed limits. Entirely wave-ROM independent:
the wave address is parked in an unmapped bank so the sample stream is a
constant, and the excitation is a preloaded DC level.

**`mix.jsonl` — pan, sends, output stage.** Pan left and right fields swept
independently at step 4 across the full 8-bit range (including the values that
read as negative and invert the channel), both effects sends swept against a
configured effects block and against an idle one, mode-register sweep plus its
field corners, dither generator seeds, output-accumulator preloads, and pairs
of voices panned against each other. Wave-ROM independent throughout.

**`multi.jsonl` — multi-voice interaction.** 1..24 identical voices summing,
the slot register swept with voices placed at slots 0/1/12/23/27 so the slot
count decides which are serviced at all, the bank-shift strap against every
bank field, voice-enable mask semantics with and without the commit read,
mask rewrites mid-run, staggered strikes, eight voices sharing one increment
source, a growing voice count into the configured effects block, detuned
unison, and scattered voice windows with differing parameters.

**`edge.jsonl` — boundaries and interface corners.** Summing-node wrap at the
20-bit limit, signed 8-bit coefficient fields at `0x00/0x01/0x7F/0x80/0xFF`,
envelope accumulators at their limits under a gated rate, phase-word corners
including the interrupt-latch and loop-phase bits, address-pointer corners,
sixteen shared-write-latch sequences, full read-back of every word of eight
different voice windows, reads of addresses with nothing behind them, the mode
register with output write-back disabled, repeated mode-register writes (the
output offset accumulates rather than replacing), slot count at both ends,
interrupt enable/latch/acknowledge, the wave read port at twelve addresses
under both bank-shift settings, and the held-nibble field.

## 7. Wave ROM dependency

396 of 1504 cases read wave data; they carry `"rom": "wave-mk1"`. The other
1108 park the wave address in a bank that decodes to no device, so the sample
stream is a constant and the case exercises the datapath alone. No ROM content
is embedded in this corpus.

A `wave-mk1` case is only meaningful against the exact wave contents the mk1
part carries. Those are three 1 MiB mask-storage devices, bank 0 / 1 / 2, and
they are **not** distributed with this corpus. Supply them to the harness as
`wave0.bin`, `wave1.bin`, `wave2.bin` in one directory (`--rom-dir`), each the
device's contents **exactly as dumped from the device** — the dumps carry the
board's address- and data-line permutation between the storage device and the
engine, and the harness undoes it itself when it loads them (so that byte
`A[19:0]` of bank *n* becomes the byte the engine sees at that address).

Identify them by content:

```
5655509a531804f97ea2d7ef05b8fec20ebf46216b389a84c44169257a4d2007  wave0.bin  (bank 0)
c655b159792d999b90df9e4fa782cf56411ba1eaa0bb3ac2bdaf09e1391006b1  wave1.bin  (bank 1)
334b2d16be3c2362210fdbec1c866ad58badeb0f84fd9bf5d0ac599baf077cc2  wave2.bin  (bank 2)
```

If your three files hash to those digests, the 396 wave-dependent cases are
runnable and their recorded values apply to you unchanged. If they do not,
your dumps are not the same bytes (a different revision, or already
re-permuted by some other tool), and only the 1108 `"rom": "none"` cases are
meaningful — run those and skip the rest.

## 8. Reproducibility

Every number in an `expect` object is an observation of the emulator, and the
file is the record of it. Two properties make that record checkable rather than
merely asserted.

**Determinism.** Every case is a closed experiment. It begins at power-on
reset, applies a literal list of host accesses in a literal order, runs a
literal number of ticks, and reads back through the host bus. There is no
seed, no wall-clock time, no randomness and no hidden input: the only thing
outside the file itself is the wave contents of §7, and 1108 of the 1504 cases
do not need even that. Running the same case twice therefore has to produce
the same `expect` object, on the emulator and on any correct implementation.

**Self-checking fields.** `audio_sha256` covers the whole frame stream, so a
case cannot be passed by matching only the handful of frames printed in
`audio_tail`. `frames` fixes the emission count, which catches an
implementation with the right samples at the wrong rate. `audio_nonzero` and
`audio_peak` are redundant with the hash and exist purely so a failure is
legible — if the hash differs and the peak matches, the divergence is in the
low bits; if the peak differs too, it is structural.

**How to verify a case by hand.** Take a `"rom": "none"` case, apply its
`writes` to a part in reset, step `ticks` ticks, collect the frames, pack them
as little-endian signed 32-bit pairs (left, right), hash them, and compare.
Then run the §3 read-back sequence and compare `status`, `rdl20` and `rdl16`.
Nothing else is required, and nothing in the case depends on anything that is
not written down in it.

**Ordering is part of the stimulus.** Host reads appear in `writes` as the
value `-1` and are issued in place; several of them have side effects (§1), so
a run that reorders or elides them is running a different experiment. `at`
entries land immediately before the tick index they name. Reproducing a case
means reproducing that order exactly.

## 9. Known coverage gaps

Stated plainly, because an implementer will otherwise assume the corpus is
tighter than it is.

1. **No within-tick stimulus.** All stimulus lands strictly between ticks. Any
   behaviour that depends on *which voice slot is being serviced* when a host
   access arrives is invisible to this corpus, and an implementation is free to
   differ there without failing a single vector.
2. **Effects tails are not run to steady state.** The delay memory has no host
   write path, so it can only be filled by running. The configured-effects
   cases run 48–64 ticks, far short of the delay lengths, so the corpus pins
   down the *entry* into the effects network, not its long-term response.
3. **Slow rate classes are only partially traversed.** The longest case is 2000
   ticks. The slowest envelope divider steps far more rarely than that.
4. **Sweeps are decimated, not exhaustive**, and single-parameter. Step sizes
   are 2, 4, 8 or 16 depending on the field; no cross-products beyond the
   handful spelled out in §6.
5. **One base voice image.** Every case derives from a single voice image taken
   from the emulator's PCM chip in service (plus one alternate wave window
   chosen for its large signal swing). Other combinations of window length,
   nibble state and pointer geometry are not systematically covered.
6. **Interrupt coverage is thin** — 12 cases, and the interrupt channel field
   is only driven from voice 0.
7. **Wave-ROM-dominated behaviour** — the sample decode's nibble and shift
   handling — is exercised only at the addresses the corpus happens to visit.
8. **mk1 straps only.** This is an **mk1** corpus: every case was recorded from
   the emulator in its mk1 configuration, and the other members of the family
   are out of scope. It exercises the mk2 only in the sense that all but two of
   its behaviours are shared, and nothing in it distinguishes the two
   revisions. The mk2 has its own corpus, `../vectors-mk2/`, recorded from the
   emulator in its mk2 configuration and executed the same way with the
   generation parameter set the other way; `mk2-deltas.md` §3.4 and §4.4 carry
   the worked values that separate the revisions by hand.
9. **Nothing analog.** The corpus ends at the digital audio frame; the output
   stage beyond it is not modelled or captured.

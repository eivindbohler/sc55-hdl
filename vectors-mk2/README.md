<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Vector corpus, mk2 revision — the authority

This directory holds the test-vector corpus for the **mk2** revision of the
SC-55 PCM/synthesis ASIC, recorded from the emulator. It stands in the same
relation to the mk2 part that `../vectors/` stands in to the mk1: **wherever
the prose of any other chunk is ambiguous, incomplete or wrong, these files
decide.** An implementation of the mk2 is correct when it reproduces every
recorded `expect` object exactly, bit for bit.

Nothing in a vector is derived, idealised or hand-authored. Each case is a
sequence of host-bus accesses and a tick count; the recorded values are what
the emulator's PCM chip put on its audio output, on its interrupt line, and on
the host data bus when read, in response to exactly that stimulus, starting
from power-on reset.

| file | family | cases | wave-ROM-dependent |
|---|---|---:|---:|
| `env.jsonl`    | envelope / gain behaviour                 | 400 | 18 |
| `pitch.jsonl`  | phase, address generation, interpolation  | 306 | 255 |
| `filter.jsonl` | filter datapath                           | 330 | 0 |
| `mix.jsonl`    | pan, sends, output stage, dither          | 292 | 0 |
| `multi.jsonl`  | multi-voice interaction, slot rotation    | 217 | 84 |
| `edge.jsonl`   | boundaries, saturation, interface corners | 252 | 138 |
| **total** | | **1797** | **495** |

The harness in `../harness/` replays these files against a design under test
and reports pass or fail per case. The design must be elaborated with its
generation parameter `MK1 = 0`, and the harness built to match — see
`../harness/README.md`, and §8 below.

**The schema is exactly the mk1 corpus's.** Everything `../vectors/README.md`
says about case structure, the `at` and `peek` keys, the read-back sequence,
`expect` fields and their provenance, and how to execute a case by hand, holds
here word for word and is not repeated. This file states only what is
*different about the mk2*, plus the two things every corpus must carry: the
storage it depends on (§7) and its coverage gaps (§10).

---

## 1. What is different about the mk2

Three things, and they are the reason this corpus exists as a separate set
rather than as extra cases in `../vectors/`.

**The filter state is carried at full width.** The mk1 folds the filter
section's two state words into 20 bits every time it uses one; the mk2 does
not. Everything downstream of a state word that has left the 20-bit range
therefore differs between the two parts under identical stimulus. The
read-back path is unchanged — it still presents 20 bits — so on the mk2 the
read-back of a state word is the *low 20 bits of a wider quantity*, and the
audio is what reveals the rest. The `filt.wide.*` cases (98 of them) are built
on this.

**Wave address bit 20 survives.** On the mk1 the address offset is 20 bits per
bank and a bank crossing folds back into the same 1 MB. On the mk2 the offset
is 21 bits and bank 0 is a 2 MB device, so the bank field's low bit selects
which half of that device is played. The `pitch.b20.*` (72) and `edge.wp20.*`
(56) cases are built on this.

**The rotation is 28 slots.** This one is a *configuration*, not a silicon
difference — see §5 — but it changes what the recorded numbers are, so the
corpus has to cover it. The standing configuration below services 28
voice slots rather than 24. The rotation's fixed effect-return injection
points do not move, but the last-serviced slot — which is a further injection
point wherever it falls — does. The `multi.tap.*` (28), `multi.slotscan.*`
(32) and `multi.slotedge.*` (10) cases are built on this.

296 cases in all are directed at these three, and they are spread through the
families rather than segregated, because the sweeps around them are the ones
that make them legible.

## 2. Ticks and timing

As `../vectors/README.md` §2, with one number changed: one tick advances the
host-cycle counter by `25 × (serviced_slots + 1)`, which with the standing
configuration below is **725** host cycles per tick, not 625.

**Standing configuration.** Unless a case says otherwise it writes mode
register `0x3C = 0xC3` and slot register `0x3D = 0x7B` before anything else —
28 serviced voice slots, the high bank-shift, oversampling on (two frames per
tick), 2-bit output truncation, the dither field disabled and the constant
output offset bit clear. These are the values a production mk2 host programs,
written once at start-up and never again, and the bulk of the corpus is
captured in them. The `mix.mode.*`, `edge.mode.*`, `edge.slots.*`,
`multi.slots.*`, `multi.slotscan.*` and `multi.slotedge.*` cases sweep these
two registers instead.

Note what this changes about *reading* the corpus. The mk1's standing
configuration sets the constant output offset, so on that part a silent voice
still shows a large `audio_peak`. Here it does not: with no offset and no
dither, silence is exactly zero, and a case with `audio_peak: [0, 0]` is a case
where nothing reached the output — not a case with a suppressed diagnostic.

**Power-on state** is as the mk1's, and so is the first tick's behaviour.

## 3. The base voice image

Every case is built from one voice image taken from the emulator's mk2 PCM chip
in normal service, overridden per case — the same discipline as the mk1 corpus,
but the image is that part's, not the mk1's. Two of its fields matter when
reading the cases:

* the wave-address bank field is **1** by default, i.e. the upper half of the
  2 MB bank-0 device, which is where a production mk2 host's own voices play
  from. This is why so much of `pitch.jsonl` and `edge.jsonl` is
  wave-dependent, and why so much of it separates the two generations;
* word 6 bit 1 is set, routing the filter section's own output to the gain
  stage rather than its state word. The mk1's service image leaves this clear.
  A reader comparing the two corpora case by case should expect the sample
  path, not just the parameters, to differ for this reason.

A second wave window, chosen for its large signal swing, backs the cases that
are about the sample path rather than about gain. It is at the same offset in
both halves of the bank-0 device and holds different material in each, so the
bank field's low bit alone changes what is played.

## 4. What each family covers

**`env.jsonl` — envelope / gain.** As the mk1 family, at the mk2 operating
point: full 256-value rate-field sweep on the first envelope at step 2,
target-field sweeps, level-accumulator preloads under both the ungated and the
gated rate classes, a 76-case sweep of the envelope timebase seed, key release
and key strike at a spread of tick offsets, strike/release/strike cycles,
mid-flight parameter rewrites, and six 2000-tick settling runs.

**`pitch.jsonl` — phase, address, interpolation.** The mk1 family's sweeps —
phase increment across its range, fractional-phase preloads, increment sourced
from another voice's window, loop-enable × direction × loop-phase in all eight
combinations against three window lengths, approach to and arrival at the
window end pointer, pointer corners, mid-note increment and phase rewrites —
plus the address-geometry set: one window offset played from bank field 0 and
from bank field 1 at eight offsets, sixteen windows scattered across the whole
upper half through bank field 1, pointer wrap off the top of a 1 MB half in
both halves, and the whole bank field swept against both settings of the
bank-shift strap with a pointer high enough that the strap changes the bank.

**`filter.jsonl` — filter datapath.** The mk1 family's sweeps — coefficient
preload, the driving envelope's rate and target, the feedback field over its
7-bit range, both output taps, state-variable preloads, excitation sweep,
coefficient byte fields at their signed limits — plus the full-width set:
state-word preloads that a 20-bit datapath would read as negative and this one
does not, against three coefficients; a feedback sweep with both state words
wide; excitation across its whole range against a wide state; a tick ladder
showing how far the state has walked; and the coefficient high byte swept
against a wide state. Entirely wave-ROM independent: the wave address is parked
in a bank that decodes to no device, so the sample stream is a constant.

**`mix.jsonl` — pan, sends, output stage.** As the mk1 family. Pan fields swept
independently at step 4, both effects sends against a configured block and
against an idle one, mode-register sweep plus its field corners, dither
generator seeds, output-accumulator preloads, and pairs of voices panned
against each other. Wave-ROM independent throughout. Nothing in the output
stage differs between the generations; this family is here so that a mk2
implementation is pinned end to end by one corpus.

**`multi.jsonl` — multi-voice interaction and the rotation.** 1..28 identical
voices summing, the slot register swept with voices at slots 0/1/12/23/27, the
bank-shift strap against every bank field, voice-enable mask semantics with and
without the commit read, mask rewrites mid-run, staggered strikes, eight voices
sharing one increment source, a growing voice count into the configured effects
block, detuned unison, scattered voice windows — plus the rotation set: one
voice at a time at each of the 28 slots with the effects block configured; the
serviced-slot count swept over its whole 1..32 range with voices sitting on the
fixed injection points; and the counts that put the last-slot injection exactly
on, just before and just after each of them.

**`edge.jsonl` — boundaries and interface corners.** As the mk1 family —
summing-node wrap at the 20-bit limit, signed 8-bit coefficient fields at their
limits, envelope accumulators at their limits, phase-word corners,
address-pointer corners, sixteen shared-write-latch sequences, full read-back
of every word of eight voice windows, reads of addresses with nothing behind
them, the mode register with output write-back disabled, repeated
mode-register writes, slot count at both ends, interrupt enable/latch/
acknowledge, the held-nibble field — plus a dense wave-read-port ladder: 28
addresses either side of every storage boundary, at both settings of the
bank-shift strap. Each of those is a single byte off the host bus with no ticks
at all, and together they pin the whole storage geometry of §7 without needing
any audio.

## 5. What is *not* different

Recorded for the implementer's benefit, because a negative result is worth as
much as a positive one when deciding what a generation parameter has to reach:

* **the output stage.** Every case in `mix.jsonl` produces the same numbers on
  a part of either generation given the same mode register. Pan, sends,
  accumulation, truncation, dither and the offset constant are common.
* **the envelope datapath and its timebase.** The 18 cases in `env.jsonl` that
  do separate the generations do so through the wave data reaching the sample
  path, not through the envelope.
* **the slot rotation itself.** 28 slots is a *configuration*, not a silicon
  difference: a part of either generation programmed with the same slot
  register services the same slots and injects the effect returns at the same
  points. `multi.tap.*`, `multi.slotscan.*` and `multi.slotedge.*` pin the
  behaviour at the mk2's operating point; they do not pin a generation
  difference, and an implementation that gets the rotation right for one
  generation has it right for both.
* **the bank-shift strap when clear.** With the strap clear the bank select
  moves down two address bits and the 2 MB bank-0 device's upper half becomes
  unreachable on either part: `pitch.b20.strap.*` and the strap-clear half of
  `edge.wp20.*` record the two generations agreeing. The extra megabyte is
  reachable only with the strap set — which is why a production host sets it.

## 6. Wave ROM dependency

495 of 1797 cases read wave data; they carry `"rom": "wave-mk2"`. The other
1302 park the wave address in a bank that decodes to no device, so the sample
stream is a constant and the case exercises the datapath alone. No ROM content
is embedded in this corpus.

## 7. The wave storage, and what the fetch port sees

A `wave-mk2` case is only meaningful against the exact wave contents the mk2
part carries. They are **two** mask-storage devices, not the mk1's three:

| bank | device | size | fetch addresses |
|---|---|---|---|
| 0 | `wave0.bin` | 2 MiB | `0x000000` – `0x1FFFFF` |
| 1 | `wave1.bin` | 1 MiB | `0x200000` – `0x2FFFFF`, and again at `0x300000` – `0x3FFFFF` |
| 2 and above | — | — | read `0x00` |

The fetch address is the flat 24-bit byte address of `../port-contract.md` §7.2
in its `MK1 = 0` form, `{bank[2:0], offset[20:0]}`. Three consequences, all of
them recorded in `edge.wp20.*` and all of them observable through the host's
own wave read port:

1. **Bank 0 is 2 MB and the offset's bit 20 reaches it.** Addresses
   `0x100000`–`0x1FFFFF` are the upper half of that device and hold different
   material from `0x000000`–`0x0FFFFF`. On the mk1 the same fetch would have
   folded into the lower half. (The first `0x1000` bytes of the two halves do
   happen to be identical, so a check that only probes low addresses proves
   nothing — the ladder starts diverging at `0x101000`.)
2. **The bank-1 device has no connection for offset bit 20**, so its 1 MiB
   appears twice inside its 2 MiB window: `0x300000` reads the same byte as
   `0x200000`, and `0x3FFFFF` the same as `0x2FFFFF`. This is not a rounding of
   the address; it is what an unconnected address input does, and the corpus
   records it.
3. **There is no bank-2 device.** Everything from `0x400000` up reads `0x00`.
   An mk1 part has a third 1 MB device there; this one does not.

The two devices are **not** distributed with this corpus. Supply them to the
harness as `wave0.bin` and `wave1.bin` in one directory (`--rom-dir`), each the
device's contents **exactly as dumped from the device** — the dumps carry the
board's address- and data-line permutation between the storage device and the
engine, and the harness undoes it itself when it loads them, so that byte
`A[20:0]` of bank *n* becomes the byte the engine sees at that address. The
permutation is the mk1's: it acts within each 1 MiB half independently, and the
2 MiB device's own bit 20 passes through it untouched.

Identify the dumps by content — these are the digests of the **raw** dumps,
before the harness de-permutes them:

```
c6429e21b9b3a02fbd68ef0b2053668433bee0bccd537a71841bc70b8874243b  wave0.bin  (bank 0, 2 MiB)
5b753f6cef4cfc7fcafe1430fecbb94a739b874e55356246a46abe24097ee491  wave1.bin  (bank 1, 1 MiB)
```

If your two files hash to those digests, the 495 wave-dependent cases are
runnable and their recorded values apply to you unchanged. If they do not, your
dumps are not the same bytes (a different revision, or already re-permuted by
some other tool), and only the 1302 `"rom": "none"` cases are meaningful — run
those and skip the rest.

To see exactly which bytes the harness will serve, and check them against your
own dumps yourself:

```
obj_dir/mk0/Vpcm_engine --rom-dir <dir> --rom-layout mk2 --wave-out image.bin
```

writes the assembled image, indexed by fetch address, and exits.

## 8. Running the corpus

The design under test must be elaborated with `MK1 = 0`, and the harness must
serve the mk2 storage geometry. Both come from one variable:

```
cd ../harness
make MK1=0 run VECTORS=../vectors-mk2 DUT=/path/to/your_engine.sv ROM_DIR=/path/to/dumps
```

`MK1=0` overrides the module's generation parameter at elaboration, builds into
its own object directory (`obj_dir/mk0`, so the two generations' builds do not
collide), and selects the §7 storage layout for the fetch port. The default
build is unaffected in every respect, and the same harness binary replays
either corpus.

Run it twice, once with `WV_LATENCY=0` and once with a nonzero value: the
results must be identical, exactly as for the mk1 corpus.

## 9. Reproducibility

As `../vectors/README.md` §8. Every case is a closed experiment: power-on
reset, a literal list of host accesses in a literal order, a literal number of
ticks, read-back through the host bus. There is no seed, no wall-clock time,
no randomness and no hidden input beyond the wave contents of §7, and 1302 of
the 1797 cases do not need even that. `audio_sha256` covers the whole frame
stream, so a case cannot be passed by matching only the frames printed in
`audio_tail`. Ordering is part of the stimulus.

## 10. Known coverage gaps

Stated plainly, because an implementer will otherwise assume the corpus is
tighter than it is. The mk1 corpus's gaps 1 to 7 and 9 apply here unchanged —
no within-tick stimulus, effects tails not run to steady state, slow rate
classes only partially traversed, sweeps decimated rather than exhaustive, one
base voice image, thin interrupt coverage, sample-decode behaviour exercised
only at the addresses visited, nothing analog. In addition:

1. **The full-width filter state is pinned over a bounded range, not to a
   width.** The mk1's fold makes its filter loop bounded; this part's is not,
   and with the coefficient's high byte in the least damped part of its range
   the state grows without limit. Those cases are therefore held to short runs
   — long enough to record the entry into the runaway, and every recorded
   number is a value the part actually settles on, but the corpus does **not**
   pin what happens once the state passes about 2^24. An implementation that
   carries the state in 32 bits passes every case here; so does one that
   carries it in 26. If your design must be right beyond that range, this
   corpus will not tell you what right is. `../mk2-deltas.md` §3.5 says the
   same thing from the other side — it tags the exact wrap width **[O]** and
   recommends 32 bits as the width that has been checked, not as one that has
   been measured.

   Two mirrored sweeps are shortened for this reason, and it is visible in the
   files: the coefficient, tap-select and coefficient-corner cases run 48, 48
   and 32 ticks for a coefficient whose high byte lies outside `0x58`–`0x7F`
   and `0xD8`–`0xFF`, and 4 ticks inside them. The tick count is part of the
   case, so nothing is hidden by this, but the long-run behaviour of the least
   damped coefficients is not recorded.

2. **The bank-1 device's mirroring is recorded, its cause is not.** §7 item 2
   is a fact about eight addresses that were probed. The corpus does not
   establish that the mirroring is exact across the whole 1 MiB, only that it
   holds everywhere it was looked.

3. **Bank fields 4 and above are recorded as reading zero at the addresses
   visited.** No device answers there on this part, but the corpus visits a
   handful of addresses per bank, not the space.

4. **The wave-address bit-20 cases are all bank-field-driven.** A voice's
   sample pointer is 20 bits, so a *playing* voice cannot walk across the 1 MB
   line inside bank 0 — only the bank field can put it on the other side. The
   host's wave read port can name the whole address and does (§7), but no case
   here has a voice crossing that boundary mid-note, because the part cannot
   be made to do it.

5. **mk2 straps only.** The mk1 part is out of scope for this corpus; it has
   its own, in `../vectors/`.

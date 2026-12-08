<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# SC-55 PCM / synthesis ASIC — behavioural specification

The body of this bundle specifies the mk1 revision; `mk2-deltas.md` specifies
the mk2 as a diff against it.

Start here.

The reference for everything in this bundle is the Nuked-SC55 emulator, not
hardware. [`KNOWN-ARTIFACTS.md`](KNOWN-ARTIFACTS.md) lists behavior that is
the emulator's. See "Provenance and license" at the end of this file.

## What the chip is

A single custom LSI that performs all sound generation in an early-1990s Roland
sample-playback synthesiser module. A host CPU reaches it through a 64-byte
register window and does nothing else: the chip owns the wave memory bus, the
delay memory bus and the stereo output. Internally it runs a fixed **service
pass** — a rotating scan of 32 register slots — once per output frame period.
Up to 28 of those slots are **voices** (the mk1 firmware programs 24, the mk2
firmware 28; the register accepts 1…32 on both); the remaining four hold the state of a
mix and effect engine that runs in one extra slot-time per pass. Each voice
fetches a block-companded delta-PCM stream from an external mask wave memory of
up to 4 MiB across three device banks (3 MiB fitted in either instrument, as
three 1 MiB devices on the mk1 and as one 2 MiB plus one 1 MiB device on the
mk2 — `mk2-deltas.md` §4), reconstructs it, resamples it through a three-tap fractional
interpolator, passes it through a two-pole time-variant filter, applies two
cascaded amplitude envelopes, and pans the result into a stereo accumulator
and into two effect send buses. The effect engine works against an external
16384 x 16-bit delay memory in a block-floating-point format and returns six
values that are folded back into the stereo sum at fixed positions in the
scan. The output stage adds a DC offset and dither, truncates with error
feedback, and emits one or two frames per pass. Everything is fixed point,
mostly 20-bit two's complement, and **nothing anywhere saturates** — every
accumulator wraps. On the mk2 revision the two filter integrators are the one
exception to *20-bit*: they are carried wider (`mk2-deltas.md` §3). Nothing
saturates on either revision.

The goal of this bundle is a **bit-exact** implementation: same registers in,
same samples out, sample for sample, from power-on reset.

## Document map

| file | answers |
|---|---|
| `regmap.md` | What is at each of the 64 host addresses. Access classes, the paged slot window, the shared write latch and read-back latch, the key-enable protocol, the status/interrupt registers, the wave probe port, power-up and the observed initialisation order. **Read this first.** |
| `math-pitch.md` | How a voice turns `PITCH` into an address and a sample: phase accumulation, wave address generation, loop and ping-pong behaviour, the block-exponent expansion of the stored delta stream, and the interpolator's weight tables. |
| `math-filter.md` | The per-voice two-pole time-variant filter: coefficient fields, the exact multiply/shift/round order, the two output taps, state behaviour across key transitions, overflow. |
| `math-envelope.md` | The envelope generators and the amplitude (TVA) stage: the shared counter, rate classes and dividers, ramp and approach recurrences, the overshoot detector, and the two-partial gain multiply. |
| `math-mixer.md` | Everything after the voice: level, pan, effect sends, stereo accumulation, where effect returns are injected, and the output stage (offset, dither, truncation, error feedback, oversampling, frame format). |
| `math-effects.md` | The delay/reverb/chorus engine: the delay-memory codec, the rotation-counter addressing, the per-slot-time transaction schedule, the all-pass and damping recurrences, the modulated taps. |
| `quirks.md` | 75 numbered anomalies — the places where the part does something other than the obvious thing. Every one of them is reachable from the host bus, and the vector corpora fail if any is missed. Read it once before you start and again when a vector fails. |
| `port-contract.md` | The pin-level contract of the module you are asked to produce: ports, command protocol, tick handshake, wave-fetch handshake, timing budget, observability outputs. |
| `vectors/README.md` | How to read and execute a test vector, what every `expect` field means, and what the corpus does *not* cover. |
| `vectors/*.jsonl` | The mk1 corpus itself: 1504 recorded cases. **Wherever prose and vectors disagree, the vectors are right.** |
| `mk2-deltas.md` | The second-generation revision of the same ASIC, as a diff: the two datapath differences (filter width, wave-memory bank 0 extent), the operating point its firmware programs, and the list of areas checked and found bit-identical. **Read it only after the mk1 documents.** |
| `vectors-mk2/README.md` | The same for the mk2 corpus: what is different about it, the storage it depends on, and its coverage gaps. It does not repeat the case schema — that is `vectors/README.md`'s. |
| `vectors-mk2/*.jsonl` | The mk2 corpus: 1797 recorded cases, recorded from the emulator in its mk2 configuration. The same rule applies — where prose and vectors disagree, the vectors are right. |
| `harness/` | A self-contained Verilator testbench that replays either corpus against your module and reports pass/fail per case. |

**How the two revisions layer.** There is one specification and one module,
with one generation parameter. Implement the **mk1 baseline** from the base
documents above — they are the complete description of the part with the
parameter set to mk1. Then, and only for `MK1 = 0`, apply `mk2-deltas.md`: it
changes exactly two things in the datapath and nothing else. It is a diff, not
a second specification, and it is not a fork: the same module serves both, and
each corpus is run against the build that matches it.

**Chunk labels.** Each document was written as a numbered chunk and its title
and cross-references still use the label. They map as:

| label | file | | label | file |
|---|---|---|---|---|
| C1 | `regmap.md` | | C6 | `math-mixer.md` |
| C2 | `vectors/` | | C7 | `quirks.md` |
| C3 | `math-envelope.md` | | C8 | `port-contract.md` |
| C4 | `math-pitch.md` | | C10 | `math-effects.md` |
| C5 | `math-filter.md` | | D1 | `mk2-deltas.md` |
| | | | D2 | `vectors-mk2/` |

A label with a suffix — `C5-R1`, `E-14`, `EFX-9`, `VOI-2` — is a **claim id**,
not a file: it names one machine-checked claim inside that document's ledger.

Suggested order: `regmap.md`, then `port-contract.md`, then
`vectors/README.md` and one vector by hand, then the five `math-*.md` files in
the order a sample travels (pitch, filter, envelope, mixer, effects), with
`quirks.md` alongside — and `mk2-deltas.md` last, if the mk2 is the target.

## Notation

Used by every document in this bundle.

- **Registers.** `R[0xNN]` is the byte the host CPU sees at window offset
  `0xNN`; `R[0xNN][b:a]` is a bit field of it. Where a logical register spans
  several bytes the byte lanes are named explicitly.
- **Fixed point.** `Qm.n` is signed unless stated. A state word's format is
  written `sN.M` (signed) or `uN.M` (unsigned) — `s20.0` is a 20-bit
  two's-complement integer, `u1.13` a fraction with one integer bit.
- **Shifts.** `>>` on an unsigned quantity is logical; `>>>` (and `≫` where a
  document uses it) is arithmetic, sign-replicating, and floors. `sextN(v)`
  keeps the low `N` bits and sign-extends from bit `N-1`. Every such
  reduction is a **truncation, not a clamp**.
- **Ticks.** One **slot-tick** is one voice-slot service. One **service pass**
  (also called a *sample-tick* or just a *tick*) is the whole scan: `N` voice
  slot-ticks plus one mix/effect slot-tick, where `N` comes from `R[0x3D]`.
  One pass emits one output frame, or two when oversampling is enabled.
  Timing counts are in slot-ticks unless a document says otherwise.
- **Slots, voices, windows.** "Slot", "voice slot" and "voice window" all mean
  one of the 32 register banks selected by `R[0x3E]`. Slots 0–27 can be
  voices; slots 28–31 belong to the mix/effect engine.
- **Register files.** Some documents address a slot's registers positionally
  rather than by host offset: `RF20[c][i]` is one of the six 20-bit words of
  slot `c`, `RF16[c][i]` one of the twelve 16-bit words. `math-effects.md`
  §4.3 tabulates the index-to-host-offset mapping; note that the 20-bit order
  is scrambled (`quirks.md` Q04 gives the law, `regmap.md` §3.1 the byte
  protocol).
- **Vectors.** JSONL, one case per line:
  `{"writes": [[addr, val], ...], "ticks": N, "expect": {...}}`.

## Confidence tags

Every normative statement carries one. They mean the same thing everywhere,
whatever letter a particular document happens to use for the top grade
(`math-mixer.md` writes `[V]`; it is the same as `[P]`).

| tag | meaning | what you should do about it |
|---|---|---|
| **[P] proven** | Matches the emulator bit for bit on the vectors, not checked against hardware. | Implement it exactly. |
| **[C] correlated** | Consistent with every observation available, and carried unchanged through a bit-exact implementation of the whole corpus — but not isolated by a single decisive experiment. Usually a *role* or a *name* rather than an equation, or an operating point the corpus never reached. | Implement it as written; it is the best available reading, but it is where a surprise would live. |
| **[O] open** | Not resolved. Stated as a question, not a fact. | Pick any behaviour consistent with the vectors. Nothing in the corpus depends on it. |

`regmap.md` §7 tallies the tags over all 99 addressable register groups:
83 `[P]`, 12 `[C]`, 4 `[O]`.

`mk2-deltas.md` uses the same three tags, with one thing worth knowing: a
`[P]` in that document is checked **in both revisions from the same stimulus**,
so it asserts the direction of a difference — or the absence of one — and not
merely that a number was observed somewhere.

## Running the harness

The harness is a Verilator testbench. It needs Verilator 5.x and a C++17
compiler and nothing else — the JSON reader and the SHA-256 it uses are inside
`harness/sim_main.cpp`.

```
cd harness
make run VECTORS=../vectors DUT=/path/to/your_engine.sv
```

Your module must present the ports in `port-contract.md`. The harness drives
reset, applies each case's host accesses, steps ticks, serves the wave-fetch
port, runs the read-back sequence, and compares. A stub DUT with the right
ports and no audio ships in `harness/pcm_engine_stub.sv`; `make` alone builds
against it, which is a quick way to prove your toolchain works before you have
anything to test.

Wave-dependent cases (396 of the 1504) need the three 1 MiB wave-memory images
supplied as `wave0.bin`, `wave1.bin`, `wave2.bin`:

```
make run VECTORS=../vectors DUT=/path/to/your_engine.sv ROM_DIR=/path/to/wave-images
```

`vectors/README.md` §7 gives the content hashes to check them against. Without
them those cases are **skipped**, not failed, and the other 1108 still run.

**The mk2 build.** The generation parameter is elaboration-time, so the mk2 is
a second build of the same module, not a second module:

```
make MK1=0 run VECTORS=../vectors-mk2 DUT=/path/to/your_engine.sv ROM_DIR=/path/to/mk2-dumps
```

`MK1=0` elaborates your module with the parameter clear, builds into its own
object directory (`obj_dir/mk0`, so the two generations' builds never collide),
and passes `--rom-layout mk2` to the run so the fetch port serves the mk2's
storage geometry — a 2 MiB device at bank 0, a 1 MiB device at bank 1, nothing
above. The mk2's wave images are **different files** from the mk1's and there
are two of them, `wave0.bin` and `wave1.bin`;
`vectors-mk2/README.md` §7 gives the digests to identify the dumps by content
before you trust a single wave-dependent result, and 495 of the 1797 cases need
them. A build elaborated one way will fail the other generation's corpus, which
is the intended behaviour and not a harness fault.

Exit status: `0` everything passed, `1` something failed or could not run,
`2` usage error or no vectors, `3` nothing failed but cases were skipped.
`harness/README.md` documents the rest of the options.

Run each corpus a second time with a nonzero `WV_LATENCY=` — the results must
be identical, for both builds. That is the check that your design really
tolerates a stalled wave fetch rather than assuming a fixed fetch time.

## The acceptance bar

**All 1504 mk1 vectors green *and* all 1797 mk2 vectors green, with the wave
images supplied for both.** Exit status 0 on both runs, and the latency sweep
identical to the zero-latency run on both builds.

Not "close", not "sounds right", not "green except the effects family". Every
`expect` field of every case, bit for bit, including `audio_sha256` — which
covers the entire emitted frame stream, so a case cannot be passed by matching
only the frames printed in `audio_tail`.

Three consequences worth stating plainly:

- **A skipped case is not a passing case.** Exit status 3 means you have not
  run the wave-dependent third of that corpus.
- **An mk1-only implementation is not accepted.** The mk2 is not an option or a
  later phase: it is `MK1 = 0` of the same module, and `vectors-mk2/` is the
  half of the acceptance bar that proves it. The deltas of `mk2-deltas.md` are
  parameter-selected, so there is no second design to build — but there is a
  second corpus to pass, and `mk2-deltas.md` §3.4 and §4.4 carry worked values
  you can check by hand before you run it.
- **The vectors outrank this prose.** These documents are a description; the
  corpus is the record. Where they disagree, the corpus is right and the
  document has a bug — implement the vector.

`vectors/README.md` §9 and `vectors-mk2/README.md` §10 list, honestly, what
each corpus does *not* pin down.
Passing everything does not prove your implementation is correct in those
areas; it proves it is correct everywhere the corpus can see.

## Provenance and license

The reference for this bundle is the Nuked-SC55 emulator by nukeykt, in the
fork by J.C. Moyer at <https://github.com/jcmoyer/Nuked-SC55>, commit
`a48ef92`. The bundle describes the emulator's model of the PCM chip in both
generations.

Claude Code sessions wrote these documents from the emulator's source code and
from captures of the emulator running Roland's firmware with the Roland ROM
images. The captures recorded the chip's host bus, register window and wave
memory fetches. The documents restate the emulator's logic as prose and
pseudo-code. Some passages follow the source statement by statement and reuse
its names. The interpolation table in `math-pitch.md` S9.1 and the ROM
descramble routine in `harness/sim_main.cpp` come from the emulator's source.

The vectors were generated by running the emulator in software. The only
comparison with Roland hardware is of output audio. The owner compared
recordings of a Roland SC-55 with recordings of the owner's FPGA board, which
runs this RTL. `KNOWN-ARTIFACTS.md` lists behavior that is the emulator's.

SPDX-License-Identifier: GPL-2.0-or-later

    Copyright (C) 2026 Eivind Bøhler

    Derived from Nuked-SC55:
        Copyright (C) 2021, 2024 nukeykt
        Copyright (C) 2024-2026 J.C. Moyer
        Modified by J.C. Moyer

This bundle is free software; you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation; either version 2 of the License, or (at your option) any later
version.

This bundle is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License in `LICENSE` for more
details.

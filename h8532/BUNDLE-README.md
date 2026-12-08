<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# SC-55 main processor — behavioural specification

Start here.

The reference for everything in this bundle is the Nuked-SC55 emulator, not
hardware. [`KNOWN-ARTIFACTS.md`](../KNOWN-ARTIFACTS.md) lists behavior that is
the emulator's. See "Provenance and license" at the end of this file.

## What the chip is

A 16-bit single-chip microcontroller that serves as the **main processor of
both generations** of an early-1990s Roland sample-playback synthesiser module.
It runs the instrument: it owns the front panel and the display, it parses the
MIDI stream, it drives the sound-generation block's register window voice by
voice, and on the second generation it talks to a companion processor that owns
the MIDI link instead. It is a member of a **vendor-documented 16-bit family**,
so its programming model is public: eight 16-bit general registers `R0`–`R7`
with `R6` a frame pointer and `R7` the stack pointer, a status register, and
five page registers that extend a 16-bit offset to a 24-bit address. It runs in
the family's maximum mode only, so every address is `page:offset` and the reset
vector is four bytes. Inside the part are 1 KiB of RAM at `0xFB80`–`0xFF7F` and
a 128-byte register field at `0xFF80`–`0xFFFF` holding nine parallel ports,
three 16-bit free-running timers, an 8-bit interval timer, three pulse-width
timers, a watchdog, an asynchronous serial channel, an eight-channel
analog-to-digital converter and the interrupt controller. Outside it, over a
byte-wide external bus, are a 32 KiB program store, an extension store, 32 KiB
of work memory and three windows onto the rest of the instrument. Of the 63
instruction types the published family defines, this part performs **52**; the
other eleven are consumed and ignored. Time is uniform — every instruction
costs the same **quantum**, and every quantum is a boundary poll, one
instruction, and six ticks of the device layer, in that order.

The goal of this bundle is a **behaviour-exact** implementation: same program
in, same architectural state, same device state and same external-bus traffic
out, quantum for quantum, from power-on reset — on both generations.

## Document map

| file | answers |
|---|---|
| `isa.md` | What the processor is and does: programming model, the address-space decode, reset, the complete instruction encoding and semantics, the exception model and its boundary discipline, the time quantum — and `isa.md` §8, the honest statement of what is *not* pinned down. **Read this first.** |
| `devices.md` | Everything behind that decode boundary: the register field, the three free-running timers and the interval timer, the serial channel, the analog block, the interrupt controller with its 21 sources, the instrument glue both generations decode, and the mk1/mk2 delta table. `devices.md` §12 is its own out-of-scope statement. |
| `quirks.md` | 36 numbered anomalies — the places where the part does something other than the published definition of its family, or other than the obvious thing. Q01–Q20 are the processor's, Q21–Q36 the device layer's. Every one is reachable and the corpus fails if any is missed. Read it once before you start and again when a vector fails. |
| `port-contract.md` | The pin-level contract of the module you are asked to produce: the 28-port declaration, clocking and reset, the external bus, the quantum pacing handshake and the stopped state, the serial line, the two interrupt inputs, the front panel, the state ports, the compliance checklist and the acceptance bar. |
| `vectors/README.md` | How to read and execute a test vector, what every `expect` field means, what the 34032-byte state image contains, what the session runs establish — and `vectors/README.md` §8, what the corpus does *not* cover. |
| `vectors/*.jsonl` | The corpus itself: 4339 recorded cases. **Wherever prose and vectors disagree, the vectors are right.** |
| `harness/` | A self-contained Verilator testbench that replays the corpus against your module and reports pass or fail per case, plus a stub design that fails everything on purpose and the machine-readable external-bus map. |

Suggested order: `isa.md` §1–§4, then `port-contract.md`, then
`vectors/README.md` and one vector by hand, then the rest of `isa.md` and
`devices.md` with `quirks.md` open alongside. `harness/README.md` when you have
something to run.

**Section labels.** Each document was written as a numbered section of one
specification and its title and cross-references still use the label. They map
as:

| label | file |
|---|---|
| H1 | `isa.md`, `quirks.md` Q01–Q20 |
| H2 | `devices.md`, `quirks.md` Q21–Q36 |
| H3 | `port-contract.md`, `vectors/` |

A reference of the form `Q27` is a **quirk id**, not a file: it names one
numbered entry in `quirks.md`'s ledger. A reference of the form
`devices.md` §5.2 names a section of the file it precedes; a bare `§5.2` names
a section of the document you are reading. Two files here have no numbered
sections of their own — this page and `harness/README.md` — so a bare `§` on
either belongs to the file named alongside it.

## Notation

Used by every document in this bundle.

- **Registers.** `R0`–`R7`, with `R6` the frame pointer and `R7` the stack
  pointer; `PC`; `SR`; and the page and base registers `CP`, `DP`, `EP`, `TP`,
  `BR`. The flag bits of `SR` are named `N Z V C` from bit 3 down to bit 0, the
  trace bit is `SR[15]` and the interrupt mask is `SR[10:8]`.
- **Addresses** are 24-bit and written `page:offset`, e.g. `0A:6000`. A bare
  `[0xNNNN]` is an offset within page 0. Bit fields are written `SR[10:8]`,
  `TCR[1:0]`, `R7[0]`.
- **Opcodes** are two hex digits with no prefix: `A9`, `D8`, `1E`. A
  general-format instruction is written as its prefix byte, then any
  effective-address extension, then its operation byte: `D8 80`.
- **Operand sizes** are "byte" and "word"; a word is 16 bits, big-endian in
  memory.
- **Time.** One **quantum** is one complete pass of the part's service machine
  and is the unit of all timing here. It costs 12 units of the part's own time
  and presents the device layer with exactly six **ticks**. Every case's
  `quanta` field counts quanta.
- **Generations.** `mk1` and `mk2`. A statement carrying neither name holds on
  both; where they differ, both behaviours are given and the difference is also
  in `devices.md` §1.2.
- **Vectors.** JSONL, one case per line: memory images, an initial state image,
  a literal schedule of stimulus, a quantum count and an `expect` object.

## Confidence tags

Every normative statement carries one, and they mean the same thing in every
document here.

| tag | meaning | what you should do about it |
|---|---|---|
| **[P] proven** | Matches the emulator bit for bit on the vectors, not checked against hardware. | Implement it exactly. |
| **[C] corroborated** | The published family definition, consistent with everything observed, but not isolated by a decisive experiment at this level. | Implement it as written; it is the best available reading, and it is where a surprise would live. |
| **[O] open** | Not resolved. Stated as a question, or as an explicit instruction to follow the published family behaviour — never as a fact. | Do what the entry tells you. Read the entry: most of these are unreached corners, and one of them is not. |

`isa.md` carries 94 tagged statements — 90 `[P]`, 1 `[C]`, 3 `[O]`.
`devices.md` carries 130 — 116 `[P]`, 3 `[C]`, 11 `[O]`. All 36 entries of
`quirks.md` are `[P]`.

The `[O]` entries are not interchangeable, and one of them is a trap worth
naming on this page: **`devices.md` §12.4, the external clock rates.** The
interval timer counts an external clock selection at a fixed internal rate —
**ø/4 on the mk1 and ø/2 on the mk2** — and that is not an unreached corner:
both control programs put the interval timer on an external selection during
initialisation and leave it there, so this is the rate the instrument's own
interval timebase runs at. What is open is only where the rate comes from,
silicon or board. Implement both rates, per generation. Build the mk2's rate on
the mk1 and every interval-timer compare match in the machine arrives twice as
often.

## Running the harness

The harness is a Verilator testbench. It needs Verilator 5.x and a C++17
compiler and nothing else — the JSON reader and the SHA-256 it uses are inside
`harness/sim_main.cpp`.

```
cd harness
make run VECTORS=../vectors DUT=/path/to/your_cpu.sv \
     MK1_ROM1=<mk1 program store> MK1_ROM2=<mk1 extension store> \
     MK2_ROM1=<mk2 program store> MK2_ROM2=<mk2 extension store>
```

Your module must present the port list of `port-contract.md` §1 exactly; it is
instantiated by name. The harness holds reset, builds each case's memory
images, serves the external bus, presents serial bytes, drives the two
interrupt inputs and the front panel, lays the case's initial state in through
the preload port, steps quanta, reads the state image back out through the
read-back port and compares every field the case names.

The four `*_ROM*` files are the two generations' own control programs and
extension stores, which are **not** distributed here. Identify them by content:
`vectors/README.md` §6 lists the four digests, and a case whose ROMs do not
match is **skipped, not failed**, and the run exits 3. Two of the 4339 cases
need them; the other 4337 carry everything they need.

A stub design with the right ports and no behaviour ships in
`harness/h8532_cpu_stub.sv`; `make` alone builds against it, which is a quick
way to prove your toolchain works before you have anything to test. It fails
every real case by construction. `make selftest` is the harness's own pass path
— the two cases a conforming design satisfies before it has executed anything,
one per generation — and must exit 0 even against the stub.

**Run the corpus twice.** Once as above, and once with a nonzero bus latency:

```
make run VECTORS=../vectors DUT=... MK1_ROM1=... MK1_ROM2=... \
     MK2_ROM1=... MK2_ROM2=... XB_LATENCY=7
```

The two runs must report the identical line. That is the check that your design
really tolerates a slow external bus — `port-contract.md` §3.2 requires
unbounded acknowledge latency — rather than assuming a fixed access time. An
implementation whose results move when the bus slows down has a bus-timing
dependence that nothing else here would catch, and this is not a hypothetical:
the part's extension store is large, slow and far away in every instrument that
fits one.

Exit status: `0` everything passed, `1` something failed or could not run,
`2` usage error or no vectors, `3` nothing failed but cases were skipped.
`harness/README.md` documents the rest of the options and how to read a
failure.

## The acceptance bar

**All 4339 vectors green, with both generations' control ROMs supplied, at two
bus latencies.**

```
TOTAL 4339 pass, 0 fail, 0 skip, 0 error
```

and exit status 0 — then the identical line again from the `XB_LATENCY=7` run,
and `make selftest` exiting 0. `port-contract.md` §10 is the statement of
record and §9 is the checklist behind it.

Not "close", not "green except the sessions". Every `expect` field of every
case, including `state_sha256`, which covers all 34032 bytes of the state image
— the work memory, the internal RAM, the register field, the architectural
state, the pending interrupt set, the four timers and the device tail — and so
cannot be satisfied by matching only the offsets a case names.

Three consequences worth stating plainly:

- **A skipped case is not a passing case.** Exit status 3 means the two long
  runs did not run, and those are the ones that execute the instrument's own
  program for 700 000 quanta each. A green result without them means only that
  the part answers pointed questions correctly.
- **The vectors outrank this prose.** These documents are a description; the
  corpus is the record. Where they disagree the corpus is right and the
  document has a bug — implement the vector. `port-contract.md` §9, item 12,
  says the same about the contract.
- **Passing everything does not prove correctness everywhere.** It proves
  correctness everywhere the corpus can see, which is not the same thing, and
  the next section is the list of the difference.

## What this bundle does not pin down

Three sections, and they are part of the contract rather than an apology. Read
all three before you decide your implementation is finished.

- **`isa.md` §8** — what is out of scope for the processor and why: the eleven
  published instruction types this part does not perform and the seven dead
  first bytes (§8.1), the extended prefix and the one observable effect it has
  (§8.2), the per-instruction cycle counts, which are unresolved because a
  uniform quantum cannot distinguish them (§8.3), the minimum operating mode,
  which this instrument never enters (§8.5), and the data transfer controller,
  which nothing here diverts a source to (§8.6).
- **`devices.md` §12** — the same for the device layer: the transfer controller
  as an observation of the emulator (§12.1), the pulse-width timers and the
  watchdog as storage with unestablished reset values (§12.2, §12.3), the timer
  pins — input capture, the external clock rates named above, the timer outputs
  (§12.4), the serial channel's framing, rate and transmitted data (§12.5), the
  mk2's unmeasured receive path (§12.6), and the parallel ports as pins
  (§12.7).
- **`vectors/README.md` §8** — the corpus's own twelve coverage gaps, several of
  which are the same fact stated from the corpus side: no per-instruction
  timing and no fetch traffic at all, the unperformed operations exercised only
  as malformations, pulse-width and watchdog as storage, no timer pins, the
  mk2's serial receive unmeasured, ports as latches rather than pins, the
  nonmaskable source only as forced state, no transfer controller, decimated
  sweeps, a mirrored rather than duplicated processor family, and ten long runs
  rather than a population, two of them included.

Where two of them describe the same gap they cross-reference each other.
Neither an `[O]` entry nor a coverage gap is optional reading: an `[O]` entry
tells you what to implement, and a coverage gap tells you where a green run is
silent.

## Provenance and license

The reference for this bundle is the Nuked-SC55 emulator by nukeykt, in the
fork by J.C. Moyer at <https://github.com/jcmoyer/Nuked-SC55>, commit
`a48ef92`. The bundle describes the emulator's model of the H8/532 main
processor in both generations.

Claude Code sessions wrote these documents from the emulator's source code,
from whole-instrument sessions of the emulator running Roland's firmware with
the Roland ROM images, and from a static trace of both generations' control
ROMs. `isa.md` section 4.5 describes the trace. The documents restate the
emulator's logic as prose and pseudo-code. Some passages follow the source
statement by statement and reuse its names.

The vectors were generated by running the emulator in software. The only
comparison with Roland hardware is of output audio. The owner compared
recordings of a Roland SC-55 with recordings of the owner's FPGA board, which
runs this RTL. `../KNOWN-ARTIFACTS.md` lists behavior that is the emulator's.

SPDX-License-Identifier: GPL-2.0-or-later

    Copyright (C) 2026 Eivind Bøhler

    Derived from Nuked-SC55:
        Copyright (C) 2021, 2024 nukeykt
        Modified by J.C. Moyer

This bundle is free software; you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation; either version 2 of the License, or (at your option) any later
version.

This bundle is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License in `../LICENSE` for
more details.

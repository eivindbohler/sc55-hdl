<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# SC-55mkII sub-MCU — behavioural specification

Start here.

The reference for everything in this bundle is the Nuked-SC55 emulator, not
hardware. [`KNOWN-ARTIFACTS.md`](../KNOWN-ARTIFACTS.md) lists behavior that is
the emulator's. See "Provenance and license" at the end of this file.

## What the chip is

An 8-bit single-chip microcontroller that serves as the MIDI sub-processor of an
early-1990s Roland sample-playback synthesiser module. It sits between the
instrument's serial MIDI input and its main processor, and it does nothing else:
it receives MIDI bytes on a serial line, keeps the instrument's timebase on an
on-chip timer, and deposits what it has parsed into a 192-byte memory window
that the main processor reads through a 256-byte host-facing port — with a
24-byte array of per-byte **access flags** telling the reader which bytes have
moved since it last looked. It is a member of a **vendor-documented family**
with a 6502-derived core, so its programming model is public: an accumulator,
two index registers, an 8-bit stack pointer that is a whole address rather than
an offset, and a status register whose flags follow the published rules. Its
address space is small and heavily aliased — only thirteen address lines are
decoded, `A12` selects a 4 KiB program ROM, and everything below that line is
128 bytes of RAM, the access flags, 32 peripheral registers and the shared
window. The peripherals the instrument reaches are a two-stage timer, one of
three serial receive channels, a four-byte mailbox in each direction, a
semaphore, a collision register and two parallel port latches. The part runs one
program, from mask ROM, and the surrounding system advances it one **service
slot** at a time: an interrupt poll, one instruction, then a peripheral advance
worth 48 internal clocks. Accepting an interrupt does not consume the
instruction — the same slot also executes the first instruction of the handler.

The goal of this bundle is a **behaviour-exact** implementation: same program in,
same architectural state and same host-visible traffic out, slot for slot, from
power-on reset.

## Document map

| file | answers |
|---|---|
| `isa.md` | What the part is and does: programming model, address space and its aliases, reset, the complete instruction encoding and semantics of every opcode the part decodes, the interrupt model, every peripheral the instrument reaches — and `isa.md` §9, the honest statement of what is *not* pinned down. **Read this first.** |
| `quirks.md` | 32 numbered anomalies — the places where the part does something other than the published definition of its family, or other than the obvious thing. Every one is reachable, and the corpus fails if any is missed. Read it once before you start and again when a vector fails. |
| `port-contract.md` | The pin-level contract of the module you are asked to produce: the 29-port declaration, clocking and reset, the program-fetch handshake, the step/retire pacing, the host window, the serial line, the observability outputs, the compliance checklist, and the acceptance bar. |
| `vectors/README.md` | How to read and execute a test vector, what every `expect` field means, what the 392-byte state image contains — and `vectors/README.md` §9, what the corpus does *not* cover. |
| `vectors/*.jsonl` | The corpus itself: 700 recorded cases. **Wherever prose and vectors disagree, the vectors are right.** |
| `harness/` | A self-contained Verilator testbench that replays the corpus against your module and reports pass or fail per case, plus a stub design that fails everything on purpose. |

Suggested order: `isa.md` §1–§3, then `port-contract.md`, then
`vectors/README.md` and one vector by hand, then the rest of `isa.md` with
`quirks.md` open alongside. `harness/README.md` when you have something to run.

**Section labels.** Each document was written as a numbered section of one
specification and its title and cross-references still use the label. They map
as:

| label | file |
|---|---|
| S1 | `isa.md`, `quirks.md` |
| S2 | `port-contract.md`, `vectors/` |

A reference of the form `Q17` is a **quirk id**, not a file: it names one
numbered entry in `quirks.md`'s ledger. A reference of the form
`vectors/README.md` §9 names a section of the file it precedes; a bare `§9`
names a section of the document you are reading.

## Notation

Used by every document in this bundle.

- **Registers.** `A`, `X`, `Y`, `S`, `PC`, `PS`. The flag bits of `PS` are named
  `N V T B D I Z C` from bit 7 down to bit 0, and are written `PS[N]`.
- **The part's own address space.** `[0xNNNN]` is the byte the core sees.
  `SFR[0xNN]` is the peripheral register at offset `0xNN` of the special
  function register block, i.e. `[0x00E0 + 0xNN]`. Bit fields are written
  `SFR[0x1F][6]`.
- **The host-facing window.** `H[0xNN]` is the byte the main processor sees at
  offset `0xNN` of the 256-byte window the part presents to it.
- **Opcodes** are two hex digits with no prefix: `A9`, `3C`. Operand forms
  follow the family's assembly syntax — `zz` a zero-page address, `hhll` a
  16-bit address, `#nn` an immediate, `rel` a signed 8-bit branch displacement.
- **Time.** One **internal clock** is one period of the core clock φ. One
  **service slot** is one pass of the part's service machine and advances the
  internal-clock counter by 48. All corpus timing is in slots; all peripheral
  timing is in internal clocks.
- **Vectors.** JSONL, one case per line: a program image, a schedule of host
  accesses and serial bytes, a slot count, and an `expect` object.

## Confidence tags

Every normative statement carries one, and they mean the same thing in every
document here.

| tag | meaning | what you should do about it |
|---|---|---|
| **[P] proven** | Matches the emulator bit for bit on the vectors, not checked against hardware. | Implement it exactly. |
| **[C] corroborated** | The published family definition, consistent with everything observed, but not isolated by a decisive experiment at this level. | Implement it as written; it is the best available reading, and it is where a surprise would live. |
| **[O] open** | Not resolved. Stated as a question, or as an explicit instruction to follow the published family behaviour — never as a fact. | Do what the entry tells you. Read the entry: some of these are unreachable, and one of them is not. |

`isa.md` carries 66 `[P]`, 7 `[C]` and 5 `[O]`. `quirks.md`'s 32 entries are
26 `[P]`, 1 `[C]` and 5 `[O]`.

The `[O]` entries are not interchangeable, and one of them is a trap worth
naming on this page: `quirks.md` Q25 / `isa.md` §9.3. Opcode `30`, `BMI`, is
**present in the control program on a statically reachable path** and is
unresolved here. The corpus never executes it, so a green run says nothing about
it. Implement the published behaviour — a 2-byte relative branch taken on
`PS[N] = 1`, writing no flag — or the instrument will break somewhere the
corpus cannot see.

## Running the harness

The harness is a Verilator testbench. It needs Verilator 5.x and a C++17
compiler and nothing else — the JSON reader and the SHA-256 it uses are inside
`harness/sim_main.cpp`.

```
cd harness
make run VECTORS=../vectors DUT=/path/to/your_cpu.sv ROM=/path/to/control-rom
```

Your module must present the port list of `port-contract.md` §1 exactly; it is
instantiated by name. The harness holds reset, builds each case's 4096-byte
program image, serves the program-fetch port, presents serial bytes, issues host
accesses at instruction boundaries, steps service slots, reads the 392-byte
state image back out through the read-back port and compares every field the
case names.

`ROM=` supplies the instrument's own 4096-byte control program, which the twelve
session cases run. The other 688 cases carry their own image and need nothing.
Without `ROM=` those twelve are **skipped, not failed**, and the run exits 3.

A stub design with the right ports and no behaviour ships in
`harness/sm37450_cpu_stub.sv`; `make` alone builds against it, which is a quick
way to prove your toolchain works before you have anything to test. It fails
every real case by construction. `make selftest` is the harness's own pass path
— one case a conforming design satisfies before it has executed anything — and
must exit 0 even against the stub.

**Run the corpus twice.** Once as above, and once with a nonzero fetch latency:

```
make run VECTORS=../vectors DUT=/path/to/your_cpu.sv ROM=/path/to/control-rom PM_LATENCY=7
```

The two runs must report the identical line. That is the check that your design
really tolerates a slow program memory — `port-contract.md` §3.2 requires
unbounded acknowledge latency — rather than assuming a fixed fetch time. An
implementation whose results move when the memory slows down has a fetch-timing
dependence that nothing else here would catch.

Exit status: `0` everything passed, `1` something failed or could not run,
`2` usage error or no vectors, `3` nothing failed but cases were skipped.
`harness/README.md` documents the rest of the options and how to read a failure.

## The acceptance bar

**All 700 vectors green, with the control ROM supplied, at two fetch latencies.**

```
TOTAL 700 pass, 0 fail, 0 skip, 0 error
```

and exit status 0 — then the identical line again from the `PM_LATENCY=7` run.
`port-contract.md` §12 is the statement of record.

Not "close", not "green except the sessions". Every `expect` field of every
case, including `state_sha256`, which covers all 392 bytes of the architectural
state image and so cannot be satisfied by matching only the offsets a case names.

Three consequences worth stating plainly:

- **A skipped case is not a passing case.** Exit status 3 means the twelve
  session cases did not run, and those are the ones that run the instrument's
  own program for hundreds of thousands of instructions. A green result without
  them means only that the part answers pointed questions correctly.
- **The vectors outrank this prose.** These documents are a description; the
  corpus is the record. Where they disagree the corpus is right and the document
  has a bug — implement the vector. `port-contract.md` §11, item 12, says the
  same about the contract.
- **Passing everything does not prove correctness everywhere.** It proves
  correctness everywhere the corpus can see, which is not the same thing, and
  the next section is the list of the difference.

## What this bundle does not pin down

Two sections, and they are part of the contract rather than an apology. Read
both before you decide your implementation is finished.

- **`isa.md` §9** — what is out of scope and why: the thirteen pointer-fetch
  addressing modes the instrument never reaches (§9.1), the 66 family opcodes
  the emulator does not resolve (§9.2), `BMI`, which *is* reached
  (§9.3), the per-instruction cycle counts, which are the published values and
  are corroborated rather than proven (§9.4), and the peripherals this
  instrument never exercises (§9.5).
- **`vectors/README.md` §9** — the corpus's own eleven coverage gaps, several of
  which are the same fact stated from the corpus side: no per-opcode
  timing, no pointer-fetch opcodes, no zero-page index wraparound, no parallel
  port *inputs*, no serial transmit, decimated sweeps, and twelve sessions
  rather than a population.

Where the two describe the same gap they cross-reference each other. Neither
list is a set of optional items: an `[O]` entry tells you what to implement, and
a coverage gap tells you where a green run is silent.

## Provenance and license

The reference for this bundle is the Nuked-SC55 emulator by nukeykt, in the
fork by J.C. Moyer at <https://github.com/jcmoyer/Nuked-SC55>, commit
`a48ef92`. The bundle describes the emulator's model of the SC-55mkII sub-MCU.

Claude Code sessions wrote these documents from the emulator's source code,
from whole-instrument sessions of the emulator running Roland's firmware with
the Roland ROM image, and from a static trace of the control ROM. `quirks.md`
Q25 cites the trace. The documents restate the emulator's logic as prose and
pseudo-code. Some passages follow the source statement by statement and reuse
its names.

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

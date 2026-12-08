<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Known artifacts

The specifications, the vectors and the RTL in this repository describe the
Nuked-SC55 emulator, in the fork at <https://github.com/jcmoyer/Nuked-SC55>,
commit `a48ef92`. The only comparison with Roland hardware is of output audio.
The owner compared recordings of a Roland SC-55 with recordings of the owner's
FPGA board, which runs this RTL.

This file lists behavior that is the emulator's. Do not read it as the chip's.

## PCM chip

- **Two interpolation table values.** Row 0 index 10 is 3534 and row 1 index
  65 is 2069. The table is in `math-pitch.md` S9.1, `model/lut.py` and
  `rtl/pcm_engine.sv`. Upstream Nuked-SC55 changed the two values to 3535 and
  2071 in commit `9c98ab9`. This repository keeps 3534 and 2069, because the
  vectors were recorded with them.
- **Configuration bits that are never cleared.** `quirks.md` Q57, the note in
  `regmap.md` section 2.3 and `math-mixer.md` 6.3 describe configuration bits
  that are never cleared. Only the fork behaves this way, from its commit
  `6387c14`. Upstream recomputes them.
- **Code the emulator's source marks as unfinished or as a shortcut.**
  - The end-of-wave flag (`math-pitch.md` S7.6).
  - The missing direction update (`math-pitch.md` S7.4.1).
  - The depth pair (`math-effects.md` 7.2, `quirks.md` Q61).
  - The counter preload (`quirks.md` Q67).
  - The 32-bit mk2 filter state (`mk2-deltas.md` 3.5).
- **Undefined registers.** Every undefined PCM register read returns 0x00
  (`regmap.md` section 1).

## Timing

Timing is the emulator's.

- Every H8/532 instruction takes 12 time units (`h8532/isa.md` section 7).
- Every sub-MCU slot takes 48 clocks (`sm37450/port-contract.md` section 4.2).
- An A/D conversion takes 200 time units (`h8532/devices.md` section 7.2).
- The serial intervals and the display interval are the emulator's
  (`h8532/devices.md` sections 6.2 and 9.4, `sm37450/isa.md` section 8.2).

## Sub-MCU

- The host's read of the outbound mailbox is destructive (`sm37450/quirks.md`
  Q10).
- Serial status always reads 0x05, or 0x07 on the channel that holds a
  received byte (`sm37450/isa.md` section 8.2, `sm37450/quirks.md` Q19).
- Nothing raises six of the nine interrupt sources (`sm37450/isa.md` sections
  7.1 and 9.5).
- Nothing drives the send-permission inputs (`sm37450/isa.md` sections 7.1 and
  9.5).
- The emulator does not resolve the 13 pointer-fetch opcodes (`sm37450/isa.md`
  section 9.1, `sm37450/quirks.md` Q09).

## Main processor

- The interrupt-line protocol in `h8532/devices.md` section 8.7, the part on
  the eight numbered input lines, is the emulator author's guess at the gate
  array.
- Divide by zero takes no exception (`h8532/quirks.md` Q13).
- The NMI request is never cleared (`h8532/quirks.md` Q34).

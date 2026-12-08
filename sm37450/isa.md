<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# S1 — SC-55mkII sub-MCU: chip behavior

Normative behavioral contract for the 8-bit microcontroller that serves as the
instrument's MIDI sub-processor. Every statement here describes the device.

The part is a member of a **vendor-documented 8-bit family** with a
6502-derived core. Where this document repeats the published family definition
it says so; where the emulator is observed to depart from that definition, the
observation is normative and the departure is carried as a numbered entry in
`quirks.md`.

Confidence tags:

- **[P] proven** — machine-checked against the emulator: a documented
  stimulus produces the documented observable.
- **[C] corroborated** — the published family definition, consistent with
  everything observed, but not isolated by a decisive experiment here.
- **[O] open** — not resolved. Stated as such, never as a fact.

Notation follows `README.md`: `[0xNNNN]` is a byte in the part's own address
space, `SFR[0xNN]` is `[0x00E0 + 0xNN]`, `H[0xNN]` is a byte of the 256-byte
window the part presents to the main processor, and one "internal clock" is one
period of the core clock φ.

---

## 1. Programming model

### 1.1 Registers

| Register | Width | Role |
|---|---|---|
| `A` | 8 | accumulator |
| `X` | 8 | index register X |
| `Y` | 8 | index register Y |
| `S` | 8 | stack pointer |
| `PC` | 16 | program counter |
| `PS` | 8 | processor status |

`S` is a **whole address, not an offset**: a push writes to `[0x0000 + S]` and
then decrements `S`; a pop increments `S` and then reads `[0x0000 + S]`. There
is no stack page offset in this instrument, so the stack occupies the top of the
internal RAM downwards and runs off its end into the peripheral block. [P] —
`quirks.md` Q03.

### 1.2 Status register

```
bit  7   6   5   4   3   2   1   0
     N   V   T   B   D   I   Z   C
```

| Flag | Bit | Meaning | Reached in this instrument |
|---|---|---|---|
| `C` | 0 | carry / no-borrow | yes, set by every compare and by `SEC`/`CLC` |
| `Z` | 1 | result is zero | yes |
| `I` | 2 | interrupt disable | yes |
| `D` | 3 | decimal mode | cleared at reset; computed by nothing reached here |
| `B` | 4 | break | computed by nothing reached here |
| `T` | 5 | X-modified operation mode | cleared at reset; computed by nothing reached here |
| `V` | 6 | overflow | computed by nothing reached here |
| `N` | 7 | result is negative (bit 7 of the result) | yes |

`T` selects whether an arithmetic or transfer instruction operates on `A` or
directly on `[0x0000 + X]`. The instruction that sets it is not reached by this
instrument's control program and its behaviour is unresolved here; see §9.2. `D`
selects decimal adjustment for add and subtract, neither of which is reached.
One route can nevertheless set any of `D`, `B`, `T` and `V`: `RTI` restores
the whole of `PS` from the stack (§1.3), and the corpus proves it does. In the
instrument the pushed status byte always carries them as zero, so in practice
they stay zero. [P] for the reset state and for `RTI`'s restoration; [O] for
the behaviour of the modes themselves.

### 1.3 Flag rules

These rules are exhaustive for the instructions §6 specifies. Anything not
listed leaves every flag unchanged. [P]

- **`N`/`Z` from a result byte `r`**: `Z = (r == 0)`, `N = r[7]`. Applied by
  every load, every transfer into `A` or an index register, every increment and
  decrement, both logic operations, `PLA`, and every compare.
- **`C` from a compare**: the part forms the 9-bit difference
  `d = reg - operand` and sets `C = NOT d[8]`, i.e. `C = 1` exactly when
  `reg >= operand` as unsigned bytes. `N` and `Z` come from `d[7:0]`.
- **Stores write no flag.** `STA`, `STX`, `STY` and `LDM` leave `PS` untouched,
  including `N` and `Z`. An implementation that updates `N`/`Z` on a store
  passes casual inspection and fails the instrument.
- **Bit set/clear write no flag.** `SEB`/`CLB` modify the byte only.
- **Bit test and branch write no flag.** `BBS`/`BBC` test and branch only.
- **`TXS` writes no flag**, although `TXA` and `TAX` both set `N`/`Z`.
- **`RTI` replaces the whole of `PS`** from the stack, including `B`, `T` and
  `V`.

---

## 2. Address space

### 2.1 Decode

**Only the low thirteen address lines participate in the decode.** `A15`,
`A14` and `A13` are ignored entirely, so the part's whole map repeats eight
times through the 64 KiB program space. `[0x0010]`, `[0x2010]`, `[0x4010]` …
`[0xE010]` are one and the same byte. [P] — `quirks.md` Q01.

Within the 8 KiB image, `A12` selects program memory:

| Range (8 KiB image) | Size | Contents |
|---|---|---|
| `0x0000`–`0x007F` | 128 B | internal RAM, read/write |
| `0x0080`–`0x00BF` | 64 B | not decoded |
| `0x00C0`–`0x00D7` | 24 B | shared-memory access flags, read-only |
| `0x00D8`–`0x00DF` | 8 B | not decoded |
| `0x00E0`–`0x00FF` | 32 B | special function registers (§7, §8) |
| `0x0100`–`0x01FF` | 256 B | not decoded |
| `0x0200`–`0x02BF` | 192 B | shared memory window, read/write |
| `0x02C0`–`0x0FFF` | — | not decoded |
| `0x1000`–`0x1FFF` | 4 KiB | program ROM, read-only |

Because the program ROM is selected by `A12` alone and is 4 KiB, it appears at
`0x1000`–`0x1FFF` of the image and therefore at `0xF000`–`0xFFFF`, `0xD000`–
`0xDFFF`, `0xB000`–`0xBFFF` and so on through the 64 KiB space. The control
program and the vector table are addressed at `0xF000`–`0xFFFF`. [P]

Every not-decoded address reads `0x00`; a write to one is accepted and
discarded. A write to the program ROM or to the access-flag array is likewise
accepted and discarded. [P]

### 2.2 The zero page is the internal RAM

Zero-page addressing reaches `[0x0000]`–`[0x00FF]`, which is 128 bytes of RAM
followed by two undecoded holes, the access-flag array, and the peripheral
register block. **Peripheral registers are therefore zero-page operands**, and
the whole of the family's zero-page repertoire — including the bit-set,
bit-clear and bit-test-and-branch instructions — applies to them directly. [P]

### 2.3 The host-facing window

The part presents a 256-byte window to the main processor. It is a distinct
decode from the part's own, and several of its locations are different
registers for read and for write.

| `H[…]` | Write | Read |
|---|---|---|
| `0x00`–`0xBF` | shared memory byte, sets its access flag | shared memory byte, may clear its access flag (§8.5) |
| `0xC0`–`0xF4` | not decoded | not decoded |
| `0xF5` | port 1 output | port 1 input |
| `0xF6` | port 0 output | port 0 input |
| `0xF7` | port 0 direction | port 0 direction |
| `0xF8`–`0xFB` | inbound mailbox bytes 0…3 (`SFR[0x10]`…`SFR[0x13]`) | outbound mailbox bytes 0…3 (`SFR[0x14]`…`SFR[0x17]`), destructive |
| `0xFC`–`0xFE` | not decoded | not decoded |
| `0xFF` | semaphore, low five bits only | semaphore, all eight bits |

Mailbox and semaphore behaviour is §8.4. [P]

---

## 3. Reset

On reset the part fetches a 16-bit little-endian address from `[0xFFFE]`/
`[0xFFFF]` into `PC` and clears `A`, `X`, `Y`, `S` and `PS` to `0x00`. [P]

Two consequences follow directly and both matter:

- `PS = 0x00` means the **interrupt-disable flag is clear at reset**, not set.
  `quirks.md` Q21.
- `S = 0x00` means the stack pointer must be loaded before anything is pushed;
  the first push after reset writes `[0x0000]` and the second writes `[0x00FF]`,
  which is a peripheral register. `quirks.md` Q03.

The stopped state (§5.11) is also cleared by reset. [P]

---

## 4. Instruction encoding

Every instruction is one, two or three bytes: an opcode followed by zero, one
or two operand bytes, fetched in ascending address order. A 16-bit operand is
little-endian: low byte first. [P]

The opcode map is the published family map. The four columns whose low nibble
is `3`, `7`, `B` or `F` are the bit-addressed instructions, and their opcode
carries the bit number:

```
bit-test-and-branch:  opcode = (bit << 5) | (type << 4) | 0x03   ; operand: rel
                      opcode = (bit << 5) | (type << 4) | 0x07   ; operands: zp, rel
bit set / bit clear:  opcode = (bit << 5) | (type << 4) | 0x0B   ; no operand
                      opcode = (bit << 5) | (type << 4) | 0x0F   ; operand: zp
                      bit  = opcode[7:5]      0…7
                      type = opcode[4]        0 = BBS / SEB, 1 = BBC / CLB
```

so `0x0B` is `SEB 0,A`, `0x1F` is `CLB 0,zp`, `0xE7` is `BBS 7,zp,rel`, and
`0xF3` is `BBC 7,A,rel`. [P]

### 4.1 Addressing modes

| Mode | Notation | Effective address |
|---|---|---|
| implied | — | none |
| accumulator | `A` | `A` |
| immediate | `#nn` | the operand byte itself |
| zero page | `zz` | `0x0000 + zz` |
| zero page, X | `zz,X` | `0x0000 + ((zz + X) & 0xFF)` [C] — `quirks.md` Q07 |
| zero page, Y | `zz,Y` | `0x0000 + ((zz + Y) & 0xFF)` [C] — `quirks.md` Q07, Q08 |
| absolute | `hhll` | `hhll` |
| absolute, X | `hhll,X` | `(hhll + X) & 0xFFFF`, no page-boundary special case |
| absolute, Y | `hhll,Y` | `(hhll + Y) & 0xFFFF`, no page-boundary special case |
| relative | `*+d` | `PC_after_instruction + sign_extend(d)` |
| immediate + zero page | `#nn,zz` | two operands: a byte and a destination |
| special page | `\ll` | `0xFF00 | ll` |
| indirect | `(zz,X)`, `(zz),Y`, `(zz)`, `(hhll)` | pointer fetch — §9.1, unresolved |

Absolute indexing carries into the high byte and is a full 16-bit add; it does
not wrap within a page and costs no extra cycle in this part's published
timing. [P] for the address arithmetic.

### 4.2 Coverage of the map

```
    |  0  1  2  3  4  5  6  7  8  9  A  B  C  D  E  F
----+------------------------------------------------
 0  | .  o  o  P  -- P  .  P* .  P  .  P  -- P  .  P*
 1  | P* o  P* P* -- P  .  P* P* P  P* P  -- P  .  P*
 2  | P* o  P  P  .  P  .  P* .  P* .  P  .  P  .  P*
 3  | !  o  .  P* -- P* .  P* P* P  P* P  P* P  .  P*
 4  | P* .  P* P  .  .  .  P  P* .  .  P  P* .  .  P*
 5  | .  .  -- P  -- .  .  P* P* .  -- P  -- .  .  P*
 6  | P* .  .  P  .  .  .  P  P* .  .  P  o  .  .  P*
 7  | .  .  -- P  -- .  .  P* P* .  -- P  -- .  .  P*
 8  | P* o  .  P  P* P* P* P* .  -- P* P  P  P* P  P*
 9  | P* o  -- P* P  P* P  P* .  P* P* P  -- P* -- P*
 A  | P  o  P* P  P* P* P* P  .  P* P* P  P  P* P* P*
 B  | P* o  o  P* P  P* P  P* .  P* .  P  P  P* P* P*
 C  | P* o  .  P  P  P* P* P  P* P* .  P  P  P  P  P*
 D  | P* o  -- P  -- P  P  P* P* P  -- P  -- P  P  P*
 E  | P* .  .  P  P* .  P* P* P* .  P* P  P  .  P  P*
 F  | P* .  -- P* -- .  P  P* .  .  -- P  -- .  P  P*

P*  specified here [P], and reached by this instrument's control program
P   specified here [P], not reached by this instrument's control program
o   a pointer-fetch mode; decoded by the part, unresolved here (§9.1)
!   reached by the control program but unresolved here (§9.3)
.   published by the family but unresolved here (§9.2)
--  no instruction at this code
```

| Population | Count |
|---|---|
| opcodes in the published family map | 231 |
| opcodes specified to the bit in this document, all [P] | **152** |
| pointer-fetch opcodes, decoded but unresolved (§9.1) | 13 |
| published opcodes unresolved here (§9.2) | 66 |
| opcodes the control program reaches on a statically traceable path | **89** |
| …of those, specified here | 88 |
| …of those, unresolved (`30`, §9.3) | 1 |
| codes with no instruction | 25 |

The control program's reachable opcode count is a **lower bound**: a transfer
through a computed address cannot be traced statically. It is a tight bound —
of the 2358 program-ROM bytes that are not erased filler, 2301 lie on a traced
path. The 57 that do not are the 20-byte vector table, a 32-byte constant table
at `0xF3DD`, three bytes below the reset entry point, and two bytes that no
traced path enters. [P]

---

## 5. Instruction set

Each table gives, per instruction: the addressing modes the part decodes, the
opcode, the instruction length in bytes, the published cycle count, and the
flags written. Cycle counts are the published family values and are tagged [C]
throughout — see §9.4. Everything else in these tables is [P].

Flags column: the flags the instruction writes. `—` means it writes none.

### 5.1 Load

`LDA`, `LDX`, `LDY` copy a byte into the named register and set `N`/`Z` from it.

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `LDA #nn` | immediate | `A9` | 2 | 2 | N Z |
| `LDA zz` | zero page | `A5` | 2 | 3 | N Z |
| `LDA zz,X` | zero page,X | `B5` | 2 | 4 | N Z |
| `LDA hhll` | absolute | `AD` | 3 | 4 | N Z |
| `LDA hhll,X` | absolute,X | `BD` | 3 | 5 | N Z |
| `LDA hhll,Y` | absolute,Y | `B9` | 3 | 5 | N Z |
| `LDX #nn` | immediate | `A2` | 2 | 2 | N Z |
| `LDX zz` | zero page | `A6` | 2 | 3 | N Z |
| `LDX zz,Y` | zero page,Y | `B6` | 2 | 4 | N Z |
| `LDX hhll` | absolute | `AE` | 3 | 4 | N Z |
| `LDX hhll,Y` | absolute,Y | `BE` | 3 | 5 | N Z |
| `LDY #nn` | immediate | `A0` | 2 | 2 | N Z |
| `LDY zz` | zero page | `A4` | 2 | 3 | N Z |
| `LDY zz,X` | zero page,X | `B4` | 2 | 4 | N Z |
| `LDY hhll` | absolute | `AC` | 3 | 4 | N Z |
| `LDY hhll,X` | absolute,X | `BC` | 3 | 5 | N Z |

Note that `LDX` indexes with `Y` and `LDY` indexes with `X`; the index register
is always the one the target register is not.

### 5.2 Store and load-immediate-to-memory

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `STA zz` | zero page | `85` | 2 | 4 | — |
| `STA zz,X` | zero page,X | `95` | 2 | 5 | — |
| `STA hhll` | absolute | `8D` | 3 | 5 | — |
| `STA hhll,X` | absolute,X | `9D` | 3 | 6 | — |
| `STA hhll,Y` | absolute,Y | `99` | 3 | 6 | — |
| `STX zz` | zero page | `86` | 2 | 4 | — |
| `STX zz,Y` | zero page,Y | `96` | 2 | 5 | — |
| `STX hhll` | absolute | `8E` | 3 | 5 | — |
| `STY zz` | zero page | `84` | 2 | 4 | — |
| `STY zz,X` | zero page,X | `94` | 2 | 5 | — |
| `STY hhll` | absolute | `8C` | 3 | 6 | — |
| `LDM #nn,zz` | immediate + zero page | `3C` | 3 | 4 | — |

`LDM` writes the first operand byte to the zero-page address given by the
second. It is the family's store-a-constant instruction and needs no register;
it occurs more often in this instrument's control program than any other single
opcode, and every peripheral register that program configures at start-up is
configured with it. It writes no flag. [P]

`STX zz,Y` (`96`) carries an unresolved index-register question — `quirks.md`
Q08.

### 5.3 Transfer and stack

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `TAX` | implied | `AA` | 1 | 2 | N Z |
| `TXA` | implied | `8A` | 1 | 2 | N Z |
| `TXS` | implied | `9A` | 1 | 2 | — |
| `PHA` | implied | `48` | 1 | 3 | — |
| `PLA` | implied | `68` | 1 | 4 | N Z |

`PHA` writes `A` to `[0x0000 + S]` and then decrements `S`. `PLA` increments
`S` and then reads `[0x0000 + S]` into `A`. [P]

### 5.4 Logic

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `ORA #nn` | immediate | `09` | 2 | 2 | N Z |
| `ORA zz` | zero page | `05` | 2 | 3 | N Z |
| `ORA zz,X` | zero page,X | `15` | 2 | 4 | N Z |
| `ORA hhll` | absolute | `0D` | 3 | 4 | N Z |
| `ORA hhll,X` | absolute,X | `1D` | 3 | 5 | N Z |
| `ORA hhll,Y` | absolute,Y | `19` | 3 | 5 | N Z |
| `AND #nn` | immediate | `29` | 2 | 2 | N Z |
| `AND zz` | zero page | `25` | 2 | 3 | N Z |
| `AND zz,X` | zero page,X | `35` | 2 | 4 | N Z |
| `AND hhll` | absolute | `2D` | 3 | 4 | N Z |
| `AND hhll,X` | absolute,X | `3D` | 3 | 5 | N Z |
| `AND hhll,Y` | absolute,Y | `39` | 3 | 5 | N Z |

`A ← A OR M` and `A ← A AND M` respectively, with `N`/`Z` from the result.

### 5.5 Compare

Every compare forms `d = reg - operand` over nine bits, writes `C = NOT d[8]`,
and writes `N`/`Z` from `d[7:0]`. No register and no other flag changes. [P]

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `CMP #nn` | immediate | `C9` | 2 | 2 | N Z C |
| `CMP zz` | zero page | `C5` | 2 | 3 | N Z C |
| `CMP zz,X` | zero page,X | `D5` | 2 | 4 | N Z C |
| `CMP hhll` | absolute | `CD` | 3 | 4 | N Z C |
| `CMP hhll,X` | absolute,X | `DD` | 3 | 5 | N Z C |
| `CMP hhll,Y` | absolute,Y | `D9` | 3 | 5 | N Z C |
| `CPX #nn` | immediate | `E0` | 2 | 2 | N Z C |
| `CPX zz` | zero page | `E4` | 2 | 3 | N Z C |
| `CPX hhll` | absolute | `EC` | 3 | 4 | N Z C |
| `CPY #nn` | immediate | `C0` | 2 | 2 | N Z C |
| `CPY zz` | zero page | `C4` | 2 | 3 | N Z C |
| `CPY hhll` | absolute | `CC` | 3 | 4 | N Z C |

Worked cases, all reproducible: `A = 0x80`, `CMP #0x80` → `C = 1`, `Z = 1`,
`N = 0`. `A = 0x7F`, `CMP #0x80` → `C = 0`, `Z = 0`, `N = 1`. `A = 0x00`,
`CMP #0x01` → `C = 0`, `Z = 0`, `N = 1`. [P]

### 5.6 Increment and decrement

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `INC A` | accumulator | `3A` | 1 | 2 | N Z |
| `DEC A` | accumulator | `1A` | 1 | 2 | N Z |
| `INC zz` | zero page | `E6` | 2 | 5 | N Z |
| `INC zz,X` | zero page,X | `F6` | 2 | 6 | N Z |
| `INC hhll` | absolute | `EE` | 3 | 6 | N Z |
| `INC hhll,X` | absolute,X | `FE` | 3 | 7 | N Z |
| `DEC zz` | zero page | `C6` | 2 | 5 | N Z |
| `DEC zz,X` | zero page,X | `D6` | 2 | 6 | N Z |
| `DEC hhll` | absolute | `CE` | 3 | 6 | N Z |
| `DEC hhll,X` | absolute,X | `DE` | 3 | 7 | N Z |
| `INX` | implied | `E8` | 1 | 2 | N Z |
| `INY` | implied | `C8` | 1 | 2 | N Z |

All arithmetic is modulo 256 and no carry flag is written: `0xFF` increments to
`0x00` with `Z = 1`, `C` unchanged; `0x00` decrements to `0xFF` with `N = 1`,
`C` unchanged. [P]

A memory increment or decrement is a read-modify-write of the effective address.
When that address is a peripheral register, both halves take effect: the read
performs whatever the read side of that register does, and the write performs
whatever the write side does. §8 gives the registers for which those two are
different things.

### 5.7 Bit set and bit clear

`SEB i` sets bit `i`; `CLB i` clears it. The accumulator form rewrites `A`; the
zero-page form is a read-modify-write of the addressed byte. Neither writes a
flag. [P]

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `SEB i,A` | accumulator | `(i<<5)｜0x0B` | 1 | 2 | — |
| `CLB i,A` | accumulator | `(i<<5)｜0x1B` | 1 | 2 | — |
| `SEB i,zz` | zero page | `(i<<5)｜0x0F` | 2 | 5 | — |
| `CLB i,zz` | zero page | `(i<<5)｜0x1F` | 2 | 5 | — |

Opcodes in full: `SEB 0..7,A` = `0B 2B 4B 6B 8B AB CB EB`; `CLB 0..7,A` =
`1B 3B 5B 7B 9B BB DB FB`; `SEB 0..7,zz` = `0F 2F 4F 6F 8F AF CF EF`;
`CLB 0..7,zz` = `1F 3F 5F 7F 9F BF DF FF`.

### 5.8 Bit test and branch

`BBS i` branches when the tested bit is 1; `BBC i` branches when it is 0. The
accumulator form tests `A`; the zero-page form fetches the addressed byte and
tests that. The displacement is signed 8-bit and is added to the address of the
instruction that follows. Neither writes a flag. [P]

| Instr | mode | op | len | cyc | flags |
|---|---|---|---|---|---|
| `BBS i,A,rel` | accumulator + relative | `(i<<5)｜0x03` | 2 | 4 (+2 taken) | — |
| `BBC i,A,rel` | accumulator + relative | `(i<<5)｜0x13` | 2 | 4 (+2 taken) | — |
| `BBS i,zz,rel` | zero page + relative | `(i<<5)｜0x07` | 3 | 5 (+2 taken) | — |
| `BBC i,zz,rel` | zero page + relative | `(i<<5)｜0x17` | 3 | 5 (+2 taken) | — |

Opcodes in full: `BBS 0..7,A` = `03 23 43 63 83 A3 C3 E3`; `BBC 0..7,A` =
`13 33 53 73 93 B3 D3 F3`; `BBS 0..7,zz` = `07 27 47 67 87 A7 C7 E7`;
`BBC 0..7,zz` = `17 37 57 77 97 B7 D7 F7`.

The zero-page form is the instrument's normal way of polling a peripheral
status bit — it reads the register and branches in one instruction, and the
read carries whatever side effect that register's read side has.

### 5.9 Branch and jump

| Instr | mode | op | len | cyc | condition |
|---|---|---|---|---|---|
| `BPL rel` | relative | `10` | 2 | 2 (+2 taken) | `N = 0` |
| `BCC rel` | relative | `90` | 2 | 2 (+2 taken) | `C = 0` |
| `BCS rel` | relative | `B0` | 2 | 2 (+2 taken) | `C = 1` |
| `BNE rel` | relative | `D0` | 2 | 2 (+2 taken) | `Z = 0` |
| `BEQ rel` | relative | `F0` | 2 | 2 (+2 taken) | `Z = 1` |
| `BRA rel` | relative | `80` | 2 | 4 | always |
| `JMP hhll` | absolute | `4C` | 3 | 3 | always |

The displacement is signed 8-bit and is added to the address of the instruction
that follows, so the reachable range is `-126` … `+129` from the opcode. A
branch not taken simply falls through. No branch writes a flag. [P]

`BMI`, `BVC` and `BVS` complete the family's branch set; `BMI` is reached by
this instrument and is unresolved here — §9.3.

### 5.10 Subroutine call and return

| Instr | mode | op | len | cyc |
|---|---|---|---|---|
| `JSR hhll` | absolute | `20` | 3 | 6 |
| `JSR \ll` | special page | `22` | 2 | 5 |
| `RTS` | implied | `60` | 1 | 6 |
| `RTI` | implied | `40` | 1 | 6 |

`JSR` pushes the return address high byte first, then the low byte, then
transfers control. `JSR \ll` (special page) takes a single operand byte and
transfers to `0xFF00 | ll`, which under the part's decode (§2.1) is the top
page of the program ROM. [P]

`RTS` pops the low byte then the high byte and resumes. A `JSR`/`RTS` pair
returns to the instruction that follows the `JSR`, and consumes and releases
exactly two stack bytes. [P] The pushed value is the address of the following
instruction and `RTS` adds nothing — a departure from the family definition's
last-operand-byte/+1 convention, pinned by the stack residue in the corpus's
final state images — `quirks.md` Q23.

`RTI` pops `PS`, then the return address low byte, then the high byte. It is
the exact inverse of an interrupt entry (§7.2), including the three-byte stack
depth, and it restores every bit of `PS`. [P]

### 5.11 Flag control and the rest

| Instr | mode | op | len | cyc | effect |
|---|---|---|---|---|---|
| `CLC` | implied | `18` | 1 | 2 | `C ← 0` |
| `SEC` | implied | `38` | 1 | 2 | `C ← 1` |
| `CLI` | implied | `58` | 1 | 2 | `I ← 0` |
| `SEI` | implied | `78` | 1 | 2 | `I ← 1` |
| `CLD` | implied | `D8` | 1 | 2 | `D ← 0` |
| `CLT` | implied | `12` | 1 | 2 | `T ← 0` |
| `NOP` | implied | `EA` | 1 | 2 | nothing |
| `STP` | implied | `42` | 1 | 2 | enter the stopped state |

Each flag instruction writes exactly the one named bit and leaves the other
seven alone. [P]

`STP` stops the part: instruction fetch ceases and the timer stops counting
(§8.3). The part leaves the stopped state only when an interrupt is accepted
(§7.3) or on reset. Nothing else — no peripheral event that does not raise an
accepted interrupt, and no host access — resumes it. [P]

---

## 6. Instruction cycle counts

The cycle column of §5 carries the published family timing. It is tagged [C]
and not [P] throughout, and §9.4 says plainly why. The two timing facts that
*are* [P] are in §8.3: the timer's divider ratio and the resulting interrupt
period.

Summary of the published rules, for the modes this part uses:

- Implied and accumulator forms: 2 cycles, except `PHA` 3, `PLA` 4, `RTS`/`RTI`
  6, and the zero-page bit forms 5.
- A conditional branch costs 2 and **+2 more when it is taken**. `BRA` costs 4
  unconditionally.
- A bit-test-and-branch costs 4 (accumulator form) or 5 (zero-page form), and
  again +2 when taken.
- A read-modify-write of memory costs 5 (zero page), 6 (zero page,X and
  absolute) or 7 (absolute,X).
- The published table lists `STY hhll` at 6 cycles while `STA hhll` and
  `STX hhll` are 5. That asymmetry is reproduced here as published; it is not
  independently confirmed.

---

## 7. Interrupts

### 7.1 Sources, gates, priority and vectors

Nine interrupt sources exist. Each is armed by up to three independent
conditions, all of which must hold before the part will accept it, and the
whole mechanism is additionally gated by `PS[I]`. [P]

| Priority | Source | Peripheral gate | Enable `SFR[0x1B]` | Request `SFR[0x1C]` | Vector |
|---|---|---|---|---|---|
| 1 (highest) | serial 1 receive | `SFR[0x06][3]` | `0x80` | `0x80` | `0xFFFC` |
| 2 | serial 2 receive | `SFR[0x0A][3]` | `0x40` | `0x40` | `0xFFFA` |
| 3 | serial 3 receive | `SFR[0x0E][3]` | `0x20` | `0x20` | `0xFFF8` |
| 4 | inbound mailbox byte 0 | `SFR[0x1F][7]` | `0x10` | `0x10` | `0xFFF6` |
| 5 | timer underflow | `SFR[0x1F][6]` | `0x08` | `0x08` | `0xFFF4` |
| 6 | collision | `SFR[0x1A][6]` and `SFR[0x1A][7]` | — | — | `0xFFF2` |
| 7 | serial 1 transmit | `SFR[0x06][4] = 0` or send permission 1 | `0x04` | `0x04` | `0xFFF0` |
| 8 | serial 2 transmit | `SFR[0x0A][4] = 0` or send permission 2 | `0x02` | `0x02` | `0xFFEE` |
| 9 (lowest) | serial 3 transmit | `SFR[0x0E][4] = 0` or send permission 3 | `0x01` | `0x01` | `0xFFEC` |

The reset vector is at `0xFFFE`. The ten vectors are ten little-endian 16-bit
words filling `0xFFEC`–`0xFFFF`, in exactly the order of the table above read
from the bottom up. [P]

Priority is strict and is re-evaluated before every instruction: with several
sources pending simultaneously, the part always takes the one highest in this
table, and the others stay pending. [P]

The collision source is the odd one out in two ways: it has no bit in the
enable or request registers, using two bits of its own register instead, and
its request bit cannot be raised by anything the part itself does —
`quirks.md` Q17.

Two of the gates sit in a register whose name does not suggest them: the
inbound-mailbox and timer sources are gated by bits 7 and 6 of the **timer
control** register. `quirks.md` Q06.

### 7.2 Entry sequence

When a source is accepted the part, in order: [P]

1. pushes `PC[15:8]`,
2. pushes `PC[7:0]`,
3. pushes `PS`,
4. sets `PS[I]`,
5. clears the stopped state,
6. clears that source's request bit — and **only** that source's bit; every
   other pending request survives untouched,
7. loads `PC` from the source's vector.

The pushed `PC` is the address of the instruction that would have executed
next. There is no off-by-one here and none is wanted: an `RTI` resumes exactly
where the part was interrupted. Stack depth is three bytes. [P]

The collision source clears `SFR[0x1A][7]` instead of a request bit. [P]

### 7.3 Blocking, waking, returning

- `PS[I] = 1` blocks every source, including collision. A blocked source stays
  pending indefinitely. [P]
- An accepted interrupt clears the stopped state entered by `STP`. This is the
  only way out of that state short of reset, and it is how the instrument idles
  between events. [P]
- `RTI` restores `PS` — so it restores `PS[I]` to whatever it was — pops the
  return address, and leaves `S` three higher than the entry left it. [P]

A worked round trip, reproducible: with `PC = 0x1234`, `S = 0x7F`,
`PS = 0x41`, and the inbound-mailbox source armed and enabled, accepting it
leaves `[0x007F] = 0x12`, `[0x007E] = 0x34`, `[0x007D] = 0x41`, `S = 0x7C`,
`PS = 0x45`, and `PC` at the vector's contents. A subsequent `RTI` restores
`PC = 0x1234`, `PS = 0x41`, `S = 0x7F`. [P]

---

## 8. On-chip peripherals

The 32 special function registers are `SFR[0x00]`…`SFR[0x1F]`, addressed by the
core at `[0x00E0]`…`[0x00FF]`.

| `SFR[…]` | Read | Write |
|---|---|---|
| `0x00` | port 1 input | port 1 output |
| `0x01` | port 1 direction | port 1 direction |
| `0x02` | shared-memory flag direction | shared-memory flag direction |
| `0x03` | plain storage; no function reached | plain storage |
| `0x04` | plain storage; no byte is delivered here (§9.5) | serial 1 transmit data |
| `0x05` | serial 1 **status** (§8.2); the mode bits do not read back | serial 1 **mode**, write-only |
| `0x06` | serial 1 control | serial 1 control |
| `0x07` | serial 1 rate | serial 1 rate |
| `0x08` | serial 2 receive data, **destructive** (§8.2) | serial 2 transmit data |
| `0x09` | serial 2 **status** (§8.2); the mode bits do not read back | serial 2 **mode**, write-only |
| `0x0A` | serial 2 control | serial 2 control |
| `0x0B` | serial 2 rate | serial 2 rate |
| `0x0C` | plain storage; no byte is delivered here (§9.5) | serial 3 transmit data |
| `0x0D` | serial 3 **status** (§8.2); the mode bits do not read back | serial 3 **mode**, write-only |
| `0x0E` | serial 3 control | serial 3 control |
| `0x0F` | serial 3 rate | serial 3 rate |
| `0x10`–`0x13` | inbound mailbox bytes 0…3 | inbound mailbox bytes 0…3 |
| `0x14`–`0x17` | outbound mailbox bytes 0…3 | outbound mailbox bytes 0…3 |
| `0x18` | plain storage; no function reached | plain storage |
| `0x19` | semaphore, all eight bits | semaphore, all eight bits |
| `0x1A` | collision control and request | collision control (§8.6) |
| `0x1B` | interrupt enable | interrupt enable |
| `0x1C` | interrupt request | interrupt request, clear-only (§8.7) |
| `0x1D` | timer prescaler **live count** | timer prescaler **reload** |
| `0x1E` | timer counter **live count** | timer counter **reload** |
| `0x1F` | timer control | timer control |

Every register in this block is directly addressable as a zero-page operand, so
`SEB`, `CLB` and `BBS`/`BBC` reach every bit of every one of them (§2.2).

### 8.1 Parallel ports

Port 1 is the part's own: `SFR[0x00]` is its data register — a read returns the
pin state, a write drives the output latch — and `SFR[0x01]` is its direction
register. **The direction register reads back the value written**, which the
published family definition says direction registers do not do; the observation
is normative here. `quirks.md` Q24. [P]

Port 0 has no register in the part's own address space at all. It is reachable
only from the host side, at `H[0xF6]` for data and `H[0xF7]` for direction. Port
1 is reachable from both sides: `H[0xF5]` reads and writes the same latch the
part sees at `SFR[0x00]`. [P]

### 8.2 Serial channels

Three serial channels are present, each with four registers: data, mode/status,
control and rate.

**Status.** `SFR[0x05]`, `SFR[0x09]` and `SFR[0x0D]` are each two registers
behind one address: the write side is the channel's **mode** register, and the
read side is its **status** register. A written mode bit does not read back.
[P] — `quirks.md` Q32.

A read returns:

```
bit 0  transmit buffer ready       reads 1 always
bit 1  receive buffer full         1 while an unread byte is waiting
bit 2  transmit shift empty        reads 1 always
all other bits                     read 0
```

so the value read is exactly `0x05`, or `0x07` on the channel that is holding a
received byte. Bits 0 and 2 read as set unconditionally on all three channels,
so a transmit readiness poll never blocks. `quirks.md` Q19. [P]

The mode bits are still live where they have an effect — `SFR[0x0D][7]` gates
the host-facing request output below — they simply cannot be read back.

**Receive.** Reception is armed by **`SFR[0x06][2]`** — bit 2 of the *channel 1*
control register. With it clear, no byte is ever delivered on any channel. With
it set, an arriving byte:

- lands in `SFR[0x08]`, the **channel 2** data register,
- sets `SFR[0x09][1]`, the channel 2 receive-full status bit,
- raises request bit `0x40`, the **channel 2** receive interrupt.

That the arming bit lives on one channel while the data, the status bit and the
interrupt live on another is the emulator's observed behaviour and is normative.
`quirks.md` Q18. [P]

A read of `SFR[0x08]` returns the byte and clears the receive-full status bit.
Reading it again returns the same byte with the status bit clear. The next byte
is not delivered until both the status bit is clear and the line's byte interval
has elapsed, so the receive path holds exactly one byte at a time and cannot
overrun from the part's point of view. [P]

Serial channels 1 and 3 have receive registers and receive interrupt sources,
and neither is driven at this level — §9.5.

**The host-facing request output.** Channel 3's registers additionally drive an
interrupt request line to the main processor:

```
host request line = SFR[0x0D][7] AND NOT SFR[0x0E][5]
```

It is asserted while the channel 3 mode register's bit 7 is set **and** the
channel 3 control register's bit 5 is *clear*. Clearing bit 5 asserts; setting
it releases. `quirks.md` Q20. [P]

**Rate.** `SFR[0x07]`, `SFR[0x0B]` and `SFR[0x0F]` are plain read/write
registers whose effect on the line rate is not observable at this level — §9.5.

### 8.3 Timer

An 8-bit prescaler feeds an 8-bit counter. Both have separate reload and count
registers sharing one address (§8.8).

The prescaler is clocked at **one sixteenth of the internal clock**. On each
prescaler clock:

```
if prescaler == 0:
    prescaler = SFR[0x1D]                 ; reload
    if counter == 0:
        counter = SFR[0x1E]               ; reload
        SFR[0x1C] |= 0x08                 ; raise the timer request
    else:
        counter = counter - 1
else:
    prescaler = prescaler - 1
```

so the interval between two consecutive timer requests is

```
period = 16 x (SFR[0x1D] + 1) x (SFR[0x1E] + 1)   internal clocks
```

observed on the emulator and confirmed for reload pairs `(0,0)`, `(1,0)`,
`(0,1)`, `(3,2)`, `(7,5)` and `(0x7C,0x31)`. The last is the pair this
instrument programs, giving `16 x 125 x 50 = 100 000` internal clocks between
timer interrupts. [P]

The whole chain is frozen — neither counter advances and no request is raised —
while either `SFR[0x1F][5]` is set or the part is in the stopped state. [P]

### 8.4 Inter-processor mailbox

Two independent four-byte mailboxes cross between the part and the main
processor.

**Inbound** (host to part). The host writes `H[0xF8]`…`H[0xFB]`; the part reads
the same bytes at `SFR[0x10]`…`SFR[0x13]`. A write to any of the four stores the
byte. A write to **byte 0 only** additionally: [P]

- raises request bit `0x10`, the inbound-mailbox interrupt, and
- clears `SFR[0x19][7]`, the semaphore's top bit.

Writes to bytes 1, 2 and 3 do neither. The intended discipline is therefore
plain: fill bytes 1…3 first, then write byte 0 to commit and signal.

**Outbound** (part to host). The part writes `SFR[0x14]`…`SFR[0x17]`; the host
reads the same bytes at `H[0xF8]`…`H[0xFB]`. **The host's read is destructive**:
the byte read is returned and the register is left at `0x00`, so each outbound
byte can be collected exactly once. `quirks.md` Q10. [P]

A host **read** of `H[0xF8]` also raises the inbound-mailbox request bit `0x10`,
exactly as a host *write* to the same address does. Collecting an outbound
message therefore interrupts the part. `quirks.md` Q11. [P]

### 8.5 Shared memory and its access flags

192 bytes are shared: the part sees them at `[0x0200]`–`[0x02BF]`, the host at
`H[0x00]`–`H[0xBF]`, byte for byte. [P]

Alongside them the part carries **one flag per shared byte**, 192 flags packed
eight to a byte into the 24 read-only bytes at `[0x00C0]`–`[0x00D7]`. For shared
offset `n`, the flag is bit `n & 7` of `[0x00C0 + (n >> 3)]`. [P]

The flags behave as a per-byte "written since last collected" mark:

- **A write from either side sets the byte's flag**, unconditionally. [P]
- **A read clears it — but only from one side**, chosen per 32-byte block by
  `SFR[0x02]`. Bit `b` of `SFR[0x02]` governs shared offsets `32b`…`32b+31`,
  for `b = 0`…`5`:
  - bit set → **the part's** read clears the flag; the host's read does not;
  - bit clear → **the host's** read clears the flag; the part's read does not.
  [P]

A shared-window read therefore has a side effect, on whichever side owns the
block. `quirks.md` Q16. The flag array itself is read-only from the part: a
write to `[0x00C0]`–`[0x00D7]` is accepted and discarded. `quirks.md` Q14. [P]

### 8.6 Semaphore

`SFR[0x19]` is a byte both sides can see, with deliberately asymmetric access:
[P]

- the part reads and writes all eight bits at `SFR[0x19]`;
- the host reads all eight bits at `H[0xFF]`, but a host write to `H[0xFF]`
  changes **only bits 4:0** and leaves bits 7:5 alone;
- bit 7 is additionally cleared as a side effect of a host write to `H[0xF8]`
  (§8.4).

So bits 7:5 are the part's to own and bits 4:0 are the shared handshake.
`quirks.md` Q13.

### 8.7 Collision register and the interrupt request register

`SFR[0x1A]` holds the collision source's enable in bit 6 and its request in bit
7, with bits 5:0 as plain storage. A write from the part stores bits 6:0
normally, but **bit 7 can only be cleared by a write, never set**: writing a 1
there leaves the bit as it was, writing a 0 clears it. Nothing the part can do
raises it. `quirks.md` Q17. [P]

`SFR[0x1C]`, the interrupt request register, is likewise clear-only, by a
different rule: a write **ANDs** the written byte into the register. A written 0
clears that request; a written 1 leaves it as it was. A request bit can never be
raised by a write — only by the peripheral event that owns it. `quirks.md` Q05.
[P]

The natural consequence, worth stating because the opposite convention is at
least as common: to acknowledge request bit `n`, write a byte with bit `n` clear
and every other bit set — which is exactly what a `CLB n,SFR[0x1C]`
read-modify-write produces.

### 8.8 The timer registers read differently than they write

`SFR[0x1D]` and `SFR[0x1E]` are each two registers sharing one address. A write
sets the **reload** value used by §8.3. A read returns the **live count**, which
is unrelated to the reload until the next reload happens. Immediately after
writing `0x05` to `SFR[0x1D]`, a read of `SFR[0x1D]` returns the current count,
not `0x05`. `quirks.md` Q04. [P]

---

## 9. What is out of scope, and why

This section is not an apology; it is part of the contract. An implementer must
know exactly which parts of this part are pinned down and which are not.

### 9.1 Pointer-fetch addressing modes — unresolved [O]

The part decodes thirteen opcodes whose operand is reached through a pointer
held in memory:

```
01 11  ORA (zz,X) / (zz),Y        21 31  AND (zz,X) / (zz),Y
81 91  STA (zz,X) / (zz),Y        A1 B1  LDA (zz,X) / (zz),Y
C1 D1  CMP (zz,X) / (zz),Y        02     JSR (zz)
6C     JMP (hhll)                 B2     JMP (zz)
```

**Nothing in this instrument's control program reaches any of them** — none
appears anywhere on a statically traceable path — and the emulator does
not resolve how the two pointer bytes are fetched. This document therefore makes
no claim about them.

The vector corpus says the same thing from the other side and adds a
count to the premise: `vectors/README.md` §9, gap 2, records that no case
executes any of the thirteen and that across the twelve sessions' 441 614
executed instructions not one of them runs. That confirms the instrument never
reaches them; it does not record what they do, and this section stands
unchanged because of it.

An implementer must follow the published family definition, which is
unambiguous: the pointer's low byte comes from the named address and its high
byte from the address **one higher**, with `(zz,X)` forming its zero-page
address as `(zz + X) & 0xFF` and `(zz),Y` adding `Y` to the fetched 16-bit
pointer. The published definition also warns not to place an indirect address at
the last byte of a page.

If a later revision of this instrument's control program reaches any of these
opcodes, this section must be replaced by a measurement.

### 9.2 Family instructions the emulator does not resolve — unresolved [O]

Of the 231 opcodes in the published family map, 66 are not resolved against the
emulator. By mnemonic they are:

```
ADC SBC          add and subtract with carry, all modes
EOR              exclusive-or, all modes
ASL LSR ROL ROR  shifts and rotates, all modes
BIT              bit test, zero page and absolute
COM TST RRF      complement, test, rotate-right-four
MUL DIV          multiply and divide
BRK              software interrupt
PHP PLP          push and pull the status register
TAY TYA TSX      transfers not otherwise listed
DEX DEY          index register decrements
CLV SED SET      clear overflow, set decimal, set X-modified mode
BMI BVC BVS      branch on minus, overflow clear, overflow set
WIT              wait for interrupt
```

None of them is reached by this instrument's control program except `BMI` —
§9.3. Their semantics are the published family semantics and an implementer who
implements the family definition will be correct; but this document has no
observation of them, so it does not assert them.

Three consequences are worth calling out because they change what an
implementation must carry:

- **`ADC` and `SBC` are absent from everything this instrument executes**, and
  with them every use of `PS[V]` and `PS[D]`. This part performs no arithmetic
  beyond increment, decrement and compare. A decimal-mode adder is not needed to
  run this instrument.
- **No shift or rotate is reached.** Bit manipulation is done entirely with the
  bit-addressed instructions of §5.7 and §5.8.
- **`SET` is not reached**, so `PS[T]` can be cleared but never set, and the
  X-modified operation mode of §1.2 is never entered. Every arithmetic and
  transfer instruction in §5 therefore has exactly one behaviour, with no
  `T`-dependent second form.

### 9.3 `BMI` — reached, unresolved [O]

Opcode `30`, `BMI rel`, **is present in this instrument's control program on a
statically reachable path** and is the one such opcode this document does not
specify. Its published definition is the obvious one: a 2-byte relative branch,
taken when `PS[N] = 1`, costing 2 cycles and 2 more when taken, writing no flag.
An implementer must provide it. It is called out separately from §9.2 precisely
because omitting it will break the instrument, while omitting the rest will not.

The corpus does not narrow this. `vectors/README.md` §9, gap 6, records that
`BMI` never executes in any of the twelve sessions — which is a statement about
where those scenarios go, not about what the opcode does. A different message, a
different configuration block or a fault path the sessions do not visit may
reach it, so a green corpus is not licence to leave it out.

### 9.4 Per-instruction cycle counts — corroborated, not proven [C]

The cycle counts in §5 are the published family values. They are **not** proven
here: the emulator advances a uniform instruction budget and does not
distinguish one opcode's duration from another's, so no directed stimulus can
confirm or refute a per-opcode count at this level.

What this means in practice:

- The *relative* timing of the part's instruction stream is unverified. An
  implementation with the published counts and one with uniform counts are
  indistinguishable by anything this chunk observes.
- The *absolute* timing of the timer is verified, in internal clocks, by §8.3 —
  and that is the clock the instrument's own event pacing is built on.
- Any later chunk that needs instruction-accurate timing must establish it by
  measurement against the instrument, not by quoting this table.

The corpus is built on that uniform budget and inherits the gap:
`vectors/README.md` §9, gap 1, states it from the corpus's side — time advances
48 internal clocks per service slot regardless of what the slot did, so an
implementation with the published per-opcode counts and one with a uniform
budget pass identically. `port-contract.md` §4.2 is where that budget becomes a
pin-level requirement. Nothing in the corpus strengthens the `[C]` on this
section, and nothing in it weakens the `[P]` on the timer period observed on
the emulator in `isa.md` §8.3, which counts the same internal clocks.

### 9.5 Peripherals not reached

The following are present on the part and are **not** exercised by this
instrument, and therefore not specified:

- **Serial receive on channels 1 and 3.** Both channels have receive data
  registers, receive-full status bits and receive interrupt sources, all
  specified in §7 and §8.2 as far as the interrupt structure goes, but no byte
  is ever delivered on either at this level. Their data registers behave as
  plain storage.
- **Serial transmit as a timed process.** A transmit data register write is
  accepted and the transmit status bits read ready unconditionally (§8.2); the
  shifting out of a byte, its duration, and the raising of a transmit interrupt
  as a consequence are not observable here. The transmit *interrupt sources*
  and their gates are specified (§7.1); what makes their request bits go up is
  not.
- **Serial rate registers.** Written and stored; their effect is not observable.
- **The send-permission inputs** that gate the three transmit interrupt sources
  (§7.1) are three external signals. Their gating behaviour is specified and
  proven; where they come from is a property of the instrument, not of this
  part.
- **`SFR[0x03]` and `SFR[0x18]`** behave as plain storage and no function of
  theirs is reached.
- Any converter, additional timer, or further port the full part may carry: no
  address in `SFR[0x00]`–`SFR[0x1F]` outside the table of §8 shows any behaviour
  beyond plain storage, and nothing in this instrument writes one.

### 9.6 Corner cases named in the quirk ledger

Two behaviours are reached but have an unexercised corner, and are carried as
open entries rather than silently guessed: zero-page index wraparound
(`quirks.md` Q07) and the index register used by `STX zz,Y` (Q08). Each entry
states what an implementer should do. A third, the subroutine return-address
convention, was carried here until it was recognised as pinned by the corpus's
stack residue — see Q23, now a proven entry.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# H1 — SC-55 main processor: chip behavior

Normative behavioral contract for the 16-bit single-chip microcontroller that
serves as the main processor of both SC-55 generations. It runs the
instrument's control program, drives the sound-generation block, services the
serial link, and works the timers and the front-panel glue. Every statement
here describes the device.

The part is a member of a **vendor-documented 16-bit family**. Where this
document repeats the published architecture it says so; where the emulator is
observed to depart from that architecture, the observation is normative and
the departure is carried as a numbered entry in `quirks.md`.

Confidence tags:

- **[P] proven** — machine-checked against the emulator: a documented
  stimulus produces the documented observable.
- **[C] corroborated** — the published architecture, consistent with
  everything observed, but not isolated by a decisive experiment here.
- **[O] open** — not resolved. Stated as such, never as a fact.

Notation follows `README.md`: addresses are 24-bit and written
`page:offset`; `[0xNNNN]` is an offset within page 0; a general-format
instruction is written as its prefix byte, any effective-address extension,
then its operation byte.

This document is the CPU. The on-chip devices — the timers, the serial
channel, what raises each interrupt source, and the contents of the
address-mapped register field — are the subject of `devices.md`, and are
referenced here rather than duplicated. §2 fixes the decode boundary that
`devices.md` fills in.

---

## 1. Programming model

### 1.1 Registers

| Register | Width | Role |
|---|---|---|
| `R0`–`R7` | 16 | general registers, all functionally alike |
| `R6` | 16 | additionally the frame pointer, used implicitly by the frame-relative short format (§5.1) |
| `R7` | 16 | additionally the stack pointer, used implicitly by every subroutine call, return, exception entry, and the multiple-register transfers |
| `PC` | 16 | program counter, an offset within the code page |
| `SR` | 16 | status register |
| `CP` | 8 | code page |
| `DP` | 8 | data page |
| `EP` | 8 | extended page |
| `TP` | 8 | stack page |
| `BR` | 8 | base register, the high half of a short absolute address |

There is no distinction between data and address registers. A general register
can be operated on as a byte or as a word; a byte operation reads and writes
only the low half and leaves the high half alone, except where §5 says
otherwise. [P]

`R7` is the stack pointer for every implicit stack access, and the stack grows
downwards: a push decrements `R7` by two and then writes a word; a pop reads a
word and then increments `R7` by two. [P]

### 1.2 Status register

```
bit  15  14  13  12  11  10   9   8   7   6   5   4   3   2   1   0
      T   -   -   -   -  I2  I1  I0   -   -   -   -   N   Z   V   C
```

| Field | Bits | Meaning |
|---|---|---|
| `T` | 15 | trace. While set, an event is raised at the end of every instruction (§6.6). |
| `I2:I0` | 10:8 | interrupt mask level, 0 (lowest) to 7 (highest). |
| `N` | 3 | the most significant bit of a result. |
| `Z` | 2 | the result was zero. |
| `V` | 1 | an arithmetic overflow occurred. |
| `C` | 0 | a carry or borrow occurred out of the most significant bit. |

**Bits 14:11 and 7:4 do not exist.** They read as zero and cannot be written.
The register's implemented mask is `0x870F`: any route that writes `SR` or its
low byte stores `value AND 0x870F`, and any route that reads it returns
`SR AND 0x870F`. [P]

There is exactly one exception to that masking, and it matters: the return
from an exception restores the whole 16-bit word from the stack **without**
masking, so `SR` can hold bits that no other route can set. Reading it
afterwards masks them away again, but they are live until the next write.
`quirks.md` Q06. [P]

### 1.3 Flag rules

These rules are exhaustive for the instructions §5 specifies. Anything not
listed leaves every flag unchanged. [P]

- **`N`/`Z`/`V` from a result `r` of size `s`** ("the logic rule"):
  `N = r[msb(s)]`, `Z = (r masked to s) == 0`, `V = 0`, `C` untouched.
  Applied by every transfer, by `AND`, `OR` and `XOR`, by the complement, and
  by the exchange of a register's two halves. The multiply and the successful
  divide apply it and additionally clear `C` (§5.2).
- **The four flags from an addition or subtraction** ("the arithmetic rule"):
  the part forms the result at the operand's width, and sets
  `C` from the carry or borrow out of the most significant bit,
  `V` from signed overflow (the signed result outside the range the width can
  represent), `N` from the result's most significant bit, and `Z` from the
  whole result being zero. Applied by add, subtract, add-with-carry,
  subtract-with-carry, negate, compare, and the quantity add.
- **A compare writes no operand**, only the four flags.
- **Add-without-flags and subtract-without-flags write no flag at all.**
  These two operations exist precisely so that a pointer can be stepped
  without disturbing a condition. [P]
- **Add-with-carry accumulates `Z`.** If `Z` was clear before the instruction,
  it is clear after it, whatever the result. `Z` can therefore only survive a
  chain of add-with-carry instructions if every step produced zero, which is
  what makes a multi-word zero test possible. Subtract-with-carry does **not**
  do this; its `Z` reflects the current word alone. `quirks.md` Q07. [P]
- **Every shift and rotate writes `C`** from the bit shifted out, then applies
  the logic rule to the result. `V` is therefore always cleared by a shift,
  including the arithmetic left shift. `quirks.md` Q10. [P]
- **Bit operations write `Z` and nothing else.** `Z` is set when the addressed
  bit was **zero** before the operation, and cleared when it was one. This is
  the inverse of the reflex reading and is uniform across set, clear, invert
  and test. [P]
- **`CLR` writes `N = 0`, `Z = 1`, `V = 0`, `C = 0`.** [P]
- **`TST` applies the logic rule and additionally clears `C`.** [P]
- **The zero-extend writes `N = 0`, `Z` from the extended byte, `V = 0`,
  `C = 0`.** The sign-extend is not its mirror image — see `quirks.md` Q09.
- **Stores write flags.** Every move, in either direction, applies the logic
  rule to the datum moved. An implementation that leaves the flags alone on a
  store passes casual inspection and fails the instrument. [P]
- **The multiple-register transfers, the exchange, the control-register store,
  and every transfer of control write no flag.** [P]

### 1.4 How a 24-bit address is formed

The part's address is 24 bits wide. The low 16 come from the program counter or
from a general register; the high 8 come from a page register, chosen by what
supplied the low 16: [P]

| Low 16 bits from | Page from |
|---|---|
| `PC` (every instruction fetch) | `CP` |
| `R0`, `R1`, `R2`, `R3` used as a pointer | `DP` |
| `R4`, `R5` used as a pointer | `EP` |
| `R6`, `R7` used as a pointer | `TP` |
| a 16-bit absolute address in the instruction | `DP` |
| an 8-bit absolute address in the instruction, extended by `BR` | page 0 always |
| `R7` in an **implicit** stack access | page 0 always — `quirks.md` Q01 |

The short absolute form builds a 16-bit offset as `(BR << 8) | operand` and
addresses it in page 0; `BR` is the high half of the offset, not a page. [P]

The last row is the one to read twice. When `R7` is named as a pointer by the
general instruction format the stack page register applies, exactly as for
`R6`. When the part uses `R7` **implicitly** — a subroutine call, a return, an
exception entry, the multiple-register transfers — the stack page register
takes no part and the access goes to page 0. `quirks.md` Q01.

---

## 2. Address-space skeleton

This section fixes the decode boundary. What lives inside the device window,
and what each of its registers does, is `devices.md`.

### 2.1 Page 0

| Range | Size | Contents |
|---|---|---|
| `0x0000`–`0x00FF` | 256 B | exception vector table (§6.1), inside the program store |
| `0x0000`–`0x7FFF` | 32 KiB | program store, read-only |
| `0x8000`–`0xDFFF` | 24 KiB | work memory, read/write |
| `0xE000`–`0xFB7F` | — | the device window — `devices.md` |
| `0xFB80`–`0xFF7F` | 1 KiB | internal RAM, read/write |
| `0xFF80`–`0xFFFF` | 128 B | on-chip register field — `devices.md` |

A write to the program store is accepted and discarded; the byte keeps its
value. [P]

Within the device window, the addresses that no device answers read `0xFF` and
discard their writes. Which sub-ranges are answered differs between the two
generations, and is `devices.md`'s subject. [P]

The 1 KiB internal RAM at `0xFB80`–`0xFF7F` is gated by a bit in the on-chip
register field, and the instrument enables it. The gate itself is
`devices.md`'s. [P] for the range and its read/write behaviour with the gate
open.

### 2.2 The higher pages

| Page | Contents |
|---|---|
| 1, 2, 3, 4 | extension store, read-only |
| 5 | reads `0xFF` |
| 6, 7 | read `0x00` |
| 8, 9 | extension store, read-only |
| 10 | work memory, read **and** write |
| 11 | work memory, read only |
| 12, 13 | read `0xFF` |
| 14, 15 | extension store, read-only |

The extension store is a single flat array; the eight pages that reach it are
windows onto fixed offsets within it: [P]

```
page  1 -> 0x10000    page  4 -> 0x00000    page  9 -> 0x50000
page  2 -> 0x20000    page  8 -> 0x40000    page 14 -> 0x60000
page  3 -> 0x30000                          page 15 -> 0x70000
```

Note the ordering: page 4 reaches the *base* of the extension store, not the
fifth window. An implementation that maps page `n` to offset `n << 16` is
wrong for pages 4, 8, 9, 14 and 15. [P]

Pages 10 and 11 are two windows onto the same work memory that page 0 shows at
`0x8000`–`0xDFFF`, with the page offset taken modulo 32 KiB. The pair is
asymmetric: **a write through page 11 is discarded**, while a read through it
answers. `quirks.md` Q02. [P]

The generation difference in this table is confined to the work-memory window
(page 10/11 in the mk2, page 5 in the mk1) and is stated in `devices.md`.

### 2.3 Word accesses and alignment

A word access at an **odd** address does not fail. The part clears the low
address bit, performs the access at the resulting even address, and completes
the instruction normally — and it *also* raises an address error, which is
taken at the next instruction boundary (§6.2). Both things happen. An
implementation that abandons the access, or that reads the two bytes straddling
the odd address, is wrong on both counts. `quirks.md` Q03. [P]

A four-byte read — which only the vector fetch performs — clears the low two
address bits in the same way. [P]

---

## 3. Reset

On reset the part reads four bytes from `00:0000`: [P]

```
[0x0000]  ignored
[0x0001]  ->  CP
[0x0002]  ->  PC, high byte
[0x0003]  ->  PC, low byte
```

and sets `SR = 0x0700` — trace off, interrupt mask 7, all four condition flags
clear. Every general register and every page and base register other than `CP`
is cleared to zero. [P]

Two consequences follow directly:

- **The interrupt mask is at its maximum after a reset**, so every maskable
  source is blocked until the control program lowers it. The nonmaskable
  source is not blocked (§6.4).
- **The stack pointer is zero after a reset.** The first push would write
  `[0xFFFE]`–`[0xFFFF]`, inside the on-chip register field. The control
  program must load `R7` before anything is pushed, and it does.

The published architecture leaves the general registers, `DP`, `EP`, `TP` and
`BR` undetermined at reset and the low four bits of `SR` undetermined; this
part clears them. An implementation may rely on the cleared values only for
this instrument. [P] for the values, [C] for the reading that the published
"undetermined" is what this part resolves to zero.

---

## 4. Instruction encoding

Every instruction begins with a **first byte** which either is a complete
instruction, or introduces a short format, or is an effective-address prefix
for the general format. Instructions are one to six bytes long and are fetched
in ascending address order. A 16-bit quantity in the instruction stream —
displacement, immediate, or absolute address — is **big-endian**: high byte
first. [P]

### 4.1 The general format

```
   <EA prefix>  [EA extension, 0-2 bytes]  <operation byte>  [immediate, 0-2 bytes]
```

The prefix byte selects the operand's location and its size; the operation
byte selects what is done to it and names the other operand. The two are
independent, which is what makes the set orthogonal.

**Prefix byte.** `Sz` is bit 3: 0 = byte, 1 = word. `rrr` is bits 2:0, a
general register number. [P]

| Prefix | Operand | EA extension | Effective address |
|---|---|---|---|
| `1010 Sz rrr` (`A0`–`AF`) | `Rn` | — | the register itself |
| `1101 Sz rrr` (`D0`–`DF`) | `@Rn` | — | `page(Rn) : Rn` |
| `1110 Sz rrr` (`E0`–`EF`) | `@(d:8,Rn)` | 1 byte | `page(Rn) : (Rn + sign_extend(d))` |
| `1111 Sz rrr` (`F0`–`FF`) | `@(d:16,Rn)` | 2 bytes | `page(Rn) : (Rn + d)` |
| `1011 Sz rrr` (`B0`–`BF`) | `@-Rn` | — | `Rn` is decremented first |
| `1100 Sz rrr` (`C0`–`CF`) | `@Rn+` | — | `Rn` is incremented after |
| `0000 Sz 101` (`05`, `0D`) | `@aa:8` | 1 byte | `00 : ((BR << 8) \| aa)` |
| `0001 Sz 101` (`15`, `1D`) | `@aa:16` | 2 bytes | `DP : aa` |
| `0000 0100` (`04`) | `#xx:8` | 1 byte | the operand is the extension byte |
| `0000 1100` (`0C`) | `#xx:16` | 2 bytes | the operand is the extension word |

`page(Rn)` is the rule of §1.4: `DP` for `R0`–`R3`, `EP` for `R4`–`R5`, `TP`
for `R6`–`R7`. The 16-bit displacement is added without sign extension, which
is the same thing modulo 65536. Both indexed forms wrap within the page: the
sum is taken modulo 65536 and never carries into the page register. [P]

**The auto-step is two for a word, and two for `R7` whatever the size.** For
`R0`–`R6` a byte operand steps by one and a word operand by two; for `R7` the
step is two in both cases, so that the stack pointer always stays even. [P]

**The predecrement happens before the address is formed and the
postincrement after**, and in the indexed-with-displacement forms the
displacement is added to the register's value *after* any predecrement. [P]

### 4.2 The operation byte

The operation byte's high five bits select an operation group and its low
three bits are a register number, a control-register number, a bit number, or
a sub-selector. [P]

| Operation byte | Group | Low field |
|---|---|---|
| `00` | extended prefix: the real operation byte is the next byte (§8.2) | — |
| `01`–`07` | `MOV:G` and `CMP:G` with an immediate second operand | selector |
| `08`–`0F` | `ADD:Q`, add a small quantity | quantity |
| `10`–`17` | the unary group | selector |
| `18`–`1F` | the shift and rotate group | selector |
| `20`–`27` | `ADD` | `Rd` |
| `28`–`2F` | `ADDS`, add without flags | `Rd` |
| `30`–`37` | `SUB` | `Rd` |
| `38`–`3F` | `SUBS`, subtract without flags | `Rd` |
| `40`–`47` | `OR` | `Rd` |
| `48`–`4F` | `BSET` with a register-supplied bit number, or `ORC` | `Rn` / `CR` |
| `50`–`57` | `AND` | `Rd` |
| `58`–`5F` | `BCLR` with a register-supplied bit number, or `ANDC` | `Rn` / `CR` |
| `60`–`67` | `XOR` | `Rd` |
| `68`–`6F` | no operation is performed here (§8.1) | — |
| `70`–`77` | `CMP` | `Rd` |
| `78`–`7F` | `BTST` with a register-supplied bit number | `Rn` |
| `80`–`87` | `MOV:G <EA>,Rd` | `Rd` |
| `88`–`8F` | `LDC <EA>,CR` | `CR` |
| `90`–`97` | `MOV:G Rs,<EA>`, or `XCH` when the operand is a register | `Rs` |
| `98`–`9F` | `STC CR,<EA>` | `CR` |
| `A0`–`A7` | `ADDX`, add with carry | `Rd` |
| `A8`–`AF` | `MULXU`, unsigned multiply | `Rd` |
| `B0`–`B7` | `SUBX`, subtract with carry | `Rd` |
| `B8`–`BF` | `DIVXU`, unsigned divide | `Rd` |
| `C0`–`CF` | `BSET #bit` | bit 0–15 |
| `D0`–`DF` | `BCLR #bit` | bit 0–15 |
| `E0`–`EF` | `BNOT #bit` | bit 0–15 |
| `F0`–`FF` | `BTST #bit` | bit 0–15 |

For the four immediate-bit groups the bit number is the low **four** bits of
the operation byte, so `C0` is bit 0 and `CF` is bit 15. [P]

Three groups are disambiguated by the operand class rather than by the
operation byte, which is the one place the format is not orthogonal: [P]

- `48`–`4F` and `58`–`5F` are the bit set and bit clear when the operand is a
  register or a memory location, and are the control-register OR and AND when
  the operand is an immediate.
- `90`–`97` is the store form of the move when the operand is memory, and the
  register exchange when the operand is a register.

### 4.3 Short formats

| First byte | Instruction | Bytes |
|---|---|---|
| `00` | `NOP` | 1 |
| `01`, `06`, `07` | `SCB/F`, `SCB/NE`, `SCB/EQ` (§5.8) | 3 |
| `02` | `LDM` (§5.1) | 2 |
| `03` | `PJSR @aa:24` | 4 |
| `08` | `TRAPA #vec` | 2 |
| `0A` | `RTE` | 1 |
| `0E` | `BSR d:8` | 2 |
| `10` | `JMP @aa:16` | 3 |
| `11` | register-indirect transfer group (§5.7) | 2 |
| `12` | `STM` (§5.1) | 2 |
| `13` | `PJMP @aa:24` | 4 |
| `14` | `RTD #xx:8` | 2 |
| `18` | `JSR @aa:16` | 3 |
| `19` | `RTS` | 1 |
| `1A` | `SLEEP` | 1 |
| `1E` | `BSR d:16` | 3 |
| `20`–`2F` | `Bcc d:8` | 2 |
| `30`–`3F` | `Bcc d:16` | 3 |
| `40`–`47` | `CMP:E #xx:8,Rn` | 2 |
| `48`–`4F` | `CMP:I #xx:16,Rn` | 3 |
| `50`–`57` | `MOV:E #xx:8,Rn` | 2 |
| `58`–`5F` | `MOV:I #xx:16,Rn` | 3 |
| `60`–`67` | `MOV:L.B @aa:8,Rn` | 2 |
| `68`–`6F` | `MOV:L.W @aa:8,Rn` | 2 |
| `70`–`77` | `MOV:S.B Rn,@aa:8` | 2 |
| `78`–`7F` | `MOV:S.W Rn,@aa:8` | 2 |
| `80`–`8F` | `MOV:F @(d:8,R6),Rn` | 2 |
| `90`–`9F` | `MOV:F Rn,@(d:8,R6)` | 2 |

All of these lengths were observed on the emulator. [P]

### 4.4 Coverage of the map

| Population | Count |
|---|---|
| first bytes | 256 |
| …that reach an instruction | **249** |
| …that reach nothing (§8.1) | 7 |
| general-format operation bytes | 256 |
| …that reach an operation, over all operand classes | **227** |
| …that reach nothing | 29 |
| operation groups (high five bits) | 32 |
| …that carry an operation | 31 |
| published instruction types | 63 |
| …this part performs | **52** |
| …this part does not perform (§8.1) | 11 |

All of these were observed on the emulator. The seven first bytes that reach
nothing are `09 0B 0F 16 17 1B 1F`; the empty operation group is `68`–`6F`. [P]

### 4.5 What the instrument's control program reaches

Decoding both generations' control ROMs from every populated exception vector,
following every branch, every direct call and jump, the scan/loop instruction,
and every transfer through a register whose value is fixed by a preceding
immediate load:

| | mk1 | mk2 |
|---|---|---|
| entry points found in the vector table | 19 | 17 |
| instructions on a traced path | 1146 | 1122 |
| instruction bytes covered | 3558 | 3281 |
| distinct first bytes reached | **107** | **119** |
| distinct operation groups reached | 24 | 23 |

These are **lower bounds**, and unlike the sub-processor of this instrument
they are not tight ones: both control programs dispatch heavily through
addresses computed at run time, which no trace that does not run the program
can follow. What the figures do establish, and what they are quoted for, is
that the instrument reaches a *broad* slice of the map rather than a narrow one
— well over a hundred distinct first bytes in each generation, and all but a
handful of the operation groups. Every first byte reached is one this part
decodes; none of the seven dead first bytes appears. [P]

**How loose a lower bound they are is now counted.** Running the instrument
itself in the emulator — both generations' boots and 1.3 million further quanta
of live traffic — reaches **172** distinct first bytes on the mk1 and **170**
on the mk2, out of the 249 the part decodes: half again as many as the figures
above, and still not everything. `vectors/README.md` §8, gap 12, is the
statement of record and carries the caveat that matters, which is that 77 and
79 first bytes are reached by neither. Even the larger numbers are a lower
bound; a different message or a fault path may reach a form nothing has
recorded. Nothing here licenses implementing a subset of the map.

One difference between the generations is worth naming because it changes what
an implementer may skip: **the mk2 control program reaches the frame-relative
short format (`80`–`9F`) and the mk1 does not.** That format carries the
size-field anomaly of `quirks.md` Q11, so an implementation that gets it wrong
will run the mk1 and fail the mk2.

---

## 5. Instruction set

Each entry gives the operation, the operand sizes it accepts, and the flags it
writes. Everything in §5 is [P] unless marked otherwise. Where a table says
"logic rule" or "arithmetic rule" it means §1.3.

### 5.1 Data transfer

| Instruction | Operation | Size | Flags |
|---|---|---|---|
| `MOV:G <EA>,Rd` (`80`+d) | `<EA> -> Rd` | B/W | logic rule on the datum |
| `MOV:G Rs,<EA>` (`90`+s) | `Rs -> <EA>` | B/W | logic rule on the datum |
| `MOV:G #xx:8,<EA>` (op `06`) | sign-extended byte `-> <EA>` | B/W | logic rule |
| `MOV:G #xx:16,<EA>` (op `07`) | word `-> <EA>` | B/W | logic rule |
| `MOV:E #xx:8,Rn` (`50`+n) | byte `-> Rn` low half | B | logic rule |
| `MOV:I #xx:16,Rn` (`58`+n) | word `-> Rn` | W | logic rule |
| `MOV:L @aa:8,Rn` (`60`+) | `[(BR<<8)\|aa] -> Rn` | B/W | logic rule |
| `MOV:S Rn,@aa:8` (`70`+) | `Rn -> [(BR<<8)\|aa]` | B/W | logic rule |
| `MOV:F @(d:8,R6),Rn` (`80`+) | frame-relative load | B/W | logic rule — Q11 |
| `MOV:F Rn,@(d:8,R6)` (`90`+) | frame-relative store | B/W | logic rule — Q11 |
| `XCH Rs,Rd` (op `90`+s, register operand) | exchange two registers | W only | none |
| `LDM` (`02`) | pop a register list | W | none |
| `STM` (`12`) | push a register list | W | none |

A byte move into a register writes only the register's low half. A word move
into memory at an odd address behaves as §2.3 says. The immediate-to-memory
form with an 8-bit immediate **sign-extends** it, so `MOV:G.W #0xFF,<EA>`
stores `0xFFFF`, not `0x00FF`. [P]

`MOV:F` addresses `TP : (R6 + sign_extend(d))` and carries the size anomaly of
`quirks.md` Q11. Its store direction is selected by bit 4 of the first byte.

**`LDM`** is followed by a one-byte register list, bit `n` selecting `Rn`. It
pops one word for each set bit, in **ascending** register order. **The word
popped for `R7` is discarded**: the stack pointer is not restored from the
stack, though the pop that fetches it still happens and still advances `R7`.
`quirks.md` Q04.

**`STM`** is followed by the same one-byte list and pushes one word for each
set bit in **descending** register order, so that `LDM` with the same list
restores what `STM` saved. **The word pushed for `R7` is not `R7`**: it is
`R7 - 2`, the value the stack pointer will hold once that push has completed.
`quirks.md` Q05.

Both use the stack pointer implicitly, so both go to page 0 whatever `TP`
holds (§1.4).

### 5.2 Arithmetic

| Instruction | Operation | Size | Flags |
|---|---|---|---|
| `ADD Rd,<EA>` (`20`+d) | `Rd + <EA> -> Rd` | B/W | arithmetic rule |
| `SUB Rd,<EA>` (`30`+d) | `Rd - <EA> -> Rd` | B/W | arithmetic rule |
| `ADDS Rd,<EA>` (`28`+d) | `Rd + <EA> -> Rd`, `Rd` always word | B/W | none |
| `SUBS Rd,<EA>` (`38`+d) | `Rd - <EA> -> Rd`, `Rd` always word | B/W | none |
| `ADDX Rd,<EA>` (`A0`+d) | `Rd + <EA> + C -> Rd` | B/W | arithmetic rule, `Z` accumulated |
| `SUBX Rd,<EA>` (`B0`+d) | `Rd - <EA> - C -> Rd` | B/W | arithmetic rule — Q07 |
| `CMP Rd,<EA>` (`70`+d) | `Rd - <EA>`, discarded | B/W | arithmetic rule |
| `CMP:G #xx:8,<EA>` (op `04`) | `<EA> - imm`, discarded | B/W | arithmetic rule — Q08 |
| `CMP:G #xx:16,<EA>` (op `05`) | `<EA> - imm`, discarded | B/W | arithmetic rule — Q08 |
| `CMP:E #xx:8,Rn` (`40`+n) | `Rn - imm`, discarded | B | arithmetic rule |
| `CMP:I #xx:16,Rn` (`48`+n) | `Rn - imm`, discarded | W | arithmetic rule |
| `ADD:Q #q,<EA>` (op `08`/`09`/`0C`/`0D`) | `<EA> + q -> <EA>`, `q` = +1, +2, -1, -2 | B/W | arithmetic rule |
| `NEG <EA>` (op `14`) | `0 - <EA> -> <EA>` | B/W | arithmetic rule — Q10 |
| `MULXU Rd,<EA>` (`A8`+d) | unsigned multiply | B/W | see below |
| `DIVXU Rd,<EA>` (`B8`+d) | unsigned divide | B/W | see below |
| `EXTS Rn` (op `11`) | sign-extend the low half | B, register only | Q09 |
| `EXTU Rn` (op `12`) | zero-extend the low half | B, register only | `N=0`, `Z`, `V=0`, `C=0` |
| `TST <EA>` (op `16`) | compare against zero | B/W | logic rule, and `C=0` |
| `CLR <EA>` (op `13`) | `0 -> <EA>` | B/W | `N=0`, `Z=1`, `V=0`, `C=0` |
| `SWAP Rn` (op `10`) | exchange the register's two halves | B-encoded, register only | logic rule at **word** width |

The quantity field of `ADD:Q` names four values and only four: `08` is `+1`,
`09` is `+2`, `0C` is `-1`, `0D` is `-2`. The other four codes in the group
are malformed and behave as `quirks.md` Q12 describes.

`ADDS` and `SUBS` sign-extend a byte operand to a word and always operate on
the whole of `Rd`. They write no flag at all. [P]

**`MULXU`** multiplies without sign. At byte size it multiplies the low halves
of `Rd` and the operand and writes the whole 16-bit product to `Rd`,
overwriting its high half. At word size it multiplies the two 16-bit values,
rounds the destination register number **down to even**, and writes the
product's high word to `Rd` and its low word to `Rd|1`. `N` comes from the
product's most significant bit at the product's width — bit 15 for a byte
multiply, bit 31 for a word multiply — `Z` from the whole product being zero,
and `V` and `C` are cleared. [P]

**`DIVXU`** divides without sign. At byte size it divides `Rd` (all 16 bits) by
the operand's low half and writes the remainder into `Rd`'s high half and the
quotient into its low half. At word size it rounds the destination register
number down to even, divides the 32-bit value `Rd:Rd|1` by the 16-bit operand,
and writes the remainder to `Rd` and the quotient to `Rd|1`. [P]

`DIVXU` has two failure results, and neither of them is an exception: [P]

- **A quotient too wide for the destination** leaves both destination
  registers untouched and sets `N=0`, `Z=0`, `V=1`, `C=0`. `V` is the
  overflow report.
- **A zero divisor** leaves both destination registers untouched and sets
  `N=0`, `Z=1`, `V=0`, `C=0`. The published architecture gives a zero divide
  its own exception vector; this part does not take it. `quirks.md` Q13.

On success both sizes apply the logic rule to the **quotient** and clear `C`.

### 5.3 Logic

| Instruction | Operation | Size | Flags |
|---|---|---|---|
| `AND Rd,<EA>` (`50`+d) | `Rd AND <EA> -> Rd` | B/W | logic rule |
| `OR Rd,<EA>` (`40`+d) | `Rd OR <EA> -> Rd` | B/W | logic rule |
| `XOR Rd,<EA>` (`60`+d) | `Rd XOR <EA> -> Rd` | B/W | logic rule |
| `NOT <EA>` (op `15`) | `NOT <EA> -> <EA>` | B/W | logic rule |

At byte size all three of `AND`, `OR` and `XOR` write only `Rd`'s low half and
compute their flags from that half. [P]

### 5.4 Shift and rotate

All seven operate on any operand the general format can name, at either size.
Each writes `C` from the bit leaving the operand, then applies the logic rule —
so `V` is cleared by every one of them. [P]

| Instruction | Op byte | Effect | `C` from |
|---|---|---|---|
| `SHAL` | `18` | shift left, zero into the low bit | the old most significant bit |
| `SHAR` | `19` | shift right, the sign bit copied into itself | the old low bit |
| `SHLL` | `1A` | shift left, zero into the low bit | the old most significant bit |
| `SHLR` | `1B` | shift right, zero into the high bit | the old low bit |
| `ROTL` | `1C` | rotate left | the old most significant bit |
| `ROTR` | `1D` | rotate right | the old low bit |
| `ROTXL` | `1E` | rotate left through `C` | the old most significant bit |

`SHAL` and `SHLL` are the same operation: at every size and for every operand
they produce the same result and the same four flags. The arithmetic left
shift does not report a sign change in `V`. `quirks.md` Q10. [P]

`SHLR` always leaves `N` clear, because the bit it shifts into the top is
zero. [P]

There is no rotate-right-through-carry — see §8.1.

### 5.5 Bit manipulation

Two ways of naming the bit, and four things to do to it. Each writes `Z` from
the bit's value **before** the operation, `Z = NOT bit`, and writes no other
flag. [P]

| Operation | Immediate bit | Register-supplied bit |
|---|---|---|
| set | `C0`–`CF` | `48`–`4F` |
| clear | `D0`–`DF` | `58`–`5F` |
| invert | `E0`–`EF` | — (§8.1) |
| test | `F0`–`FF` | `78`–`7F` |

The immediate forms carry the bit number in the operation byte's low four
bits, 0 through 15. The register forms take it from the **low four bits** of
the named register, so a value of 16 or more wraps. [P]

**A bit number above 7 on a byte operand always finds a zero.** The operand is
fetched as a byte, so bits 8 to 15 do not exist in it: a test sets `Z`, and a
set or invert computes a value whose high half is then discarded on the way
back to memory. The instruction completes normally and the memory byte is
unchanged by the set. `quirks.md` Q14. [P]

### 5.6 Control-register transfer

`LDC` (`88`+c) loads a control register from the operand; `STC` (`98`+c)
stores it to the operand; `ORC` (`48`+c) and `ANDC` (`58`+c) OR and AND an
immediate into it. The control register is named by the operation byte's low
three bits, and **which numbers are legal depends on the operand size**: [P]

| `c` | Word size | Byte size |
|---|---|---|
| 0 | `SR`, all 16 bits | malformed |
| 1 | malformed | `SR`'s low byte |
| 2 | malformed | malformed |
| 3 | `BR` | `BR` |
| 4 | `EP` | `EP` |
| 5 | `DP` | `DP` |
| 6 | malformed | malformed |
| 7 | malformed | `TP` |

`CP` cannot be reached by any of the four. It is written only by a
page-crossing transfer of control and by an exception entry, and read only by
the pushes those perform. [P]

A **word** transfer of one of the three 8-bit registers `BR`, `EP` and `DP`
reads the byte **duplicated into both halves** of the word, and writes only
the word's low byte. `quirks.md` Q15. [P]

`ORC` and `ANDC` apply the logic rule to the resulting value when `c >= 2`,
and write no flag when `c` is 0 or 1 — that is, an operation on the status
register does not then recompute the status register's own flags from itself.
[P]

Every write to `SR` or its low byte through these four instructions is masked
with `0x870F` (§1.2). All four additionally inhibit the next boundary poll
(§6.7). [P]

### 5.7 Transfer of control

| Instruction | Encoding | Effect |
|---|---|---|
| `Bcc d:8` | `20`+cc, disp | branch within the page if the condition holds |
| `Bcc d:16` | `30`+cc, disp | as above, 16-bit displacement |
| `BSR d:8` | `0E`, disp | push `PC`, then branch |
| `BSR d:16` | `1E`, disp | push `PC`, then branch |
| `JMP @aa:16` | `10`, addr | `PC = addr`, page unchanged |
| `JSR @aa:16` | `18`, addr | push `PC`, then `PC = addr` |
| `JMP @Rn` | `11 D0`+n | `PC = Rn`, page unchanged |
| `JSR @Rn` | `11 D8`+n | push `PC`, then `PC = Rn` |
| `PJMP @aa:24` | `13`, page, addr | `CP = page`, `PC = addr` |
| `PJSR @aa:24` | `03`, page, addr | push `PC`, push `CP`, then set both |
| `PJSR @Rn` | `11 C8`+n | push `PC`, push `CP`, `CP = Rn&0xFF`, `PC = Rn+1` |
| `RTS` | `19` | pop `PC` |
| `PRTS` | `11 19` | pop `CP`, then pop `PC` |
| `RTD #xx:8` | `14`, imm | pop `PC`, then `R7 += sign_extend(imm)` |

A displacement is added to the program counter **after** the whole instruction
has been fetched, so it is relative to the following instruction. Both widths
are signed and the sum wraps within the page; a branch never changes `CP`. [P]

The saved return address is the address of the **next** instruction, and the
return adds nothing to what it pops. [P]

`PJSR @Rn` names an **even** register: bit 0 of the register field is ignored,
the page comes from the low byte of the even register and the offset from the
odd register above it. `quirks.md` Q16. [P]

`RTD` adds a signed byte to the stack pointer after popping the return
address, which is how a called routine discards its arguments. If the sum is
odd, the part records a malformation and leaves the odd value in `R7`; the
instruction completes. `quirks.md` Q17. [P]

**Branch conditions.** `cc` is the first byte's low four bits. [P]

| `cc` | Mnemonic | Taken when |
|---|---|---|
| `0` | `BRA` / `BT` | always |
| `1` | `BRN` / `BF` | never |
| `2` | `BHI` | `C OR Z` is 0 |
| `3` | `BLS` | `C OR Z` is 1 |
| `4` | `BCC` / `BHS` | `C = 0` |
| `5` | `BCS` / `BLO` | `C = 1` |
| `6` | `BNE` | `Z = 0` |
| `7` | `BEQ` | `Z = 1` |
| `8` | `BVC` | `V = 0` |
| `9` | `BVS` | `V = 1` |
| `A` | `BPL` | `N = 0` |
| `B` | `BMI` | `N = 1` |
| `C` | `BGE` | `N XOR V` is 0 |
| `D` | `BLT` | `N XOR V` is 1 |
| `E` | `BGT` | `Z OR (N XOR V)` is 0 |
| `F` | `BLE` | `Z OR (N XOR V)` is 1 |

The never-taken condition is a real instruction: it fetches its displacement,
advances past it, and does nothing else. A branch writes no flag. [P]

### 5.8 The scan/loop instruction

```
01 10111rrr disp      SCB/F   Rn,disp
06 10111rrr disp      SCB/NE  Rn,disp
07 10111rrr disp      SCB/EQ  Rn,disp
```

Three bytes. The condition is tested first; if it holds, the instruction does
nothing at all and falls through. Otherwise the named register is decremented
by one, and the branch is taken **unless** the decremented value is `0xFFFF`:
[P]

```
if condition_holds:            fall through
else:
    Rn = Rn - 1
    if Rn != 0xFFFF:  PC = PC + sign_extend(disp)
```

| First byte | Condition that ends the loop |
|---|---|
| `01` | never — the loop always runs to exhaustion |
| `06` | `Z = 0` — the mnemonic's `NE` names the *ending* condition |
| `07` | `Z = 1` |

(An earlier revision of this table had `06` and `07` swapped against §4.3 and
against the vectors. `flow.scb.*` is decisive: `06` falls through — ends the
loop — when `Z` is clear, `07` when `Z` is set.)

So a count of `n` in `Rn` executes the loop body `n` times when `n >= 1`, and
`65536` times when `n` is zero, because the termination test is against
`0xFFFF` rather than against zero. The instruction writes no flag, so the
condition it tests is whatever the loop body last left. [P]

### 5.9 System control

| Instruction | Encoding | Effect |
|---|---|---|
| `NOP` | `00` | advance past the byte |
| `SLEEP` | `1A` | enter the stopped state (§7) |
| `TRAPA #vec` | `08`, `0001vvvv` | raise the trap event for vector `vec` (§6.5) |
| `RTE` | `0A` | return from an exception (§6.5) |

The trap instruction's second byte must have `0001` in its high half; the low
half is the vector number 0 through 15. A second byte outside that shape is
malformed and raises nothing. `quirks.md` Q18. [P]

---

## 6. Exceptions

### 6.1 The vector table

The table occupies the first 256 bytes of page 0, four bytes per vector, 64
vectors. Vector `v` is read from `[4v]` as a four-byte quantity: [P]

```
[4v + 0]   ignored
[4v + 1]   ->  CP
[4v + 2]   ->  PC, high byte
[4v + 3]   ->  PC, low byte
```

| Vector | Address | Source |
|---|---|---|
| 0 | `0x0000` | reset (§3) |
| 1 | `0x0004` | reserved |
| 2 | `0x0008` | invalid instruction |
| 3 | `0x000C` | zero divide — never taken, `quirks.md` Q13 |
| 4 | `0x0010` | overflow trap — never taken, §8.1 |
| 5–7 | `0x0014`–`0x001F` | reserved |
| 8 | `0x0020` | address error |
| 9 | `0x0024` | trace |
| 10 | `0x0028` | reserved |
| 11 | `0x002C` | nonmaskable interrupt |
| 12–15 | `0x0030`–`0x003F` | reserved |
| 16–31 | `0x0040`–`0x007F` | trap instruction, vectors 0 through 15 |
| 32 | `0x0080` | external interrupt request `IRQ0` |
| 33 | `0x0084` | external interrupt request `IRQ1` |
| 34–63 | `0x0088`–`0x00FF` | on-chip device sources — `devices.md` |

The vector table lives in the program store, which is read-only, so it is part
of the control ROM image. [P]

### 6.2 The boundary discipline

**No event is ever taken in the middle of an instruction.** An event raised
while instruction `N` is executing — including one raised by instruction `N`
itself — is recorded as pending, instruction `N` runs to completion with all
of its ordinary effects, and the vector is taken at the boundary between `N`
and `N+1`. [P]

This is the single most consequential structural fact in this document, and it
has three parts an implementer must get right together:

1. **Raising is not taking.** An address error raised by an odd word access
   does not stop that access (§2.3). A trap instruction does not transfer
   control; it sets a pending mark and the instruction ends normally.
2. **The pending state is a single slot for the exception classes.** Address
   error, invalid instruction and trace share one slot, and the last one
   raised during an instruction is the one taken. The trap instruction's marks
   are separate — one per vector number — and are taken before the shared slot
   (§6.3).
3. **The boundary poll happens before the instruction, not after it.** At each
   boundary the part first takes any pending event, and then, in the same
   step, executes one instruction. A step in which an exception is taken
   therefore also runs the first instruction of the handler; the entry
   sequence does not consume a step of its own. §7.

### 6.3 Priority at the boundary

At a boundary at most one event is taken, chosen in this order: [P]

1. a pending trap-instruction mark, lowest vector number first;
2. the shared exception slot — address error, invalid instruction, or trace;
3. the nonmaskable interrupt;
4. a maskable interrupt whose level exceeds the interrupt mask.

Taking one clears exactly that one; anything else stays pending for the next
boundary.

### 6.4 The entry sequence

For every class other than reset the part performs the same five steps, in
this order: [P]

```
push PC        ; R7 -= 2, then write the word
push CP
push SR
SR[15] = 0                       ; trace off
if the source is an interrupt:  SR[10:8] = the source's level
CP, PC <- the vector
```

The frame that leaves on the stack, read upwards from the final `R7`: [P]

| Offset from final `R7` | Contents |
|---|---|
| `+0`, `+1` | `SR` as it was before the entry |
| `+2`, `+3` | `CP` as it was before the entry, in the low byte; the high byte is zero |
| `+4`, `+5` | `PC` as it was before the entry |

The pushed program counter is the address of the instruction that would have
run next, so the return resumes at the boundary the event was taken at.

Every push here uses `R7` implicitly and therefore writes **page 0**, not the
stack page (§1.4). [P]

**Only an interrupt changes the mask.** Address error, invalid instruction,
trace and the trap instruction all clear the trace bit and leave `SR[10:8]`
exactly as they found it. An interrupt sets the mask to its own level, which
is 7 for the nonmaskable source. `quirks.md` Q19. [P]

**An address error raised by the entry sequence's own pushes is discarded.**
If `R7` is odd when the entry begins, each of the three pushes raises an
address error — and the slot is emptied *after* the entry completes, so none
of them is ever taken. The handler is entered with no pending exception.
`quirks.md` Q20. [P]

### 6.5 The classes

**Address error.** Raised by a word access at an odd address (§2.3), by an
implicit stack access with an odd `R7`, and by an odd operand address in the
short absolute forms of the move. The access still happens, at the aligned
address. Vector 8. The mask is unchanged. [P]

**Invalid instruction.** Raised when an instruction attempts to **store into
an immediate operand** — the store form of the general move, and the
control-register store, with an immediate effective address. Vector 2. The
mask is unchanged. [P]

Note carefully what does *not* raise it: a malformed register field, a
malformed sub-selector, and a first byte that reaches no instruction all
record a malformation and continue, without raising this or any other
exception. `quirks.md` Q12 and §8.1.

**Trace.** While `SR[15]` is set, an event is raised at the end of **every**
instruction and taken at the following boundary. The entry clears `SR[15]`, so
the handler runs untraced; the saved status word on the stack still has it
set, so a return from the exception resumes tracing. Vector 9. The mask is
unchanged. [P]

**Trap instruction.** Sixteen independent marks. The instruction sets one and
completes; the boundary takes the lowest-numbered set mark and clears it.
Vectors 16 through 31. The mask is unchanged. [P]

**Interrupts.** The nonmaskable source is accepted at every mask level and
sets the mask to 7. A maskable source carries a level of 0 to 7 and is
accepted only when **the mask is strictly less than the level**; on acceptance
the mask becomes the level. A source whose level does not exceed the mask
stays pending, indefinitely, until the mask drops. [P]

A mask of 7 therefore blocks every maskable source, since no level exceeds 7,
and a level of 0 is never accepted at all. Which source carries which level,
and what raises each source, is `devices.md`. [P] for the acceptance rule and
for the mask update.

### 6.6 Trace is checked after the instruction, not before

The trace check is part of finishing an instruction: the instruction executes,
then the trace bit is examined, then the boundary comes. An instruction that
*clears* the trace bit therefore does not trace itself, and one that *sets* it
does. [P]

### 6.7 The one-instruction inhibit

Four instructions suppress the **next** boundary poll entirely: the return
from an exception, and the three control-register writes `LDC`, `ORC` and
`ANDC`. After any of them, the following instruction is guaranteed to execute
before any pending event is taken. [P]

This is what makes the reset sequence safe: the instruction that loads the
stack page register cannot be interrupted before the instruction that loads
the stack pointer has run. It applies to *all* pending events, not only
interrupts — a trap mark or a trace event raised before one of these
instructions also waits one instruction longer.

The control-register **store** does not inhibit anything, and neither does any
other instruction. [P]

### 6.8 Return from an exception

`RTE` pops three words in the order the entry pushed them — status, code page,
program counter — and then inhibits the next boundary poll (§6.7). [P]

The popped status word is written to `SR` **unmasked** (§1.2, `quirks.md`
Q06).

---

## 7. Time

**The part presents a uniform time quantum: every instruction advances time by
the same amount, and that amount is 12 units.** A multiply, a divide, a
sixteen-register push and a `NOP` all cost exactly 12. [P]

Two consequences follow, and both are contractual:

- **Relative instruction timing is not established by this document.** The
  published architecture gives per-instruction cycle counts that vary by
  operation and addressing mode; nothing at this level distinguishes them. An
  implementation with the published counts and one with a uniform 12 are
  indistinguishable by anything observed here. Any later work that needs
  instruction-accurate timing must establish it by measurement against the
  instrument, not by quoting a published table. [O]
- **A step is a boundary poll plus an instruction.** Time advances once per
  step, so a step in which an exception is taken advances 12, not 24 — the
  entry sequence is free and the handler's first instruction is what the step
  executes (§6.2). [P]

The **stopped state**, entered by `SLEEP`, suspends instruction execution: the
boundary poll still happens each step and time still advances, but no
instruction is fetched. Any accepted event clears the stopped state as part of
its entry sequence, and the handler runs from the next step. [P]

The on-chip devices advance on the same quantum. What they do with it is
`devices.md`.

---

## 8. What is out of scope, and why

This section is not an apology; it is part of the contract. An implementer
must know exactly which parts of this part are pinned down and which are not.

### 8.1 Published operations this part does not perform

Of the 63 instruction types the published architecture defines, **this part
performs 52 and does not perform 11**. Every one of the eleven behaves the
same way: the part records a malformation, consumes the bytes the encoding
occupies, and continues with the following instruction. **No exception is
raised.** [P]

| Not performed | Encoding | What it would have done |
|---|---|---|
| `MOVTPE` | extended prefix, op `90`+n | store synchronised to an external clock |
| `MOVFPE` | extended prefix, op `80`+n | load synchronised to an external clock |
| `DADD` | extended prefix, op `A0`+n | decimal add with carry |
| `DSUB` | extended prefix, op `B0`+n | decimal subtract with carry |
| `TAS` | op `17` | test and set |
| `ROTXR` | op `1F` | rotate right through carry |
| `XORC` | op `68`–`6F`, immediate operand | exclusive-or into a control register |
| `BNOT` register-bit form | op `68`–`6F`, other operands | invert a register-named bit |
| `TRAP/VS` | `09` | trap if `V` is set |
| `LINK` | `17`, `1F` | build a stack frame |
| `UNLK` | `0F` | release a stack frame |
| `PRTD` | `11 14`, `11 1C` | page return and deallocate |
| `RTD #xx:16` | `1C` | return and deallocate, wide immediate |
| `PJMP @Rn` | `11 C0`+n | page jump through a register |
| `JMP`/`JSR @(d,Rn)` | `11 E0`–`11 FF` | transfer through an indexed address |

(The table lists fifteen encodings because four of the eleven types survive in
one addressing form and are absent in another.)

Three of these deserve a sentence each:

- **There is no rotate-right-through-carry**, although its three siblings are
  all present. A multi-word right shift must be built some other way.
- **`RTD` exists only with a byte immediate.** The wide form pops the return
  address and then records a malformation without adjusting the stack pointer.
- **The register-indirect transfers are only the four with no displacement.**
  `JMP @Rn`, `JSR @Rn`, `PJSR @Rn` and `PRTS` work; the indexed forms and the
  page jump through a register do not.

The first bytes `0B`, `16` and `1B` carry no instruction in the published map
either; they behave the same way. [P]

### 8.2 The extended prefix

An operation byte of `00` means the real operation byte is the byte after it.
The part fetches both. **Every operation reachable through the extended prefix
is one of the four this part does not perform** (§8.1), so the prefix has
exactly one observable effect that is not a malformation: it shifts the byte
stream by one.

Worth stating precisely, because it is not obvious: the prefix is remembered
only by the two general-move operation codes, which refuse to act on it.
Every other operation code executes **normally** after an extended prefix,
ignoring it entirely — `D8 00 20` performs the same addition as `D8 20`, one
byte later. This is behaviour an implementer will not guess. [P]

### 8.3 Per-instruction cycle counts — unresolved [O]

§7. The published per-operation counts are not reproduced here, because
nothing at this level can confirm or refute one.

### 8.4 The device layer

Everything behind the device window of §2.1 and the on-chip register field at
`0xFF80`–`0xFFFF`: the timers, the serial channel, the analog inputs, the
front-panel and display glue, the sound-generation block's register window,
the companion-processor window, the data transfer controller, and **what
raises each interrupt source and what level it carries**. All of it is
`devices.md`.

Two hooks are left for it here and nowhere else: the interrupt *acceptance*
rule of §6.5, which is the CPU's, and the vector numbers 34 to 63 of §6.1,
which are the device sources' vectors.

### 8.5 Operating mode

The published architecture defines a minimum mode in which the page registers
take no part and addresses are 16 bits. **This instrument runs in the maximum
mode only**: the reset vector is read as four bytes, the code page register is
loaded from it, and the exception frame carries the code page. Nothing here
describes the minimum mode and an implementation for this instrument does not
need it. [P]

### 8.6 The data transfer controller

The published part carries a controller that can service an interrupt source
by moving data instead of interrupting the processor, selected per source by
bits in the register field. **Nothing in this part diverts a source to it**;
every accepted source enters the processor through §6.4.

`devices.md` §12.1 settles this at the level that can settle it, and an
implementer should read it rather than this paragraph: the four selection
registers are plain storage, they hold `0x00` throughout both generations'
boots and are still `0x00` at the end of every long run in `vectors/README.md`
§6, and every accepted source is observed to enter the processor across all 21
sources on both generations. What stays open is the controller's own behaviour,
which no part of this specification implements: provide the four registers as
storage and nothing else. If a later revision of a control program sets a
selection bit, that section must be replaced by a measurement. [O]

### 8.7 Corner cases named in the quirk ledger

Every departure from the published architecture, and every behaviour a
reasonable implementer would get wrong, is a numbered entry in `quirks.md`.
The processor contributes Q01 through Q20 and all twenty are proven; the device
layer contributes Q21 through Q36 and all sixteen are proven (`devices.md`
§12.9). Thirty-six entries in the ledger, none optional.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# H2 — SC-55 main processor: on-chip devices

Normative behavioral contract for the device layer of the 16-bit single-chip
microcontroller specified as a processor by `isa.md`: the address-mapped
register field, the three free-running timers, the interval timer, the serial
channel, the analog block, the interrupt controller, and the instrument glue
the part answers as deployed. Every statement here describes the device.

`isa.md` is the CPU and this document is everything behind its §2 decode
boundary. The two hooks `isa.md` §8.4 leaves are filled here and nowhere else:
what raises each interrupt source and what level it carries (§8), and the
vector numbers 34 to 63 of its §6.1 (§8.1).

The part is a member of a **vendor-documented 16-bit family**, and its
peripherals are documented as fully as its core. Where this document repeats
the published architecture it says so; where the emulator is observed to depart
from it, the observation is normative and the departure is carried as a
numbered entry in `quirks.md`. The agreement is close: every register address,
every abbreviation, every bit name, every internal prescale divisor, every
vector address and every priority-register assignment below is the published
one, confirmed against the emulator. The divergences are concentrated in what
the part declines to implement, in one ordering, and in a handful of write
masks.

Confidence tags:

- **[P] proven** — machine-checked against the emulator: a documented
  stimulus produces the documented observable.
- **[C] corroborated** — the published architecture, consistent with
  everything observed, but not isolated by a decisive experiment here.
- **[O] open** — not resolved. Stated as such, never as a fact.

Notation follows `README.md` and `isa.md`: addresses are 24-bit and written
`page:offset`, and a bare address such as `0xFF90` is an offset within page 0.
Register bits are written `TCR[1:0]`; a register's own abbreviation is the
published one. "quantum" is the uniform per-instruction time step of `isa.md`
§7.

**The two generations** are written `mk1` and `mk2`. A statement with neither
name holds on both. Where they differ, both behaviours are given and the
difference is also carried in the delta table of §1.2, which is where this
bundle states the generation deltas; every other mention quotes them from
there.

---

## 1. The device layer, and what differs between the generations

### 1.1 What is here

The part carries, inside the 128-byte register field at `0xFF80`–`0xFFFF`:
nine parallel ports, three 16-bit free-running timers, three pulse-width
timers, one 8-bit interval timer, a watchdog timer, one asynchronous serial
channel, an eight-channel analog-to-digital converter, the interrupt
controller's priority and data-transfer-enable registers, a bus wait-state
register and the on-chip RAM enable. It carries, outside the field, 1 KiB of
internal RAM at `0xFB80`–`0xFF7F`.

Of those, the instrument's control program exercises, **on both generations**,
the ports, the interrupt controller, the serial channel, the RAM enable, the
wait-state register, all three free-running timers, the interval timer, the
analog block and the first two pulse-width channels. What it leaves alone, on
both generations, is the third pulse-width channel, the watchdog and the data
transfer controller; §12 says what that costs. Every device here is specified
whether the instrument reaches it or not, because the specification is of the
chip.

The part also answers a set of addresses that belong to no on-chip device:
the sound-generation block, the display, the companion processor and the
front panel are reached through windows in page 0 that the part decodes.
Those windows are the instrument glue of §9. What lives behind them is other
parts' specifications; **which addresses reach them, and what the decode does
on the way, is this one's.**

### 1.2 The generation delta table

Every difference between the two generations' device layers, in one place.
Rows that are identical are kept, because absence of a delta is a claim. [P]

| | mk1 | mk2 |
|---|---|---|
| register-field map, and every reset value in it | identical | identical |
| — `P9DR` read on an input pin | `0x00` | **`0x02`** |
| free-running timer, clock selects 0/1/2 | ø/4, ø/8, ø/32 | ø/4, ø/8, ø/32 |
| — clock select 3 (external input) | ø/4 | **ø/2** |
| interval timer, clock selects 1/2/3 | ø/8, ø/64, ø/1024 | ø/8, ø/64, ø/1024 |
| — clock selects 5/6/7 (external input) | ø/4 | **ø/2** |
| serial receive: a byte reaches `RDR` | yes (§6.2) | **never (§6.5)** |
| serial transmit: `TDRE` recovers and `TXI` is raised | yes (§6.3) | **never (§6.5)** |
| A/D channel 7 input | battery, always `0x2A0` | **multiplexed by the panel latch (§7.3)** |
| A/D channels 0–6 | `0x000` | `0x000` |
| sound-generation window | `0xE000`–`0xE03F` | **`0xE000`–`0xE3FF`** |
| companion-processor window | — none | **`0xEC00`–`0xEFFF`** |
| gate-array window | `0xF000`–`0xF107` | **`0xE400`–`0xE7FF`** |
| interrupt-line trigger register | `0xF106` | **`0xE402`** |
| interrupt-line enable | none — every line enabled from reset | **`0xE402`, the written byte shifted left one (§8.7)** |
| what drives the interrupt line | the display write-armed counter, line 1 | **the companion processor, line 5** |
| panel latch loaded by | the low byte of **any address** in `0xF000`–`0xF0FF`, read or write; and by a write to `0xF107` | **a write to `0xE401`** |
| display data register | `0xF104`, `0xF105` | **`0xE404`, `0xE405`** |
| second work-memory window | page 5, read **and** write | **page 10 read and write, page 11 read only** |
| page 5 | work memory | **reads `0xFF`** |
| pages 10 and 11 | **read `0xFF`** | work memory |
| pulse-width block written by the control program | no | **yes, channels 1 and 2 (§12.2)** |
| interrupt line from the sound-generation block | `IRQ0` | `IRQ0` |

Three consequences are worth calling out because they change what an
implementation must carry:

- **The on-chip devices proper are generation-independent except for two
  prescale entries.** Every register, every reset value, every flag protocol,
  every vector and every level assignment is the same part on both. An
  implementation that gets §2 to §8 right runs both generations, save for the
  external-clock selections and the one identity bit.
- **The serial channel is the mk1's MIDI receiver and is dead silicon on the
  mk2.** On the mk2 the companion processor owns the serial link and hands
  bytes across the `0xEC00` window instead; nothing ever sets `RDRF`. §6.5.
- **The glue is where the generations really differ**, and it differs
  wholesale: different windows, different trigger register, different enable
  mechanism, different source of the interrupt, and the two work-memory
  windows swapped between pages. §9.

---

## 2. The register field

### 2.1 The map

The highest 128 addresses of page 0 are the register field. An access is
decoded on the low seven address bits alone. [P]

| Address | Abbreviation | Read | Write | Reset |
|---|---|---|---|---|
| `0xFF80` | `P1DDR` | **always `0xFF`**, whatever was stored — Q21 | plain storage | `0x03` |
| `0xFF81` | `P2DDR` | plain storage | plain storage | `0xE0` |
| `0xFF82` | `P1DR` | plain storage | plain storage | `0x00` |
| `0xFF83` | `P2DR` | plain storage | plain storage | `0xE0` |
| `0xFF84` | `P3DDR` | plain storage | plain storage | `0x00` |
| `0xFF85` | `P4DDR` | plain storage | plain storage | `0x00` |
| `0xFF86` | `P3DR` | plain storage | plain storage | `0x00` |
| `0xFF87` | `P4DR` | plain storage | plain storage | `0x00` |
| `0xFF88` | `P5DDR` | plain storage | plain storage | `0x00` |
| `0xFF89` | `P6DDR` | plain storage | plain storage | `0xF0` |
| `0xFF8A` | `P5DR` | plain storage | plain storage | `0x00` |
| `0xFF8B` | `P6DR` | plain storage | plain storage | `0xF0` |
| `0xFF8C` | `P7DDR` | plain storage | plain storage | `0x00` |
| `0xFF8D` | — | plain storage | plain storage | not written — §2.4 |
| `0xFF8E` | `P7DR` | **always `0xFF`**, whatever was stored — Q21 | plain storage | `0x00` |
| `0xFF8F` | `P8DR` | plain storage | plain storage | `0x00` |
| `0xFF90`–`0xFF99` | free-running timer 1 | §4 | §4 | §4 |
| `0xFF9A`–`0xFF9F` | — | **`0xFF`** | discarded | — |
| `0xFFA0`–`0xFFA9` | free-running timer 2 | §4 | §4 | §4 |
| `0xFFAA`–`0xFFAF` | — | **`0xFF`** | discarded | — |
| `0xFFB0`–`0xFFB9` | free-running timer 3 | §4 | §4 | §4 |
| `0xFFBA`–`0xFFBF` | — | **`0xFF`** | discarded | — |
| `0xFFC0`, `0xFFC1`, `0xFFC2` | `PWM1 TCR`, `DTR`, `TCNT` | plain storage | plain storage | not written — §12.2 |
| `0xFFC4`, `0xFFC5`, `0xFFC6` | `PWM2 TCR`, `DTR`, `TCNT` | plain storage | plain storage | not written |
| `0xFFC8`, `0xFFC9`, `0xFFCA` | `PWM3 TCR`, `DTR`, `TCNT` | plain storage | plain storage | not written |
| `0xFFD0`–`0xFFD4` | interval timer | §5 | §5 | §5 |
| `0xFFD8` | `SMR` | plain storage | plain storage | `0x04` |
| `0xFFD9` | `BRR` | plain storage | plain storage | `0xFF` |
| `0xFFDA` | `SCR` | plain storage | plain storage | `0x0C` |
| `0xFFDB` | `TDR` | plain storage | plain storage | `0xFF` |
| `0xFFDC` | `SSR` | storage, **and latches itself** (§6.4) | **whole byte stored**, plus the clear protocol — Q30 | `0x87` |
| `0xFFDD` | `RDR` | **the received byte**, not what was stored — Q22 | stored, and unreachable | `0x00` |
| `0xFFE0`–`0xFFE7` | `ADDRA`–`ADDRD` (H, L) | plain storage | plain storage, overwritten by a conversion | `0x00` |
| `0xFFE8` | `ADCSR` | storage, **and latches bit 7** (§7.2) | **bits 6:0 only**, plus the clear protocol | `0x00` |
| `0xFFEC`, `0xFFED` | watchdog timer | plain storage | plain storage | not written — §12.3 |
| `0xFFF0` | `IPRA` | plain storage | plain storage, **reserved bits included** — Q23 | `0x00` |
| `0xFFF1` | `IPRB` | plain storage | plain storage | `0x00` |
| `0xFFF2` | `IPRC` | plain storage | plain storage | `0x00` |
| `0xFFF3` | `IPRD` | plain storage | plain storage | `0x00` |
| `0xFFF4`–`0xFFF7` | `DTEA`–`DTED` | plain storage | plain storage, **no effect whatever** — §12.1 | `0x00` |
| `0xFFF8` | `WCR` | plain storage | plain storage, no effect | `0xF3` |
| `0xFFF9` | `RAMCR` | plain storage | bit 7 gates the internal RAM (§10) | `0x80` — Q24 |
| `0xFFFC` | `P1CR` | plain storage | bits 6 and 5 gate `IRQ1` and `IRQ0` (§8.3) | `0x87` |
| `0xFFFE` | `P9DDR` | plain storage | plain storage | `0x00` |
| `0xFFFF` | `P9DR` | direction-mixed (§2.3) | plain storage | `0x00` |

Every other address in the field is plain storage: a write stores the byte and
a read returns it. Nothing else in the part reads any of them. [P]

"Plain storage" is a complete description and not a shrug: the byte written is
the byte read back, all eight bits of it, with no mask, no reserved bit forced
to a constant, and no side effect. The published definition marks reserved
bits in several of these registers as unwritable and fixed; **this part stores
them.** `quirks.md` Q23. [P]

### 2.2 The two registers that ignore what was stored

`P1DDR` and `P7DR` accept a write, store it where the field can be dumped, and
then **answer every read with `0xFF`**. There is no route by which a program
can read back what it put there. `quirks.md` Q21. [P]

`RDR` is the third of the kind and the most consequential, because it is not a
constant it answers with but live state: a read of `RDR` returns the byte the
serial receiver last delivered, and a write to `RDR` is stored somewhere no
read can reach. `quirks.md` Q22. [P]

### 2.3 The port-9 data register, and the generation identity bit

A read of `P9DR` is assembled from two sources, bit by bit, under the control
of `P9DDR`: [P]

```
P9DR read = (identity AND NOT P9DDR) OR (P9DR stored AND P9DDR)
```

where `identity` is `0x00` on the **mk1** and `0x02` on the **mk2**. So a pin
configured as an output reads back what was written to it, and a pin
configured as an input reads the identity value's bit — which is zero
everywhere except bit 1, and bit 1 is set on the mk2 and clear on the mk1.

**`P9DR[1]`, read with `P9DDR[1]` clear, is the one place in the device layer
where the part tells the two generations apart.** With `P9DDR = 0x00`, `P9DR`
reads `0x00` on the mk1 and `0x02` on the mk2. [P]

### 2.4 What a reset writes, and what it does not

A reset writes the registers the part assigns a meaning to and **leaves every
other index of the field exactly as it was.** The indices written are
`0xFF80`–`0xFF8C`, `0xFF8E`, `0xFF8F`, the two timer blocks, `0xFFD8`–`0xFFDD`,
`0xFFE0`–`0xFFE8`, `0xFFF0`–`0xFFF9`, `0xFFFC`, `0xFFFE` and `0xFFFF`. The
pulse-width block, the watchdog registers and the unassigned addresses keep
whatever they held. [P]

**The reset value of the pulse-width and watchdog registers is therefore not
established by this document.** [O] — §12.2, §12.3.

The `RAMCR` reset value is `0x80`. The published definition gives `0xFF`, its
seven reserved bits reading as ones; this part clears them and only bit 7 comes
up set. The functional effect is the same, because only bit 7 has one.
`quirks.md` Q24. [P]

---

## 3. Time: how the devices step

### 3.1 The tick

`isa.md` §7 fixes a uniform quantum of 12 time units per instruction and says
the devices advance on it. They do, and the grain is finer than the quantum:

**Each quantum presents the devices with exactly six consecutive counter
ticks.** Ticks are numbered from zero at the cold start and never reset; the
`n`-th quantum, counting from one, carries ticks `6(n−1)` through `6n−1`. [P]

The tick is the part's system clock ø. That identification is not needed to
implement anything — the six-per-quantum rule and the periods below are
sufficient — but it is what makes the prescale table read correctly: the
published divisors are ø/4, ø/8, ø/32 for the free-running timers and ø/8,
ø/64, ø/1024 for the interval timer, and the periods observed on the emulator
are 4, 8, 32 and 8, 64, 1024 ticks. **A quantum is six ø periods.** [C] for the
identification, [P] for every period.

Two things follow that an implementation must carry:

- **Every instruction buys six ticks, and only six.** A multiply, a divide, a
  sixteen-register push and a `NOP` advance the timers by exactly the same
  amount. [P]
- **The stopped state still buys them.** `SLEEP` suspends instruction
  execution and not the devices: a step in the stopped state advances the tick
  counter by six exactly as an executed instruction does, which is what lets a
  timer wake the part. [P]

### 3.2 The phase rule

A counter with prescale period `P` advances on a tick whose number is a
multiple of `P`, and on no other: [P]

```
advance on tick t  <=>  t mod P == 0
```

This is a phase rule and not a divider, and the difference is visible. Because
a quantum spans six ticks and `P` is 2, 4, 8, 32, 64 or 1024, **the number of
advances in one quantum is not constant.** With `P = 4`, ticks 0 and 4 fall in
the first quantum and only tick 8 falls in the second, so the counter advances
twice, then once, then twice, then once: after each of the first twelve quanta
a counter started from zero reads

```
2  3  5  6  8  9  11  12  14  15  17  18
```

An implementation that advances a ø/4 counter by a fixed amount per
instruction — one, or one-and-a-half rounded either way — matches the average
and never matches the value. `quirks.md` Q25. [P]

Two corollaries, and the `timer.*` family of the corpus turns on both:

- **Tick 0 is a multiple of every period**, so every counter advances on the
  very first tick after a cold start, whatever its prescale. Over `N` ticks a
  counter advances `floor((N−1) / P) + 1` times, not `N / P`. [P]
- **All four counters share one tick numbering**, so two timers set to the
  same prescale stay exactly in step, and a timer at ø/4 and a timer at ø/8
  coincide on every second advance of the faster one. [P]

---

## 4. The three free-running timers

Three identical 16-bit channels, at `0xFF90`, `0xFFA0` and `0xFFB0`. Below,
offsets are from a channel's base. Everything in §4 applies to all three
channels and to both generations unless it says otherwise. [P]

### 4.1 Registers

| Offset | Abbreviation | Width | Read | Write | Reset |
|---|---|---|---|---|---|
| `+0` | `TCR` | 8 | plain | plain | `0x00` |
| `+1` | `TCSR` | 8 | value, **and latches its flags** (§4.5) | bits 3:0 only; bits 7:4 clear-only | `0x00` |
| `+2` | `FRC (H)` | 8 of 16 | high byte, **and latches the low byte** | into the transfer latch | `0x0000` |
| `+3` | `FRC (L)` | 8 of 16 | **the transfer latch** | latch and byte together into `FRC` | |
| `+4` | `OCRA (H)` | 8 of 16 | high byte, and latches the low byte | into the transfer latch | `0xFFFF` |
| `+5` | `OCRA (L)` | 8 of 16 | the transfer latch | latch and byte together into `OCRA` | |
| `+6` | `OCRB (H)` | 8 of 16 | high byte, and latches the low byte | into the transfer latch | `0xFFFF` |
| `+7` | `OCRB (L)` | 8 of 16 | the transfer latch | latch and byte together into `OCRB` | |
| `+8` | `ICR (H)` | 8 of 16 | high byte, and latches the low byte | into the transfer latch — Q26 | `0x0000` |
| `+9` | `ICR (L)` | 8 of 16 | the transfer latch | latch and byte together into `ICR` — Q26 | |
| `+10`–`+15` | — | — | **`0xFF`** | discarded | — |

`TCR` bits, published names, all readable and writable: [P]

```
bit  7      6      5      4      3     2     1      0
    ICIE   OCIEB  OCIEA  OVIE   OEB   OEA  CKS1   CKS0
```

`TCSR` bits: [P]

```
bit  7      6      5      4      3      2      1      0
    ICF    OCFB   OCFA   OVF   OLVLB  OLVLA  IEDG  CCLRA
     <------- flags, clear-only ------> <--- plain, writable --->
```

A write to `TCSR` stores bits 3:0 and cannot set any of bits 7:4; the four
flags are cleared only by the protocol of §4.5. [P]

`OEA`, `OEB`, `OLVLA`, `OLVLB` and `IEDG` are stored and read back and drive
nothing this specification can observe: they configure output pins and an
input edge. §12.4.

### 4.2 The 16-bit transfer latch is one register, shared by all three channels

Every 16-bit quantity is reached a byte at a time through a single 8-bit
transfer latch, in the published manner: a read of the high byte returns it and
simultaneously copies the low byte into the latch, so that the following read
of the low half returns a value consistent with the high half; a write of the
high byte goes into the latch, and the following write of the low half commits
both halves at once.

**There is one latch in the part, not one per channel.** All three
free-running timers use it. Interleaving a 16-bit access to one channel with a
16-bit access to another therefore crosses the two over:

| Sequence | Result |
|---|---|
| read `FRC (H)` of channel 1, then `FRC (L)` of channel 2 | the second read returns **channel 1's** low byte |
| write `0xAA` to `FRC (H)` of channel 1, then `0xBB` to `FRC (L)` of channel 2 | **channel 2's** counter becomes `0xAABB` |

`quirks.md` Q27. [P]

The natural consequence, worth stating because the opposite arrangement is at
least as common: a routine that reads two channels' counters must complete
each 16-bit read before beginning the next, and an interrupt handler that
touches any timer's 16-bit register corrupts a 16-bit access the interrupted
code was halfway through — on **any** channel, not only its own.

A low-half read with no preceding high-half read returns whatever the latch
last held, which after a cold start is `0x00`. [P]

### 4.3 Counting and prescale

`FRC` is a 16-bit up-counter. Its prescale period, in ticks (§3), is selected
by `TCR[1:0]`: [P]

| `CKS1` | `CKS0` | Published source | Period, mk1 | Period, mk2 |
|---|---|---|---|---|
| 0 | 0 | ø/4 | 4 | 4 |
| 0 | 1 | ø/8 | 8 | 8 |
| 1 | 0 | ø/32 | 32 | 32 |
| 1 | 1 | external input, rising edge | **4** | **2** |

The first three rows are the published internal divisors and they agree to the
tick. The fourth is the external clock pin, and it is where the two
generations differ: **the part counts an external-clock selection at a fixed
internal rate, and that rate is ø/4 on the mk1 and ø/2 on the mk2.** [P] for
both rates as observed; [O] for whether either is a property of the silicon
rather than of the board the pin is wired to. §12.4.

**There is no selection that stops a free-running counter.** All four
selections count. An implementation cannot leave one of these timers idle by
programming it; it can only leave its interrupts disabled. [P]

### 4.4 Compare match, counter clear and overflow

On every tick at which the counter advances, in this order: [P]

```
matchA = (FRC == OCRA)                   ; both tested BEFORE the increment
matchB = (FRC == OCRB)
if CCLRA and matchA:  FRC = 0
else:
    FRC = FRC + 1
    if FRC == 0:  OVF = 1
if matchA:  OCFA = 1
if matchB:  OCFB = 1
```

**The comparison is made against the counter's value before the increment.**
So the flag appears on the tick that carries the counter *past* the compare
value, and an interrupt handler that reads `FRC` on entry sees `OCRA + 1`, not
`OCRA`. `quirks.md` Q28. [P]

`CCLRA` (`TCSR[0]`) clears the counter on compare match A instead of
incrementing it, so with `OCRA = k` the counter runs `1, 2, … k, 0, 1, …` and
the match period is `k + 1` advances. **A counter cleared by compare match A
never overflows**, because the overflow flag is set only on the increment path
and the clear replaces it. `OCFA` is still set on the clearing tick. [P]

`OVF` is set when the counter increments from `0xFFFF` to `0x0000`. Because
`OCRA` and `OCRB` both reset to `0xFFFF`, a counter left at its reset
configuration sets `OCFA`, `OCFB` and `OVF` all three within two ticks of
wrapping, and `TCSR` reads `0x70`. [P]

### 4.5 The flags, their requests, and the clear protocol

Each of `OVF`, `OCFA` and `OCFB` has an enable bit in `TCR` (`OVIE`, `OCIEA`,
`OCIEB`) and an interrupt source of its own (§8.1). Requests are raised like
this, on **every** tick at which the channel advances, not only on the tick
that set the flag: [P]

```
if OVIE  and OVF:   request FOVI
if OCIEA and OCFA:  request OCIA
if OCIEB and OCFB:  request OCIB
```

Two things follow, and both are traps:

- **Setting an enable bit while its flag is already set does not raise the
  request at once.** The request appears on the channel's next advancing tick.
  With a ø/32 selection that is up to 32 ticks — more than five instructions —
  after the enable was written. `quirks.md` Q31. [P]
- **A request is re-asserted for as long as the flag stands.** Returning from
  the handler without clearing the flag re-enters it at the next boundary,
  indefinitely. Clearing the flag is the only exit. [P]

**The clear protocol is read-then-write-zero, and both halves are required.**
A flag is cleared by a write with a `0` in its bit position **only if the CPU
has read `TCSR` while that flag was set** since the flag was last cleared. A
write of zero with no preceding read leaves the flag standing and leaves the
interrupt request standing with it. [P]

```
read TCSR       ; latches, per flag, every flag that reads as 1
write TCSR      ; a 0 in a latched flag's position clears the flag
                ; and withdraws its interrupt request
```

The latch is per flag and sticky: a read latches every flag that is set at that
moment, and each latched bit survives until that flag is cleared. This is the
published protocol, stated in the vendor documentation for each flag in the
words "cleared when the CPU reads the bit, then writes a 0 in this bit", and
the part implements it exactly. It is in `quirks.md` all the same, as Q29,
because an implementation that treats the flag as an ordinary
clear-on-write-zero bit passes casual inspection, runs, and then loses an
interrupt acknowledgement exactly once per race. [P]

Writing a `1` to a flag position never sets the flag. [P]

### 4.6 Input capture is present and inert

`ICR`, `ICIE` (`TCR[7]`), `ICF` (`TCSR[7]`) and `IEDG` (`TCSR[1]`) all exist,
and the interrupt vector for input capture is populated in the table (§8.1).
**Nothing in this part ever performs a capture.** `ICF` is never set by
anything, the input-capture interrupt source is never requested, and the
capture interrupt is not dispatchable even if its source is forced (§8.4).
[P]

`ICR` is nevertheless a read/write register here. The published definition
makes it read-only; this part accepts a write through the transfer latch, and
the value written is read back. `quirks.md` Q26. [P]

---

## 5. The interval timer

One 8-bit channel at `0xFFD0`. [P]

### 5.1 Registers

| Address | Abbreviation | Read | Write | Reset |
|---|---|---|---|---|
| `0xFFD0` | `TCR` | plain | plain | `0x00` |
| `0xFFD1` | `TCSR` | value, **and latches its flags** | bits 3:0 only; bits 7:5 clear-only; bit 4 untouchable | `0x10` |
| `0xFFD2` | `TCORA` | plain | plain | `0xFF` |
| `0xFFD3` | `TCORB` | plain | plain | `0xFF` |
| `0xFFD4` | `TCNT` | plain | plain | `0x00` |

```
TCR   bit  7      6      5      4      3      2     1     0
          CMIEB  CMIEA  OVIE  CCLR1  CCLR0  CKS2  CKS1  CKS0

TCSR  bit  7      6      5      4      3     2     1     0
          CMFB   CMFA   OVF     —    OS3   OS2   OS1   OS0
           <--- flags ---->  reads 1  <--- plain, writable --->
```

**`TCSR[4]` is a reserved bit that reads as one and cannot be changed.** It is
outside the writable low nibble and outside the clear-only flags, so it comes
up set at reset and stays set: `TCSR` never reads with bit 4 clear. An
implementation that models `TCSR` as eight ordinary bits reads back `0x00`
where the part reads back `0x10`. [P]

`OS3`–`OS0` are stored, read back, and drive an output pin this specification
does not observe. §12.4.

### 5.2 Counting and prescale

`TCNT` is an 8-bit up-counter. Its prescale period in ticks is selected by
`TCR[2:0]`: [P]

| `CKS2` | `CKS1` | `CKS0` | Published source | Period, mk1 | Period, mk2 |
|---|---|---|---|---|---|
| 0 | 0 | 0 | no clock — timer stopped | **stopped** | **stopped** |
| 0 | 0 | 1 | ø/8 | 8 | 8 |
| 0 | 1 | 0 | ø/64 | 64 | 64 |
| 0 | 1 | 1 | ø/1024 | 1024 | 1024 |
| 1 | 0 | 0 | no clock — timer stopped | **stopped** | **stopped** |
| 1 | 0 | 1 | external input, rising edge | **4** | **2** |
| 1 | 1 | 0 | external input, falling edge | **4** | **2** |
| 1 | 1 | 1 | external input, both edges | **4** | **2** |

A stopped selection is genuinely stopped: the counter does not advance, no
flag is set and no request is raised, however long the part runs. This is the
reset configuration, so **an interval timer that is never programmed never
does anything at all.** [P]

The three external selections are one rate, not three: the part does not
distinguish rising, falling and both-edge counting, and counts all three at
ø/4 on the mk1 and ø/2 on the mk2. Same status as §4.3's fourth row: [P] as
observed, [O] as silicon. §12.4.

**This is the selection the instrument actually uses.** Both control programs
put this timer on an external clock and leave it there — `TCR = 0x0F` on the
mk1 and `0x0D` on the mk2 — so the ø/4 and ø/2 rates above are the rate the
instrument's interval timebase runs at, not an unreached corner. §12.4 says
what that costs an implementation that gets the generation wrong.

### 5.3 Compare match, counter clear and overflow

On every tick at which the counter advances, in this order: [P]

```
matchA = (TCNT == TCORA)                 ; both tested BEFORE the increment
matchB = (TCNT == TCORB)
if CCLR1:CCLR0 == 01 and matchA:  TCNT = 0
elif CCLR1:CCLR0 == 10 and matchB:  TCNT = 0
else:
    TCNT = TCNT + 1
    if TCNT == 0:  OVF = 1
if matchA:  CMFA = 1
if matchB:  CMFB = 1
```

| `CCLR1` | `CCLR0` | Published meaning | Behaviour here |
|---|---|---|---|
| 0 | 0 | not cleared | free-running |
| 0 | 1 | cleared on compare match A | cleared on compare match A |
| 1 | 0 | cleared on compare match B | cleared on compare match B |
| 1 | 1 | cleared on the external reset input | **free-running** — there is no reset input |

The fourth selection is not an error and raises nothing: it simply behaves as
the first. [P]

As in §4.4 the comparison precedes the increment, so a handler reads
`TCORA + 1`; a counter cleared by a match never overflows; and with `TCORA = k`
and clear-on-A the counter's period is `k + 1` advances. [P]

### 5.4 Flags and requests

`CMFA`, `CMFB` and `OVF` are enabled by `CMIEA`, `CMIEB` and `OVIE` and drive
the three sources `CMIA`, `CMIB` and `OVI` (§8.1). The request rule, the
"enable arrives after the flag" behaviour and the read-then-write-zero clear
protocol are all exactly §4.5's, bit for bit, with the flags at bits 7:5
instead of 7:4. [P]

---

## 6. The serial channel

One asynchronous channel at `0xFFD8`–`0xFFDD`. This is the instrument's MIDI
receiver **on the mk1** (§6.2) and is dead silicon on the mk2 (§6.5).

### 6.1 Registers

| Address | Abbreviation | Read | Write | Reset |
|---|---|---|---|---|
| `0xFFD8` | `SMR` | plain storage | plain storage | `0x04` |
| `0xFFD9` | `BRR` | plain storage | plain storage | `0xFF` |
| `0xFFDA` | `SCR` | plain storage | plain storage, and it is live | `0x0C` |
| `0xFFDB` | `TDR` | plain storage | plain storage | `0xFF` |
| `0xFFDC` | `SSR` | the stored byte, **and latches it whole** | **the whole byte, flags included** — Q30 | `0x87` |
| `0xFFDD` | `RDR` | **the received byte** | stored where nothing reads it — Q22 | `0x00` |

```
SCR  bit  7    6    5    4    3    2     1     0
         TIE  RIE   TE   RE   —    —   CKE1  CKE0

SSR  bit  7     6     5     4     3    2  1  0
        TDRE  RDRF  ORER   FER   PER   <-- reserved, read 1 -->
```

`SMR` and `BRR` set the framing and the bit rate. **Neither has any effect
that this specification can observe**: the byte-arrival timing of §6.2 is
fixed and does not depend on `BRR`, and the framing bits of `SMR` change
nothing. Both are plain storage. §12.5. [P]

Of `SCR`, four bits are live: `RE` (bit 4) enables the receiver, `RIE` (bit 6)
enables the receive interrupt, `TE` (bit 5) enables the transmitter and `TIE`
(bit 7) enables the transmit interrupt. `CKE1`, `CKE0` and bits 3:2 are stored
and do nothing. [P]

Of `SSR`, only `TDRE` (bit 7) and `RDRF` (bit 6) are produced by the part.
`ORER`, `FER` and `PER` are never set by anything: **the receiver cannot
overrun and cannot report a framing or parity error**, because a byte is
delivered only when `RDRF` is clear (§6.2). Bits 2:0 are reserved and come up
set at reset, which is where the reset value `0x87` gets its low nibble. [P]

### 6.2 Receive [mk1]

A byte is delivered into `RDR` at the first tail of a quantum at which all four
of these hold: [P]

```
SCR[RE] is set                       ; the receiver is enabled
a byte is waiting on the line
SSR[RDRF] is clear                   ; the previous byte has been collected
at least 250 quanta have elapsed since RDRF was last cleared
```

On delivery the part writes the byte to `RDR`, sets `RDRF`, and **sets the
receive request to the current value of `RIE`** — so with `RIE` clear the
delivery not only raises nothing but actively withdraws any receive request
that was standing. [P]

Three consequences:

- **The receiver never overruns.** A byte is delivered only into an empty
  `RDR`; a second byte waits on the line indefinitely while the first is
  uncollected. `ORER` is unreachable. [P]
- **The 250-quantum spacing is the frame time**, and it is a floor and not a
  period: the interval is measured from the clearing of `RDRF`, so a program
  that is slow to collect a byte does not lose the next one, it delays it. A
  program that collects immediately sees bytes exactly 250 quanta apart. [P]
- **Disabling the receiver stops delivery but preserves the queue.** Bytes
  that arrive while `RE` is clear are delivered, in order, once it is set.
  [P]

### 6.3 Transmit [mk1]

`TDRE` reports the transmit register empty and comes up **set** at reset, so
the transmitter is idle from the start. The part does the following at the tail
of a quantum: [P]

```
if SCR[TE] and TDRE is clear and at least 250 quanta have elapsed
   since TDRE was cleared:
       TDRE = 1
       transmit request = SCR[TIE]
```

The instrument's route through this is: clear `TDRE` by the protocol of §6.4,
which starts the 250-quantum interval; 250 quanta later `TDRE` returns and, if
`TIE` is set, the transmit interrupt is requested. **The byte in `TDR` takes no
part.** Nothing observable depends on it, and no serial output is modelled by
this specification. §12.5. [P]

With `TIE` and `TE` both set and `TDRE` already set — the reset state — nothing
is requested, because the transmitter is not empty-ing, it is already empty.
The first transmit interrupt of a program's life therefore requires it to clear
`TDRE` first. [P]

### 6.4 The status register is written whole

This is the sharpest edge in the serial channel, and it is a genuine departure
from the published definition. That definition makes every flag in `SSR`
clear-only: "software can write a 0 to clear the status flag bits, but cannot
write a 1."

**This part stores the whole byte.** A write to `SSR` replaces all eight bits
with the value written, flags included: writing `0xFF` leaves `SSR` reading
`0xFF`, with `TDRE`, `RDRF`, `ORER`, `FER` and `PER` all set by software.
Writing `0x00` clears the reserved low bits that no other route can clear. [P]

Layered on top of that store, and independent of it, is the request-clear
protocol, which **does** follow the published read-then-write-zero rule: [P]

```
read SSR                ; latches the whole byte
write SSR with bit 7 clear
    if the latched byte had bit 7 set:
        withdraw the transmit request, and start the 250-quantum interval
write SSR with bit 6 clear
    if the latched byte had bit 6 set:
        withdraw the receive request, and start the 250-quantum interval
```

So a write with a flag bit clear always removes the flag from the register, and
removes the corresponding interrupt request **only** if `SSR` was read first.
The failure this produces is precise and nasty: clear `RDRF` without reading
`SSR` first and the flag disappears, the next byte is free to arrive — and the
receive interrupt request stands, un-withdrawn, so the handler is re-entered at
the next boundary with nothing to collect. `quirks.md` Q30. [P]

Unlike the timers', this latch is the whole byte and is replaced on each read,
not accumulated per bit. Reading `SSR` while a flag is clear un-arms the clear
for that flag. [P]

### 6.5 On the mk2 the channel receives nothing [mk2]

The receive path of §6.2 does not run on the mk2. No byte is ever delivered,
`RDRF` is never set, `RDR` never changes from `0x00`, and no receive request is
ever raised — with `RE` and `RIE` set, with bytes waiting, for as long as the
part runs. The transmit path of §6.3 does not run either: `TDRE`, once
cleared, never returns and no transmit request is ever raised. [P]

This is a deployment fact and not a defect: on the mk2 the companion processor
owns the serial link, and MIDI reaches the control program through the
`0xEC00` window (§9.2) instead. **The mk2's serial channel is the same silicon
as the mk1's with nothing wired to it.** [C]

What is *not* established is what the mk2's channel would do if a byte reached
it. An implementation should build one channel, shared by both generations,
behaving as §6.2 and §6.3 describe, and deliver bytes into it only on the mk1.
[O] for the mk2's receive behaviour as silicon. §12.6.

---

## 7. The analog block

Eight input channels, one 10-bit converter, four 16-bit result registers.

### 7.1 Registers

| Address | Abbreviation | Contents |
|---|---|---|
| `0xFFE0`, `0xFFE1` | `ADDRA (H)`, `(L)` | result of channel 0 or 4 |
| `0xFFE2`, `0xFFE3` | `ADDRB (H)`, `(L)` | result of channel 1 or 5 |
| `0xFFE4`, `0xFFE5` | `ADDRC (H)`, `(L)` | result of channel 2 or 6 |
| `0xFFE6`, `0xFFE7` | `ADDRD (H)`, `(L)` | result of channel 3 or 7 |
| `0xFFE8` | `ADCSR` | control and status |

```
ADCSR  bit  7     6      5      4     3    2    1    0
           ADF  ADIE   ADST   SCAN   —   CH2  CH1  CH0
```

A 10-bit result `v` is placed **right-justified across the register pair**:
[P]

```
ADDRn (H) = v[9:2]
ADDRn (L) = v[1:0] << 6          ; bits 5:0 read 0
```

**The destination pair is `(channel AND 3)`, not the channel.** Channels 4
through 7 write the same four registers as channels 0 through 3, so a
conversion of channel 7 lands in `ADDRD` — the register a conversion of
channel 3 would use. [P]

A write to `ADCSR` stores bits 6:0 and cannot set bit 7. [P]

### 7.2 A conversion

With `ADST` (`ADCSR[5]`) set, the part starts a conversion and completes it
**18 quanta later**; the interval is 200 time units, checked at the tail of
each quantum, so the result appears at the tail of the eighteenth quantum after
the start. [P]

On completion: [P]

```
if SCAN is clear:                       ; single mode
    convert channel CH2:CH0
    ADST = 0                            ; the start bit clears itself
else:                                   ; scanning mode
    convert channels (CH2 & 4) + 0 .. (CH2 & 4) + (CH1:CH0)
    ADST stays set and another 18-quantum interval begins
ADF = 1
if ADIE:  request ADI
```

So single mode converts once and stops, and scanning mode converts a group of
one to four consecutive channels every 18 quanta for as long as `ADST` stands.
In scanning mode the group's base is `CH2` alone — channel 0 or channel 4 —
and its length is `CH1:CH0` plus one. [P]

**`ADF` and its request are cleared by two different rules, and this is the
trap.** [P]

```
write ADCSR with bit 6 (ADIE) clear
    -> the conversion request is withdrawn, unconditionally,
       whether or not ADCSR was read first
write ADCSR with bit 7 (ADF) clear
    -> ADF is cleared ONLY if ADCSR was read while ADF was set,
       and clearing it this way ALSO withdraws the request
```

The two rules differ in their read-first guard, not in what they withdraw:
**either** successful clear takes the request down. An implementation that
leaves the request standing after a read-then-write clear of `ADF` re-enters
the conversion handler at every boundary — the second generation's boot does
exactly this clear from inside that handler, and the session cases count its
entries. (An earlier revision attached the withdrawal only to the `ADIE`
rule; the sessions overrule it.) An implementation that ties the two rules
together the other way — clearing the flag whenever it clears the request —
diverges on the very common sequence "disable the converter's interrupt and
leave the flag for later". `quirks.md` Q32.

**Clearing `ADST` aborts a conversion in flight.** [P] A write that leaves
`ADCSR[5]` clear while the 18-quantum interval is running stops the
conversion: no result is written, `ADF` does not set, and the interval is
discarded rather than left counting. The first generation's boot ends with a
started-then-abandoned conversion, and its session case records the interval
gone, not ticking.

### 7.3 What the channels read

Channels 0 through 6 read `0x000` on both generations, always. [P]

Channel 7 is the one live input. [P]

| | mk1 | mk2 |
|---|---|---|
| channel 7 | `0x2A0` always | selected by the panel latch (§9.3) bits 3:2 |
| — latch bits 3:2 = 0 | | `0x2A0` |
| — latch bits 3:2 = 1 | | `0x000` |
| — latch bits 3:2 = 2, bits 1:0 nonzero | | `0x3FF` |
| — latch bits 3:2 = 2, bits 1:0 zero | | `0x000` |
| — latch bits 3:2 = 3 | | `0x000` |

The selector-2 row is qualified by the latch's **low two bits**: the corpus
records `0x000` with the latch at `0x08` and `0x3FF` with it at `0x0B`, and
those are the only two selector-2 latch values either instrument produces.
Whether the qualifier is bit 1, bit 0 or their OR is not decidable from those
two points; take "bits 1:0 nonzero" as written. **[O]** for the qualifier's
exact shape, [P] for both recorded points.

**The mk2 multiplexes channel 7 through a latch that lives in the gate array,
not in the register field**, so a conversion's result depends on a byte written
to `0xE401` (§9.2). An implementation that treats the analog block as
self-contained gets channel 7 wrong on the mk2 and right on the mk1. [P]

---

## 8. The interrupt controller

`isa.md` §6.5 fixes the CPU's half of this: the nonmaskable source is accepted
at every mask level and sets the mask to 7; a maskable source is accepted only
when the mask is **strictly less than** the source's level, and on acceptance
the mask becomes that level. This section fixes the controller's half — which
sources exist, what raises them, what vector and level each carries, which are
gated, and which one wins when two are pending.

### 8.1 The sources

Twenty-one sources. The **source number** is not decoration: it is the
resolution order of §8.4. [P]

| # | Source | Raised by | Vector | Address | Level from |
|---|---|---|---|---|---|
| 0 | `NMI` | nothing on-chip — §8.6 | 11 | `0x002C` | — (always 7) |
| 1 | `IRQ0` | the sound-generation block (§8.7) | 32 | `0x0080` | `IPRA[6:4]` |
| 2 | `IRQ1` | the gate array (§8.7) | 33 | `0x0084` | `IPRA[2:0]` |
| 3 | `FRT1 ICI` | nothing — §4.6 | — | — | — |
| 4 | `FRT1 OCIA` | `OCIEA` and `OCFA` of timer 1 | 37 | `0x0094` | `IPRB[6:4]` |
| 5 | `FRT1 OCIB` | `OCIEB` and `OCFB` of timer 1 | 38 | `0x0098` | `IPRB[6:4]` |
| 6 | `FRT1 FOVI` | `OVIE` and `OVF` of timer 1 | 39 | `0x009C` | `IPRB[6:4]` |
| 7 | `FRT2 ICI` | nothing | — | — | — |
| 8 | `FRT2 OCIA` | timer 2 | 41 | `0x00A4` | `IPRB[2:0]` |
| 9 | `FRT2 OCIB` | timer 2 | 42 | `0x00A8` | `IPRB[2:0]` |
| 10 | `FRT2 FOVI` | timer 2 | 43 | `0x00AC` | `IPRB[2:0]` |
| 11 | `FRT3 ICI` | nothing | — | — | — |
| 12 | `FRT3 OCIA` | timer 3 | 45 | `0x00B4` | `IPRC[6:4]` |
| 13 | `FRT3 OCIB` | timer 3 | 46 | `0x00B8` | `IPRC[6:4]` |
| 14 | `FRT3 FOVI` | timer 3 | 47 | `0x00BC` | `IPRC[6:4]` |
| 15 | `CMIA` | `CMIEA` and `CMFA` of the interval timer | 48 | `0x00C0` | `IPRC[2:0]` |
| 16 | `CMIB` | `CMIEB` and `CMFB` of the interval timer | 49 | `0x00C4` | `IPRC[2:0]` |
| 17 | `OVI` | `OVIE` and `OVF` of the interval timer | 50 | `0x00C8` | `IPRC[2:0]` |
| 18 | `ADI` | `ADIE` and `ADF` (§7.2) | 56 | `0x00E0` | `IPRD[2:0]` |
| 19 | `RXI` | `RIE` and `RDRF` (§6.2) | 53 | `0x00D4` | `IPRD[6:4]` |
| 20 | `TXI` | `TIE` and `TDRE` (§6.3) | 54 | `0x00D8` | `IPRD[6:4]` |

Every vector address is the published maximum-mode address, confirmed against
the emulator. [P]

**Three published sources have a vector reserved and no way to reach it.** The
input-capture interrupts of the three timers occupy vectors 36, 40 and 44
(`0x0090`, `0x00A0`, `0x00B0`); nothing raises them, and if one is forced into
the pending set by other means the controller resolves no vector for it and it
stays pending for ever. The serial error interrupt `ERI`, at vector 52
(`0x00D0`), does not exist as a source at all. Those four vectors are dead in
this part, and their sixteen bytes in the table are never read. [P]

### 8.2 Levels

Each priority register carries two three-bit levels, and the assignment is the
published one: [P]

| Register | Address | Bits 6:4 | Bits 2:0 |
|---|---|---|---|
| `IPRA` | `0xFFF0` | `IRQ0` | `IRQ1` |
| `IPRB` | `0xFFF1` | free-running timer 1 | free-running timer 2 |
| `IPRC` | `0xFFF2` | free-running timer 3 | interval timer |
| `IPRD` | `0xFFF3` | serial channel | analog block |

A module's three or four sources share one level; there is no way to give a
timer's overflow a different level from its compare match. All four registers
reset to `0x00`, which is level 0 for every source, and **level 0 is never
accepted at any mask** (`isa.md` §6.5), so every maskable source is masked
until the control program writes a priority register. [P]

Bits 7 and 3 of each priority register are reserved. The published definition
says they cannot be modified and always read as zero; this part stores them
and reads them back. `quirks.md` Q23. [P]

### 8.3 The two external-request gates

`IRQ0` and `IRQ1` are the only sources with a gate outside the priority
registers, and it is in `P1CR` at `0xFFFC`: [P]

| Bit | Name | Effect |
|---|---|---|
| 5 | `IRQ0E` | `IRQ0` is resolvable only while this bit is set |
| 6 | `IRQ1E` | `IRQ1` is resolvable only while this bit is set |

`P1CR` resets to `0x87`, in which both gates are **clear**. So both external
sources are unreachable out of reset, and a request raised while its gate is
shut is not lost: it stays pending, and is taken as soon as the gate opens and
the mask allows. [P]

An implementation that ignores these two bits takes an interrupt during
initialisation that the part defers. [P]

### 8.4 Priority: the source number decides, the level only gates

This is the largest divergence in this document, and it is worth stating
carefully because the published rule is the one an implementer will assume.

**The published rule.** Sort the pending requests by their priority level;
among equal levels, break the tie by a fixed order — the modules ranked
`IRQ0`, `IRQ1`, timer 1, timer 2, timer 3, interval timer, serial channel,
analog block, and within a module by a fixed sub-order. Take the highest; if
its level exceeds the mask, accept it.

**This part's rule.** Ignore the level as a ranking entirely. Walk the pending
sources in ascending source number; take the **first** whose level exceeds the
mask. [P]

```
if NMI is pending:  take NMI
for src in 1, 2, 3, ... 20:
    if src is pending and src is resolvable and mask < level(src):
        take src, and stop
```

The two rules differ in two ways, and both are observable:

- **A low-level source beats a high-level one** whenever it comes first in the
  order. With `FRT1 OCIA` at level 1 and `RXI` at level 7 both pending at mask
  0, the part takes `FRT1 OCIA` — and then sets the mask to **1**, its level,
  leaving the level-7 request pending underneath a mask that no longer blocks
  it. Under the published rule `RXI` would have been taken. [P]
- **The analog block outranks the serial channel.** The order this part walks
  is exactly the published module order in every respect but one: the analog
  block sits at source 18, ahead of `RXI` at 19 and `TXI` at 20, where the
  published table puts the analog converter last of all. With `ADI` and `RXI`
  both pending at any pair of levels, `ADI` wins. [P]

`quirks.md` Q33. An implementation that sorts by level runs the instrument
until two sources coincide, and then takes the wrong handler — which is the
kind of fault that appears as an occasional stuck note rather than as a crash.

**The loser is untouched.** Taking one source clears nothing else: every other
pending request survives the entry, at its own level, and is reconsidered at
the next boundary. [P]

### 8.5 A request is a level, not an event

**Accepting a source does not clear its request.** The controller takes the
vector and leaves the pending bit exactly as it found it. What clears a
request is the device that raised it, through that device's own protocol: the
timers' and the serial channel's read-then-write-zero flag clears (§4.5, §5.4,
§6.4), the analog block's two rules (§7.2), or the trigger-register read of
§8.7. [P]

So a handler that returns without clearing its device's flag is re-entered at
the next boundary, for ever. This is the correct behaviour for a level-sensitive
request and it is the opposite of what an edge-triggered model produces; an
implementation that clears the pending bit on acceptance runs the instrument's
handlers exactly once each and then goes quiet. [P]

### 8.6 The nonmaskable source

Source 0 is accepted at every mask level, sets the mask to 7, and takes vector
11. **Nothing on this chip raises it.** There is no on-chip route to the
nonmaskable request in this part: no watchdog overflow, no pin. [P]

If it is raised by other means it behaves like every other source in the one
respect that matters and unlike the published part in another: **accepting it
does not clear it**, and since nothing can clear it, the part re-enters the
handler at every subsequent boundary without limit. `quirks.md` Q34. [P]

### 8.7 The two lines the rest of the instrument drives

Two of the twenty-one sources are raised from outside the chip. Both are
specified here because their protocol is the part's, even though what pulls
them is not.

**`IRQ0` — the sound-generation block.** The block asserts `IRQ0` when a voice
reaches an interrupt point, on **both generations**, and withdraws it when the
control program reads the block's own status register. There is no register in
the device layer between the block and the source: the assertion is direct.
[P] for the source and its vector and level; the condition that produces it is
the sound-generation block's specification.

**`IRQ1` — the gate array's interrupt line.** This one has a protocol, and it
is the same protocol on both generations with different registers and a
different thing pulling it.

The part carries eight numbered input lines, a `line enable` byte, and a
one-byte `trigger` register. On a transition of line `n` from low to high: [P]

```
if the line was low, is now high, and bit n of the enable byte is set:
    trigger = n
request IRQ1  <-  (trigger != 0)
```

and the trigger register is read at a fixed address, which returns the line
number and clears both the trigger and the `IRQ1` request:

| | mk1 | mk2 |
|---|---|---|
| trigger register | `0xF106` | `0xE402` |
| enable byte | none: **`0xFF` from reset**, every line enabled | written at `0xE402`, **as the written byte shifted left one place** |
| line that is driven | line 1, by the display counter of §9.4 | line 5, by the companion processor |

Four properties, all of which an implementation must carry: [P]

- **Line 0 can never raise the interrupt.** A rising edge on line 0 sets the
  trigger to 0, and the request is `trigger != 0`. Line 0 is unusable as a
  source however it is enabled. `quirks.md` Q35.
- **On the mk2 the enable byte is the written value shifted left one place**,
  so writing `1 << n` to `0xE402` enables line `n + 1`, and no write can
  enable line 0 at all. Writing `0x80` enables nothing. `quirks.md` Q35.
- **A falling edge does not withdraw the request.** The trigger holds the last
  line number that armed it, and only a read of the trigger register clears
  it. A line that goes high and immediately low leaves `IRQ1` requested. [P]
- **The trigger holds one line number, not a set.** A second rising edge
  before the register is read overwrites the first, and the first line's
  identity is lost. [P]

The mk1's enable byte comes up `0xFF` at reset and there is no register that
writes it, so on the mk1 **every line is armed before the control program has
executed an instruction**. On the mk2 it comes up `0x00` and stays there until
`0xE402` is written. [P]

**What drives the two lines that move.** On the mk1, line 1 is pulled by the
part's own display write-armed counter (§9.4) — the source is *inside* the
part and needs nothing from the outside world. On the mk2, line 5 is pulled by
the companion processor, and the pattern is **one pulse — a rise and then a
fall — per MIDI byte the companion has ready**, at the pace the bytes arrive;
the control program answers each pulse by reading the trigger register and
then fetching the byte through the companion window (§9.2). [P] — the four
warm mk2 session runs of `vectors/README.md` §6 carry exactly this stimulus on
their `lines` schedule, machine-checked against the emulator: with the
companion absent and nothing but the recorded window bytes and these line
pulses reaching the part, every one of them reproduces bit for bit. Those four
runs are not included in this repository. A design under test receives the same
two-sided feed — the pulse on the line, the byte over the window — and needs
no companion of its own.

---

## 9. The instrument glue

Everything the part answers in page 0 at or above `0x8000` that is not the
register field and not memory. `isa.md` §2.1 states the rule these tables
refine: an address inside the window that no device answers reads `0xFF` and
discards its write.

### 9.1 The mk1 map

| Range | Read | Write |
|---|---|---|
| `0x8000`–`0xDFFF` | work memory | work memory |
| `0xE000`–`0xE03F` | sound-generation block, register `address AND 0x3F` | the same |
| `0xE040`–`0xEFFF` | `0xFF` | discarded |
| `0xF000`–`0xF0FF` | the front-panel scan (§9.3), **and the low address byte is latched** | discarded, **and the low address byte is latched** |
| `0xF100`–`0xF103` | `0xFF` | discarded |
| `0xF104` | `0xFF` | display data register 1, **and arms the counter of §9.4** |
| `0xF105` | `0xFF` | display data register 0, **and arms the counter of §9.4** |
| `0xF106` | the interrupt-line trigger (§8.7) | discarded |
| `0xF107` | `0xFF` | **the written byte is latched** (§9.3) |
| `0xF108`–`0xFB7F` | `0xFF` | discarded |
| `0xFB80`–`0xFF7F` | internal RAM, gate permitting (§10) | internal RAM, gate permitting |
| `0xFF80`–`0xFFFF` | register field (§2) | register field |

### 9.2 The mk2 map

| Range | Read | Write |
|---|---|---|
| `0x8000`–`0xDFFF` | work memory | work memory |
| `0xE000`–`0xE3FF` | sound-generation block, register `address AND 0x3F` | the same |
| `0xE400` | `0xFF` | discarded |
| `0xE401` | `0xFF` | **the written byte is latched** (§9.3) |
| `0xE402` | the interrupt-line trigger (§8.7) | the line enable byte (§8.7) |
| `0xE403` | `0xFF` | discarded |
| `0xE404` | `0xFF` | display data register 0 |
| `0xE405` | `0xFF` | display data register 1 |
| `0xE406`–`0xE7FF` | `0xFF` | discarded |
| `0xE800`–`0xEBFF` | `0xFF` | discarded |
| `0xEC00`–`0xEFFF` | companion processor, register `address AND 0xFF` | the same |
| `0xF000`–`0xFB7F` | `0xFF` | discarded |
| `0xFB80`–`0xFF7F` | internal RAM, gate permitting (§10) | internal RAM, gate permitting |
| `0xFF80`–`0xFFFF` | register field (§2) | register field |

Both windows alias: the sound-generation block's 64 registers are decoded on
five address bits, so on the mk1 the 64-byte window is exact and on the mk2 the
1 KiB window repeats them sixteen times. The companion processor's window
decodes eight bits, so its 1 KiB repeats a 256-byte register set four times.
[P]

Note the asymmetry that runs through both maps: **on both generations every
address in the gate-array block except the trigger register reads `0xFF` and
answers nothing, while several of them accept a write.** The display data
registers are write-only, and so is the panel latch. An implementation that
makes them readable will return a plausible byte where the part returns `0xFF`.
[P]

### 9.3 The panel latch

One byte, outside the register field, loaded differently on the two
generations. It selects the front-panel scan column, gates the display, and —
on the mk2 — multiplexes the analog block's channel 7 (§7.3).

**On the mk1 the latch is loaded from the ADDRESS.** Any access in
`0xF000`–`0xF0FF`, read or write, stores the low byte of the address into the
latch. A read of `0xF03C` sets the latch to `0x3C`; so does a write to
`0xF03C`, whatever byte is written. `quirks.md` Q36. [P]

That same read returns the front-panel scan: the columns selected by the
latch's low four bits, with a bit clear for each key held down. **With no key
held it reads `0xFF`.** [P]

A write to `0xF107` loads the latch from the **written byte** instead, in the
ordinary way. So the mk1 has two routes to the same latch, one addressing it
with the address and one with the data. [P]

**On the mk2 the latch is loaded only from a written byte, at `0xE401`.**
There is no address-as-data route, and no front-panel scan in the memory map at
all — the mk2's panel is the companion processor's. [P]

### 9.4 The write-armed display counter [mk1]

A write to `0xF104` or `0xF105` — the display data registers — loads a counter
with **500** and starts it. The counter decrements by one per quantum, and on
reaching zero it drives interrupt line 1 low and then high, which arms the
trigger of §8.7 and requests `IRQ1`. [P]

```
write to 0xF104 or 0xF105     ->  counter = 500
each quantum, if counter != 0 ->  counter = counter - 1
                                  if counter == 0:
                                      line 1 low, then line 1 high
```

The counter does not reload itself: after firing it stays at zero until the
next display write. And because the mk1's line enable byte is `0xFF` from
reset (§8.7), **the line is armed and the interrupt fires whether or not the
control program has configured anything** — subject only to the `IRQ1E` gate
of §8.3 and the mask.

This is the mk1's display-ready interrupt: the instrument writes a character
to the display and is told 500 quanta later that the display has taken it.
There is no equivalent on the mk2, whose display sits behind the companion
processor. [P]

### 9.5 The higher pages

`isa.md` §2.2 gives this table for the mk2 and defers the generation
difference here. The extension-store rows are identical on both generations;
the work-memory rows are swapped. [P]

| Page | mk1 | mk2 |
|---|---|---|
| 1, 2, 3, 4, 8, 9, 14, 15 | extension store, read-only | extension store, read-only |
| 5 | **work memory, read and write** | reads `0xFF` |
| 6, 7 | read `0x00` | read `0x00` |
| 10 | reads `0xFF` | **work memory, read and write** |
| 11 | reads `0xFF` | **work memory, read only** — `isa.md` Q02 |
| 12, 13 | read `0xFF` | read `0xFF` |

So the asymmetric pair of `quirks.md` Q02 — a window that answers reads and
discards writes — **exists only on the mk2.** The mk1 has one high work-memory
window, at page 5, and it is symmetric. An implementation built for one
generation and pointed at the other loses its entire high work-memory window.
[P]

The extension-store window offsets of `isa.md` §2.2 are unchanged by
generation. [P]

---

## 10. Internal RAM

1 KiB at `0xFB80`–`0xFF7F`, read/write, on both generations. [P]

It is gated by `RAMCR[7]`, the published `RAME` bit, at `0xFFF9`: [P]

- With the bit **set**, the range is the internal RAM. This is the reset state
  (§2.4), and the control program leaves it that way.
- With the bit **clear**, the range is not answered at all: a read returns
  `0xFF` and a write is discarded, both with an undecoded access.
- **The contents survive.** Clearing the bit hides the RAM and does not erase
  it; setting it again reveals every byte unchanged, including bytes written
  before it was hidden. A write attempted while the bit is clear is lost, not
  deferred.

The window is exactly 1 KiB and does not alias into its neighbours: `0xFB7F`
is not answered on either generation, and `0xFF80` is the register field. [P]

`RAMCR`'s other seven bits are stored and read back and do nothing. §2.4,
`quirks.md` Q24.

---

## 11. Reset, collected

For convenience, the whole device layer's state immediately after a reset,
identical on both generations except where marked: [P]

```
register field           the values of the table in §2.1; the pulse-width and
                         watchdog registers and the unassigned addresses are
                         NOT written (§2.4)
free-running timers 1-3  TCR 0x00, TCSR 0x00, FRC 0x0000,
                         OCRA 0xFFFF, OCRB 0xFFFF, ICR 0x0000
                         -> all three counting at o/4, no interrupt enabled
interval timer           TCR 0x00, TCSR 0x10, TCORA 0xFF, TCORB 0xFF,
                         TCNT 0x00  -> stopped
serial channel           SMR 0x04, BRR 0xFF, SCR 0x0C, TDR 0xFF,
                         SSR 0x87, RDR 0x00
                         -> receiver and transmitter both disabled,
                            transmit register empty
analog block             ADDRA-D 0x0000, ADCSR 0x00  -> idle
interrupt controller     IPRA-IPRD 0x00  -> every maskable source at level 0,
                                            which is never accepted
                         DTEA-DTED 0x00
                         P1CR 0x87       -> both external gates shut
internal RAM             enabled, contents undetermined
interrupt line enable    0xFF on the mk1, 0x00 on the mk2
interrupt line trigger   0x00
display counter          stopped (mk1)
```

Combined with `isa.md` §3's `SR = 0x0700`, the part comes out of reset with
every maskable source blocked twice over — by a mask of 7 and by a level of 0 —
and with three free-running counters already running.

---

## 12. What is out of scope, and why

`isa.md` §8 makes this point for the processor and it holds here: an
implementer must know exactly which parts of the device layer are pinned down
and which are not. Everything below is present on the part and unpinned by
this document, with what an implementation should do about each.

### 12.1 The data transfer controller — verified unused [P]

The published part carries a controller that can service an interrupt by
moving data instead of interrupting the processor. It is selected per source by
bits in the four data-transfer-enable registers `DTEA`–`DTED` at
`0xFFF4`–`0xFFF7`, and the published interrupt sequence consults them at the
step between accepting a request and entering the CPU's exception handler: if
the accepted source's bit is set, the controller runs and the CPU is not
interrupted.

**No source is ever diverted.** The evidence is three-fold and the first two
parts are observations of the emulator:

1. **The four enable registers hold `0x00` for the whole of both generations'
   traced boots.** Running each control program from its own reset vector for
   2 097 152 instructions, the value of every one of `DTEA`–`DTED` is `0x00` at
   every step, and none of the four ever departs from its reset value. The same
   sweep records that `IPRA`, `IPRB`, `IPRD`
   and `P1CR` **are** written — so the trace demonstrably reaches the
   interrupt-controller initialisation, which is where a program that wanted
   the controller would enable it, and finds it declining to.
2. **The registers have no effect in this part.** They are plain storage
   (§2.1): a write stores the byte, a read returns it, and no path in the part
   reads them. Setting one by hand diverts nothing; the accepted source enters
   the processor through `isa.md` §6.4 exactly as before.
3. Every accepted source is observed to enter the processor, across all 21
   sources on both generations (§8.1).

`isa.md` §8.6 can therefore be read as settled at this level: **nothing in this
part diverts a source to the transfer controller, and the instrument does not
ask it to.** [P] for the two observations. [O] for the controller's own
behaviour, which is not implemented here at all: an implementation should
provide the four registers as plain storage and nothing else.

The transfer controller's own register set — the mode, source, destination and
count registers the published part places in RAM — is not reachable through
anything in this specification, and is not described. If a later revision of a
control program sets a transfer-enable bit, this section must be replaced by a
measurement.

### 12.2 The pulse-width timers — reached, and inert [O]

Three channels at `0xFFC0`, `0xFFC4` and `0xFFC8`, each with a control
register, a duty register and a counter. All nine registers are plain storage:
the counters never count, no duty cycle is produced, and no interrupt source
exists for them.

This is not an unreached corner. **Both control programs program channels 1 and
2, and neither ever writes channel 3.** On both generations the writes land in
`0xFFC0`, `0xFFC1`, `0xFFC4` and `0xFFC5`, and both channels are left with a
control byte and a duty byte standing. On the mk2 they land early, within a
short boot; on the mk1 they land late in initialisation, at quanta 596 254 and
599 780, so only a run that goes that far sees them. [P]

So an implementation must provide the nine registers as read/write storage,
because **both** generations write them and may read them back, and need
provide nothing else, because nothing at this level observes a pulse-width
output. **What those two channels drive on either board is outside this
specification.** Their reset values are also unestablished (§2.4): the reset
does not write them.

### 12.3 The watchdog timer — never touched [O]

The published part carries a watchdog timer at `0xFFEC`/`0xFFED` whose overflow
is one of the published routes to the nonmaskable interrupt. Both addresses are
plain storage here, the timer does not count, and nothing raises the
nonmaskable source (§8.6). **Neither control program ever writes either
address**: both remain `0x00` through both generations' boots and through every
long run of live traffic that `vectors/README.md` §6 records. Reset values
unestablished — the reset does not write them either (§2.4), so `0x00` there is
the power-on state persisting, not a value the part chose.

### 12.4 The pins — input capture, external clocks, timer outputs [O]

The part's timers have pins, and this specification observes none of them:

- **Input capture.** `ICR`, `ICIE`, `ICF` and `IEDG` exist and nothing ever
  performs a capture (§4.6). An implementation should provide the registers
  and may omit the capture logic.
- **The external clock selections.** `CKS = 3` on a free-running timer and
  `CKS = 5`, `6` or `7` on the interval timer select an external pin. This
  part counts them at a fixed internal rate — ø/4 on the mk1, ø/2 on the mk2 —
  and does not distinguish the interval timer's three edge selections from one
  another (§4.3, §5.2).

  **This is not a selection the instrument avoids: the instrument's interval
  timebase runs on it.** Both control programs put the interval timer on an
  external selection during initialisation and leave it there for the whole of
  every long run — `TCR = 0x0F` on the mk1, the both-edge form, and `0x0D` on
  the mk2, the rising-edge form. So ø/4 and ø/2 are not a
  curiosity at the edge of the envelope; **they are the rate at which the
  instrument's own interval counter advances.** An implementation must
  reproduce both, and must reproduce them per generation: build the mk2's ø/2
  on the mk1 and every interval-timer compare match in the machine arrives
  twice as often, with `TCORA`, `TCORB`, the counter-clear and the flag
  cadence of §5.3 all moving with it. Nothing else in this document has a
  wrong answer that is so cheap to reach.

  **What remains open is where the rate comes from.** Whether ø/4 and ø/2 are
  properties of the silicon or of what each generation's board wires to the pin
  is not established here, and it cannot be established from inside the part.
  That question now carries the instrument's timebase rather than an unreached
  selection: if a later measurement moves either rate, every interval-timer
  figure in §5 moves with it. An external selection on a *free-running* timer
  is a different matter: the instrument never makes one — its three
  free-running channels run on internal divisors on both generations — so
  `CKS = 3` stays an unexercised corner, reproduce the observed rate and treat
  a program that relies on it as outside the pinned envelope. [O]
- **The timer outputs.** `OEA`, `OEB`, `OLVLA`, `OLVLB` on the free-running
  timers and `OS3`–`OS0` on the interval timer are stored, read back, and drive
  output pins nothing here observes.

### 12.5 The serial channel's framing, rate and transmitted data [O]

`SMR` sets the character length, parity and stop bits; `BRR` sets the bit rate;
`TDR` holds the byte to transmit. All three are plain storage, and none of them
changes anything *downstream*: the receive and transmit intervals of §6.2 and
§6.3 are a fixed 250 quanta regardless of `BRR`, no framing is checked, and the
byte in `TDR` reaches no line this specification can see.

Their **contents**, on the other hand, are pinned exactly: all three are
register-field indices, so what a write stores and a read returns is inside
every case's `field` image and under `state_sha256`. "Nothing observable
changes" would be the wrong reading — an implementation that drops a write to
`BRR`, or masks a bit of `SMR`, fails. What is unspecified is only what the
stored value would *do* to a serial line, and this part exposes no serial line
to ask.

What is specified is the **interrupt structure** — `RDRF`, `TDRE`, their
enables, their sources, their vectors and their clear protocols — and the
**arrival of a byte into `RDR`**. What is not specified is the serial line
itself. An implementation that produces MIDI output from this channel is
producing behaviour this document does not pin.

The error flags `ORER`, `FER` and `PER` are reachable only by writing them
(§6.4) and are never produced by the part. [P]

### 12.6 The mk2's serial receive path [O]

§6.5. Nothing delivers a byte into the mk2's channel, so its receive behaviour
is unmeasured. The channel is the same silicon on both generations and an
implementation should build one, but only the mk1's behaviour is proven. If a
later revision of the mk2's control program is found to take `RXI`, this
section must be replaced by a measurement.

### 12.7 The ports as pins [C]

Nine parallel ports are present, with data and direction registers, and with
two exceptions (§2.2, §2.3) they are plain storage. **What is on the pins is
not modelled.** A direction register selects nothing; a data register drives
nothing; reading a data register returns what was written rather than a pin
state. The three places where a port's value is actually consumed are all
specified: `P1CR`'s two interrupt gates (§8.3), `P9DR`'s generation identity
bit (§2.3), and the analog block's inputs (§7.3).

This is not a gap an implementation can close from here, and it does not need
to: the instrument's front panel, display and companion processor are reached
through the glue windows of §9, not through the ports.

### 12.8 What the reachability sweep does and does not establish

Several statements above are qualified with "on any traced path". The trace
behind them is a boot: each generation's control program run from its own reset
vector for 2 097 152 instructions, recording every register-field index that
ever departs from its reset value, the union of every value each ever held, and
every interrupt source ever requested.

Both boots run to the end of the sweep and both reach the device
initialisation — ports, wait-state register, priority registers, port-1
control, serial control — so the trace is not a stall at the reset vector. But
both then spend most of their instructions polling the sound-generation block,
which does not answer during that run, and neither reaches its run loop. **The
sweep
is a lower bound on what the instrument reaches and not an upper bound on it.**
That distinction has already been cashed in once, and it is worth recording how:

- **The sweep sees no timer programmed and no interrupt taken. That was a fact
  about the sweep, not about the instrument.** The long runs of
  `vectors/README.md` §6, which do reach the run loop, show both control
  programs programming all four timers and taking interrupts by the thousand.
  §4 and §5 were specified as chip behaviour and proven as such regardless, so
  nothing normative moved; what moved is what an implementer should expect the
  instrument to exercise. §12.2 and §12.4 above are written from the longer
  runs and supersede the sweep wherever the two disagree.
- The registers the sweep reports as never departing from their reset value
  may still be *read* by the control program, and may be written with the value
  they already hold. The sweep sees changes, not accesses.

What the sweep is still quoted for, and all it is quoted for, is §12.1's first
observation: that the four transfer-enable registers hold zero throughout a run
that demonstrably reaches the interrupt-controller initialisation. The longer
runs corroborate it — all four registers are still `0x00` at the end of every
one of them, on both generations — and no evidence anywhere in this
specification shows a transfer-enable bit set. **Where a longer run and the
sweep disagree, the longer run wins.**

### 12.9 Corner cases named in the quirk ledger

Every departure from the published peripheral definitions, and every device
behaviour a reasonable implementer would get wrong, is a numbered entry in
`quirks.md`. The device layer contributes Q21 through Q36; all sixteen are
proven.

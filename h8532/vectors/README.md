<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Vector corpus — the authority (chunk H3)

This directory holds the test-vector corpus, recorded from the emulator, for
the SC-55's main processor: the CPU of `../isa.md` together with the on-chip
device layer of `../devices.md`, as one part. **Wherever the prose of any other
document is ambiguous, incomplete or wrong, these files decide.** An
implementation is correct when it reproduces every recorded `expect` object
exactly, byte for byte.

Nothing in a vector is derived, idealised or hand-authored. Each case is an
initial state image, a memory image, a literal schedule of stimulus, and a
number of quanta to run; the recorded values are what the part did in response
to exactly that stimulus.

| file | family | cases | mk1 | mk2 | checkpoints | needs the control ROMs |
|---|---|---:|---:|---:|---:|---:|
| `core.jsonl`   | every operation family across its addressing modes, operand sizes and edge values | 2229 | 372 | 1857 | — | 0 |
| `addr.jsonl`   | the decode: page registers, alignment, the higher pages, the extension-store windows | 150 | 75 | 75 | — | 0 |
| `stack.jsonl`  | the stack, the multiple-register transfers, the stack edges | 52 | 26 | 26 | — | 0 |
| `flow.jsonl`   | branches, jumps, calls, returns, the scan/loop instruction | 230 | 39 | 191 | — | 0 |
| `exc.jsonl`    | every exception class, the boundary discipline, the entry frame, the inhibit | 120 | 60 | 60 | — | 0 |
| `quirks.jsonl` | one decisive case per entry of `../quirks.md` | 139 | 21 | 118 | — | 0 |
| `field.jsonl`  | the register field, read / write / read-back, register by register | 372 | 186 | 186 | — | 0 |
| `timer.jsonl`  | the three free-running timers and the interval timer | 392 | 196 | 196 | — | 0 |
| `serial.jsonl` | the serial channel, both directions, both generations | 54 | 27 | 27 | 36 | 0 |
| `analog.jsonl` | the analog block | 64 | 32 | 32 | — | 0 |
| `irq.jsonl`    | the interrupt controller: sources, levels, gates, priority, the lines | 358 | 179 | 179 | — | 0 |
| `glue.jsonl`   | the instrument glue on both generations | 159 | 91 | 68 | 21 | 0 |
| `reset.jsonl`  | what reset does and does not do | 18 | 9 | 9 | — | 0 |
| `session.jsonl`| whole sessions of the instrument's own control program | 2 | 1 | 1 | 26 | 2 |
| **total** | | **4339** | **1314** | **3025** | **83** | **2** |

The harness in `../harness/` replays these files against a design under test
and reports pass or fail per case; see `../harness/README.md`.

---

## 1. The part as the corpus sees it

Only these things are touched, and they are all pins:

* **The external bus** — everything OUTSIDE the part: the program store, the
  extension store, the work memory, the sound-generation block's register
  window, the companion processor's register window and the display's two data
  registers. The corpus supplies what the memories hold and what the two
  instrument windows answer; the part supplies the addresses. §4.
* **Quanta** — the corpus advances the part one quantum at a time (§2).
* **The serial receive line** — bytes are presented to the part and taken by it
  at the part's own pace.
* **The sound-generation block's interrupt line** — a level the corpus drives.
* **The eight interrupt input lines** — transitions the corpus drives.
* **The front-panel keys** — a 32-bit held-key mask.
* **A state preload port and a state read-back port** — a side-effect-free
  write and read of the part's whole architectural and device state, in one
  fixed layout (§5.1), so that a case can start anywhere the part can be and be
  checked at a granularity finer than a program can reach.

Register addresses, bit fields and instruction semantics live in `../isa.md`
and `../devices.md`. This file documents only what is needed to *execute* a
vector.

## 2. Quanta and time

* **quantum** — one complete pass of the part's service machine: the boundary
  poll of `../isa.md` §6.2 and §6.3, then one instruction unless the part is in
  the stopped state, then the device advance of `../devices.md` §3. All corpus
  timing is in these units and every case's `quanta` field counts them.
* **Accepting an event does not consume the instruction.** A quantum in which
  an exception or an interrupt is taken *also* executes the first instruction
  of that handler. `exc.jsonl` is the statement of record.
* **A quantum presents the devices with exactly six counter ticks**, numbered
  from the cold start and never reset (`../devices.md` §3.1). The corpus's
  `reset_at` is a reset *pulse*, and it does **not** reset the tick numbering;
  `reset.ticks.*` is the case that pins this.
* Stimulus lands **strictly between quanta**. An entry keyed to quantum *n* is
  applied after exactly *n* quanta have run and before quantum *n*+1 begins.
* Within one boundary the order is fixed: serial bytes are presented first,
  then interrupt-line transitions in the order listed, then the
  sound-generation block's line, then a reset if the case asks for one, then a
  checkpoint if the case asks for one.

**Power-on.** Every case begins from power-on: every byte of the work memory,
the internal RAM and the register field is zero, every device field is zero,
the tick counter is zero, and the part then performs its reset sequence
(`../isa.md` §3, `../devices.md` §11). The memory images and the initial state
image of §3 are laid down after that reset and before the first quantum.

## 3. Case schema

One JSON object per line. Blank lines and lines beginning with `#` are skipped.
`id`, `family`, `note`, `variant`, `quanta` and `expect` are always present;
the rest appear only when a case needs them.

```json
{"id":"timer.frt0.cks1.n06.mk2","family":"timer","note":"...","variant":"mk2",
 "quanta":6,
 "prog":{"0x0000":"00000004","0x0400":"20fe"},
 "state0":{"0x84A4":"01"},
 "expect":{ ... }}
```

| key | meaning |
|---|---|
| `id` | unique, stable. The leading dot-separated components name the sweep. |
| `family` | one of `core`, `addr`, `stack`, `flow`, `exc`, `quirks`, `field`, `timer`, `serial`, `analog`, `irq`, `glue`, `reset`, `session`. |
| `note` | human-readable one-liner. Not normative. |
| `variant` | `mk1` or `mk2`: which generation the part is configured as. |
| `quanta` | number of quanta to run. |
| `prog` | the program store, as `{"0xNNNN": "<hex bytes>"}`. The key is an offset into the 32 KiB store, the value an even-length hex string laid down from there. Everything not named is `0x00`. |
| `ext` | the extension store, the same way, over 512 KiB. See §4.2 for how the eight windows fold onto it. |
| `state0` | the initial state image, as `{"0xNNNN": "<hex bytes>"}` at offsets into the image of §5.1. Applied after the reset sequence and before the first quantum. Anything not named keeps its reset value. |
| `snd_tape` | a hex string: the bytes the sound-generation block's window answers, in the order the part reads them. §4.3. |
| `cmp_tape` | the same, for the companion processor's window. |
| `buttons` | the 32-bit front-panel held-key mask, `0` when absent. |
| `serial` | `[[quantum, [byte, ...]], ...]` in ascending order: bytes presented on the receive line at that quantum. Presenting a byte does not deliver it — the part takes bytes at its own pace (`../devices.md` §6.2). |
| `irq0` | `[[quantum, level], ...]`: the sound-generation block's interrupt line driven to that level. |
| `lines` | `[[quantum, line, level], ...]`: a transition of interrupt input line 0–7 to that level. |
| `reset_at` | quanta at which the reset input is pulsed. |
| `checkpoint_at` | quanta at which the state is sampled into `expect.checkpoints`. |
| `expect` | observables to compare, §5. |
| `roms`, `warm`, `rom1_sha256`, `rom2_sha256` | session cases only, §6. |

Addresses and values are decimal in the file where they are numbers and hex
strings where they are offsets; `id` and `note` quote them in hex. An unknown
**top-level** key is ignored, so a later corpus may carry its own metadata. An
unknown key inside `expect` is **not** ignored — see §5.

### 3.1 Why a case is an image plus a program

Most directed cases are one instruction, run for one quantum, from a state the
`state0` image names outright. That is deliberate and it is what the preload
port of `../port-contract.md` §7 exists for: the states the part can be in are
not all states a short program can *reach*, and a corpus that could only set up
state by running instructions would be unable to ask half of the questions
here — a pending trap mark with the poll already inhibited, a timer flag
standing with its enable clear, a receive interval part-elapsed.

Every synthetic program nevertheless ends at a two-byte self-branch, so a case
that runs one quantum longer than intended spins harmlessly rather than falling
into undecoded memory — and `expect.regs.pc` records where the part actually
ended, which is what catches the mistake.

## 4. The external bus

The part answers the internal RAM, the register field and the glue registers
itself. Everything else is fetched or written over the external bus, and the
harness serves it. `../harness/xbus_map.h` is the machine-readable statement of
this section.

### 4.1 What is outside

| region | reached at | served from |
|---|---|---|
| program store, 32 KiB, read-only | page 0, `0x0000`–`0x7FFF` | `prog`, or the control ROM |
| work memory, 32 KiB | page 0, `0x8000`–`0xDFFF`; page 5 on the mk1; pages 10 and 11 on the mk2 | the image of §5.1 |
| extension store, read-only | pages 1, 2, 3, 4, 8, 9, 14, 15 | `ext`, or the control ROM |
| the sound-generation block | page 0, `0xE000`–`0xE03F` (mk1) / `0xE000`–`0xE3FF` (mk2) | `snd_tape` |
| the companion processor [mk2] | page 0, `0xEC00`–`0xEFFF` | `cmp_tape` |
| the display data registers, write-only | `0xF104`, `0xF105` (mk1) / `0xE404`, `0xE405` (mk2) | — |

Everything else in page 0 above `0x8000` — the panel window, the trigger
register, the panel latch, the addresses that read `0xFF`, the internal RAM
window, the register field — is answered inside the part, and no external cycle
appears for it. Pages 6, 7, 12, 13 and the generation's dead work-memory pages
are likewise answered inside.

**A write the part discards never leaves the part.** The program store, the
extension store and the mk2's page 11 accept a write and discard it
(`../isa.md` §2.1, `../quirks.md` Q02); the part does that itself and issues no
external write cycle. The harness treats one as a protocol fault.

### 4.2 The extension store folds

The eight pages that reach the extension store show it at fixed offsets
(`../isa.md` §2.2), and the store the instrument fits is **256 KiB on the mk1
and 512 KiB on the mk2**. The offset is therefore taken modulo that size:

```
mk1:  offset AND 0x3FFFF     mk2:  offset AND 0x7FFFF
```

So on the mk1 pages 8, 9, 14 and 15 are second views of pages 4, 1, 2 and 3,
and on the mk2 they are four more distinct windows. `addr.hipage.*` and
`addr.extwin.*` record both. The store's size is a property of the instrument,
not of the part, and it is stated here because a vector cannot be executed
without it.

### 4.3 The two window tapes

A read of the sound-generation window returns the next byte of `snd_tape`; a
read of the companion window returns the next byte of `cmp_tape`. Each tape has
its own position and neither advances on a write. A tape that runs out answers
`0x00`.

This is the whole of what a design under test needs in place of the two other
parts. The tape is not a model of them: it is a transcript of what they
answered, in order, and it is valid only for the case that carries it. The
order in which the part reads is therefore part of what the case checks — see
`expect.xb`.

## 5. Every `expect` field

Provenance: **B** = a pin (the external bus, the serial line, the pacing
handshake); **S** = the state read-back port, which is side-effect free and
exists for verification.

| field | src | meaning |
|---|---|---|
| `executed` | B | number of quanta in which an instruction body executed. A quantum spent entirely in the stopped state does not count; one in which an event was accepted and the handler's first instruction ran does. |
| `state_sha256` | S+B | SHA-256 over the canonical state image of §5.1. **This is the strong check**: it covers every addressable byte, not just the ones spelled out below. |
| `regs` | S | `{"r0".."r7","pc","sr"}` as `"0xNNNN"`, and `{"cp","dp","ep","tp","br"}` as `"0xNN"`. |
| `sleep` | S | 1 if the part is in the stopped state, else 0. |
| `inhibit` | S | 1 if the next boundary poll is suppressed (`../isa.md` §6.7), else 0. |
| `exc` | S | the shared exception slot: `none`, `address`, `invalid` or `trace`. |
| `traps` | S | the pending trap-instruction marks, `"0xNNNN"`, bit *v* for vector *v*. |
| `irq` | S | the pending interrupt sources, `"0xNNNNNNNN"`, bit *s* for source *s* of `../devices.md` §8.1. |
| `field` | S | the whole 128-byte register field as **stored bytes**, as one hex string. §5.2. |
| `timers` | S | the 56 bytes of the four timers, as one hex string. §5.1. |
| `devtail` | S | the 20 bytes of everything else the device layer holds. §5.1. |
| `ram` | S | `{"0xNNNN": "0xVV"}` for every non-zero byte of the 1 KiB internal RAM. **An offset the object does not name must read `0x00`** — the map is exhaustive, not a sample. |
| `ram_n` | S | replaces `ram` when more than 64 bytes are non-zero: the count alone. |
| `work` | B | the same, for the 32 KiB work memory. |
| `work_n` | B | replaces `work` the same way. |
| `xb_n` | B | the number of external cycles to the three instrument windows. |
| `xb_sha256` | B | SHA-256 over those cycles, three bytes each: kind, address, data, in order. Kinds are `0` sound read, `1` sound write, `2` companion read, `3` companion write, `4` display write. |
| `xb` | B | the same transcript run-length encoded as `[[count, kind, addr, data], ...]` with `kind` spelled `"sr"`, `"sw"`, `"cr"`, `"cw"`, `"dw"`. Present when the encoding is short enough. |
| `xb_head`, `xb_tail` | B | replace `xb` when it is not: the first and last sixteen runs, for legibility. The digest is the check. |
| `serial_taken` | B | the number of bytes the part took off the receive line. |
| `checkpoints` | S+B | present exactly when `checkpoint_at` is, §5.3. |

An implementation must match **all** present fields. An `expect` key a reader
does not recognise **fails the case** rather than being silently skipped: a
corpus that needs a new observable needs harness support, and quietly passing
would hide that.

Note that memory *fetch* traffic is not an observable. Nothing here counts or
orders the part's reads of the program store, the extension store or the work
memory; only the effect of the writes, through the state image. §8, gap 1.

### 5.1 The canonical state image

`state_sha256` is SHA-256 over **34032 bytes**, concatenated in this order with
no padding or separators. The same offsets index `state0` and the preload and
read-back ports.

| offset | size | contents |
|---:|---:|---|
| `0x0000` | 32768 | **work memory**, the whole 32 KiB array. Page 0 shows its first 24 KiB at `0x8000`–`0xDFFF`; the generation's high work-memory window shows all of it. |
| `0x8000` | 1024 | **internal RAM**, `[0xFB80]`…`[0xFF7F]` |
| `0x8400` | 128 | **register field**, `[0xFF80]`…`[0xFFFF]`, stored bytes (§5.2) |
| `0x8480` | 32 | **architectural state**, below |
| `0x84A0` | 4 | **pending interrupt sources**, 32-bit big-endian, bit *s* for source *s* |
| `0x84A4` | 48 | **the three free-running timers**, 16 bytes each, below |
| `0x84D4` | 8 | **the interval timer**, below |
| `0x84DC` | 20 | **the rest of the device layer**, below |

Architectural state, from `0x8480`:

| +off | contents |
|---:|---|
| 0…15 | `R0`…`R7`, each a big-endian word |
| 16, 17 | `PC` |
| 18, 19 | `SR` |
| 20…24 | `CP`, `DP`, `EP`, `TP`, `BR` |
| 25 | 1 in the stopped state |
| 26 | 1 when the next boundary poll is inhibited |
| 27 | the shared exception slot: 0 none, 1 address error, 2 invalid instruction, 3 trace |
| 28, 29 | the pending trap marks, big-endian, bit *v* for vector *v* |
| 30, 31 | reserved, zero |

Each free-running timer, from `0x84A4` + 16·(channel − 1):

| +off | contents |
|---:|---|
| 0 | `TCR` |
| 1 | `TCSR`, stored |
| 2, 3 | `FRC` |
| 4, 5 | `OCRA` |
| 6, 7 | `OCRB` |
| 8, 9 | `ICR` |
| 10 | the flag-read latch of `../devices.md` §4.5, one bit per flag in bits 7:4 |
| 11…15 | reserved, zero |

The interval timer, from `0x84D4`: `TCR`, `TCSR`, `TCORA`, `TCORB`, `TCNT`, the
flag-read latch, then two reserved bytes.

The rest of the device layer, from `0x84DC`:

| +off | contents |
|---:|---|
| 0 | the 16-bit transfer latch shared by the three free-running timers (`../quirks.md` Q27) |
| 1 | the serial receive holding byte — what a read of `RDR` returns (`../quirks.md` Q22) |
| 2 | the whole byte the last read of `SSR` latched (`../devices.md` §6.4) |
| 3 | 1 if the last read of `ADCSR` saw `ADF` set (`../devices.md` §7.2) |
| 4, 5 | quanta remaining before the serial receive interval expires; 0 when it has |
| 6, 7 | the same for the transmit interval |
| 8, 9 | quanta remaining before a conversion completes; 0 when none is in flight |
| 10, 11 | the display counter of `../devices.md` §9.4; 0 when stopped [mk1] |
| 12 | the panel latch (`../devices.md` §9.3) |
| 13 | the interrupt-line enable byte (`../devices.md` §8.7) |
| 14 | the interrupt-line trigger register |
| 15 | the level of the eight interrupt input lines, bit *n* for line *n* |
| 16…19 | reserved, zero |

The tick counter is deliberately **not** in the image. It is a function of the
quantum count — six ticks per quantum from the cold start — so recording it
would only restate what the case already says.

### 5.2 "Stored byte" is not "the byte a read returns"

`field` records what a write to each index *stored*, not what a load from it
would produce. Several registers differ:

* `P1DDR` and `P7DR` store the byte and always **read** `0xFF`
  (`../quirks.md` Q21);
* `RDR` stores where nothing reads and **reads** the received byte, which is at
  `0x84DC`+1 (`../quirks.md` Q22);
* `P9DR` **reads** a direction-dependent mix carrying the generation identity
  bit (`../devices.md` §2.3);
* the timer indices `0x10`–`0x3F` and `0x50`–`0x54` of the field are **not**
  the timers: those live at `0x84A4` and `0x84D4`, and the field bytes at those
  indices are unused storage.

A case that wants to pin what a *read* returns does what the part does: it
executes a load from that address and stores the result somewhere the image can
see it. That is why so many `field.*` cases are a write, then a load into `R0`.

### 5.3 Checkpoints

A checkpoint is a long run's replayable milestone. A directed case's entry has
exactly these keys:

```json
{"quantum":250,"executed":250,"pc":"0x0404","sr":"0x0700","r7":"0xA000",
 "sleep":0,"state_sha256":"..."}
```

A session case's entry carries two more, `cp` and `xb_n`. `quantum` matches
`checkpoint_at` entry for entry; the rest have the meanings of §5, sampled at
that instant. A run that diverges at quantum 900 fails at the first checkpoint
past it rather than only at the end, which is the difference between a
bisectable failure and a shrug.

## 6. The session anchors

The two `session.jsonl` cases run the instrument's own control program. They
carry no `prog` and no `ext`: they need the generation's two control ROMs,
which are **not** distributed with this corpus. Supply them to the harness as
flat files. Identify them by content — each case carries the two digests its
recorded values belong to, and the harness skips a case whose ROMs do not
match.

| set | file | bytes | sha256 |
|---|---|---:|---|
| `sc55-mk1` | program store | 32768 | `7e1bacd1d7c62ed66e465ba05597dcd60dfc13fc23de0287fdbce6cf906c6544` |
| `sc55-mk1` | extension store | 262144 | `effc6132d68f7e300aaef915ccdd08aba93606c22d23e580daf9ea6617913af1` |
| `sc55-mk2` | program store | 32768 | `8a1eb33c7599b746c0c50283e4349a1bb1773b5c0ec0e9661219bf6c067d2042` |
| `sc55-mk2` | extension store | 524288 | `a4c9fd821059054c7e7681d61f49ce6f42ed2fe407a7ec1ba0dfdc9722582ce0` |

If your files hash to those digests, the two session cases are runnable and
their recorded values apply to you unchanged. If they do not, you have
different revisions, and only the 4337 directed cases are meaningful — run
those and skip the rest.

A session case is an ordinary case in every respect. Two fields are extra:

* `roms` names the set above.
* `warm` is the number of quanta the emulator had already run when the case's
  start state was sampled. It is **documentation, not stimulus**. Both cases
  in this directory have `warm: 0`. They carry no `state0` at all and start
  from the part's own reset. That is itself the assertion that a design's
  reset produces the same image the emulator's did.

**Ten session runs were recorded, and two of them are in this directory.** The
two are the boots. The other eight are warm runs. Each warm run starts from a
`state0` that the emulator sampled 700 000 or 1 000 000 quanta into the control
program, and that image holds data the control program copied from its ROMs.
The eight warm runs are not included in this repository. The table below lists
all ten, because §6.1, §6.2 and `../devices.md` rest on all of them.

The four warm mk2 runs also carry a `lines` schedule: the companion
processor's interrupt-line transitions, one rise and one fall of **line 5 per
MIDI byte it has ready** (`../devices.md` §8.7). The mk1 runs carry none —
the only line that moves there is driven by the part's own display counter,
which is inside the part. The recorded schedule is machine-checked to be
**sufficient**: the emulator reproduces every one of the ten runs bit for
bit, checkpoint for checkpoint, with the sound-generation block and the
companion processor absent and nothing reaching the part but its two tapes,
its `serial` and `lines` schedules, and its own devices. That is exactly the
feed the harness gives a design under test, so nothing outside the case is
needed to pass it.

| id | warm | quanta | instructions | window cycles | what it drives |
|---|---:|---:|---:|---:|---|
| `session.boot.mk1` | 0 | 700 000 | 615 633 | 400 | power-on through the whole of initialisation, with no traffic at all. The receive enable is armed at quantum **599 785** and the receive interrupt at **601 828** |
| `session.notes.mk1` | 700 000 | 300 000 | 278 307 | 5 055 | live note traffic: a note on with status, three more in running status, a controller change, note offs by zero velocity, a program change, a pitch bend, a chord |
| `session.sysex.mk1` | 700 000 | 300 000 | 174 115 | 2 399 | a twenty-byte Roland system exclusive followed by a chord on and off |
| `session.gsreset.mk1` | 700 000 | 300 000 | 175 970 | 968 | a note, the eleven-byte general system reset exclusive, another note |
| `session.steady.mk1` | 1 000 000 | 400 000 | 277 648 | 4 166 | the instrument at its operating point: sparse traffic across four channels |
| `session.boot.mk2` | 0 | 700 000 | 181 251 | 1 400 | the same boot on the second generation, whose device initialisation completes by quantum **50 820** |
| `session.notes.mk2` | 700 000 | 300 000 | 234 632 | 5 090 | as `notes.mk1` |
| `session.sysex.mk2` | 700 000 | 300 000 | 137 613 | 2 580 | as `sysex.mk1` |
| `session.gsreset.mk2` | 700 000 | 300 000 | 88 847 | 1 241 | as `gsreset.mk1` |
| `session.steady.mk2` | 1 000 000 | 400 000 | 208 345 | 3 917 | as `steady.mk1` |

Together the ten execute **2 372 361 instructions** over 4 000 000 quanta and
carry 110 checkpoints. The two in this directory execute 796 884 instructions
over 1 400 000 quanta and carry 26 checkpoints.

The session runs are the corpus's trust argument. The directed families prove
that an implementation does the documented thing when asked a pointed question;
the sessions prove that it runs the instrument.

### 6.1 What the sessions establish about the firmware

Both control programs, run to their operating point, do this:

* **All four timers are programmed, and three of them raise interrupts.** The
  free-running channels take their compare-match-A interrupt; the interval
  timer is programmed but has no interrupt enabled and is polled.
* **The interval timer is set to an external clock selection on both
  generations** — `TCR = 0x0F` on the mk1 (both-edge) and `0x0D` on the mk2
  (rising) — which `../devices.md` §5.2 counts at ø/4 and ø/2 respectively.
* **Every priority register is written to level 7** except the interval
  timer's, which is left at 0 and therefore never accepted.
* **Both external interrupt gates are opened**: `P1CR` is written `0x68`.
* **The mk1's MIDI arrives on the serial channel** and takes `RXI`; the mk2's
  arrives across the companion window and takes `IRQ1` through interrupt input
  **line 5, and no other line ever moves on that generation** — one pulse per
  byte, carried on the warm mk2 runs' `lines` schedules. On the mk1 the
  only line that moves is **line 1**, driven by the display counter.
* **Both generations write the first two pulse-width channels** and neither
  writes the third or the watchdog.
* **The mk1 takes nine address errors during its initialisation** and none
  afterwards.

These are properties of the ten runs below rather than claims about them. The
register values behind most of the items — the four timers' control bytes, the
priority registers, `P1CR`, the pulse-width channels — sit inside the state
image that each session case's `state_sha256` covers, so an implementation that
programs a timer differently, or leaves the interval timer on an internal
divisor, fails those cases without any named field having to point at it.

### 6.2 What the sessions settled in `../devices.md`

`../devices.md` §12.8 warned that several of that document's statements about
what the instrument reaches were qualified "on any traced path", that the trace
behind them was a boot which never got past polling the sound-generation block,
and that it was therefore a lower bound and not an upper one. These sessions do
reach the run loop, and sections 1.1, 12.2, 12.3, 12.4 and 12.8 of
`../devices.md` are written from them rather than from that shorter trace. Nothing in this
directory contradicts that document; it is the source those sections were
settled against, and §6.1 above is the list.

**Where this corpus and any prose in this bundle disagree, this corpus wins.**
That applies to every document here, not only to the one this section names.

## 7. Reproducibility

**Determinism.** Every case is a closed experiment. It begins at power-on, lays
down a literal memory image and a literal state image, applies a literal list
of stimulus at literal quantum numbers, runs a literal number of quanta, and
reads back. There is no seed, no wall-clock time, no randomness and no hidden
input: the only thing outside the file itself is the pair of control ROMs of
§6, and 4337 of the 4339 cases do not need even that.

**Self-checking fields.** `state_sha256` covers every addressable byte, so a
case cannot be passed by matching only the handful of offsets spelled out in
`ram` or `work`. `executed` fixes how many quanta actually ran an instruction,
which catches an implementation that gets the right answer by running a
different number of them. `xb_sha256` fixes the whole external-bus transcript,
in order. The sparse maps, the named registers and the checkpoint ladder are
redundant with those three and exist so that a failure is legible — if the
digest differs and every named field matches, the divergence is in a byte no
field names.

**Ordering is part of the stimulus.** A read of an instrument window consumes a
tape byte, so a run that issues its window reads in a different order is
running a different experiment.

**How to verify a case by hand.** Take a case with no `roms`. Lay its `prog`
into a zeroed 32 KiB program store and its `ext` into a zeroed extension store.
Reset the part. Lay its `state0` into the image of §5.1. Run `quanta` quanta,
applying each `serial`, `irq0`, `lines`, `reset_at` and `checkpoint_at` entry at
the quantum it names, in the order of §2. Read the 34032 bytes of §5.1 back,
hash them, and compare. Nothing else is required, and nothing in the case
depends on anything that is not written down in it.

## 8. Known coverage gaps

Stated plainly, because an implementer will otherwise assume the corpus is
tighter than it is.

1. **Per-instruction timing is not covered at all, and neither is fetch
   traffic.** Time advances one quantum per instruction whatever the
   instruction (`../isa.md` §7), and nothing here counts, orders or times the
   part's reads of the program store, the extension store or the work memory.
   An implementation that prefetches, re-fetches, or fetches wide is
   indistinguishable from one that does not. `../isa.md` §8.3 is the statement
   of record and nothing in this corpus strengthens it.

2. **The eleven published operations the part does not perform are exercised
   only as malformations.** `core.dead.*`, `core.ext.*` and `flow.dead11.*`
   record that the part consumes the bytes and continues, which is what
   `../isa.md` §8.1 says. They do not record what those operations *would* do,
   because the part does not do it.

3. **The pulse-width timers are storage only.** `field.rw.4*` writes and reads
   all nine registers and the sessions record that both control programs write
   the first two channels, but no case makes a pulse-width output do anything,
   because nothing at this level observes one. `../devices.md` §12.2 stands.

4. **The watchdog timer is storage only**, for the same reason, and neither
   control program writes it in any session. `../devices.md` §12.3 stands.

5. **The timer pins are not covered.** No case performs an input capture, and
   none makes a timer output pin do anything. The external-clock selections
   *are* covered — `timer.frt*.cks3.*` and `timer.tmr.cks5/6/7.*` record the
   observed rates on both generations, and the sessions show that the
   instrument's own interval timer runs on one — but whether those rates are
   properties of the silicon or of what the board wires to the pins is not
   established here. `../devices.md` §12.4.

6. **The mk2's serial receive path is unmeasured.** `serial.rx.*.mk2` records
   that no byte is ever delivered with the receiver armed and bytes waiting,
   which is what `../devices.md` §6.5 says; it does not establish what the
   channel would do if a byte reached it. Build one channel for both
   generations and deliver into it only on the mk1.

7. **The parallel ports are latches here, not pins.** Every port register is
   written and read back by `field.rw.*`, and the three places a port value is
   actually consumed — the two interrupt gates, the generation identity bit and
   the analog inputs — are covered. Nothing drives a value onto a port pin from
   outside, so an implementation is free to differ there.

8. **The nonmaskable source is covered only as forced state.** Nothing on the
   part raises it (`../devices.md` §8.6), so `exc.nmi.*` and `quirk.Q34` set the
   pending bit through the preload port. What would raise it on a board is out
   of scope.

9. **The data transfer controller is absent.** `field.rw.7[4-7].*` records the
   four enable registers as plain storage and no case sets one and observes a
   diversion, because the part performs none (`../devices.md` §12.1). An
   implementation that provides the four registers and nothing else passes
   every case here.

10. **Sweeps are decimated, not exhaustive.** The arithmetic grids are five by
    five edge values, the shift sweep is eight values by two carries, the
    immediate-bit sweep is three patterns per bit. There are no cross-products
    beyond the ones §1 of each family spells out. In particular the general
    format's ten effective addresses are crossed with the operation byte only
    for the move; the arithmetic, logic and unary groups are exercised at one
    or two addressing modes each.

11. **The core, flow and stack families are recorded on the mk2 in full and
    mirrored onto the mk1 every fifth case.** `../isa.md` says the CPU is
    generation-independent and the mirror is what checks it; a divergence in a
    case the mirror skips would not be caught here.

12. **The session runs are ten, not a population, and two of them are in this
    directory.** The ten cover both generations' boots, note traffic with
    running status, a system exclusive, a general system reset and a long
    steady state. Under them the mk1 executes **172** distinct first bytes and
    the mk2 **170**, out of the 249 the part decodes — so 77 and 79
    respectively are never reached. None of the seven first bytes that reach no
    instruction (`../isa.md` §4.4) is ever executed by either. A different
    message, a different front-panel action, or a fault path these scenarios do
    not enter may reach a form no case here records.

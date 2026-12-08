<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# DECISIONS.md — free choices, reconciliations and working notes

Working record for the implementation in `rtl/`. Everything here
is derived from the sealed bundle and the vector corpus; nothing else was
consulted.

Status (bundle v2, both revisions):

* **mk1** — all 1504 `vectors/` green under the default build, exit status 0.
* **mk2** — all 1797 `vectors-mk2/` green under `make MK1=0`, exit status 0.
* Both byte-identical under `WV_LATENCY` 1, 3 and 7.

All 28 files of bundle v2 verified against `HANDOFF.md` (3959321 bytes) and
both wave-image sets against their corpora's §7 before any work began.

---

## 1. `[O]` items — behaviour the bundle leaves open

The bundle marks these unresolved. Where the corpus reaches them the vectors
decided; where it does not, the choice is recorded here and is free.

### O-1 `R[0x3C]` repeated writes (`regmap.md` §2.3, `math-mixer.md` §6.3, Q57)

The two documents disagree: `math-mixer.md` §6.3 reads sub-code `0` as "hold
the field", `quirks.md` Q57 says the DC constant and the frame-doubling flag
are "only ever set". The corpus settles part of it and leaves the rest free.

Implemented decode, per write of byte `b`:

| field | rule | pinned by |
|---|---|---|
| offset | **OR-accumulated**, never cleared | `edge.mode.seq.2/3/6/7` |
| oversample | **sticky set**, never cleared | free (see below) |
| truncation mask | **re-assigned** every write | `edge.mode.seq.*` |
| dither width | re-assigned, **sub-code 0 holds** the field | free (see below) |

`edge.mode.seq.2` (`0xF9` then `0xFA`) and `.3` (the same pair reversed) both
expect the same output, and the offset that reproduces them is
`0x1100 | 0x1500 = 0x1500` — order-independent, so OR, not replace and not
sum. `edge.mode.seq.6` (`0xF1,0xF2,0xF1`) and `.7` (`0x31,0xF2`) agree.

Two parts of this are **not reachable by the corpus** and are therefore free
choices:

* **Dither width.** Every case that writes `R[0x3C]` more than once leaves the
  LFSR at its reset value of zero, which is the generator's absorbing state, so
  `LFSR & dither_mask` is identically zero and the dither field is invisible.
  Conversely every case that seeds the LFSR (`mix.dither.*`) writes `R[0x3C]`
  exactly once. Chose `math-mixer.md` §6.3's "sub-code 0 holds" reading.
* **Oversampling cleared by a later write.** No case writes `R[0x3C]` with bit
  6 set and then again with it clear. Chose Q57's sticky-set reading.

### O-2 `R[0x3D][7:6]` (`regmap.md` §2.5)

No observable effect found in the bundle. Ignored entirely; the field is stored
in `slotcfg` and read by nothing.

### O-3 Unused slot words (`regmap.md` §4.2, §4.3, `math-effects.md` §11.1)

Slot 30 `R[0x36]`, slot 31 `R[0x24]`, `R[0x1C]` and `R[0x36]` are read and
written by nothing in the device. Implemented as plain host-readable/writable
storage in the register file, which is what the `edge.rb.*` full-window
read-backs require. They take part in `state_hash` like every other word.

### O-4 Power-up state of the register files (`regmap.md` §6)

Both files are cleared to zero during the initialisation interval. This is what
the emulator is observed to do, and `port-contract.md` §2.4 requires
every host-readable register to read zero when `cmd_busy` first falls.

### O-5 Delay-memory power-up (`math-effects.md` §3.4.2)

All 16384 words are cleared to zero in the same interval. `math-effects.md`
§3.4.1 is `[P]` that they read zero before the first pass; whether the silicon
clears them or powers up indeterminate is not decidable from the host side, and
clearing is the only choice consistent with the corpus.

The initialisation interval is therefore 16384 clocks — one word per cycle,
well inside `port-contract.md` §2.3's 65536-cycle limit.

### O-6 One exponent prefetch is sometimes insufficient (`math-pitch.md` §S6.3.2)

The bundle gives the equations but no closed-form predicate for when the cached
exponent is stale across a loop reload or a ping-pong turn. Implemented exactly
as §S6.3 and §S8.1 are written, with no special case — the staleness falls out
of the equations, which is what the corpus reproduces.

### O-7 Placement of the five wave reads inside a slot (`math-pitch.md` §S7.4.2)

The count is required by the datapath; the schedule is not established. Chose:
the exponent prefetch first, then the four delta fetches in walk order. Not
observable — the corpus never presents stimulus within a tick
(`vectors/README.md` §9.1).

### O-8 Closed form for the interpolation table (`math-pitch.md` §S9.1)

None exists. Shipped as data: `INTERP_LUT` in `rtl/pcm_engine.sv`, generated
from `model/lut.py`, which is transcribed from the document's normative block
and checked against it programmatically.

### O-9 `HIADR[0]` (`math-pitch.md` §S13)

It does not reach the bank decode when `SLOTCFG[5] = 1` and no other use is
established. Implemented as a plain address bit: it participates in the 24-bit
address and therefore in the bank decode only when `SLOTCFG[5] = 0`.

---

## 1b. `[O]` items introduced by the mk2 revision

### O-10 The exact width at which the mk2 filter state wraps
(`mk2-deltas.md` §3.5 and §6, `vectors-mk2/README.md` §10 gap 1)

The mk2 carries `FLP` and `FBP` at full accumulated width instead of folding
them to 20 bits every pass. **How wide "full" is, is explicitly `[O]`**: both
documents say the same thing from opposite sides — nothing in either corpus,
and nothing any known programming of the part does, brings a filter node near
2³¹, and a 26-bit state passes every recorded case exactly as a 32-bit one
does. `mk2-deltas.md` §3.5 calls 32 bits "a recommendation, not a
measurement".

Chose **32-bit two's complement**, the recommended width, on the grounds that
it is the one that has been checked against the emulator and it costs
nothing here.

Measured, to show the choice is safely inside the pinned region rather than
merely asserted: over all 1797 mk2 cases the largest excursions this
implementation reaches are `|FLP| = 5647286` (2^22.43) and
`|FBP| = 14199472` (2^23.76) — under the ~2^24 that gap 1 names as the limit
of what the corpus pins, and about 128x below the 32-bit rail. So the corpus
genuinely cannot separate 26 bits from 32, and this design never approaches
either.

### O-11 The upper bits of a shared register word written by a non-filter path

Word indices 1 and 3 of every slot are `FBP` and `FLP` for a voice, but for
slots 28–31 the same physical words are effect-engine working registers,
mixer accumulators and truncation residues (`math-effects.md` §4.4,
`math-mixer.md` §9). On the mk2 those words are wider than the 20-bit values
the effect engine and the output stage put in them, so something has to
occupy the top 12 bits, and no document says what.

This is reachable only at `N >= 29`, where slot 28 (and above) is serviced as
an ordinary voice and its filter reads a word the effect engine wrote earlier
in the same pass (`quirks.md` Q21).

Chose **sign extension**, for consistency with `port-contract.md` §8.3's
statement that on the mk1 `dbg_state32`'s top 12 bits "are always the sign
extension of bit 19".

**Verified free.** Rebuilding the model with zero-extension instead and
replaying both corpora gives 1504/1504 and 1797/1797 unchanged, so nothing
recorded depends on it.

### O-12 `HIADR[0]` — resolved for the mk2, still open for the mk1

O-9 above recorded `HIADR[0]` as having no established use on the mk1.
`mk2-deltas.md` §4.3 resolves it for the mk2: it is the top address bit of
the 2 MiB bank-0 device, and a live control bit. It remains a don't-care on
the mk1, where the packing drops it. Both fall out of the one packing
function without a special case.

---

## 2. `[C]` items where an order had to be picked

### C-1 Order within the extra slot-time (`math-effects.md` §1.0)

Items 2, 3 and 4 share no operand, so no observation distinguishes them.
Implemented in this order, which is the order the documents list:

1. output stage (`math-mixer.md` §7) — consumes the previous scan's sum;
2. rotation counter (seeded from the modulation phase word on the first pass);
3. modulation depth pair;
4. bus-1 intake, then the swept-gain envelope, then bus-0 intake
   (this sub-order **is** fixed, by `math-mixer.md` §5.2.5 and §8.4);
5. clear `ACC_L`, `ACC_R`, `BUS0`, `BUS1`.

The intakes read the send buses before the clear, which `math-mixer.md` §5.2.3
requires (the sum consumed is the previous scan's).

### C-2 Effect-return injection versus the transaction group at the same `p`

The return is injected first, then the transaction group runs, then the voice.
`math-mixer.md` §4.3.1 fixes only "return before that slot's voice
contribution". At every position that carries a return, the node it reads was
finished at an earlier position and is not touched by that position's own
group, so the two orders are indistinguishable.

### C-3 `ENVG`'s instance index (`math-envelope.md` §1, `math-effects.md` §6.6)

The swept-gain generator runs the same recurrence as the three voice
instances, but the bundle does not say which instance index it carries. Its
gain word is not wired anywhere, so the `ENV1` overshoot substitution cannot
matter; the `ENV2` level-feedback gate could matter only while its `active`
input is low, which is the first two passes after reset, when every register it
touches is zero. Chose "neither instance 1 nor instance 2" — full level
feedback, no overshoot substitution.

### C-4 Inter-stage diffuser node

`math-effects.md` §4.4 names a register for every stage *node* but not for the
`y` handed from one diffuser stage to the next. Used `RF20[28][3]`, which is
free until `p = 7` and is where stage 4's output must land anyway
(§6.2 reads the diffuser-4 output from it). Not observable — the corpus cannot
read the file mid-pass.

---

## 3. Where the vectors overruled the prose

Both of these cost a debugging pass and are worth recording.

### V-1 The interrupt line asserts on the suppressed first pass

`math-pitch.md` §S3.4 suppresses every write-back named in that chunk on the
first service pass, and `IRQLAT` lives in the `PHASE` word. Reading that as
"no interrupt on pass 1" fails `pitch.inc.silent.*`, which expect
`irq_rises = 1`, `irq_line = 1` **and** `PHASE` with bit 14 clear.

The behaviour that reproduces them: the raise condition is evaluated and the
line, the latched slot number and the rise all happen on pass 1; only the
`IRQLAT` bit misses its write-back. From pass 2 on the line is already
asserted, so `IRQ_PENDING` blocks any further raise (Q64) and `IRQLAT` is never
set at all — which is exactly the recorded state.

### V-2 The `SUM_L`/`SUM_R` hand-off is on the voice accumulate, not the return

`math-mixer.md` §4.4.2 says the last slot's accumulation result goes to the
hold pair instead of to `ACC_L`/`ACC_R`. Applying that to the *whole* last
slot-time — including the `p = 31` effect-return injection — leaves `ACC_R`
without the chorus return and fails all 62 `mix.send.*`, 14 `mix.wet.*` and
6 `multi.wet.*` cases, while `ACC_L` (whose returns all fall at non-last
positions) matches exactly. That asymmetry is what identified it.

The behaviour that reproduces them: the return injection at `p = 31` writes
`ACC_R` itself; only the voice contribution of the last slot is redirected,
reading `ACC` and writing `SUM`. `ACC_L`/`ACC_R` therefore keep the
second-to-last partial sum, as §4.4.2 states, and the peeked values match.

This also makes `N = 32` work: slot 31's own voice write-back lands on
`RF20[31][1]`/`[3]`, which alias `ACC_L`/`ACC_R`, and the frame is already
safe in the hold pair by then (`edge.slots.1f/3f/9f/bf/ff`).

---

## 3b. The mk2 deltas, as implemented

Two changes, both gated on the elaboration-time `MK1` parameter so that one of
the two collapses away at synthesis and the mk1 build is unaffected.

**Delta 1 — filter width (`mk2-deltas.md` §3).** The register file's 20-bit
words are now carried in a 32-bit file, and one function does the whole job:

```systemverilog
function automatic logic [31:0] red32(input logic [31:0] v);
    red32 = MK1 ? {{12{v[19]}}, v[19:0]} : v;
endfunction
```

`red32` wraps every TVF operand and every TVF node. On the mk1 it is
`math-filter.md` §3's `sx20` and the datapath is exactly what it was; on the
mk2 it is the identity and the two integrators accumulate. The topology, the
shift amounts, the carry injections, the operand ages and the tap select are
one shared piece of code — which is what makes it a diff rather than a fork.

The four boundary rules of §3.3 are each one line:

* host read-back takes `[19:0]` (D1-W6);
* a host write stores `{12'd0, value}`, i.e. an unsigned word, so `0x80000` is
  `+524288` on the mk2 and `-524288` on the mk1 (D1-W4);
* the inactive-slot clear writes `32'd0`, wiping the whole width (D1-W8);
* `XIN` enters through `sx20` and the output tap leaves through `[19:0]` on
  both revisions (D1-W5, D1-W6).

**Delta 2 — bank-0 extent (`mk2-deltas.md` §4, `port-contract.md` §7.2).**
Likewise one function:

```systemverilog
function automatic logic [23:0] wv_pack(input logic [23:0] a);
    wv_pack = MK1 ? {1'b0, wv_bank(a), a[19:0]}
                  : {      wv_bank(a), a[20:0]};
endfunction
```

The bank decode itself is untouched. Offset bit 20 is `HIADR[0]` for a voice
fetch and `peek_addr[20]` for the probe port, so both paths get the delta from
one place. Banks 1 and 2 stay 1 MiB windows because the *server* drops
`offset[20]` there, exactly as §7.2 requires — the engine emits the full
21-bit offset on the mk2 and lets the server window it.

Unchanged on both: banks 3 and above are decoded to `0x00` inside the engine
without issuing a fetch. That is still what makes a `"rom": "none"` case
genuinely wave-independent (§5 below), and `mk2-deltas.md` §4.1 keeps the rule.

### Worked values checked by hand before running the corpora

`mk2-deltas.md` §3.4 and §4.4 were reproduced against the built RTL, from a
rig reconstructed independently from the documents' own description of it —
not from any corpus case:

* **§3.4 table A** (`FBP = 0x80000`, one measured pass): `FBP'`/`FLP'` of
  `0x7DFA1`/`0x01040` on the mk1 and `0x840DF`/`0xFEFC0` on the mk2, and the
  pin pair `+17039360` / `-17039360` — the exact negation the table claims.
* **§3.4 table B** (`FBP = 0x40000`, `LEV2 = 0x7F7F`): all six passes of both
  columns, including the rig detail the section warns about — slot 31's
  counter word seeded to `0x2AAA` with one pass run first, so that no pass
  inside the sequence takes the `ENVA2 = 0x0000` decrement.
* **§4.4**: all eight probe rows on both builds, including the one row that
  differs (`0x1ABCDE` reads `0x1F` aliased on the mk1 and a distinct `0xA9`
  on the mk2) and the bank-1 mirror (`0x300000` == `0x200000`).

The §3.4 arithmetic was also worked through by hand on paper for both
revisions before the rig was built, and agrees.

---

## 4. A corpus labelling defect

`pitch.bank.lo.8`, `.9`, `.c` and `.d` carry `"rom": "none"` but do read
populated wave storage. With the bank-shift strap clear the bank is
`{HIADR[1:0], SPTR[19]}`, so `HIADR` of `8`/`9`/`c`/`d` gives `HIADR[1:0]` of
`00`/`01` and selects bank 0 or bank 2 — both fitted. Their recorded `SREF` and
`NIB` are non-zero, which a genuinely wave-independent case could not produce.

Consequence: without wave images these four fail rather than being skipped
(the harness serves its built-in pattern for them). With the images supplied —
which is the stated acceptance condition — all 1504 pass. No implementation
change was warranted; the bank decode is verified by the other 28
`pitch.bank.*` cases and by `multi.bankshift.*`.

---

## 5. Implementation choices (not constrained by the bundle)

* **Register files — one array per word index.** A first version declared them
  as `rf20[0:31][0:7]` / `rf16[0:31][0:15]` and wrote several words of one
  array in a single cycle. That does not infer as RAM: synthesis reported
  discrete `rf20_reg[ch][word]` flop arrays — about 8K flops for the 20-bit
  file alone — plus large asynchronous read-mux trees, and the `MK1 = 0`
  build then failed placement inside its companion design.

  The files are now **one array per word index**: six 32-deep planes for the
  20-bit file and twelve for the 16-bit file. Each plane

  * has **exactly one write statement**, at the bottom of the sequencer,
    fed by a per-plane `(we, addr, data)` triple that the FSM sets with
    blocking assignments in the same `always_ff` — so the triples are
    intra-cycle temporaries with no cross-block ordering to depend on;
  * is **read asynchronously**, which is what forces distributed rather than
    block RAM;
  * is **never reset** — the power-on clear runs through the write ports as
    ordinary FSM cycles (one slot per cycle, every plane at once), because a
    reset on the array would push it back to flops.

  Word indices 6/7 of the 20-bit file and 12..15 of the 16-bit file have no
  host address and no use (`quirks.md` Q04), so they are not stored at all
  and read as zero.

  Two cycles had to be split to hold "one write per plane per cycle". Both
  were found empirically rather than by reading the code: `wr20`/`wr16` carry
  a `` `ifdef RF_CONFLICT_CHECK `` reporter that fires when a plane is written
  twice at different addresses in one cycle, and a build with it defined was
  run over both complete corpora until it was silent.

  * `ST_ROT` wrote 16-bit plane 10 at slot 30 (the dither LFSR) and at slot 31
    (the modulation depth pair). The rotation counter and depth pair moved to
    a new `ST_DEPTH`.
  * `ST_V_MIX` wrote 20-bit planes 1 and 3 at slot 31 (the stereo
    accumulators) and at the voice's own slot (the filter state). The
    write-back moved to a new `ST_V_WB`.

  Note that two writes to the same plane *at the same address* are fine and
  are left alone: the depth pair's two sign tests can both select the same
  register, and the blocking write-port assignment makes the second win,
  which is exactly `quirks.md` Q61's behaviour.

  `state_hash` and the debug probe read every plane combinationally and stay
  inside `` `ifndef SYNTHESIS ``, as `port-contract.md` §8.2 allows, so they
  cost no read ports in a synthesis build.

* **Strict IEEE 1800 conformance.** A synthesis tool rejected
  `rd20(i, sl)[19]` — a bit-select applied directly to a function-call
  result, which Verilator accepts and IEEE 1800 does not allow. The call
  result now goes through a variable inside `dbg_w32`. That function also
  called `rd20` from *above* its declaration, which strict declare-before-use
  rejects, so it moved below `rd20`/`rd16`.

  The whole file was then swept for the same class rather than waiting for
  the next build: selects applied to any non-variable primary (function call,
  system-function call, cast, parenthesised expression, concatenation or
  replication), subroutines used before declaration, zero-width or computed
  replication counts, unsized literals inside concatenations, non-constant
  part-select widths, `defparam`/`initial`/`fork`/`#` delays, `casex`/`casez`,
  `unique`/`priority`, bare `always @`, tri/wand/wor nets, x/z literals, and
  functions whose `case` has no `default`. The two defects on that one line
  were the only hits; both builds now lint clean at `-Wall` with only the
  documented don't-care-bit notes suppressed.

* **Register-file width.** Only `FBP` and `FLP` are carried wider than 20
  bits, and only on the mk2 (`RFW = MK1 ? 20 : 32`). The other four 20-bit
  planes are 20 bits on both generations, and the previous blanket 32-bit
  file is gone. Stored bits: **9984** under `MK1 = 1` and **10752** under
  `MK1 = 0`, against 16384 before, and now in RAM rather than flops.
* **Delay memory.** 16384x16 with a registered address, synchronous read and
  synchronous write — the block-RAM form (~8 BRAM36). A read issued in step
  *k* has its data in `dm_q` at step *k+2*; a write issued at step *k* lands at
  the edge ending step *k+1*, so each group's last write is followed by a dead
  step. Reads and writes are never issued in the same cycle, so the read/write
  collision behaviour of the inferred RAM does not matter.
* **Multipliers.** Written as inline `20 x 8` signed products rather than
  shared through one multiplier. `port-contract.md` §9 does not require
  sharing. `ST_V_INTERP` and `ST_V_FILT1`
  used to be one cone of three products plus the chained adds; they are now
  one product-and-add per FSM state (see below). Other states still issue
  several products in the same cycle where the expression needs them.
* **Interpolator and FILT1 schedule.** `port-contract.md` leaves pipeline
  depth and clk-cycles-per-tick free subject only to the §9 budget (1152 clk
  per tick at 36.864 MHz). Chose to walk `math-pitch.md` S9.2 and
  `math-filter.md` S5 one product-and-add per state:

  * `ST_V_INTERP` / `ST_V_INTERP1` / `ST_V_INTERP2` — taps 0, 1, 2. `v_y`
    holds the running `Y`; tap 0 still starts from the pre-update `SREF`
    (`v_sref0`). Truncation order is unchanged: `≫ 8`, then `≪ 1 ≫ sh`,
    then `add20(..., v ≫ 1, v[0])`.
  * `ST_V_FILT1` / `ST_V_FILT1B` / `ST_V_FILT1C` — `Phi` into `t`, `Plo`
    into `FLP'`, then `Pq` / `D` / `FDIF` / the output tap. `v_flpn` holds
    `t` then `FLP'`. Operand ages, `red32` placement and the `XIN` sx20
    reduction are unchanged.

  Four extra clk per voice slot. `cycle_count` is still `(S + 1) * 25` at
  tick end — chip-time, not FSM states. `ST_V_FILT2` (two products) is left
  as it was.
* **Cycles per tick, mk2.** Four extra clk per voice slot on top of the
  previous ~821–825 at `N = 28`, so ~933–937 at that operating point (84 %
  of the mk2 budget of ~1114 at 36.864 MHz / 24 MHz / 28 slots). The whole
  `vectors-mk2` corpus still completes inside that budget (`--max-cycles
  1114` is silent).
* **Cycles per tick.** Four extra clk per voice slot on top of the previous
  ~716–720 at `N = 24`, so ~812–816 at that operating point. The 32-slot
  `edge.slots.*` cases are the corpus outliers — they need more than 1000
  clk — but they finish inside `port-contract.md` §9's 1152 (`--max-cycles
  1152` is silent on the full mk1 corpus; 1000 is not).
* **Unpopulated banks.** `regmap.md` §2.2 makes banks 3 and above read `0x00`.
  The engine applies that decode itself and does **not** issue a fetch for
  those addresses, rather than relying on the server to return zero. This is
  what makes the 1108 `"rom": "none"` cases genuinely wave-independent: the
  harness's built-in pattern responds to every address, including unpopulated
  banks, so an engine that fetched and used the result would fail them.

---

## 6. `model/` — the Python reference model

`model/sc55.py` is a bit-exact model of the part built from the same
documents, with `model/run_vectors.py` replaying the corpus against it
(including its own copy of the harness's ROM de-permutation). It exists as a
fast, fully-observable oracle: it reaches all 1504 green and was where V-1 and
V-2 above were actually found, in seconds per iteration rather than minutes.

It is not part of the deliverable and nothing in `rtl/` depends on it, but it
is kept because it is the cheapest way to re-diagnose a future divergence.

It carries the same `MK1` parameter and reproduces **both** corpora
independently of the RTL — 1504/1504 and 1797/1797 — which is a real check on
the mk2 deltas, since the two are separate transliterations of the same
documents rather than one derived from the other.

```
python3 -m model.run_vectors --rom-dir "$ROM_DIR/mk1"
python3 -m model.run_vectors --mk2 --rom-dir "$ROM_DIR/mk2"
```

`ROM_DIR` is a placeholder for the directory that holds your ROM images, in
one subdirectory per chip. ROM images are not part of this repository.

## 7. Reproducing the result

```
make -C harness run VECTORS=../vectors DUT=../rtl/pcm_engine.sv \
     ROM_DIR="$ROM_DIR/mk1"

make -C harness MK1=0 run VECTORS=../vectors-mk2 DUT=../rtl/pcm_engine.sv \
     ROM_DIR="$ROM_DIR/mk2"
```

and each again with `WV_LATENCY=1` (or any nonzero value); the four reports
must be `pass=1504` / `pass=1797` with `fail=0 error=0 skip=0`, and each
latency run identical to its zero-latency counterpart.

---

# Part 2 — sm37450_cpu, the SC-55mkII MIDI sub-processor

Working record for `rtl/sm37450_cpu.sv`, built from the sealed `sm37450/`
bundle. All 18 files verified against `sm37450/HANDOFF.md` (615715 bytes,
nothing unlisted) and the instrument's 4096-byte control ROM against
`sm37450/vectors/README.md` §7 before any work began.

Status: **`TOTAL 700 pass, 0 fail, 0 skip, 0 error`, exit 0, at both
`PM_LATENCY=0` and `PM_LATENCY=7`, identical lines** — and, since bundle
v1.1, `make selftest` green against this design too (S-3b).

Verified against `sm37450/HANDOFF.md` v1.2: 18 files, 617459 bytes, nothing
unlisted, nothing mismatched. v1.2 is prose only — no vector file changed —
and it retags Q23 `[O]` to `[P]` (S-2) and withdraws `vectors/README.md` §9
gap 5.

The sequencer was rebuilt for throughput in S-6 (15.90 -> 5.30 clk per
service slot) and traded most of that slack back for area in S-7, where it
settled at **7.66 - 8.33 clk per slot** against a comfortable 24. Nothing
about the behaviour has moved.

## S-1. `[O]` items — what the bundle leaves open, and what was done

The bundle is explicit that its `[O]` entries are instructions, not gaps to
fill freely. Each one below says what it told me to do and what I did.

### S-O1 `BMI` (quirks.md Q25, isa.md §9.3) — the trap

Opcode `30` is on a statically reachable path in the control program and is
the one reachable opcode the bundle does not specify. The corpus never
executes it, so a green run says nothing about it.

Implemented as instructed: a 2-byte relative branch taken on `PS[N] = 1`,
writing no flag — the exact mirror of `BPL`.

**Checked rather than assumed.** Since the corpus is silent here, I built two
directed cases of my own by taking the corpus's `opcode.bpl.fall` and
`opcode.bpl.taken` programs, substituting opcode `30` for `10`, and swapping
the expected outcome because the condition inverts. Both pass against
hand-derived register, `pc`, `cyc` and `retired` values. That is not a
measurement of the part — nothing here can be — but it does confirm the
opcode is present, has the right length, branches the right way and leaves
`PS` alone.

### S-O2 Zero-page indexed wraparound (Q07)

Instructed to mask the sum to eight bits, for every zero-page indexed mode
including the stores. Done: `ea = {8'h00, opr1 + index}`, an 8-bit add that
cannot carry into `0x0100` — which under this decode is an undecoded hole, so
getting it wrong would be silent data loss rather than a crash (Q26).

### S-O3 `STX zz,Y` (Q08)

Instructed to index by `Y`. Done — opcode `96` is `M_ZPY`, consistent with
`LDX`/`STX` indexing by `Y` and `LDY`/`STY` by `X` throughout.

### S-O4 Pointer-fetch addressing (Q09, isa.md §9.1)

Instructed to implement the published behaviour for all thirteen opcodes,
none of which the instrument reaches. Done: the pointer's low byte comes from
the named address and its high byte from the address one higher;
`(zz,X)` forms its zero-page address as `(zz + X) & 0xFF`; `(zz),Y` adds `Y`
to the fetched 16-bit pointer.

One sub-choice the instruction does not settle, because it warns you off the
case rather than defining it ("do not place an indirect pointer at the last
byte of a page"): whether the `+1` wraps. Chose **wrap within the zero page**
for the zero-page pointer forms (`(zz,X)`, `(zz),Y`, `JMP (zz)`, `JSR (zz)`)
and a **full 16-bit `+1`** for `JMP (hhll)`. Unreachable either way.

### S-O5 The 66 unresolved family opcodes (isa.md §9.2)

Unlike the entries above, §9.2 does not instruct: it says the semantics are the
published ones and that an implementer following them will be correct, but that
the document has no observation of them and does not assert them. None is
reached by the control program and none appears in the corpus.

**Not implemented.** They decode to no operation and consume one byte. This
is the one place I deliberately left a gap rather than guessing, because a
wrong guess at `ADC`/`SBC` decimal behaviour or a shift's carry handling
would be worse than an honest absence — and §9.2 is explicit that the bundle
makes no claim. `BMI` is excluded from this and is implemented (S-O1), which
is exactly the distinction the bundle's front page draws.

### S-O6 `PS[D]`, `PS[B]`, `PS[T]`, `PS[V]` (isa.md §1.2, Q27)

The modes themselves are `[O]`; the reset state and `RTI`'s restoration are
`[P]`. Implemented accordingly: the four bits are carried in `PS`, cleared at
reset, restorable in full by `RTI`, and no instruction consults them. The
`T`-dependent second form of the arithmetic and transfer instructions is not
carried, which Q27 explicitly permits since `SET` is unreachable.

## S-2. The subroutine return-address convention (Q23)

**Settled, and the spec now agrees.** Bundle v1.2 retags `quirks.md` Q23 from
`[O]` to `[P]` and withdraws `vectors/README.md` §9 gap 5. This section is
kept because the reasoning is the audit record; no code changed.

### What was found, against bundle v1.0/v1.1

Q23 called the convention unresolved and directed an implementer to the
published family definition — push the address of the last operand byte, and
have `RTS` add one — on the reasoning that a matched `JSR`/`RTS` round trip
is identical either way.

The corpus says otherwise, and the vectors outrank the prose. `opcode.jsr.abs`
puts a `JSR 0xF10E` at `0xF107` and expects `ram[0x7f] = 0xF1`,
`ram[0x7e] = 0x0A` — the pushed address is `0xF10A`, the instruction *after*
the call, not `0xF109`, the last operand byte. `opcode.jsr.sp` agrees for the
special-page form, and `stack.jsr.depth` for a three-byte `JSR` at `0xF109`
expects `0xF10C`.

Implemented accordingly: `JSR` pushes `PC` as it stands after every operand
byte has been fetched, and `RTS` resumes at the popped address with no
adjustment. Q23's "whichever is chosen, the two instructions must use the
same convention" is satisfied — this is the other self-consistent pair.

### Why the round-trip argument was wrong

The premise was that nothing observes the pushed bytes. It missed that the
popped bytes **persist in RAM below the stack pointer**, and every case's
final `ram` map and `state_sha256` cover them. So the convention is visible
in the residue of any case that makes a call and returns — which is most of
them. `stack.jsr.deep` makes it vivid: six nested calls leave all six return
addresses at `[0x00]`–`[0x0A]`, every one of them a following-instruction
address.

v1.2 states this directly: an implementation following the published family
convention "passes every control-flow check and fails every post-`JSR` state
hash by one in the residue low byte." That is exactly the failure mode seen
here — the first version of this design pushed the last operand byte and
failed `opcode.jsr.abs`, `opcode.jsr.sp` and `opcode.jsr.nested` on their
`ram` maps while every `pc` matched.

The contrast the ledger draws still holds and was never ambiguous: interrupt
entry pushes the address of the instruction that would have run next, and
`RTI` pops it with no adjustment.

## S-3b. A selftest/corpus contradiction — raised, and resolved in bundle v1.1

**Resolved.** This section is kept because the reasoning is the audit record,
but the defect it describes is fixed and this implementation was not changed.

### What was found, against bundle v1.0

`harness/selftest.jsonl` was `slots: 0` with a reset vector of `0x1000`, and
its `state_sha256` was the digest of **392 zero bytes** — so it required
`PC = 0x0000` when `busy` first falls after reset, i.e. the reset vector not
yet fetched.

`vectors/reset.jsonl` required the opposite. `reset.clears_registers` pulses
reset after its last slot and reads the state with **no slot following**, and
expects `pc = 0xf100`, the vector. `reset.i_flag_clear` and
`reset.ram_survives` are the same shape. The harness calls the same
`b.reset()` in both places, so no single design could satisfy both.

Measured rather than argued. Deferring the vector fetch to the first slot:

```
selftest      1 pass, 0 fail          corpus  697 pass, 3 fail
                                      (reset.clears_registers,
                                       reset.i_flag_clear, reset.ram_survives)
```

Fetching it during the reset interval, which is what this implementation
does and what `port-contract.md` §2 item 2 describes:

```
selftest      0 pass, 1 fail          corpus  700 pass, 0 fail
```

The corpus was taken as decisive, by the bundle's own rule — `BUNDLE-README.md`,
`vectors/README.md` and `port-contract.md` §11 item 12 all say the vectors
outrank the prose — and by the stated acceptance bar, which is the 700
vectors at two fetch latencies. The v1.0 selftest's digest was the stub's
do-nothing state, and the stub of that revision never fetched a vector.

### How v1.1 resolved it

The defect was on the specification side, and the corpus-conforming choice
was the right one. Bundle v1.1 changes exactly two files and neither is the
corpus or a specification document:

| file | v1.0 | v1.1 |
|---|---:|---:|
| `harness/selftest.jsonl` | 689 B | 758 B |
| `harness/sm37450_cpu_stub.sv` | 4460 B | 5450 B |

The other sixteen files, including all eight `vectors/*.jsonl` and
`isa.md` / `quirks.md` / `port-contract.md` / `BUNDLE-README.md`, are
byte-identical to v1.0.

The selftest was re-captured from the emulator at the conforming post-reset
state — architectural registers zero, **`PC` at the reset vector** — and its
digest is now
`2579cb0a60e0dcf5240eae0b82f36e613096b8088bdf5856023198e2d7cdd841`, which is
exactly the value computed here for the 392-byte image with `PC = 0x1000`
while diagnosing the contradiction. The stub was given a reset-vector fetch
so that it still exercises the harness's PASS path.

`make -C sm37450/harness selftest DUT=../../rtl/sm37450_cpu.sv` now reports
`TOTAL 1 pass, 0 fail, 0 skip, 0 error` and exits 0 against this design,
unchanged, and the selftest still passes against the shipped stub. The
corpus is unaffected — 700 pass at both fetch latencies, exactly as before,
because not one byte of it moved.

## S-4. Implementation notes

* **One shared bus state.** Every access — instruction bytes, operands, the
  stack, vectors, the reset vector — goes through `S_BUSA`, so the
  thirteen-line decode (Q01, Q02), the undecoded-hole rule (Q26) and every
  read and write side effect exist in exactly one place. That is what makes
  the awkward cases fall out for free: a push landing in `SFR[0x1F]` (Q03), a
  bit test consuming the serial byte (Q30), an `INC` on a peripheral firing
  both halves (Q16), and the flag-clearing read of the shared window (Q15).
* **`pm_req`/`pm_addr` are registered** and never depend on `pm_ack`/`pm_data`,
  which §3.2 requires because a zero-latency server drives `pm_ack`
  combinationally from `pm_req`. The `PM_LATENCY=7` run is the check.
* **Power-on state** (§2) is established in an `initial` block, not in the
  reset branch, because reset must clear the architectural registers, the
  stopped state and `clk_count` and **nothing else** — `reset.jsonl` fails an
  implementation that clears memory.
* **The peripheral advance** is one cycle: 48 internal clocks is exactly three
  prescaler clocks (the prescaler runs at one sixteenth), and the serial
  interval counter decrements by 48, reaching zero exactly 250 slots after a
  take — 12000 internal clocks, which is what §6.2 requires and what
  `periph.rx.interval.before`/`.after` bracket at 240 and 260.
* **`req_out`** is written as the combinational function §7 defines rather
  than as something re-evaluated on writes; the two are identical because
  nothing but a write changes either source bit.

## S-6. Throughput: 15.90 -> 5.30 cycles per service slot

The integration paces the whole system behind this module and budgets about
**35 clk cycles per slot**. Measured with a `PERF_COUNT` counter in the RTL
(clk edges and retires, printed every 1000 slots; the build is
`-DPERF_COUNT`, and the counter is `ifdef`-guarded so it costs nothing
otherwise):

| workload | before | after |
|---|---:|---:|
| `session.notes`, `PM_LATENCY=0` | 15.90 | **5.30** |
| `session.notes`, `PM_LATENCY=7` | 31.83 | **21.22** |
| worst single slot, `PM_LATENCY=0` | 31 | **10** |
| all twelve sessions, `PM_LATENCY=0` | 13.5 – 16.1 | **4.75 – 5.33** |

The counter was validated against a hand-countable program before being
trusted: a `NOP`/`BRA` loop predicts 12.5 cycles per slot on the old design
by hand, and measured 12.51.

### Where the cycles went

The old sequencer spent three cycles on every program byte — one state to
set up the access, then a two-cycle bus round trip — and gave the interrupt
poll, the effective-address calculation, the peripheral advance and the
retire a cycle each of their own. A two-byte zero-page load cost 16 cycles
for two program bytes and one internal read.

Four changes, in descending order of payoff:

1. **The fetch is pipelined, one cycle per program byte.** The byte arriving
   at an edge decides the next fetch at that same edge, via `oplen()` — a
   standalone function of the raw opcode byte, so the operand count is known
   without waiting for the opcode to be registered. This is a *registered*
   decision from `pm_data`, not a combinational path from `pm_data` to
   `pm_req`, which `port-contract.md` §3.2 forbids; the `PM_LATENCY=7` run
   is what proves it.
2. **Internal accesses are combinational and happen in the cycle that needs
   them.** `int_rd()` returns the byte in the same cycle the address is
   named, so an operand read, its execute and the write-back of a
   read-modify-write are one cycle rather than four. Every side effect still
   goes through a single funnel at the bottom of the sequencer, applied
   exactly once, so Q14/Q15/Q16/Q30 are unchanged.
3. **The interrupt poll folds into the step edge** and the **peripheral
   advance folds into whichever cycle finishes the instruction**, removing
   two dedicated cycles per slot.
4. **Stack traffic is one push or pop per cycle.** The stack is always
   internal — `S` is eight bits, so `[0x0000 + S]` never leaves the decoded
   region — so `PHA`/`PLA` finish in their execute cycle and `JSR`/`RTS`/
   `RTI` need only one extra cycle each.

### The one hazard the restructure introduced

Folding the peripheral advance into the instruction's own cycle breaks the
ordering `port-contract.md` §4 requires — instruction first, then the
peripheral advance — because the instruction's register writes are
non-blocking and the advance would read the pre-instruction values. Three
corpus families caught it immediately: `periph.timer.*`, `irq.timer.*` and
`stack.into_peripherals`, the last being Q03's push that lands in the timer
control register and stops the timer.

The fix forwards the instruction's own write to the four registers the
advance reads (`SFR[0x1D]`, `SFR[0x1E]`, `SFR[0x1F]`, `SFR[0x06]`) and
carries `stopped`, `SFR[0x1C]` and the receive-full flag as blocking working
copies through the cycle in program order, written back once at the bottom.
That is also what keeps Q05's AND-then-OR ordering right when an instruction
acknowledges a request in the same slot the timer raises one.

## S-7. Area: 5.30 cycles of slack traded back

The fleet-wide squeeze reached this module last: 4,310 LUTs against a target
of 2,800, with 5.30 clk per service slot against a comfortable 24.  Six
changes, in descending order of what they removed.

### 1. One internal read port

`int_rd()` -- the thirteen-line decode, the read ports on `ram`, `shm`,
`flg` and the SFR file, and the mux that picks between them -- was a
*function called from the sequencer*, so it existed **nine times**: once for
the fetch path and once at each stack pop and operand load.  Every copy is a
separate read port on all four memories.

The cure is the shape the sibling processor's round proved: one address, one
read.  `rd_a` names the address the cycle wants -- a push, a pop, an operand,
or a byte outside the ROM -- and `rd_b` is the byte for that cycle.  Only one
of those is ever live at a time, so one address mux replaces nine decodes.
This alone took the estimate down 15%, and it is what let everything below
follow: with one address there is one region decode, so the access funnel's
`ia_shm` / `ia_sfr` / `ia_ram` are the read side's own wires, computed once.

### 2. The decode tables into a block ROM

Two wide tables over one byte -- a hundred-arm map from opcode to class and
addressing mode, and a second, independent map from opcode to operand count
(`oplen`) -- became one 256 x 21 ROM with a registered read, `rom_style =
"block"`.  The word also carries `n_opr`, `is_ptr` and `needs_ld`, which were
comparator chains over the class and mode enums.

The two tables were generated from the RTL they replace and **cross-checked
against each other**: the operand count derived from the class/mode table
matches `oplen`'s independent table for all 256 bytes, which is what says the
extraction is faithful.

The ROM read is loaded in the cycle `S_F0` takes the opcode off the bus, so
the word is valid from the next cycle -- every state that consults it.  That
costs one cycle per instruction (the new `S_F0B`), which the budget pays for
happily.  The opcode byte itself is now dead except for the three bits the
bit-addressed forms carry, so `opc` shrank to `bitn`.

### 3. One result byte

Every arm of the execute case used to build its own value and hand it to its
own destination: `reg_a`, `reg_x`, `reg_y`, `reg_s`, `reg_ps`, `reg_pc`, the
store datum.  That is a multiplexer per destination per arm.

Now each class names a **source and a function** once, in one `always_comb`
ahead of the sequencer, and `res` is the byte: the register file, the status
byte, the stack and the store path all take it, and the arms carry enables
rather than data.  The source mux has nine inputs and the function is one of
six (pass, or, and, and-not, increment, decrement); one shifter serves both
the bit-addressed forms and the flag instructions.  `a_val`, `x_val`,
`y_val`, `ps_val`, `cmp_a` and `ia_wd` all disappeared.

The status byte, the stack pointer and PC went behind the same kind of
funnel: `ps_sel` (none / whole byte / N-Z / compare), `s_sel` (none /
pre-decrement / post-increment / from the result), `pc_en` with one adder.

### 4. The flag array and the shared block behind one write port each

`flg` was read-modify-written from three places -- a host write, a host read,
and the part's own read -- and `shm` written from two.  The host window is
served only at an instruction boundary and the part's own access only inside
an instruction, so no two of them ever want the array in the same cycle: one
funnel each, and one address mux gives `shm` a single read port for both
sides.  LUTRAM units fell from 44 to 11.

### 5. A sequential peripheral tail

The advance was three chained prescaler steps in the cycle that finished the
instruction, which also forced four forwarding muxes (`eff_1d`, `eff_1e`,
`eff_1f`, `eff_06`) and three blocking working copies, because the
instruction's own writes had not landed yet.

It is now one prescaler step per cycle, taken in the two cycles of `S_TICK`
and in the retire cycle, which had nothing else to do.  One
compare-and-decrement serves all three.  Nothing needs forwarding any more:
the ordering `port-contract.md` S4 requires -- instruction first, then the
advance -- **is** the ordering of the cycles, which is also what keeps Q03's
push into the timer control register, Q05's AND-then-OR and Q22's stop
correct without a single special case.

### 6. Smaller things

* One effective-address adder.  A base, an index and one add serve every
  mode, with the zero-page forms masked to eight bits (Q07); it replaced four
  adders inside `calc_ea`, two inlined copies of it, and the pointer form's
  own adder.  This needed `b` -- the byte the current access delivers -- to
  become a real combinational signal rather than a procedural variable, since
  the address unit reads it outside the sequencer.
* The interrupt vector and request-bit tables became arithmetic.  The ten
  vectors fill 0xFFEC-0xFFFF read from the bottom up, so source *s* takes
  `0xFFE - 2s` and its partner is the same address with bit 0 set; the
  request bit walks down from bit 7 with a gap at the collision source, which
  has no bit of its own (Q17).
* `pc_op` had been written and never read since the throughput round; `tgt`,
  `took` and `is_rmw` likewise.

### What it bought

There is no Vivado in this repository, so the only area measure available
here is a **Yosys `synth_xilinx` mapping**, which reports about half the LUT
count the bench does for the same source -- it is a proxy, good for deltas
and not for absolute numbers:

| | HEAD | after | change |
|---|---:|---:|---:|
| LUT1-6 | 2,077 | 1,214 | **-42%** |
| Yosys "estimated LCs" | 1,518 | 902 | **-41%** |
| LUTRAM | 44 | 11 | -75% |
| CARRY4 | 99 | 53 | -46% |
| flip-flops | 607 | 526 | -13% |

Applied to the bench's 4,310, both proxies land near **2,520-2,560**.  That
is the estimate, not a measurement, and the bench's own number is the one
that counts.

Cycles per service slot over the twelve session anchors:

| | before | after | budget |
|---|---:|---:|---:|
| `PM_LATENCY=0`, average | 4.75 - 5.33 | **7.66 - 8.33** | 24 |
| `PM_LATENCY=0`, worst slot | 10 | **13** | |
| `PM_LATENCY=7`, average | 17.69 - 21.69 | **20.60 - 24.69** | 48 |
| `PM_LATENCY=7`, worst slot | 45 | **48** | |

`TOTAL 700 pass, 0 fail, 0 skip, 0 error` at both bus latencies, identical
lines, and `make selftest` green.

### One thing worth checking on the bench

`dbg_rdata` is inside `ifdef SYNTHESIS`, as `port-contract.md` S10 allows.
If the integration's synthesis run does not define that macro, the read-back
port adds four more variable-index read ports across `ram`, `shm`, `flg` and
the SFR file -- exactly the duplication item 1 above removed -- and the
distributed-RAM count roughly doubles.  Worth confirming the macro is set.

## S-5. Reproducing the result

```
make -C sm37450/harness selftest
make -C sm37450/harness run VECTORS=../vectors DUT=../../rtl/sm37450_cpu.sv \
     ROM="$ROM_DIR/sm/rom_sm.bin"
make -C sm37450/harness run VECTORS=../vectors DUT=../../rtl/sm37450_cpu.sv \
     ROM="$ROM_DIR/sm/rom_sm.bin" PM_LATENCY=7
```

The last two must both report `TOTAL 700 pass, 0 fail, 0 skip, 0 error` and
exit 0.

---

# Part 3 — h8532_cpu, the main processor

`rtl/h8532_cpu.sv` implements the CPU of `h8532/isa.md` together with the
on-chip device layer of `h8532/devices.md` as one module, both instrument
generations behind the `mk2` strap, per `h8532/port-contract.md`.

Status against bundle v1.1: **`TOTAL 4347 pass, 0 fail, 0 skip, 0 error`,
exit 0, at both `XB_LATENCY=0` and `XB_LATENCY=7`**, identical lines, and
`make selftest` green.  All 4337 directed cases and all ten session anchors.

Eight of the ten session anchors, the warm ones, are not included in this
repository.  `h8532/vectors/` holds 4339 cases: the 4337 directed cases and
the two boot sessions.  The sections below record runs over all 4347.

The divide is sequential since the timing report of H-6; the sequencer was
rebuilt for throughput in H-7, shared back down for area in H-8, the register
field moved behind that shared engine in H-9, and the register file, the
status register and PC put behind write funnels in H-10, where it settled at
**8.385 clk per quantum** over the ten session anchors.  Nothing about the
behaviour has moved.

## H-1. Where the corpus overruled the prose — settled, and the spec now agrees

**All six entries below were found against bundle v1.0 by running the corpus,
and bundle v1.1 revises the documents to match.  No code changed.**  The
sections are kept because the reasoning is the audit record.


- **A reset pulse does not clear the stopped state.**  `port-contract.md` §2
  item 2 and §4.1 both say it does.  `reset.sleep.{mk1,mk2}` executes `SLEEP`,
  pulses `rst_n` at quantum 3, runs to quantum 6 and expects
  `executed = 1`, `pc = 0x0400`, `sleep = 1`: the reset reloads `PC` from the
  vector and clears the registers, and the part is still stopped afterwards.
  An implementation that clears it executes `SLEEP` again and reports
  `executed = 2`, `pc = 0x0401`.  `ST_RST0` therefore leaves `stopped` alone.

- **`SCB`'s conditions.**  `isa.md` §5.8's table gives `06` the ending
  condition `Z = 1` and `07` the condition `Z = 0`; §4.3 names them `SCB/NE`
  and `SCB/EQ`, which is the other way round.  `flow.scb.*` decides for §4.3:
  **`06` falls through when `Z` is clear, `07` when `Z` is set.**

- **The mk1's display data registers are numbered against their addresses.**
  `devices.md` §9.1 calls `0xF104` display data register **1** and `0xF105`
  register **0**; the mk2's `0xE404`/`0xE405` are registers 0 and 1 in the
  usual order.  The harness derives the transcript's offset from
  `xb_addr & 1`, and `glue.write.f104.mk1` expects offset 1 for a write to
  `0xF104`.  So on the mk1 the module inverts bit 0 of the address it emits
  for a display write, and on the mk2 it does not.  Nothing else in the design
  translates an address.

- **Clearing `ADF` withdraws the `ADI` request.**  `devices.md` §7.2 and Q32
  give two clear rules and attach the request withdrawal only to the one that
  clears `ADIE`; §8.5 speaks of "the analog block's two rules".  With the
  request left standing, `session.boot.mk2` re-enters the conversion handler
  at every boundary from the first channel-7 conversion onwards (measured:
  1054 accepted `ADI` entries in 70 000 quanta where the emulator has a
  handful).  Clearing `ADF` through the read-then-write protocol therefore
  also clears source 18, and `boot.mk2` then reproduces exactly — 700 000
  quanta, 181 251 instructions, every checkpoint, `state_sha256`,
  `work_sha256`, `ram_sha256` and `xb_sha256`.

- **Clearing `ADST` aborts a conversion in flight.**  Not stated anywhere.
  `session.boot.mk1` ends with `adc_iv = 0` where a design that lets the
  interval run out reports 4; nothing else in the run differs.  The analog
  tail therefore forces the interval to zero whenever `ADST` is clear.

- **The mk2's analog channel-7 multiplexer.**  `devices.md` §7.3 gives four
  rows indexed by the panel latch's bits 3:2 — `0x2A0`, `0x000`, `0x3FF`,
  `0x000`.  `analog.mux2.mk2` writes `0x08` to `0xE401`, which is selector 2,
  and records `0x000`; `session.boot.mk2` needs `0x3FF` at selector 2 with the
  latch at `0x0B` (the first channel-7 conversion is at quantum 109 441, right
  between the checkpoints that match and the ones that do not).  The two are
  reconciled by qualifying the `0x3FF` row with the latch's low two bits:
  `0x2A0` when bits 3:2 are 0, `0x3FF` when they are 2 **and** bits 1:0 are
  non-zero, `0x000` otherwise.  Whether the qualifier is really bit 1, bit 0
  or "either" is not decidable from the corpus — the only two selector-2
  latch values it exercises are `0x08` and `0x0B`.  **[O]**


**What v1.1 changed.**  `port-contract.md` §2 and §4.1 now say the stopped
state survives a reset pulse; `isa.md` §5.8's condition table is un-swapped to
agree with §4.3 and with `flow.jsonl` (whose case notes were corrected too —
no recorded behaviour moved); `port-contract.md` §3.4 states the mk1 display
register numbering pointedly; `devices.md` §7.2 and `quirks.md` Q32 give the
`ADF` clear the request withdrawal, and add that clearing `ADST` aborts a
conversion in flight; and `devices.md` §7.3's channel-7 mux carries the
low-two-bits qualifier with the undecidable part of it marked `[O]`.

## H-2. `[O]` items and other free choices

- **Per-instruction cycle counts** (`isa.md` §8.3): every instruction costs
  one quantum and 12 time units, as §7 requires; the design's own cycle count
  per quantum is not observable and is not tuned.
- **The data transfer controller** (`isa.md` §8.6, `devices.md` §12.1): the
  four enable registers are plain storage and nothing reads them.
- **The pulse-width and watchdog registers** (`devices.md` §12.2, §12.3): plain
  storage, not written by reset, and they survive a reset pulse.
- **The mk2's serial receive path** (`devices.md` §12.6): one channel is built
  for both generations and delivery is gated on `!mk2`, as §6.5 asks.
- **Timer pins** (`devices.md` §12.4): `ICR`, `ICIE`, `ICF`, `IEDG`, `OEA`,
  `OEB`, `OLVLA`, `OLVLB` and `OS3`–`OS0` are storage; the external-clock
  selections count at ø/4 on the mk1 and ø/2 on the mk2, per generation.
- **The parallel ports** (`devices.md` §12.7): latches, with the three live
  consumers — `P1CR`'s two gates, `P9DR`'s identity bit, the analog inputs.
- **Malformed forms** consume their bytes and do nothing: operation bytes
  `0x17`, `0x1F`, `0x68`–`0x6F`, `0x00`–`0x03`, the malformed control-register
  numbers, and the `11` group's unimplemented second bytes.  The seven dead
  first bytes are **one** byte long and the dead `11 xx` forms are two —
  `core.dead.*` and `flow.dead11.*` measure both.

## H-3. Structure of the implementation

One `always_ff` and one state register.  Every multi-cycle operation is a
state with an explicit return state, so there is no recursion and no latch.

- **Every memory access is one byte at a time**, which is what the part
  itself does: `devices.md` §4.2's single 16-bit transfer latch is only
  describable that way, and the mk1 panel window's address latching (Q36)
  falls out of it for free.  A word access is two byte accesses at
  consecutive addresses, with the odd-address alignment and the address error
  of Q03 applied once, before the pair.  H-7 has the engine that runs them.
- **Internal RAM** is a 1024 x 8 array with a synchronous read, so it infers
  as block RAM; the read costs the bus engine one wait cycle (H-7).  The
  verification read-back port reads it asynchronously inside the
  SYNTHESIS guard.
- **The register field** is 128 bytes of flops with a combinational read mux.
  That is the largest single register cost in the module (about 1 K FF plus
  the mux) and the obvious thing to convert to distributed RAM if a synthesis
  field report asks for it; the live bits scattered through it (`SCR`, `SSR`,
  `ADCSR`, `IPRA`–`IPRD`, `P1CR`, `RAMCR`, `P9DDR`) are read in several places
  at once, which is why they are flops for now.
- **`MULXU` is one 16 x 16 -> 32 product and `DIVXU` is sequential.**  See
  H-6; the first version of this design used `/` and `%` and did not close
  timing.
- **`MOV:F`** (Q11) is implemented from the four recorded rows of
  `core.mov.f.*`: with bit 3 clear a load reads a **byte** and replaces the
  whole register with flags at word width, and a store writes a **word** with
  flags at word width; with bit 3 set a load reads a **word**, ORs it into the
  destination's cleared low half and takes byte-width flags from the datum's
  low byte, and a store writes a **byte**.
- **The boundary poll** clears the shared exception slot only when the event
  it took came *from* that slot.  `exc.entry.oddr7.*` is the case that decides
  it: a trap entry with an odd `R7` raises three address errors from its own
  pushes, and one of them **is** taken at the next boundary — so Q20's "the
  slot is emptied after the entry completes" is the address-error entry's own
  clear, deferred past its pushes, not a blanket clear.

## H-6. The divide, made multi-cycle

**A field report from the integration bench.**  At 36.864 MHz (27.127 ns)
synthesis for the Spartan-7 `xc7s50` closed every path in the module but one:
register file to register file through the 32/16 unsigned divide, **189 logic
levels, 152 carry stages, 47.6 ns over the period**.  Nothing else in the
module exceeded 9 levels.  H-3 had named this as the one place where
correctness was put ahead of implementation cost, and named the fix.

`port-contract.md` §4 is what makes the fix free: a quantum may take any
number of `clk` cycles, how many is not observable, and `busy` carries them.
Nothing in the corpus counts cycles.

**What changed.**  `ST_GEXE`'s `DIVXU` arm now settles only the zero divisor —
Q13's no-exception case, both destination registers untouched, `N=0 Z=1 V=0
C=0` — and otherwise loads the divider and hands off to two new states:

- `ST_DIV` performs one **restoring** step per cycle, 32 of them.  The step is
  `{r,q} <<= 1`, then a 17-bit compare against the divisor and, if it fits, a
  17-bit subtract with a 1 into the quotient's low bit.  The remainder is
  always strictly below the divisor, so 16 bits hold it between steps and the
  17th exists only inside the step.  The whole cone is one 17-bit carry chain
  and a mux — five `CARRY4` blocks at this technology, comfortably inside
  20 ns.
- `ST_DIVF` applies the result.  The overflow test is a bare OR of the
  quotient's high bits (`dv_q[31:8]` at byte size, `dv_q[31:16]` at word
  size), not a wide magnitude compare, so it adds no carry chain either.

One divider serves both sizes: a byte divide is the same 32-step loop with the
dividend zero-extended and the divisor in the low eight bits, and its overflow
threshold is the only difference.  The cost is **33 cycles** for a `DIVXU`,
against a worst-case quantum still well under the harness's 4096-cycle
watchdog.

**And the multiply.**  It closed already, but the byte form was written
`{24'd0, Rd[7:0]} * {24'd0, <EA>[7:0]}` — a 32 x 32 product as far as a
synthesis tool is concerned.  Both sizes now go through one 16 x 16 -> 32
product with the operands zero-extended by the size mux, so the module holds a
single DSP-shaped multiplier rather than two differently-shaped ones.

No behaviour changed: `TOTAL 4347 pass, 0 fail, 0 skip, 0 error` at both bus
latencies, unchanged, and `core.divxu.*`, `core.mulxu.*` and `quirk.Q13` are
the cases that cover it.

## H-7. Cycles per quantum: 22.8 -> 4.2

**A second field report from the integration bench.**  Timing closed, the
module was bit-exact through both instruments' acceptance gates and played at
correct pitch on silicon, but it could not hold real time: the instrument
advances the part at 2 000 000 quanta per second against a 36.864 MHz fabric
clock, a sustained budget of **18.43 clk per quantum** with bus latency
included, and a four-note chord came out at about 78% of real time.  The bench
measured 17.35 clk per quantum against 5.30 for the previous implementation of
this part.

### Measuring it

`harness/sim_main.cpp` is a bundle file, so the meter is an out-of-tree copy of
it that brackets the `step_quantum` loop with the testbench's own cycle counter
and prints, per case, `quanta`, `cycles`, the mean, the worst single quantum
and the worst 1000-quantum window.  Nothing in `rtl/` carries measurement code.
On this design's own scale the ten session anchors started at **22.815** clk
per quantum.

### Where the cycles were

Three places, and the first was most of it.

1. **Every byte cost six or seven cycles.**  A byte walked `ST_FB` ->
   `ST_ACC0` -> `ST_MEM` -> `ST_MEMW` -> `ST_ACC1` -> `ST_FB2` and back, one
   state per step, when the bus itself retires a byte per cycle.
2. **The device tail cost seven cycles** — six one-tick states and a tail
   state — in every quantum, executing or not.
3. **The decode was a chain of single-visit states**: `ST_QPOLL`, `ST_FETCH`,
   `ST_DEC`, `ST_GEAD`, `ST_GOP`, `ST_GOP2`, `ST_GIMD`, `ST_GADDR`, `ST_GEXE`,
   `ST_IEND`, each spending a cycle on one decision.

### What replaced them

- **A pipelined bus engine.**  `bus_start` issues; `bus_step` retires a byte
  and issues the next **at the same edge**, so a zero-latency server delivers
  one byte per cycle and a slow one simply stalls.  The request side is still
  a function of registered state only, as `port-contract.md` §3.2 requires:
  the next address is a registered assignment gated by `xb_ack`, not a
  combinational function of it.  Accesses the module answers itself complete
  in the same cycle; the internal RAM takes one wait cycle so that its datum
  reaches the ALU from a register rather than through a 1024:1 read mux.
- **Purpose-built wait states.**  `ST_FB0`, `ST_FEA`, `ST_FOP`, `ST_FIM`,
  `ST_GEXE` and `ST_SFX` are each both the wait for a group of bytes and the
  decode of what arrived: the edge that captures a group's last byte is the
  edge that decodes it and issues the next access.  The decode chain is gone.
  Nothing is fetched speculatively — every group's length is known from the
  byte before it — so a program byte in the register field or the glue is read
  exactly once, and no prefetch can stumble into an instrument window and
  corrupt `xb_sha256`.
- **The boundary poll folded into the cycle that accepts `step`**, which also
  issues the instruction's first fetch, or the exception entry's first push.
  `busy` is still `state != ST_IDLE` and still depends on no input.
- **The device tail is one cycle.**  All six ticks of `devices.md` §3.1 land in
  it: no counter the part offers can advance more than three times in six
  ticks, because the shortest period is two, so three chained
  compare-and-advance steps cover every prescale — about twelve levels, inside
  the bench's budget.  The serial, analog and display checks follow in the same
  edge, and the trace check of `isa.md` §6.6 rides along, which retires
  `ST_IEND` as well.

A stopped quantum is now **two cycles**; a two-byte register-operand
instruction is five; a four-byte instruction with a word memory operand is
eight.

### The result

| case | quanta | clk/quantum | worst quantum | worst 1000-quantum window |
|---|---:|---:|---:|---:|
| `session.boot.mk1`    | 700 000 | 3.930 | 41 | 7.79 |
| `session.notes.mk1`   | 300 000 | 5.805 | 41 | 6.92 |
| `session.sysex.mk1`   | 300 000 | 4.434 | 41 | 6.91 |
| `session.gsreset.mk1` | 300 000 | 4.458 | 41 | 7.08 |
| `session.steady.mk1`  | 400 000 | 4.841 | 41 | 7.00 |
| `session.boot.mk2`    | 700 000 | 3.154 | 41 | 7.79 |
| `session.notes.mk2`   | 300 000 | 5.269 | 41 | 7.01 |
| `session.sysex.mk2`   | 300 000 | 3.996 | 41 | 7.03 |
| `session.gsreset.mk2` | 300 000 | 3.343 | 41 | 6.91 |
| `session.steady.mk2`  | 400 000 | 4.245 | 41 | 7.18 |
| **all ten** | **4 000 000** | **4.196** | **41** | **7.79** |

**22.815 -> 4.196, a factor of 5.4**, against a budget of 18.43 and a target of
6.  The worst *sustained* stretch is 7.79 over any thousand quanta; the worst
single quantum is 41, which is a `DIVXU` and its 32 restoring steps (H-6) —
one instruction, not a section.

### What was watched on the timing side

The divider round's cones were not reinvented.  The three deepest paths in the
new design are the device tail's three chained counter advances (about twelve
levels), the boundary poll feeding the fetch issue (the poll and the two
candidate addresses resolve in parallel; about ten), and an external operand
byte through the ALU (`xb_rdata` is one mux away from the arithmetic rule;
about ten).  The internal RAM is deliberately **not** in the last of those:
its wait cycle is what keeps a 1024:1 read mux out of the operand-to-ALU cone,
and it costs 0.09 clk per quantum measured — 4.196 against 4.109 with the
array read combinationally.

No observable moved: `TOTAL 4347 pass, 0 fail, 0 skip, 0 error` at both bus
latencies, unchanged.  What did move was the LUT count — see H-8, which trades
most of this speed back for the area it cost.

## H-8. Area: sharing the bus engine back down

**A third field report from the integration bench.**  The throughput rebuild
of H-7 hit 4.2 clk per quantum but synthesized to **17 072 LUTs** against a
budget of roughly 6 000 — the whole design has to fit a 32 600-LUT part
alongside the sound engine and the card shell — and no longer placed.  The
sustained budget is 18 clk per quantum over any thousand, so anything under
about 12 is comfortable; 4.2 was paying for speed nobody needed.

### Where the LUTs went

H-7's engine was written as SystemVerilog **tasks and functions called from a
dozen wait states**, and a task called from an always block is inlined at
every call site.  So `bus_effects` — the whole register-field write decode,
the timers' flag-clear protocol, the serial and analog clear protocols, the
trigger and panel latches — existed **twelve times**; `bus_dat`, with the
128-entry field read multiplexer inside it, existed twelve times; and
`bus_start`, with the address decode inside it, existed twenty times.  The
device tail's three chained counter advances were a smaller second helping.

Verilator's elaborated node counts make the shape of it plain:

| node | H-7 | H-8 |
|---|---:|---:|
| `COND` | 13 216 | 652 |
| `SEL`  | 9 324 | 2 038 |
| `AND`  | 9 485 | 2 111 |
| `EQ`   | 4 073 | 307 |
| `ASSIGNDLY` | 2 446 | 1 097 |
| `ARRAYSEL` | 1 281 | 501 |

H-8's counts sit within about a third of the pre-throughput design of H-6,
which was the last build the bench was content with on area.

### What changed

- **One bus engine, one instance.**  `ST_BUS` now owns the only copy of the
  address decode, the internal read multiplexer and the internal side
  effects.  Callers write the request registers through `bus_req(addr, we,
  wdata, n, return_state)` — plain register assignments, which a synthesis
  tool turns into the multiplexers those registers need anyway — and hand
  over.  Inside `ST_BUS` a byte still retires per cycle, so the cost of
  sharing is **one issue cycle per access**, not one per byte.
- **One decode of the operation byte.**  `ST_FIM` is gone: `ST_FOP` handles
  the operation byte and, on a second visit flagged by `imm_ph`, its
  immediate, so `ea_setup` is instantiated once instead of twice.
- **One advance chain in the device tail.**  `ST_DEVT` is visited twice, three
  ticks each.  No counter can advance more than twice in three ticks, so the
  chain is **two** compare-and-advance stages rather than three, and it is
  built once rather than once per phase.
- Two states that did nothing but wait a cycle — `ST_WB` and `ST_XJMP` — were
  folded into their successors, which is free in both area and cycles.

### The result

| case | quanta | clk/quantum | worst quantum | worst 1000-quantum window |
|---|---:|---:|---:|---:|
| `session.boot.mk1`    | 700 000 |  7.745 | 47 | 15.36 |
| `session.notes.mk1`   | 300 000 | 11.756 | 47 | 13.65 |
| `session.sysex.mk1`   | 300 000 |  8.509 | 47 | 13.69 |
| `session.gsreset.mk1` | 300 000 |  8.499 | 49 | 13.67 |
| `session.steady.mk1`  | 400 000 |  9.497 | 47 | 13.66 |
| `session.boot.mk2`    | 700 000 |  5.533 | 47 | 15.45 |
| `session.notes.mk2`   | 300 000 | 10.521 | 49 | 13.68 |
| `session.sysex.mk2`   | 300 000 |  7.498 | 49 | 13.96 |
| `session.gsreset.mk2` | 300 000 |  5.957 | 49 | 13.83 |
| `session.steady.mk2`  | 400 000 |  8.077 | 49 | 13.74 |
| **all ten** | **4 000 000** | **8.037** | **49** | **15.45** |

**8.037 clk per quantum** against a target of 10, and **15.45** over the worst
thousand quanta against a sustained budget of 18.

### Timing

Every cone got *shorter*, not longer.  The device tail is two chained
advances instead of three (about nine levels).  The boundary poll no longer
feeds a bus issue in the same edge, because `bus_req` only writes registers.
And the operand now reaches the ALU from `acc_rd`, a register, rather than
through the internal read multiplexer, so the arithmetic rule's cone is about
nine levels rather than the twelve of H-7.

`TOTAL 4347 pass, 0 fail, 0 skip, 0 error` at both bus latencies, unchanged.
The LUT count this left — 12 117 as placed — is H-9's subject.

## H-9. Area again: the register field into a RAM

**A fourth field report.**  H-8 placed and met timing on the first instrument
— 12 117 LUTs, WNS +2.0 ns, worst window 15.45 against 18 sustained — but the
second instrument's fabric is fuller and the design missed fitting there by
128 LUTs, with roughly 2 000 more wanted for healthy placement.  Target
≤9 000, average at or under 12 clk per quantum, cones inside the period.

### The 128-byte register field was the outlier

`fld[0:127]` was 128 bytes of flops written from **six different indices** —
`bus_effects` (three branches), the reset's field-init loop, the device tail's
five bit-writes into `SSR`, `ADCSR` and the analog result registers, and the
preload port.  Six indexed write statements into one flop array is six
7-to-128 address decoders and, per byte, an eight-input write multiplexer;
add the 128-to-1 read multiplexer and it is the largest structure in the
module by a wide margin, for 128 bytes of storage most of which nothing but a
program ever touches.

It is now **one array behind one write port**:

- Every would-be writer instead sets three combinational temporaries —
  `fw_en`, `fw_idx`, `fw_data` — and a single `fld[fw_idx] <= fw_data;` at the
  bottom of the sequencer performs the write.  The array has exactly one write
  statement and one read, so it maps to a small distributed RAM.
- The bytes the devices consult **outside** a field access are mirrored into
  registers beside it, updated by the same write port: `SCR`'s four live bits,
  `SSR`, `ADCSR`, `IPRA`–`IPRD` for the poll's levels, `P1CR`'s two gates,
  `RAMCR`'s internal-RAM gate, `P9DDR`, and `ADDRA`–`ADDRD`.  Eighteen bytes of
  register instead of a hundred and twenty-eight.
- Three of those mirrors carry values the storage array is *not* kept current
  for, because the device tail writes them directly: `SSR`, `ADCSR` and the
  analog results.  `fld_st()` is the one place that knows it, and both the
  field read path and the verification read-back go through it.

### Three smaller shares in the same spirit

- **One address decoder.**  `ST_BUS` used to decode the next byte's address in
  the same edge that retired the current one, which meant two instances of
  `aclass` and its fifteen range compares.  The next byte now goes round
  through the issue phase instead, so the decode exists **once in the whole
  module**.  It costs one cycle per byte beyond the first in an access — and
  it also retires the internal RAM's wait cycle, because the address is now
  always a cycle old by the time the datum is wanted.
- **One bit-mask shifter.**  The six bit operations of `isa.md` §5.5 built
  `16'h0001 << bn` five times over.  The number and the mask are now formed
  once at the top of `ST_GEXE` — the immediate forms take it from the
  operation byte, the register forms from the low four bits of `Rn`.
- **`MOV:F`'s three shadow registers are gone**; direction, size and register
  number are read straight from `b0`, which is still live in the completion
  state.

### The result

| case | quanta | clk/quantum | worst quantum | worst 1000-quantum window |
|---|---:|---:|---:|---:|
| `session.boot.mk1`    | 700 000 |  8.190 | 48 | 16.36 |
| `session.notes.mk1`   | 300 000 | 12.260 | 48 | 14.43 |
| `session.sysex.mk1`   | 300 000 |  8.824 | 48 | 14.49 |
| `session.gsreset.mk1` | 300 000 |  8.825 | 50 | 14.49 |
| `session.steady.mk1`  | 400 000 |  9.858 | 48 | 14.44 |
| `session.boot.mk2`    | 700 000 |  5.692 | 48 | 16.48 |
| `session.notes.mk2`   | 300 000 | 10.966 | 50 | 14.46 |
| `session.sysex.mk2`   | 300 000 |  7.776 | 50 | 14.75 |
| `session.gsreset.mk2` | 300 000 |  6.145 | 50 | 14.62 |
| `session.steady.mk2`  | 400 000 |  8.385 | 50 | 14.51 |
| **all ten** | **4 000 000** | **8.363** | **50** | **16.48** |

8.363 against a ceiling of 12, and 16.48 over the worst thousand quanta
against 18 sustained.

### What is not measured here

There is no synthesis tool in this repository, so the LUT count is the
integration bench's to take.  What can be said from here is structural: the
field is now one write port and one read into a 128 x 8 array rather than six
decoders and a per-byte write multiplexer over 1 K of flops, and the address
decode went from two instances to one.  Verilator's elaborated node counts
barely move for either change — they count the array as an array either way —
which is exactly why they were not the guide.

Cones did not grow.  The field read is a small distributed-RAM read where it
was a 128-to-1 multiplexer; the mirrors the poll and the tail consult are
plain registers where they were taps on that array; and nothing was added to
the operand-to-ALU path.

`TOTAL 4347 pass, 0 fail, 0 skip, 0 error` at both bus latencies, unchanged.

**What the bench measured afterwards: 12 335 LUTs, against H-8's 12 117.**  So
this section's structural argument was right and its expectation was wrong —
the decoders it removed had already been shared by resource-sharing.  H-10 is
where the area actually came from, and it retires the node-count proxy.

## H-10. Write funnels for the register file, the status register and PC

**A fifth field report, with the measurement H-9 was missing.**  H-9 did not
reduce area: 12 335 LUTs against H-8's 12 117.  The field-to-RAM landed
structurally — 36 LUTRAM, about 500 fewer flops — but the six write decoders
it removed had already been shared by synthesis resource-sharing, so nothing
was recovered.  **The elaborated-node proxy of H-8 over-credits savings the
tools were already finding**, and it is retired here as a guide; the only
numbers that count are the bench's.

What the primitive mix pointed at instead was the **general register file and
the status register, written from many execute arms**.  Every `R[dn] <= ...`
sitting in its own case arm is a per-bit multiplexer tree keyed on state and
arm, and there were about thirty of them into `R` and thirty-eight into `SR`.

### The three funnels

The arms no longer write those registers.  They set combinational
temporaries, and one assignment at the bottom of the sequencer performs the
write — the shape already proved on the register field in H-9:

- **The register file.**  `rw_en`, `rw_idx`, `rw_data`, `rw_byte`, and one
  `if (rw_en) R[rw_idx] <= rw_data;` (with the byte form beside it).  Where an
  arm used to branch on size to pick between a word and a low-half write, it
  now sets `rw_byte = ~gsz` and offers one datum.
- **The status register.**  Two temporaries, `sr_en`/`sr_nxt` for the five
  places that replace `SR` wholesale — `LDC`, `ORC`, `ANDC`, the exception
  entry, `RTE`'s unmasked restore (Q06) — and `fl_en` for the thirty-two arms
  that only set condition flags.  Those arms now write `nf`, `zf`, `vf`, `cf`,
  which default at the top of the sequencer to the current `SR` bits, so an
  arm that touches two flags says two words about it and the funnel builds
  `{SR[15:4], nf, zf, vf, cf} & SRMASK` once.  Four bits of multiplexing
  across the arms instead of sixteen.
- **The program counter**, same shape: `pc_en`/`pc_nxt`, which also collapses
  the ten inlined copies of the fetch's `PC + n` into one adder.

### Multi-result instructions take the extra cycle

One funnel means one register per cycle, so the three instructions that write
two registers hand the second to `ST_RW2`, which drives the funnel again on
the following cycle: `XCH`, and the word forms of `MULXU` and `DIVXU`.  `LDM`
likewise splits its two writes — the popped word and the pop's own step of
`R7` — across two visits, one register per visit.  Together this costs
0.02 clk per quantum.

### The result

| case | quanta | clk/quantum | worst quantum | worst 1000-quantum window |
|---|---:|---:|---:|---:|
| `session.boot.mk1`    | 700 000 |  8.192 | 53 | 16.36 |
| `session.notes.mk1`   | 300 000 | 12.307 | 53 | 14.47 |
| `session.sysex.mk1`   | 300 000 |  8.855 | 53 | 14.54 |
| `session.gsreset.mk1` | 300 000 |  8.850 | 53 | 14.53 |
| `session.steady.mk1`  | 400 000 |  9.893 | 53 | 14.49 |
| `session.boot.mk2`    | 700 000 |  5.704 | 53 | 16.50 |
| `session.notes.mk2`   | 300 000 | 11.001 | 53 | 14.54 |
| `session.sysex.mk2`   | 300 000 |  7.798 | 53 | 14.80 |
| `session.gsreset.mk2` | 300 000 |  6.161 | 53 | 14.66 |
| `session.steady.mk2`  | 400 000 |  8.410 | 53 | 14.56 |
| **all ten** | **4 000 000** | **8.385** | **53** | **16.50** |

8.385 against a ceiling of 12, and 16.50 over the worst thousand quanta
against 18 sustained.

### Timing

The funnels shorten rather than lengthen.  What used to be an arm's own
sixteen-bit multiplexer tree feeding `R` or `SR` is now a four-bit flag
multiplexer or a shared datum path, and the write itself is a single indexed
assignment.  Nothing was added between the operand and the ALU.

`TOTAL 4347 pass, 0 fail, 0 skip, 0 error` at both bus latencies, unchanged.

## H-11. The decode tables into a block ROM

The sixth field report put the second instrument 83 slices short and named the
resource asymmetry: LUTs are scarce, block RAM is not.  Everything in this
section moves table-shaped combinational logic out of LUTs and into one
synchronous ROM, at no cycle cost.

**What was table-shaped.**  Three wide `casez` trees over a single byte, each
returning constants:

| where | keyed on | what it produced |
|---|---|---|
| `ST_FB0` | the first byte | the effective-address mode, how many bytes follow, and which of seven first-byte kinds it is |
| `ST_FOP` | the operation byte | the immediate length that follows it, and whether the operation reads its effective address |
| `ST_SFX` | the first byte | which of twenty short formats it is |
| `ST_GEXE` | the operation byte | which of twenty-four execute arms it is |

Four dispatches, two source bytes.  Collapsed into one 256-entry word:

```
  [3:0]   eac    effective-address mode         [13:9]  sfk   short-format class
  [5:4]   fcnt   bytes to fetch after this one  [15:14] iml   immediate length
  [8:6]   b0k    first-byte kind                [16]    rd    reads its operand
                                                [21:17] opk   execute-case arm
```

**Why it costs nothing.**  The bus engine's issue and retire phases are
separate cycles, and `bus_dat()` is already a module-level combinational
signal.  Addressing the ROM with that signal and registering its output means
the decode of the byte retiring at edge *X* is valid in cycle *X*+1 — which is
exactly the cycle `ST_FB0` or `ST_FOP` runs.  This is the same shape the
internal RAM already uses (`ir_a` combinational, `ir_q` registered), so it
introduces no new timing assumption.

`dec_q` is overwritten by every byte that retires afterwards, so the two
classes consumed later than the cycle they are produced are latched at their
producing state: `ST_FB0` latches `sfk` for `ST_SFX`, and `ST_FOP` latches
`opk` and the operand-read bit for `ST_GEXE` and for `ea_setup`'s second
visit.  `ea_setup` now takes that bit as an argument rather than decoding the
operation byte again, and `op_reads` is gone.

**The second port.**  `ST_RSTF` walks the register field one index per cycle
for 128 cycles, and `rst_writes`/`rst_value` were a 128-entry constant table
consulted once per cycle — the same shape.  Its nine bits ride in the upper
half of entries `0x00`-`0x7F`, read through the ROM's second port.  Because the
walk's next index is always `tmp16 + 1`, that port is addressed a cycle ahead
with no change to the walk itself, and no change to how many cycles reset
takes.

The array carries `(* rom_style = "block" *)`; a 256 x 31 ROM is one block RAM
in either width mode, and the bench reports half the tiles free.  If the tool
declines the attribute the fallback is distributed ROM, which is still far less
than four `casez` trees over a byte.

**Two polarity notes**, since the arm bodies no longer see their own case
labels: the control-register OR/AND pair inside `OP_ORCBIT` is `0x48`-`0x4F`
OR and `0x58`-`0x5F` AND, distinguished by `opb[4]` — OR is the *clear* bit —
and the register-supplied `BSET`/`BCLR` in the same arm splits the same way.
Both are keyed off `opb[4]` directly now.

**Result.**  `TOTAL 4347 pass, 0 fail, 0 skip, 0 error` at both bus latencies,
`make selftest` green, and the session cycle counts are identical to H-10's
cycle for cycle — 8.385 clk per quantum over the four million session quanta,
worst 1000-quantum window 16.50 against the 18 sustained budget.  Identical
cycles is the intended outcome: the ROM read rides in a cycle the fetch engine
already spends.

| session case | quanta | cpq | worst 1000-quantum window |
|---|---|---|---|
| `boot.mk1`    | 700 000 |  8.192 | 16.36 |
| `notes.mk1`   | 300 000 | 12.307 | 14.47 |
| `sysex.mk1`   | 300 000 |  8.855 | 14.54 |
| `gsreset.mk1` | 300 000 |  8.850 | 14.53 |
| `steady.mk1`  | 400 000 |  9.893 | 14.49 |
| `boot.mk2`    | 700 000 |  5.704 | 16.50 |
| `notes.mk2`   | 300 000 | 11.001 | 14.54 |
| `sysex.mk2`   | 300 000 |  7.798 | 14.80 |
| `gsreset.mk2` | 300 000 |  6.161 | 14.66 |
| `steady.mk2`  | 400 000 |  8.410 | 14.56 |
| **all ten**   | **4 000 000** | **8.385** | **16.50** |

**What was looked at and left alone.**  The interrupt controller's
source-to-vector and source-to-level maps are 21-entry, and both are consulted
inside a priority scan whose loop index is a constant per iteration, so each
inlined copy already folds to a wire or a nibble select — there is no wide
decode to move.  `panel_scan`, `ft_msk`, `it_msk` and `pagesel` are single
instances of a handful of gates each.  `aclass`, `fld_rd` and `bus_effects`
are address and state logic, not constant tables, and each already exists in
exactly one instance behind the shared bus engine.

## H-4. Reproducing the result

```
make -C h8532/harness selftest DUT=../../rtl/h8532_cpu.sv
make -C h8532/harness run VECTORS=../vectors DUT=../../rtl/h8532_cpu.sv \
     MK1_ROM1="$ROM_DIR/h8/sc55_rom1.bin" \
     MK1_ROM2="$ROM_DIR/h8/sc55_rom2.bin" \
     MK2_ROM1="$ROM_DIR/h8/rom1.bin" \
     MK2_ROM2="$ROM_DIR/h8/rom2.bin"
```

and the same with `XB_LATENCY=7`.  Both report the identical line.

## H-5. The mk2's MIDI arrival signal — raised, and resolved in bundle v1.1

**Resolved.**  Bundle v1.1 adds `devices.md` §8.7's statement of the mechanism
— on the mk2, interrupt input line 5 is pulled by the companion processor as
**one pulse, a rise then a fall, per MIDI byte the companion has ready**, at
the pace the bytes arrive — and gives the four warm mk2 session cases the
`lines` schedules that carry it.  They are applied through the `ga_*` pins
like any directed case, the expects are unchanged, and this design passes all
four with no RTL change: the strobe handling written for `irq.jsonl` and
`quirk.Q35.*` was already the whole of what was needed.  `notes.mk2`'s first
pulse is at quantum **471**, which is exactly the wake the arithmetic below
predicted.

The rest of this section is the analysis as it stood against bundle v1.0, kept
because it is the audit record.

### What was found

`session.{notes,sysex,gsreset,steady}.mk2` were the only cases failing.
All four start from a `state0` image that this design reproduces exactly:
`session.boot.mk2` runs its full 700 000 quanta bit-exact, and the SHA-256 of
`notes.mk2`'s `state0` blob **is** `boot.mk2`'s expected final
`state_sha256`.  A preload round-trip test confirms the image is restored
byte for byte.  So the four cases begin where a passing case ends, on a design
that agrees with the emulator everywhere else.

What the corpus records for them:

- Their `cmp_tape` is a transcript of four-byte groups
  `01 87 <byte> 00`, and **the third byte of each group is exactly the
  sequence of MIDI bytes the case's `serial` field presents**, in order, with
  `ff ff ff ff` groups where a poll found nothing.  For `notes.mk2` there are
  41 presented bytes, 41 data groups and one `ff` group at the point where the
  presented traffic pauses.
- `expect.serial_taken` is **0** for every mk2 session, and
  `port-contract.md` §5.2 forbids `rx_take` on the second generation, so the
  module may not consume the receive queue.
- The cases carry **no `lines` and no `irq0` stimulus**, and every mk2
  session ends with the interrupt-line level register and the trigger register
  both `0x00`.
- `vectors/README.md` §6.1 nevertheless states, of these ten runs, that "the
  mk2's [MIDI] arrives across the companion window and takes `IRQ1` through
  interrupt input **line 5**, and no other line ever moves on that
  generation."

The failure is that this design's part sleeps where the emulator's is busy.
`notes.mk2` expects `executed = 24529` of the first 25 000 quanta — 471 idle,
and the same 471 at the 50 000 and 75 000 checkpoints, so the part sleeps for
471 quanta at the start and then runs continuously.  From the `state0` image
the part is stopped (`sleep = 1`, no pending source, mask 0) and the only
device event in the first 700 quanta is free-running timer 2's compare match
A, at quantum 630 — measured, and consistent with the recorded `FRC = 0x0101`,
`OCRA = 0x0177`, `CKS = ø/32` and `devices.md` §3.2's phase rule.  A part that
first wakes at 630 cannot execute more than 24 371 of 25 000 quanta, so the
emulator is woken at quantum 472 by something this design does not raise.

Three experiments, all reverted:

1. **Analog mux.**  Reproducing `devices.md` §7.3's `0x3FF` row unqualified
   changes `boot.mk2`'s state but not its instruction count, and does not
   touch the warm cases.  (It is separately needed, and is now in — H-1.)
2. **`ADI` request withdrawal.**  Fixed `boot.mk2` completely; no effect on
   the warm cases.
3. **Interrupt line 5 driven from the receive line.**  Pulsing line 5 on the
   mk2 whenever a byte is waiting, at the 250-quantum frame interval, makes
   the part busy — `executed` 24 999 of 25 000 — but polls far too often
   (`xb_n` 10 160 against 574) because nothing consumes the queue.  Adding
   `rx_take` so the queue does advance brings the window traffic to within 3%
   (`xb_n` 556 against 574) and `executed` to 18 684, which says the *kind* of
   mechanism is right — one interrupt per presented MIDI byte — but it also
   makes `serial_taken` non-zero, which the corpus forbids.

So the mechanism that hands the mk2's control program its MIDI was one the
bundle did not describe: the tape supplies the data, but something must tell
the part a byte is there, once per byte.  The pin was there all along —
`ga_wr`/`ga_line`/`ga_st`, `port-contract.md` §6 — but no mk2 case drove it.
The work was stopped for escalation at that point rather than ground further,
and v1.1 supplies both the statement and the stimulus.  Experiment 3 above had
the shape of the answer right — one interrupt per presented MIDI byte — and
was wrong only in trying to derive the pace inside the module from a receive
line the mk2 may not consume.

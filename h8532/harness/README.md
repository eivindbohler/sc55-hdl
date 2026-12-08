<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Verification harness

A self-contained Verilator testbench for the module contract in
`../port-contract.md`. It drives every pin, serves the external bus, presents
bytes on the serial receive line, drives the two external interrupt inputs,
replays the vector corpus in `../vectors/` and reports pass or fail per case.

Everything it observes comes from the pins and from the state read-back port of
`../port-contract.md` §7. It never reaches inside the design.

| file | role |
|---|---|
| `sim_main.cpp` | the driver: pin protocol, external-bus server, serial presenter, vector reader, comparator |
| `xbus_map.h` | the external-bus map: which addresses leave the module and where each one lands. Compiled by `sim_main.cpp` and normative for `../port-contract.md` §3.1 |
| `h8532_cpu_stub.sv` | placeholder design with the right ports and handshakes, executing nothing |
| `selftest.jsonl` | the two cases a conforming design satisfies before executing anything; exercises the harness's own pass path |
| `Makefile` | build and run |

Nothing outside this directory is needed except Verilator (5.x) and a C++17
compiler. The JSON reader and the SHA-256 used for the state digest are part of
`sim_main.cpp`; there are no third-party dependencies.

## Build and run

```
make                                          # build against the stub
make run VECTORS=../vectors                   # build + replay the corpus
make run VECTORS=../vectors DUT=../../my_cpu.sv \
     MK1_ROM1=<f> MK1_ROM2=<f> MK2_ROM1=<f> MK2_ROM2=<f>
make run VECTORS=../vectors/irq.jsonl         # a single file
make run VECTORS=../vectors XB_LATENCY=7      # slow the external bus
make lint DUT=../../my_cpu.sv                 # syntax-check a design alone
make selftest                                 # the harness's own pass path
```

Variables: `DUT`, `VECTORS`, `MK1_ROM1`, `MK1_ROM2`, `MK2_ROM1`, `MK2_ROM2`,
`XB_LATENCY`, `MAX_QUANTA`, `ARGS`.

The executable can also be run directly:

```
obj_dir/Vh8532_cpu <vectors-dir-or-file>
                   [--mk1-rom1 f --mk1-rom2 f] [--mk2-rom1 f --mk2-rom2 f]
                   [--xb-latency n] [--max-quanta n]
                   [--stop-on-fail] [--allow-skip] [-v|-q]
```

Exit status:

| code | meaning |
|---|---|
| 0 | every case ran and passed |
| 1 | at least one case failed or could not be run |
| 2 | usage error, or no vectors found |
| 3 | nothing failed, but cases were skipped for want of the control ROMs |

Each case gets a **fresh design instance and its own reset**, so one failure
never contaminates the next, and every case really does start from power-on.

`--max-quanta n` skips cases longer than `n` quanta. It is a convenience for a
first bring-up run, not a way to pass: a run that skips anything exits 3.
`--allow-skip` downgrades that to 0 and should be used only when you know why.

## What the driver does per case

1. Build the external memory: the 32 KiB program store and the extension store
   from the case's `prog` and `ext`, or from the named control ROM set; the
   32 KiB work memory zeroed.
2. Hold `rst_n` low for four cycles, release it, and wait for `busy` to fall,
   bounded at 65536 cycles.
3. Lay down the case's `state0`: bytes below `0x8000` of the image into the
   harness's work memory, bytes from `0x8000` on into the design through the
   preload port.
4. Apply anything the case schedules at quantum 0.
5. Run `quanta` quanta. Each is: wait for `busy` low, assert `step` for one
   cycle, wait for `retire` (bounded at 4096 cycles), and count the quantum as
   executed if `did_exec` was high. After each quantum, apply anything the case
   schedules at that quantum number — serial bytes first, then interrupt-line
   transitions, then the sound-generation block's line, then a reset pulse,
   then a checkpoint.
6. Read the design's 1264 bytes out through the state read-back port, prepend
   the harness's 32768 bytes of work memory, hash the 34032, and compare every
   field the case's `expect` names.

Throughout, the external bus is served: when `xb_req` is high the driver
classifies `xb_addr` with `xbus_map.h`, serves the byte from the right region
either in the same cycle (the default) or after `XB_LATENCY` cycles, and
asserts `xb_ack`. Reads of the two instrument windows are answered from the
case's `snd_tape` and `cmp_tape` and appended, with every window write and every
display write, to the external-bus transcript the case's `xb_*` fields check.

**Running the corpus twice, once with `XB_LATENCY=0` and once with a nonzero
value, is the intended check that a design really tolerates bus stalls** — the
results must be identical. That is item 3 of the compliance checklist and half
of the acceptance bar.

## Vector format

One JSON object per line; blank lines and lines starting with `#` are skipped.
`../vectors/README.md` §3 is the statement of record for the schema, §5 for the
`expect` fields, and §5.1 for the state image the digest covers. The harness
consumes:

| key | type | meaning |
|---|---|---|
| `variant` | string | `mk1` or `mk2`, driven onto the `mk2` strap |
| `quanta` | integer | quanta to run |
| `prog`, `ext` | `{"0xNNNN": "<hex>"}` | the two read-only stores |
| `state0` | `{"0xNNNN": "<hex>"}` | the initial state image |
| `snd_tape`, `cmp_tape` | hex string | what the two instrument windows answer |
| `buttons` | integer | the front-panel held-key mask |
| `serial` | `[[quantum, [byte, ...]], ...]` | bytes presented on the receive line |
| `irq0` | `[[quantum, level], ...]` | the sound-generation block's line |
| `lines` | `[[quantum, line, level], ...]` | an interrupt input line transition |
| `reset_at`, `checkpoint_at` | `[quantum, ...]` | reset pulses and state samples |
| `roms`, `rom1_sha256`, `rom2_sha256` | string | the control ROM set the case needs, and the digests its recorded values belong to |
| `expect` | object | observables to compare |
| `id`, `family`, `note`, `warm` | | labels used in the report |

Unknown **top-level** keys are ignored, so a corpus may carry its own metadata.
An unknown key inside `expect` **fails the case**: a corpus that needs a new
observable needs harness support, and quietly passing would hide that.

Integers may be JSON numbers or `"0x..."` strings; both forms compare equal.

### How sparse maps are compared

`ram` and `work` are exhaustive, not samples. Every offset the object names must
match, **and every offset it does not name must read zero**. An implementation
that leaves a stray byte in the internal RAM fails even though no case mentions
that offset. When a case has too many non-zero bytes to list, it carries
`ram_n` / `work_n` instead — the count alone — and `state_sha256` is what pins
the contents.

## Interpreting failures

* `FAIL` — the design ran the protocol correctly but produced a different
  value. Every mismatching observable is listed, up to twelve, then suppressed.
  Start with `state_sha256`: if it differs and every named field matches, the
  divergence is in a byte no field names, and the sparse maps will not find it —
  bisect with the case's checkpoints instead, or with a shorter case in the same
  family.
* `ERROR` — the case could not be run to completion: malformed JSON, a
  malformed case, or a protocol fault. The protocol faults the harness detects
  are an initialisation longer than 65536 cycles, `busy` never releasing,
  `retire` not arriving inside the quantum watchdog, an external cycle at an
  address that is not outside the boundary, an external *write* to an address
  whose write the part discards, and an external read of a display data
  register. A protocol fault is a contract violation, not a numerical
  difference, and should be fixed first.
* `SKIP` — the case needs a control ROM set that was not supplied, or one whose
  content does not match the digests the case names.

The stub design produces `FAIL` for every real case, by design, so a run against
it exercises that report path before a real design is connected.
`make selftest` exercises the `PASS` path with the two cases the stub genuinely
satisfies — the power-on state on each generation — and must exit 0 against any
design that gets `../port-contract.md` §2 right.

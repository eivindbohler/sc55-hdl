<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Verification harness

A self-contained Verilator testbench for the module contract in
`../port-contract.md`. It drives every pin, serves the program-memory fetch
port, presents bytes on the serial receive line, issues host-window accesses,
replays the vector corpus in `../vectors/` and reports pass or fail per case.

Everything it observes comes from the pins and from the state read-back port of
`../port-contract.md` §10. It never reaches inside the design.

| file | role |
|---|---|
| `sim_main.cpp` | the driver: pin protocol, memory server, serial presenter, vector reader, comparator |
| `sm37450_cpu_stub.sv` | placeholder design with the right ports and handshakes, executing nothing |
| `selftest.jsonl` | one case a conforming design satisfies before executing anything; exercises the harness's own pass path |
| `Makefile` | build and run |

Nothing outside this directory is needed except Verilator (5.x) and a C++17
compiler. The JSON reader and the SHA-256 used for the state digest are part of
`sim_main.cpp`; there are no third-party dependencies.

## Build and run

```
make                                          # build against the stub
make run VECTORS=../vectors                   # build + replay the corpus
make run VECTORS=../vectors DUT=../../my_cpu.sv ROM=/path/to/control-rom
make run VECTORS=../vectors/irq.jsonl         # a single file
make run VECTORS=../vectors PM_LATENCY=7      # slow the program memory
make lint DUT=../../my_cpu.sv                 # syntax-check a design alone
make selftest                                 # the harness's own pass path
```

Variables: `DUT`, `VECTORS`, `ROM`, `PM_LATENCY`, `MAX_SLOTS`, `ARGS`.

The executable can also be run directly:

```
obj_dir/Vsm37450_cpu <vectors-dir-or-file> [--rom <control-rom>]
                     [--pm-latency n] [--max-slots n]
                     [--stop-on-fail] [--allow-skip] [-v|-q]
```

Exit status:

| code | meaning |
|---|---|
| 0 | every case ran and passed |
| 1 | at least one case failed or could not be run |
| 2 | usage error, or no vectors found |
| 3 | nothing failed, but cases were skipped for want of the control ROM |

Each case gets a **fresh design instance and its own reset**, so one failure
never contaminates the next, and every case really does start from power-on.

`--max-slots n` skips cases longer than `n` service slots. It is a convenience
for a first bring-up run, not a way to pass: a run that skips anything exits 3.
`--allow-skip` downgrades that to 0 and should be used only when you know why.

## What the driver does per case

1. Build the 4096-byte program image: from the case's `image` object for a
   `"rom": "synthetic"` case, or from `--rom` for one that needs the
   instrument's control ROM. Without `--rom` the latter are skipped.
2. Hold `rst_n` low for four cycles, release it, and wait for `busy` to fall,
   bounded at 65536 cycles.
3. Apply anything the case schedules at slot 0.
4. Run `slots` service slots. Each is: wait for `busy` low, assert `step` for
   one cycle, wait for `retire` (bounded at 4096 cycles), and count the slot as
   retired if `did_exec` was high. After each slot, apply anything the case
   schedules at that slot number — serial bytes first, then host accesses in
   order, then a reset pulse, then a checkpoint.
5. Read the 392 bytes of `../vectors/README.md` §5.1 out through the state
   read-back port, hash them, and compare every field the case's `expect`
   names.

Throughout, the program-memory port is served: when `pm_req` is high the driver
presents the addressed byte and asserts `pm_ack`, either in the same cycle (the
default) or after `PM_LATENCY` cycles. The serial line presents the next queued
byte on `rx_valid`/`rx_data` and advances on `rx_take`. `req_out` level changes
and `sw_valid` strobes are counted and logged from the end of the first reset.

**Running the corpus twice, once with `PM_LATENCY=0` and once with a nonzero
value, is the intended check that a design really tolerates fetch stalls** —
the results must be identical. That is item 3 of the compliance checklist and
half of the acceptance bar.

## Vector format

One JSON object per line; blank lines and lines starting with `#` are skipped.
`../vectors/README.md` §3 is the statement of record for the schema and §5 for
the `expect` fields. The harness consumes:

| key | type | meaning |
|---|---|---|
| `slots` | integer | service slots to run |
| `rom` | string | `"synthetic"` uses the case's own `image`; anything else needs `--rom` and the case is skipped without it |
| `image` | `{"0xNNN": "<hex>"}` | program image bytes at 12-bit offsets |
| `host` | `[[slot, [op, ...]], ...]` | `["w", addr, val]` or `["r", addr]` |
| `serial` | `[[slot, [byte, ...]], ...]` | bytes presented on the receive line |
| `reset_at` | `[slot, ...]` | slots at which `rst_n` is pulsed |
| `checkpoint_at` | `[slot, ...]` | slots at which state is sampled |
| `expect` | object | observables to compare |
| `id`, `family`, `note` | string | labels used in the report |

Unknown **top-level** keys are ignored, so a corpus may carry its own metadata.
An unknown key inside `expect` **fails the case**: a corpus that needs a new
observable needs harness support, and quietly passing would hide that.

Integers may be JSON numbers or `"0x..."` strings; both forms compare equal.

### How sparse maps are compared

`ram`, `shared`, `flags` and `sfr` are exhaustive, not samples. Every offset the
object names must match, **and every offset it does not name must read zero**.
An implementation that leaves a stray byte in the internal RAM fails even
though no case mentions that offset.

## Interpreting failures

* `FAIL` — the design ran the protocol correctly but produced a different
  value. Every mismatching observable is listed, up to twelve, then suppressed.
  Start with `state_sha256`: if it differs and every named offset matches, the
  divergence is in a byte no case names, and the sparse maps will not find it —
  bisect with `checkpoint_at` instead, or with a shorter case in the same
  family.
* `ERROR` — the case could not be run to completion: malformed JSON, a
  malformed case, or a protocol fault (initialisation longer than 65536 cycles,
  `busy` never releasing, `retire` not arriving within the slot watchdog, the
  host window never acknowledging). A protocol fault is a contract violation,
  not a numerical difference, and should be fixed first.
* `SKIP` — the case needs the control ROM and it was not supplied.

The stub design produces `FAIL` for every real case and `SKIP` for every session
case without `--rom`, by design, so a run against it exercises those report
paths before a real design is connected. `make selftest` exercises the `PASS`
path with a case the stub genuinely satisfies — the power-on state — and must
exit 0 against any design that gets `../port-contract.md` §2 right.

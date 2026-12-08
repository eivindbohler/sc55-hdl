<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Verification harness

A self-contained Verilator testbench for the module contract in
`../port-contract.md`. It drives every pin, serves the external wave fetch
port, replays the vector corpus in `../vectors/` and reports pass/fail per case.

Everything it observes comes from the pins: audio frames, and bytes the host
bus returned from a register read. It never reaches inside the device.

| file | role |
|---|---|
| `sim_main.cpp` | the driver: pin protocol, wave server, vector reader, comparator |
| `pcm_engine_stub.sv` | placeholder DUT with the right ports and handshakes, no audio |
| `Makefile` | build and run |

Nothing outside this directory is needed except Verilator (5.x) and a C++17
compiler. The JSON reader and the SHA-256 used for the audio digest are part of
`sim_main.cpp`; there are no third-party dependencies.

## Build and run

```
make                                       # build against the stub DUT
make run VECTORS=../vectors                # build + replay the corpus
make run VECTORS=../vectors DUT=../../my_engine.sv ROM_DIR=/path/to/wave-dumps
make run VECTORS=../vectors/edge.jsonl     # a single file
make lint DUT=../../my_engine.sv           # syntax-check a DUT alone
make MK1=0 run VECTORS=../vectors-mk2 ROM_DIR=/path/to/mk2-dumps   # mk2
```

Variables: `DUT`, `MK1`, `VECTORS`, `WAVE`, `ROM_DIR`, `WV_LATENCY`, `ARGS`,
`OBJDIR`.

The executable can also be run directly:

```
obj_dir/Vpcm_engine <vectors-dir-or-file> [--wave f] [--rom-dir d]
                    [--rom-layout mk1|mk2] [--wave-out f]
                    [--wv-latency n] [--max-cycles n] [--allow-skip]
                    [--stop-on-fail] [-v|-q]
```

## Generations

`pcm_engine` carries one parameter, `MK1`, and it is elaboration-time: the two
generations are two elaborations of the module, not a runtime mode. The
`MK1` make variable follows that.

| `make MK1=` | elaborates | builds into | fetch port serves | corpus |
|---|---|---|---|---|
| `1` (default) | `MK1 = 1` | `obj_dir` | mk1 layout | `../vectors` |
| `0` | `MK1 = 0` | `obj_dir/mk0` | mk2 layout | `../vectors-mk2` |

`MK1=0` adds `-GMK1=0` to the elaboration, gives the build its own object
directory (nested inside the default one, so both generations' artifacts stay
in the same place) and passes `--rom-layout mk2` to the run. The default
build's command line is byte for byte what it was before the variable existed,
so a design that only targets the mk1 sees no change at all. `make distclean`
removes both builds.

The two corpora are separate directories and are not interchangeable: a design
elaborated `MK1 = 1` will fail `../vectors-mk2` and vice versa. Point `VECTORS`
at the one that matches the build.

Exit status:

| code | meaning |
|---|---|
| 0 | every case ran and passed |
| 1 | at least one case failed or could not be run |
| 2 | usage error, or no vectors found |
| 3 | nothing failed, but cases were skipped for want of wave contents |

Each case gets its own reset, so one failure never contaminates the next.

## What the driver does per case

1. Assert reset for four cycles, release it, wait for `cmd_busy` to fall
   (bounded at 65536 cycles), and check the power-on state.
2. Apply the case's stimulus: register writes and host reads, one command per
   clock, waiting for `cmd_busy` to be low before each.
3. Issue ticks, one at a time, each waiting for `tick_done`. Every frame
   reported by `samp_n` is appended to a frame list in emission order. Stimulus
   scheduled by `at` is applied between the ticks it names.
4. Read the status register (the read that does not acknowledge the interrupt),
   then run the read-latch sequence for every word named in `peek`.
5. Compare the requested observables and print one line per mismatch.

Rising edges of `irq_line` are counted throughout, from the end of reset.

Throughout, the wave fetch port is served: when `wv_req` is high the driver
presents the addressed byte and asserts `wv_ack`, either in the same cycle (the
default) or after `--wv-latency` cycles. Running the corpus twice, once with
`WV_LATENCY=0` and once with a nonzero value, is the intended check that an
implementation really tolerates fetch stalls — the results must be identical.

## Vector format

One JSON object per line; blank lines and lines starting with `#` are skipped.
The base form is the one in `../README.md`:

```json
{"writes": [[addr, val], ...], "ticks": N, "expect": { ... }}
```

Top-level keys:

| key | type | meaning |
|---|---|---|
| `writes` | array of `[addr, val]` | stimulus applied before the ticks. A **negative value means a host read** of that address instead of a write — reads are side-effecting and are part of the stimulus |
| `ticks` | integer | total TICK commands for the case |
| `at` | array of `[tick, ops]` | stimulus applied after that many completed ticks; `ops` has the same form as `writes` |
| `peek` | `{"rdl20": [[window, index], ...], "rdl16": [...]}` | words to read back through the read latch after the ticks. `rdl20` selects 20-bit words (index 0..5), `rdl16` 16-bit words (index 0..15) |
| `expect` | object | observables to compare, see below |
| `rom` | string | wave contents this case needs; `"none"` means it never fetches. Anything else requires `--rom-dir` or `--wave`, and the case is skipped without one |
| `id` / `name` | string | label used in the report |
| `family`, `note` | string | free metadata, ignored |
| `wave_file` | string | flat wave image for this case, relative to the vector file |
| `wave` | object `{addr: byte}` | sparse wave overrides; addresses decimal or `"0x.."` |
| `wv_latency` | integer | per-case fetch latency override |
| `probe` | `[slot, index]` | selects the debug probe for `dbg_state32` / `dbg_state16` |

Unknown top-level keys are ignored, so a corpus may carry its own metadata.

Integers may be JSON numbers or `"0x..."` strings. Values compared against
signed outputs may be written as a negative number or as the unsigned 32-bit
pattern — the comparison is on the 32-bit two's complement pattern.

### `expect` keys

| key | compared against |
|---|---|
| `frames` | integer: number of frames emitted across the whole case. As an array of `[left, right]` instead: the frame stream itself |
| `audio` | array of `[left, right]`: the complete frame stream |
| `audio_tail` | array of `[left, right]`: the last N frames |
| `audio_sha256` | SHA-256 over the frames packed as little-endian signed 32-bit pairs, left then right |
| `audio_nonzero` | number of frames with either channel nonzero |
| `audio_peak` | `[max abs left, max abs right]` over the frame stream |
| `irq_line` | the interrupt level at the end of the case |
| `irq_rises` | rising edges of the interrupt line during the case |
| `reads` | array of bytes returned by the stimulus reads, in order |
| `status` | the byte from the non-acknowledging status read |
| `rdl20` / `rdl16` | object keyed `"window.index"`: values read back through the read latch, matching `peek` |
| `cycle_count`, `state_hash` | the corresponding output ports |
| `samp_l0`, `samp_r0`, `samp_l1`, `samp_r1`, `samp_n` | the frame outputs after the last tick |
| `frame_count` | number of frames emitted (alias of the integer `frames`) |
| `dbg_state32`, `dbg_state16` | the probed state words (needs `probe`) |
| `dbg_mix_l`, `dbg_mix_r`, `dbg_fx0`, `dbg_fx1` | the four accumulators |

An `expect` key the harness does not recognise fails the case rather than being
silently skipped — a corpus that needs a new observable needs harness support,
and quietly passing would hide that.

## Wave memory contents

The fetch address is a flat byte address; the image is indexed by it directly.
For the mk1 packing that means bank 0 at `0x000000`, bank 1 at `0x100000`,
bank 2 at `0x200000`, each 1 MB.

For the mk2 packing (`--rom-layout mk2`, which `MK1=0` passes for you) bank 0
is one 2 MB device at `0x000000`, bank 1 one 1 MB device at `0x200000` which —
having no connection for offset bit 20 — also answers at `0x300000`, and there
is no bank 2: `0x400000` and above read zero. `../vectors-mk2/README.md` §7 is
the statement of record for that geometry.

* `--rom-dir <dir>` reads `wave0.bin`, `wave1.bin` and `wave2.bin` from that
  directory — the dumps of the three 1 MB wave storage devices, in bank order,
  exactly as read off the devices. It undoes the board's address- and data-line
  permutation between those devices and the engine and lays the three banks out
  as above. This is the normal way to run the corpus. Under `--rom-layout mk2`
  it reads `wave0.bin` (2 MB) and `wave1.bin` (1 MB) only, de-permutes each the
  same way — the permutation acts within each 1 MB half and leaves the 2 MB
  device's own bit 20 alone — and lays them out as above.
* `--wave-out <file>` writes the assembled image, whatever produced it, and
  exits without running any vectors. Use it to check that the bytes the fetch
  port will serve are the bytes you expect at the addresses you expect.
* `--wave <file>` uses a flat image that is already in that form. Addresses
  past the end read as zero.
* With neither, the port is served from a deterministic built-in pattern, so an
  ad-hoc vector can touch wave memory without shipping an image. For a byte
  address `a`, all arithmetic modulo 2^32:

  ```
      x  = a * 2654435761
      x ^= x >> 15
      x  = x * 2246822519
      x ^= x >> 13
      byte = x & 0xFF
  ```

Per-case `wave` entries override individual addresses in every mode.

## Interpreting failures

* `FAIL` — the DUT ran the protocol correctly but produced a different value.
  Every mismatching observable is listed; frame mismatches are listed for the
  first eight and then suppressed.
* `ERROR` — the case could not be run to completion: malformed JSON, a
  malformed case, or a protocol fault (initialisation too long, `cmd_busy`
  never releasing, `tick_done` not arriving within the watchdog, `samp_n` out
  of range, nonzero `cycle_count` at power-on). A protocol fault is a contract
  violation, not a numerical difference, and should be fixed first.
* `SKIP` — the case needs wave contents that were not supplied.

The stub DUT produces a mixture of all of these by design, so a run against
it exercises every report path before a real design is connected.

<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# HANDOFF.md — bundle manifest

SC-55 main-processor behavioural specification: the processor
document, the on-chip device document, the anomaly ledger, the module
port contract, a 4339-case vector corpus and a self-contained
verification harness.
Start at `BUNDLE-README.md`.

- version: v1.3 (SPDX license headers added, sources and hardware comparison stated, no behavioral change)
- exported: 2026-12-10 (UTC)
- files: 26 (plus this manifest)
- total size: 6.03 MiB (6318230 bytes), excluding this file

Every file in this bundle, with its SHA-256. If a file is not listed
here it is not part of the bundle; if a digest does not match, the
copy has been altered.

| file | bytes | sha256 |
|---|---:|---|
| `BUNDLE-README.md` | 16064 | `7154bbebc3185b24d7726f5c0b7b94c2caddaf5c560f6995b550451126738ac7` |
| `isa.md` | 49738 | `92cc23cc7f158ad670ff9ece8c969d8cfc1c64cf5f152ba01648be50ffbe65f6` |
| `devices.md` | 72821 | `f0940dba96e1b7546b66e53f5d0664022f69e1283360ec760b91b6853f01c654` |
| `quirks.md` | 38831 | `d5d6779df67ff1147dcd648096ef6e787a4e46b51c1582a30914098faed9e1d1` |
| `port-contract.md` | 30400 | `9bc1a03db7da07e88a28ac0dcbab36bf7e1a5015be77d60bb259c8fa2a0af1dd` |
| `vectors/README.md` | 33185 | `81502defb9080418c0c4f3a62819e7bdc5aa30c79f07c52dc1fdbf3dc4fcca4e` |
| `vectors/addr.jsonl` | 186446 | `5a4ddfc875e089472f8f6b89b6773c01e523d63d30a402090348a42131a832d1` |
| `vectors/analog.jsonl` | 74058 | `4fb368ece3977d816a1e65c7d18bd6da4e0ba2287f482255226b2e11ad3a343b` |
| `vectors/core.jsonl` | 2676906 | `0e36af47236fe2d3b1006771d38aea0f3cf31b8a2cb5ed5dad9d1c6babe91611` |
| `vectors/exc.jsonl` | 309868 | `f6a84f2dda8fccebeb7f0e0be336f60ec093a33c383eaa00ee3a2b9326c50892` |
| `vectors/field.jsonl` | 428774 | `6d173f97f2636d5934b100d1142cf52e582eee94a7378948504d720a84daf517` |
| `vectors/flow.jsonl` | 270840 | `ff3689461a8da2a4d254b650c127ce9d627c724fead54c99705eebf9a1c2c22d` |
| `vectors/glue.jsonl` | 193580 | `15e0ef065483d33479b8645f512c3a1aa06cd0744c8aaf0f83b9ad4c29f397c9` |
| `vectors/irq.jsonl` | 1056744 | `b6d462b3272ac0fd838aa8a5e1f8abcaa6a570c0a023f3f271dc674abd6c639e` |
| `vectors/quirks.jsonl` | 184947 | `4cad8f65ff73bc725fe8d76965b5be6fef33f9b0126507399bd4685c07d861c3` |
| `vectors/reset.jsonl` | 22654 | `a27dd35c8f586da826b6ec8075fb6c47478bd265f76939c80cb3c6297ef55879` |
| `vectors/serial.jsonl` | 70786 | `aa289cb360fe05fb419b7f1d399599180943823a4df71d4ee8d00a1d1c5093cf` |
| `vectors/session.jsonl` | 9619 | `c1af1c8b21fa0e22b6e181e423f59cc0705f5c4f6f5a0e73d1d3b5657d4dea2e` |
| `vectors/stack.jsonl` | 68162 | `d729fa8a7b2747f03dedc0be7c430db651cbdffd2d96b16541faf8a199cde21e` |
| `vectors/timer.jsonl` | 460774 | `b84c035558af118c4fee6f2b926968f3492d356016318dad148e7fe8fce69f33` |
| `harness/README.md` | 8274 | `c603aa10e8c48311c2196a180e149cf5498591a83828a2a7705d06ee6291df8a` |
| `harness/Makefile` | 2798 | `7ce37bfe794cd68d549a6f315230e516ab941b737e4b86c3ca3e7523c576c9eb` |
| `harness/sim_main.cpp` | 40107 | `037ad06189e3687b45ec93fef7b0b6197e5e644aedbf5544b129ac00ab9c0c1d` |
| `harness/h8532_cpu_stub.sv` | 5760 | `84c6b6f2d6d4f2c53d517db8d37cc4f8bbf66e74ea397e632c162c58fb7ea82f` |
| `harness/xbus_map.h` | 3750 | `2d69c28bc1c0e452872e934d57b790d7d906c54b57890603ce72a87cba645901` |
| `harness/selftest.jsonl` | 2344 | `04a7d32777fa310c7760c3c61f1afa4627067bdcb8ef78e41e5f79d777dfbda8` |

## Acceptance

All 4339 vectors in `vectors/*.jsonl` green under `harness/` with
both generations' control ROMs supplied:

```
TOTAL 4339 pass, 0 fail, 0 skip, 0 error
```

and exit status 0 — then the identical line again from a second run
with `XB_LATENCY=7`, which is what proves the design tolerates a slow
external bus, and `make selftest` exiting 0. A run that skips the two
long cases exits 3 and is not a pass.
See `BUNDLE-README.md` and `port-contract.md` §10.

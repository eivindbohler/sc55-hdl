<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# HANDOFF.md — bundle manifest

SC-55mkII sub-MCU behavioural specification: the chip behaviour
document, the anomaly ledger, the module port contract, a 700-case
vector corpus and a self-contained verification harness.
Start at `BUNDLE-README.md`.

- version: v1.4 (SPDX license headers added, sources and hardware comparison stated, no behavioral change)
- exported: 2026-12-10 (UTC)
- files: 18 (plus this manifest)
- total size: 605.3 KiB (619805 bytes), excluding this file

Every file in this bundle, with its SHA-256. If a file is not listed
here it is not part of the bundle; if a digest does not match, the
copy has been altered.

| file | bytes | sha256 |
|---|---:|---|
| `BUNDLE-README.md` | 13270 | `77ccc939fab42d9be68b4a859e8ce14479045086550aa78d436384ba76ddc670` |
| `isa.md` | 45385 | `4b6cf651857ad2ffc079c494f633832df7ceba65a31fe4e4f01da586838a36bd` |
| `quirks.md` | 25650 | `5ffe4721cd9bf3717d9289530309c98bbbff526157ea3fda70513bd3ccda035d` |
| `port-contract.md` | 20698 | `5bc8083e373ba48df0dc320cb26ac74a1880e7a91775fe21d6c4c8e67352a84e` |
| `vectors/README.md` | 27897 | `20f1dc596e2b54f738a33cd8ad5a910cd6accc0d312edf11608fbb1c55ebea56` |
| `vectors/addr.jsonl` | 18763 | `cee4722f76b0c75706c109daada39e5ede5be652798f587ec522e3050297907a` |
| `vectors/flags.jsonl` | 41809 | `c7daaede5695ff7764d029892b57388b7c2b5fbea73b9b5aa3654c5f0468e2aa` |
| `vectors/irq.jsonl` | 33510 | `83856be3d94b45996cc0a2c3a268363834fd98c6cc8691dd137c1c2251f33f15` |
| `vectors/opcode.jsonl` | 231345 | `c351a2f2e49afdd90c9c8975e5efaa085f81631c4a825895707aa178bcca0cfc` |
| `vectors/periph.jsonl` | 39167 | `12b456c892ef799e988d831e16f9a14e1cda5e8147769893b53b4f2a795a2db0` |
| `vectors/reset.jsonl` | 2918 | `fb2d88657e6ab95d07e0406c99df6f9c80a6ed70bc43e5c3e6e6c169d4e8a62f` |
| `vectors/session.jsonl` | 64410 | `b331540ef763145b3c09d8a24f009f97c9bf0ce1acb3109074e2c5e4dd0a176c` |
| `vectors/stack.jsonl` | 5473 | `623b827d719667dea7659466d7b3f7bcfa25df6fcea567924ebd6412e31129c9` |
| `harness/README.md` | 6963 | `f7ba4df19e91fe24b498c210773c2b7de67d624ab28739506d028e8c241b50ed` |
| `harness/Makefile` | 2443 | `d616ffd25b529fdfb7a0bc4c738a2171e4152428558a6570538c86b6bc512c55` |
| `harness/sim_main.cpp` | 33811 | `5a1af7732d86192a6f637a62b0ede5f85792ad6d5320100500a0c788ce7cfd5c` |
| `harness/sm37450_cpu_stub.sv` | 5536 | `bb1d53d68650bac8e7dd100d4fe89e6bbc793be4c75ad5c8a2609a9b5ac40b43` |
| `harness/selftest.jsonl` | 757 | `bd8c69146206e95499a6b0bbed7ab21c5915c581af50d761d2027103e5f81dca` |

## Acceptance

All 700 vectors in `vectors/*.jsonl` green under `harness/` with the
instrument's 4096-byte control program supplied as `ROM=`:

```
TOTAL 700 pass, 0 fail, 0 skip, 0 error
```

and exit status 0 — then the identical line again from a second run
with `PM_LATENCY=7`, which is what proves the design tolerates a slow
program memory. A run that skips the twelve session cases exits 3 and
is not a pass.
See `BUNDLE-README.md` and `port-contract.md` §12.

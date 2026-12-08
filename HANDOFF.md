<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# HANDOFF.md — bundle manifest

SC-55 PCM / synthesis ASIC behavioural specification, bundle v3.1:
the mk1 as the baseline, plus `mk2-deltas.md` and a second corpus
for the mk2 revision.
Start at `BUNDLE-README.md`.

- version: v3.1 (SPDX license headers added, sources and hardware comparison stated, no behavioral change)
- exported: 2026-12-10 (UTC)
- files: 28 (plus this manifest)
- total size: 3.78 MiB (3963516 bytes), excluding this file

Every file in this bundle, with its SHA-256. If a file is not listed
here it is not part of the bundle; if a digest does not match, the
copy has been altered.

| file | bytes | sha256 |
|---|---:|---|
| `BUNDLE-README.md` | 15820 | `9efcb9bd497147f7cd371e85e5a945b7ba469d413863ed5d5d9729e2623fa87b` |
| `regmap.md` | 42094 | `2c6e9e18e804f0c9e8485157e24e2a50c0ea1f9cfe18f370083c42825c50841a` |
| `quirks.md` | 39958 | `9a7d21dad0aa249aa5ffeade97ac05b29a92a79df9c590f5d1b38f76b5755393` |
| `math-envelope.md` | 25612 | `4b3ee8b729eb7d3a3258820d59783024171e3003c5ab20fae2eed1a2e8313646` |
| `math-pitch.md` | 34793 | `85f76c3384a2dd3904a506be7d847d41abfe03e2fbc6ee9e3c44e4d8f29fe39c` |
| `math-filter.md` | 21153 | `5c9bcd603832bf91c7cc1c256df12851adcb4bd23a86d743f524eb9f001a767f` |
| `math-mixer.md` | 33981 | `e2556f2468326797c76df14c0e76b83e8fde3bbe9332feabc4a5e9dd3263b0bd` |
| `math-effects.md` | 48570 | `f82674a3693a90a3efb4a14dd66975f955a9866bc07d3953132993ca6e721c9d` |
| `port-contract.md` | 22663 | `4f45cf59de8ebf25fc7c33fd72f2b1fb6b1653c49993b505c8777270f17788cd` |
| `mk2-deltas.md` | 25443 | `d87ac45e945d787cd02708f2b7848631745942f1484d65d4305d3d5de8d12a31` |
| `harness/Makefile` | 3069 | `04108a27722d72fd2b7efe875551d60c459b11fe2c7a517167738e68998fae25` |
| `harness/README.md` | 10347 | `07ca712e1489c725b8c3332e6cea149aadd787d5fc59b622003f344e2b2da944` |
| `harness/pcm_engine_stub.sv` | 4781 | `c2b3f69fce67f9a2c9c5793b82b09ae3d4e2bed5255d173fcaa96c40faa98fae` |
| `harness/sim_main.cpp` | 47574 | `8c1cc18f165d42111ddaad1f01e6dc8ec46cb6be49aa968dbe261f309103b3dd` |
| `vectors/edge.jsonl` | 193677 | `611a325c1338f8f2d8787f92cd769f5f0a18885c0ce8a5adc839012efa101f74` |
| `vectors/env.jsonl` | 375452 | `c37a3641ce0d7ed1a636f33a8d77803e2451bd32a2bc52c9cc9acd3238411be2` |
| `vectors/filter.jsonl` | 214267 | `aa1221adf62471afdad9040892cb56d5f39ba6dce531dff52c1568c605c85a6a` |
| `vectors/mix.jsonl` | 318576 | `5c93633a2e3a33261a88606eb98671e3899d7e11c38823d4d26c0f499b161018` |
| `vectors/multi.jsonl` | 307683 | `82b178f3f2262920611957e73dd4719579bb63658a35ea8439e117c7e67bb5e1` |
| `vectors/pitch.jsonl` | 223362 | `70bb9e86e026356710caff3afc3d31187e94a64ad3e36dd23252b79305fe0e97` |
| `vectors/README.md` | 19810 | `58fb9ee377ad2f975fcb8e194586406f806fb49cacbab5069853d57e96225dec` |
| `vectors-mk2/edge.jsonl` | 223127 | `8056e3b61b8321a546fff199f709f3c29b6e3b7c3359a648fc65633bff6e773d` |
| `vectors-mk2/env.jsonl` | 345954 | `3a75424e3c3ef1557571022f4141d62ce3eee333679e5ac9c78da9d9db8418bb` |
| `vectors-mk2/filter.jsonl` | 320927 | `71cb4e2b7a4a08644c2f2070185169ab4c778d004f9b79f6425926b90e344f02` |
| `vectors-mk2/mix.jsonl` | 313553 | `062b25faa00a8479ad62e9a7f212225f6267f87bffe6a26edae738b8a08577b7` |
| `vectors-mk2/multi.jsonl` | 443018 | `3d59465719df6f917a1ae3920fa31bc1fcc98761725a8fd30b2d39ecd5267b45` |
| `vectors-mk2/pitch.jsonl` | 268813 | `b1a0f0531467b479ce21a0bea1f1f360b888221b8b53163221f84d404fec2c5d` |
| `vectors-mk2/README.md` | 19439 | `57402cc49f36b7057ebf66a0a3575cd6166f8af23d85d38afb61dd62e94ba229` |

## Acceptance

All 1504 vectors in `vectors/*.jsonl` green under `harness/` with
the mk1 build and its three wave-memory images supplied, AND all 1797
vectors in `vectors-mk2/*.jsonl` green under the `MK1=0` build with
its two wave-memory images supplied. Exit status 0 on both, and the
nonzero-latency re-run identical to the first on both.
See `BUNDLE-README.md`.

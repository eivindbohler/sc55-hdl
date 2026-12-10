# Contributing

Bug reports and fixes are welcome. Open an issue first for a change to a
specification or to the test vectors, so we can agree on it before you write
the code.

The RTL in this repository runs in the SC-55 and SC-55mkII personas of
[Rollin' Llama](https://github.com/eivindbohler/rollin-llama). That repository
holds the card-level tests, which run the original firmware against this RTL.

## Setup

The tests need Verilator 5, a C++17 compiler, `make` and a POSIX shell. The
recorded counts come from Verilator 5.048.

## Running the tests

```sh
tools/test.sh
```

The script runs the four test benches, each at its two bus latencies, and
prints a line for each bench with its time and its case counts. It exits with
status 1 if a bench fails. All four take about 50 seconds.
`tools/test.sh pcm-mk1 sm` runs two of them. The names are `pcm-mk1`,
`pcm-mk2`, `sm` and `h8`.

A bench without its ROM images skips the cases that need them, and must report
the pass counts in the README. A bench with its images must pass every case.
To give the images, set `ROM_DIR` to a directory in the layout of Rollin'
Llama's `roms/`:

```sh
ROM_DIR=/path/to/rollin-llama/roms tools/test.sh
```

The header of `tools/test.sh` lists the file names, and the variables that
name each image on its own. The script checks each image against the SHA-256
in the vectors READMEs and stops when one differs, because the recorded
results hold only for those dumps. Never commit a ROM image.

## Changing a specification or the vectors

The vectors are the reference. A change to the RTL that needs a change to a
vector is a change to the specification. For such a change:

- Change the specification document and the vectors in the same commit.
- Update the SHA-256 digests in the bundle's `HANDOFF.md`.
- If the number of vectors or of skipped vectors changes, update the counts in
  the README and in the `COUNTS_` lines of `tools/test.sh`.
- Say in the pull request where the new values come from, such as the
  emulator's code at a named commit, or a measurement of a chip.

## Testing in Rollin' Llama

A change to the RTL also needs the card-level tests. In a Rollin' Llama
checkout, point `SC55_RTL` at the `rtl/` directory of your sc55-hdl checkout:

```sh
SC55_RTL=/path/to/sc55-hdl/rtl tools/test.sh quick roms
```

The `roms` tier needs the ROMs of the SC-55 and the SC-55mkII. Rollin' Llama's
CONTRIBUTING.md describes the tests and the fpga build, which checks timing.

## Pull requests

- Paste the output of `tools/test.sh` into the pull request, and say which
  ROM images you ran it with.
- Say which Rollin' Llama tests you ran.
- Write commit messages in the imperative mood, with a short first line.
- New files carry the SPDX line `GPL-2.0-or-later` and a copyright line. By
  contributing, you license your change under GPL-2.0-or-later.

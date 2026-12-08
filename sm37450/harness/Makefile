# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler

# =============================================================================
# Sub-MCU verification harness
#
#   make                                    build against the stub DUT
#   make run VECTORS=../vectors             build and replay the corpus
#   make run VECTORS=../vectors DUT=../../my_cpu.sv ROM=/path/to/control-rom
#   make run VECTORS=../vectors/irq.jsonl   one file
#   make lint DUT=../../my_cpu.sv           syntax-check a DUT on its own
#
# Variables:
#   DUT          SystemVerilog file declaring module sm37450_cpu
#                (default: sm37450_cpu_stub.sv)
#   VECTORS      directory of .jsonl vector files, or a single .jsonl file
#   ROM          the instrument's control ROM image, 4096 bytes.  Cases whose
#                "rom" field is not "synthetic" are skipped without it.
#   PM_LATENCY   program-fetch acknowledge latency in clk cycles (default 0)
#   MAX_SLOTS    skip cases longer than this many service slots (default 0 =
#                no limit)
#   ARGS         extra harness arguments (-v, -q, --stop-on-fail, --allow-skip)
# =============================================================================

VERILATOR  ?= verilator
DUT        ?= sm37450_cpu_stub.sv
VECTORS    ?=
ROM        ?=
PM_LATENCY ?= 0
MAX_SLOTS  ?= 0
ARGS       ?=

OBJDIR := obj_dir
BIN    := $(OBJDIR)/Vsm37450_cpu

VFLAGS := -cc --exe --build -j 0 \
          --top-module sm37450_cpu \
          -Mdir $(OBJDIR) \
          -o Vsm37450_cpu \
          -Wall -Wno-fatal -Wno-DECLFILENAME \
          -CFLAGS "-O2 -std=c++17"

RUNARGS := $(VECTORS) --pm-latency $(PM_LATENCY) +verilator+rand+reset+0
ifneq ($(ROM),)
RUNARGS += --rom $(ROM)
endif
ifneq ($(MAX_SLOTS),0)
RUNARGS += --max-slots $(MAX_SLOTS)
endif
RUNARGS += $(ARGS)

.PHONY: all run lint selftest clean distclean

all: $(BIN)

$(BIN): $(DUT) sim_main.cpp
	$(VERILATOR) $(VFLAGS) $(DUT) sim_main.cpp

run: $(BIN)
ifeq ($(VECTORS),)
	@echo "error: set VECTORS=<dir-or-file>, e.g. make run VECTORS=../vectors" >&2
	@exit 2
endif
	./$(BIN) $(RUNARGS)

lint:
	$(VERILATOR) --lint-only --top-module sm37450_cpu -Wall $(DUT)

# The harness's own PASS path: one case that a conforming DUT satisfies
# before it has executed anything.  Must exit 0 even against the stub.
selftest: $(BIN)
	./$(BIN) selftest.jsonl +verilator+rand+reset+0

clean:
	rm -rf $(OBJDIR)

distclean: clean

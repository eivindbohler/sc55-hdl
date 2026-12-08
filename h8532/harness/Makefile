# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler

# =============================================================================
# H8/532 main-processor verification harness
#
#   make                                    build against the stub design
#   make run VECTORS=../vectors             build and replay the corpus
#   make run VECTORS=../vectors DUT=../../my_cpu.sv MK1_ROM1=... MK1_ROM2=...
#   make run VECTORS=../vectors/irq.jsonl   one file
#   make lint DUT=../../my_cpu.sv           syntax-check a design on its own
#   make selftest                           the harness's own pass path
#
# Variables:
#   DUT          SystemVerilog file declaring module h8532_cpu
#                (default: h8532_cpu_stub.sv)
#   VECTORS      directory of .jsonl vector files, or a single .jsonl file
#   MK1_ROM1/MK1_ROM2, MK2_ROM1/MK2_ROM2
#                each generation's control ROMs: the 32 KiB program store and
#                the extension store (256 KiB on the mk1, 512 KiB on the mk2).
#                Session cases are skipped without the pair they name.
#   XB_LATENCY   external-bus acknowledge latency in clk cycles (default 0)
#   MAX_QUANTA   skip cases longer than this many quanta (default 0 = no limit)
#   ARGS         extra harness arguments (-v, -q, --stop-on-fail, --allow-skip)
# =============================================================================

VERILATOR  ?= verilator
DUT        ?= h8532_cpu_stub.sv
VECTORS    ?=
MK1_ROM1   ?=
MK1_ROM2   ?=
MK2_ROM1   ?=
MK2_ROM2   ?=
XB_LATENCY ?= 0
MAX_QUANTA ?= 0
ARGS       ?=

OBJDIR := obj_dir
BIN    := $(OBJDIR)/Vh8532_cpu

VFLAGS := -cc --exe --build -j 0 \
          --top-module h8532_cpu \
          -Mdir $(OBJDIR) \
          -o Vh8532_cpu \
          -Wall -Wno-fatal -Wno-DECLFILENAME \
          -CFLAGS "-O2 -std=c++17"

RUNARGS := $(VECTORS) --xb-latency $(XB_LATENCY) +verilator+rand+reset+0
ifneq ($(MK1_ROM1),)
RUNARGS += --mk1-rom1 $(MK1_ROM1) --mk1-rom2 $(MK1_ROM2)
endif
ifneq ($(MK2_ROM1),)
RUNARGS += --mk2-rom1 $(MK2_ROM1) --mk2-rom2 $(MK2_ROM2)
endif
ifneq ($(MAX_QUANTA),0)
RUNARGS += --max-quanta $(MAX_QUANTA)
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
	$(VERILATOR) --lint-only --top-module h8532_cpu -Wall -Wno-DECLFILENAME $(DUT)

# The harness's own PASS path: one case a conforming design satisfies before
# it has executed anything. Must exit 0 even against the stub.
selftest: $(BIN)
	./$(BIN) selftest.jsonl +verilator+rand+reset+0

clean:
	rm -rf $(OBJDIR)

distclean: clean

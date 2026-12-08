# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler

# =============================================================================
# PCM engine verification harness
#
#   make                          build with the stub DUT
#   make VECTORS=../vectors run   build and replay a vector directory
#   make DUT=../../my_engine.sv VECTORS=../vectors run
#   make MK1=0 VECTORS=../vectors-mk2 ROM_DIR=/path/to/mk2-dumps run
#
# Variables:
#   DUT         SystemVerilog file declaring module pcm_engine
#               (default: pcm_engine_stub.sv)
#   MK1         the DUT's generation parameter: 1 (default) or 0. MK1=0
#               elaborates the module with MK1=0, builds into its own object
#               directory, and serves the fetch port with the mk2 storage
#               geometry. The default build is unaffected in every respect.
#   VECTORS     directory of .jsonl vector files, or a single .jsonl file
#   WAVE        flat wave image served on the fetch port, indexed by the
#               fetch address (default: the built-in deterministic pattern)
#   ROM_DIR     directory of wave dumps to load and de-permute instead
#   WV_LATENCY  fetch-ack latency in clk cycles to inject (default 0)
#   ARGS        extra harness arguments (-v, -q, --stop-on-fail, --max-cycles n)
# =============================================================================

VERILATOR ?= verilator
DUT       ?= pcm_engine_stub.sv
MK1       ?= 1
VECTORS   ?=
WAVE      ?=
ROM_DIR   ?=
WV_LATENCY ?= 0
ARGS      ?=

ifeq ($(MK1),1)
OBJDIR  ?= obj_dir
else
# nested inside the default build's directory: one directory holds every
# build artifact, and nothing new appears beside the files that ship
OBJDIR  ?= obj_dir/mk$(MK1)
endif
BIN     := $(OBJDIR)/Vpcm_engine

VFLAGS  := -cc --exe --build -j 0 \
           --top-module pcm_engine \
           -Mdir $(OBJDIR) \
           -o Vpcm_engine \
           -Wall -Wno-fatal -Wno-DECLFILENAME \
           -CFLAGS "-O2 -std=c++17"

# The generation is an elaboration-time parameter of the top module, so it is
# overridden at elaboration and the two builds are separate objects. The flag
# is added only when it would change something, so the default build's command
# line is exactly what it was.
ifneq ($(MK1),1)
VFLAGS  += -GMK1=$(MK1)
endif

RUNARGS := $(VECTORS) --wv-latency $(WV_LATENCY)
ifneq ($(WAVE),)
RUNARGS += --wave $(WAVE)
endif
ifneq ($(ROM_DIR),)
RUNARGS += --rom-dir $(ROM_DIR)
endif
ifneq ($(MK1),1)
RUNARGS += --rom-layout mk2
endif
RUNARGS += $(ARGS)

.PHONY: all run lint clean distclean

all: $(BIN)

$(BIN): $(DUT) sim_main.cpp
	@mkdir -p $(OBJDIR)  # Verilator creates only the last level of -Mdir
	$(VERILATOR) $(VFLAGS) $(DUT) sim_main.cpp

run: $(BIN)
ifeq ($(VECTORS),)
	@echo "error: set VECTORS=<dir-or-file>, e.g. make run VECTORS=../vectors" >&2
	@exit 2
endif
	./$(BIN) $(RUNARGS)

# syntax/lint the DUT alone, without building the harness
lint:
	$(VERILATOR) --lint-only --top-module pcm_engine -Wall $(DUT)

clean:
	rm -rf $(OBJDIR)

distclean:
	rm -rf obj_dir

VERILATOR ?= verilator
JOBS ?= 2
SEEDS ?= 1 7 42 2026

# The switch sources live in the repository root.
ROOT := ..
RTL := $(ROOT)/UCIe_sync_FIFO.v \
       $(ROOT)/UCIe_routing_table.v \
       $(ROOT)/UCIe_arbiter_rr.v \
       $(ROOT)/UCIe_crossbar.v \
       $(ROOT)/UCIe_switch_top.sv
VFLAGS := --binary --timing --assert --trace -j $(JOBS) -Wno-PINCONNECTEMPTY

.PHONY: test lint trace clean

build/Vtb_switch: $(RTL) tb_switch.sv
	@mkdir -p build
	$(VERILATOR) $(VFLAGS) --top-module tb_switch --Mdir build $^

test: build/Vtb_switch
	@set -eu; for seed in $(SEEDS); do \
		build/Vtb_switch +SEED=$$seed > build/switch_seed_$$seed.log 2>&1 || { cat build/switch_seed_$$seed.log; exit 1; }; \
		cat build/switch_seed_$$seed.log; \
	done

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-EOFNEWLINE -Wno-PINCONNECTEMPTY -Wno-UNUSEDSIGNAL --top-module ucie_switch_top $(RTL)

trace: build/Vtb_switch
	build/Vtb_switch +SEED=1 +TRACE

clean:
	rm -rf build

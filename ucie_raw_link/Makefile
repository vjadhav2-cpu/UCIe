VERILATOR ?= verilator
JOBS ?= 2
SEEDS ?= 1 7 42 2026

RTL := $(wildcard rtl/*.sv) rtl/ucie_sync_fifo.v
VFLAGS := --binary --timing --assert --trace -j $(JOBS)

.PHONY: test test-fifo test-link lint trace clean

test: test-fifo test-link

build/fifo/Vtb_ucie_sync_fifo: rtl/ucie_sync_fifo.v tb/tb_ucie_sync_fifo.sv
	@mkdir -p build/fifo
	$(VERILATOR) $(VFLAGS) --top-module tb_ucie_sync_fifo --Mdir build/fifo $^

build/link/Vtb_ucie_raw_link: $(RTL) raw_link.f tb/tb_ucie_raw_link.sv
	@mkdir -p build/link
	$(VERILATOR) $(VFLAGS) --top-module tb_ucie_raw_link --Mdir build/link -f raw_link.f tb/tb_ucie_raw_link.sv

test-fifo: build/fifo/Vtb_ucie_sync_fifo
	@set -eu; build/fifo/Vtb_ucie_sync_fifo > build/fifo.log 2>&1 || { cat build/fifo.log; exit 1; }; cat build/fifo.log

test-link: build/link/Vtb_ucie_raw_link
	@set -eu; for seed in $(SEEDS); do \
		build/link/Vtb_ucie_raw_link +SEED=$$seed > build/link_seed_$$seed.log 2>&1 || { cat build/link_seed_$$seed.log; exit 1; }; \
		cat build/link_seed_$$seed.log; \
	done

lint:
	$(VERILATOR) --lint-only --timing --assert --top-module ucie_raw_link_top -f raw_link.f

trace: build/link/Vtb_ucie_raw_link
	build/link/Vtb_ucie_raw_link +SEED=1 +TRACE

clean:
	rm -rf build

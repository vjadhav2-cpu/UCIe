VERILATOR ?= verilator
JOBS ?= 2
SEEDS ?= 1 7 42 2026
RTL := $(wildcard rtl/*.sv) rtl/ucie_sync_fifo.v
FLAGS := --binary --timing --assert --trace -j $(JOBS)
.PHONY: test test-codec test-link test-sideband fixtures lint trace clean

test: fixtures test-codec test-sideband test-link
fixtures:
	python3 tools/generate_fixtures.py --check

build/codec/Vtb_codec: $(RTL) rtl.f tb/reference_pkg.sv tb/tb_codec.sv
	@mkdir -p build/codec
	$(VERILATOR) $(FLAGS) --top-module tb_codec --Mdir build/codec -f rtl.f tb/reference_pkg.sv tb/tb_codec.sv
test-codec: build/codec/Vtb_codec
	@set -eu; $< > build/codec.log 2>&1 || { cat build/codec.log; exit 1; }; cat build/codec.log

build/link/Vtb_cxl_link: $(RTL) rtl.f tb/reference_pkg.sv tb/tb_cxl_link.sv
	@mkdir -p build/link
	$(VERILATOR) $(FLAGS) --top-module tb_cxl_link --Mdir build/link -f rtl.f tb/reference_pkg.sv tb/tb_cxl_link.sv
test-link: build/link/Vtb_cxl_link
	@set -eu; for seed in $(SEEDS); do \
		$< +SEED=$$seed > build/link_seed_$$seed.log 2>&1 || { cat build/link_seed_$$seed.log; exit 1; }; \
		cat build/link_seed_$$seed.log; \
	done

build/sideband/Vtb_sideband: $(RTL) rtl.f tb/tb_sideband.sv
	@mkdir -p build/sideband
	$(VERILATOR) $(FLAGS) --top-module tb_sideband --Mdir build/sideband -f rtl.f tb/tb_sideband.sv
test-sideband: build/sideband/Vtb_sideband
	@set -eu; $< > build/sideband.log 2>&1 || { cat build/sideband.log; exit 1; }; cat build/sideband.log

lint:
	$(VERILATOR) --lint-only --timing --assert --top-module ucie_cxl_flit_link_top -f rtl.f
trace: build/link/Vtb_cxl_link
	$< +SEED=1 +TRACE
clean:
	rm -rf build

VERILATOR ?= verilator
JOBS ?= 2
SEEDS ?= 1 7 42 2026
RTL := $(wildcard rtl/*.sv) rtl/ucie_sync_fifo.v
FLAGS := --binary --timing --assert --trace -j $(JOBS)
.PHONY: test test-codec test-link test-sideband test-capability test-state test-arbmux test-almp \
	test-flit68 test-retry68 test-rdi test-phy fixtures lint trace clean
HARNESS := tb/reference_pkg.sv tb/link_harness.svh
SUITES := capability state arbmux almp

test: fixtures test-codec test-sideband test-phy test-capability test-state test-arbmux test-almp test-link test-flit68 test-retry68 test-rdi
fixtures:
	python3 tools/generate_fixtures.py --check

build/codec/Vtb_codec: $(RTL) rtl.f tb/reference_pkg.sv tb/tb_codec.sv
	@mkdir -p build/codec
	$(VERILATOR) $(FLAGS) --top-module tb_codec --Mdir build/codec -f rtl.f tb/reference_pkg.sv tb/tb_codec.sv
test-codec: build/codec/Vtb_codec
	@set -eu; $< > build/codec.log 2>&1 || { cat build/codec.log; exit 1; }; cat build/codec.log

build/link/Vtb_cxl_link: $(RTL) rtl.f $(HARNESS) tb/tb_cxl_link.sv
	@mkdir -p build/link
	$(VERILATOR) $(FLAGS) -Itb --top-module tb_cxl_link --Mdir build/link -f rtl.f tb/reference_pkg.sv tb/tb_cxl_link.sv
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

build/phy/Vtb_phy: $(RTL) rtl.f tb/reference_pkg.sv tb/tb_phy.sv
	@mkdir -p build/phy
	$(VERILATOR) $(FLAGS) --top-module tb_phy --Mdir build/phy -f rtl.f tb/reference_pkg.sv tb/tb_phy.sv
test-phy: build/phy/Vtb_phy
	@set -eu; for seed in $(SEEDS); do \
		$< +SEED=$$seed > build/phy_seed_$$seed.log 2>&1 || { cat build/phy_seed_$$seed.log; exit 1; }; \
		cat build/phy_seed_$$seed.log; \
	done

build/flit68/Vtb_flit68: $(RTL) rtl.f $(HARNESS) tb/tb_flit68.sv
	@mkdir -p build/flit68
	$(VERILATOR) $(FLAGS) -Itb --top-module tb_flit68 --Mdir build/flit68 -f rtl.f tb/reference_pkg.sv tb/tb_flit68.sv
test-flit68: build/flit68/Vtb_flit68
	@set -eu; for seed in $(SEEDS); do \
		$< +SEED=$$seed > build/flit68_seed_$$seed.log 2>&1 || { cat build/flit68_seed_$$seed.log; exit 1; }; \
		cat build/flit68_seed_$$seed.log; \
	done

build/retry68/Vtb_retry68: $(RTL) rtl.f $(HARNESS) tb/tb_retry68.sv
	@mkdir -p build/retry68
	$(VERILATOR) $(FLAGS) -Itb --top-module tb_retry68 --Mdir build/retry68 -f rtl.f tb/reference_pkg.sv tb/tb_retry68.sv
test-retry68: build/retry68/Vtb_retry68
	@set -eu; for seed in $(SEEDS); do \
		$< +SEED=$$seed > build/retry68_seed_$$seed.log 2>&1 || { cat build/retry68_seed_$$seed.log; exit 1; }; \
		cat build/retry68_seed_$$seed.log; \
	done

build/rdi/Vtb_rdi: $(RTL) rtl.f $(HARNESS) tb/tb_rdi.sv
	@mkdir -p build/rdi
	$(VERILATOR) $(FLAGS) -Itb --top-module tb_rdi --Mdir build/rdi -f rtl.f tb/reference_pkg.sv tb/tb_rdi.sv
test-rdi: build/rdi/Vtb_rdi
	@set -eu; for seed in $(SEEDS); do \
		$< +SEED=$$seed > build/rdi_seed_$$seed.log 2>&1 || { cat build/rdi_seed_$$seed.log; exit 1; }; \
		cat build/rdi_seed_$$seed.log; \
	done

# Directed link-level suites (ADAPTER_TEST_PLAN.md CAP/LSM/ARB/ALMP).
define SUITE_RULES
build/$(1)/Vtb_$(1): $$(RTL) rtl.f $$(HARNESS) tb/tb_$(1).sv
	@mkdir -p build/$(1)
	$$(VERILATOR) $$(FLAGS) -Itb --top-module tb_$(1) --Mdir build/$(1) -f rtl.f tb/reference_pkg.sv tb/tb_$(1).sv
test-$(1): build/$(1)/Vtb_$(1)
	@set -eu; $$< > build/$(1).log 2>&1 || { cat build/$(1).log; exit 1; }; cat build/$(1).log
endef
$(foreach s,$(SUITES),$(eval $(call SUITE_RULES,$(s))))

lint:
	$(VERILATOR) --lint-only --timing --assert --top-module ucie_cxl_flit_link_top -f rtl.f
trace: build/link/Vtb_cxl_link
	$< +SEED=1 +TRACE
clean:
	rm -rf build

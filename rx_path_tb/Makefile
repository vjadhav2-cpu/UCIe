VERILATOR ?= verilator
JOBS ?= 2
SEEDS ?= 1 7 42 2026

# The RX path sources live in the repository root.
ROOT := ..
RTL := $(ROOT)/ucie_crc_gen.sv \
       $(ROOT)/UCIe_rx_flitparser.sv \
       $(ROOT)/UCIe_rx_crc_check.sv \
       $(ROOT)/UCIe_rx_error_detect.sv \
       $(ROOT)/UCIe_retry_handler.sv \
       $(ROOT)/UCIe_reorder_fifo.sv \
       $(ROOT)/UCIe_rx_path.sv
VFLAGS := --binary --timing --assert --trace -j $(JOBS) -Wno-TIMESCALEMOD

.PHONY: test lint trace clean

build/Vtb_rx_path: $(RTL) tb_rx_path.sv
	@mkdir -p build
	$(VERILATOR) $(VFLAGS) --top-module tb_rx_path --Mdir build $^

test: build/Vtb_rx_path
	@set -eu; for seed in $(SEEDS); do \
		build/Vtb_rx_path +SEED=$$seed > build/rx_path_seed_$$seed.log 2>&1 || { cat build/rx_path_seed_$$seed.log; exit 1; }; \
		cat build/rx_path_seed_$$seed.log; \
	done

lint:
	$(VERILATOR) --lint-only --timing -Wno-TIMESCALEMOD --top-module UCIe_rx_path $(RTL)

trace: build/Vtb_rx_path
	build/Vtb_rx_path +SEED=1 +TRACE

clean:
	rm -rf build

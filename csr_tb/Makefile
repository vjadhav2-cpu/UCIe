VERILATOR ?= verilator
JOBS ?= 2

# The CSR block sources live in ../adapter_csr_block.
SRC := ../adapter_csr_block
RTL := $(SRC)/UCIe_csr_pkg.sv \
       $(SRC)/UCIe_config_regs.sv \
       $(SRC)/UCIe_link_state_regs.sv \
       $(SRC)/UCIe_error_regs.sv \
       $(SRC)/UCIe_status_regs.sv \
       $(SRC)/UCIe_adapter_csr_block.sv
VFLAGS := --binary --timing --assert --trace -j $(JOBS)

.PHONY: test lint trace clean

build/Vtb_csr: $(RTL) tb_csr.sv
	@mkdir -p build
	$(VERILATOR) $(VFLAGS) --top-module tb_csr --Mdir build $^

test: build/Vtb_csr
	build/Vtb_csr

# Writes are full DWORDs; registers keep only their defined bits, so the
# other wdata bits are unused by design.
lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-EOFNEWLINE -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM --top-module UCIe_adapter_csr_block $(RTL)

trace: build/Vtb_csr
	build/Vtb_csr +TRACE

clean:
	rm -rf build

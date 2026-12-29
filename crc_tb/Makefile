VERILATOR ?= verilator
JOBS ?= 2

# The CRC generator and its C++ testbench live in the repository root.
ROOT := ..

.PHONY: test trace clean

build/Vucie_crc_gen: $(ROOT)/ucie_crc_gen.sv $(ROOT)/tb_top.cpp
	@mkdir -p build
	$(VERILATOR) --cc --exe --build --trace -j $(JOBS) --top-module ucie_crc_gen \
		--Mdir build $(ROOT)/ucie_crc_gen.sv $(ROOT)/tb_top.cpp

# tb_top.cpp always writes waves/dump.vcd, so the folder must exist.
test: build/Vucie_crc_gen
	@mkdir -p waves
	build/Vucie_crc_gen

trace: test

clean:
	rm -rf build waves

# Master Frontend Verification Makefile for FlexPSM
# Targets:
#   make unit      - Datapath unit tests (+ optional local PSM-16 differential suite)
#   make formal    - All 4 SymbiYosys unbounded k-induction formal proofs
#   make asm       - Assemble & flexcheck WCET verify all 12 protocol programs
#   make system    - Full-chip Cocotb protocol suite (RTL generic SRAM)
#   make macros    - Full-chip Cocotb protocol suite (IHP RM_IHPSG13_1P_1024x16 models)
#   make coverage  - Full-chip Cocotb on Verilator with line/toggle/branch coverage
#   make all       - Run complete frontend verification suite
R     = ../src
BUILD = build
IV    = iverilog -g2012 -DFLEX_GENERIC_SRAM

.PHONY: all unit formal mutate asm system macros coverage clean

all: asm unit formal mutate system macros

asm:
	@for p in ../programs/*.fpsm; do python3 ../tools/flexasm.py "$$p" --report || exit 1; done

unit: | $(BUILD)
	@if [ -f unit/gen_psm_vectors.py ]; then \
		(cd unit && python3 gen_psm_vectors.py 42 50) && \
		$(IV) -s tb_psm16_diff -o $(BUILD)/psm_diff.vvp $(R)/flex_pkg.sv $(R)/flex_psm16.sv unit/tb_psm16_diff.sv && \
		(cd unit && vvp -n ../$(BUILD)/psm_diff.vvp | tee ../$(BUILD)/psm_diff.log) && \
		grep -q '^PASS' $(BUILD)/psm_diff.log; \
	fi
	$(IV) -s tb_datapath -o $(BUILD)/datapath.vvp $(R)/flex_pkg.sv $(R)/flex_timer.sv $(R)/flex_shifter.sv $(R)/flex_bitassist.sv unit/tb_datapath.sv
	vvp -n $(BUILD)/datapath.vvp | tee $(BUILD)/datapath.log
	@grep -q '^PASS' $(BUILD)/datapath.log

formal:
	cd formal && sby -f formal_pinmux.sby
	cd formal && sby -f formal_psm16.sby
	cd formal && sby -f formal_queues.sby
	cd formal && sby -f formal_timer.sby

mutate:
	@if [ -f unit/mutate.py ]; then python3 unit/mutate.py; fi

system:
	cd ../test && $(MAKE) clean && $(MAKE)

macros:
	cd ../test && $(MAKE) clean && $(MAKE) MACROS=1

coverage: | $(BUILD)
	cd ../test && $(MAKE) clean && $(MAKE) SIM=verilator EXTRA_ARGS="--coverage --Wno-fatal"
	@if [ -f ../test/coverage.dat ]; then verilator_coverage --write-info $(BUILD)/coverage.info ../test/coverage.dat && verilator_coverage --annotate $(BUILD)/cov_annotate ../test/coverage.dat && verilator_coverage --rank ../test/coverage.dat | head -n 30; fi

$(BUILD):
	mkdir -p $@

clean:
	rm -rf $(BUILD) formal/formal_pinmux formal/formal_psm16 formal/formal_queues formal/formal_timer unit/psm_vectors.txt

# Master Frontend Verification Makefile for FlexPSM
# Targets:
#   make unit      - Per-block unit testbenches (ALU, Timer, Shifter, BitAssist, Queues, PinMux, HostSPI)
#   make subsys    - Per-subsystem integration testbenches (WireFabric + Control/Memory Plane)
#   make formal    - All 4 SymbiYosys unbounded k-induction formal proofs
#   make asm       - Assemble & flexcheck WCET verify all 12 protocol programs
#   make system    - Full-chip Cocotb protocol suite (RTL generic SRAM)
#   make macros    - Full-chip Cocotb protocol suite (IHP RM_IHPSG13_1P_1024x16 models)
#   make coverage  - Full-chip Cocotb on Verilator with line/toggle/branch coverage
#   make all       - Run complete frontend verification suite
R     = ../src
BUILD = build
IV    = iverilog -g2012 -DFLEX_GENERIC_SRAM

PSM_SRCS   = $(R)/flex_pkg.sv $(R)/flex_psm16_decode.sv $(R)/flex_psm16_alu.sv $(R)/flex_psm16.sv
TIMER_SRCS = $(R)/flex_pkg.sv $(R)/flex_timer_trig.sv $(R)/flex_timer.sv
SH_SRCS    = $(R)/flex_pkg.sv $(R)/flex_shifter_lut4.sv $(R)/flex_shifter.sv
BA_SRCS    = $(R)/flex_pkg.sv $(R)/flex_crc_engine.sv $(R)/flex_line_codec.sv $(R)/flex_bitassist.sv
WF_SRCS    = $(R)/flex_pkg.sv $(R)/flex_timer_trig.sv $(R)/flex_timer.sv \
             $(R)/flex_shifter_lut4.sv $(R)/flex_shifter.sv \
             $(R)/flex_crc_engine.sv $(R)/flex_line_codec.sv $(R)/flex_bitassist.sv \
             $(R)/flex_pinmux.sv $(R)/flex_wirefab_subsys.sv
CTRL_SRCS  = $(R)/flex_pkg.sv $(R)/flex_sram.sv $(R)/flex_sys_regs.sv \
             $(R)/flex_psm16_decode.sv $(R)/flex_psm16_alu.sv $(R)/flex_psm16.sv \
             $(R)/flex_dmem_queues.sv $(R)/flex_host_spi.sv

.PHONY: all unit subsys formal mutate asm system macros coverage clean

all: asm unit subsys formal system macros

asm:
	@for p in ../programs/*.fpsm; do python3 ../tools/flexasm.py "$$p" --report || exit 1; done

unit: | $(BUILD)
	$(IV) -s tb_psm16_alu   -o $(BUILD)/tb_psm16_alu.vvp   $(R)/flex_pkg.sv $(R)/flex_psm16_alu.sv unit/tb_psm16_alu.sv
	vvp -n $(BUILD)/tb_psm16_alu.vvp | tee $(BUILD)/tb_psm16_alu.log && grep -q '^PASS' $(BUILD)/tb_psm16_alu.log
	$(IV) -s tb_timer       -o $(BUILD)/tb_timer.vvp       $(TIMER_SRCS) unit/tb_timer.sv
	vvp -n $(BUILD)/tb_timer.vvp | tee $(BUILD)/tb_timer.log && grep -q '^PASS' $(BUILD)/tb_timer.log
	$(IV) -s tb_shifter     -o $(BUILD)/tb_shifter.vvp     $(SH_SRCS) unit/tb_shifter.sv
	vvp -n $(BUILD)/tb_shifter.vvp | tee $(BUILD)/tb_shifter.log && grep -q '^PASS' $(BUILD)/tb_shifter.log
	$(IV) -s tb_bitassist   -o $(BUILD)/tb_bitassist.vvp   $(BA_SRCS) unit/tb_bitassist.sv
	vvp -n $(BUILD)/tb_bitassist.vvp | tee $(BUILD)/tb_bitassist.log && grep -q '^PASS' $(BUILD)/tb_bitassist.log
	$(IV) -s tb_dmem_queues -o $(BUILD)/tb_dmem_queues.vvp $(R)/flex_pkg.sv $(R)/flex_sram.sv $(R)/flex_dmem_queues.sv unit/tb_dmem_queues.sv
	vvp -n $(BUILD)/tb_dmem_queues.vvp | tee $(BUILD)/tb_dmem_queues.log && grep -q '^PASS' $(BUILD)/tb_dmem_queues.log
	$(IV) -s tb_pinmux      -o $(BUILD)/tb_pinmux.vvp      $(R)/flex_pkg.sv $(R)/flex_pinmux.sv unit/tb_pinmux.sv
	vvp -n $(BUILD)/tb_pinmux.vvp | tee $(BUILD)/tb_pinmux.log && grep -q '^PASS' $(BUILD)/tb_pinmux.log
	$(IV) -s tb_host_spi    -o $(BUILD)/tb_host_spi.vvp    $(R)/flex_pkg.sv $(R)/flex_host_spi.sv unit/tb_host_spi.sv
	vvp -n $(BUILD)/tb_host_spi.vvp | tee $(BUILD)/tb_host_spi.log && grep -q '^PASS' $(BUILD)/tb_host_spi.log
	@if [ -f unit/gen_psm_vectors.py ]; then \
		(cd unit && python3 gen_psm_vectors.py 42 50) && \
		$(IV) -s tb_psm16_diff -o $(BUILD)/psm_diff.vvp $(PSM_SRCS) unit/tb_psm16_diff.sv && \
		(cd unit && vvp -n ../$(BUILD)/psm_diff.vvp | tee ../$(BUILD)/psm_diff.log) && \
		grep -q '^PASS' $(BUILD)/psm_diff.log; \
	fi

subsys: | $(BUILD)
	$(IV) -s tb_wirefab_subsys     -o $(BUILD)/tb_wirefab_subsys.vvp     $(WF_SRCS) subsystems/tb_wirefab_subsys.sv
	vvp -n $(BUILD)/tb_wirefab_subsys.vvp | tee $(BUILD)/tb_wirefab_subsys.log && grep -q '^PASS' $(BUILD)/tb_wirefab_subsys.log
	$(IV) -s tb_control_mem_subsys -o $(BUILD)/tb_control_mem_subsys.vvp $(CTRL_SRCS) subsystems/tb_control_mem_subsys.sv
	vvp -n $(BUILD)/tb_control_mem_subsys.vvp | tee $(BUILD)/tb_control_mem_subsys.log && grep -q '^PASS' $(BUILD)/tb_control_mem_subsys.log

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

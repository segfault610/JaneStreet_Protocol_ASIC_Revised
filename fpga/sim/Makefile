# Simulate the Chameleon96 Avalon-MM FPGA harness BEFORE running Quartus!
SIM ?= icarus
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../../src
FPGA_RTL = $(PWD)/../rtl

COMPILE_ARGS += -g2012 -DFLEX_GENERIC_SRAM -DSIM
VERILOG_SOURCES = \
	$(SRC_DIR)/flex_pkg.sv \
	$(SRC_DIR)/flex_sram.sv \
	$(SRC_DIR)/flex_psm16.sv \
	$(SRC_DIR)/flex_timer.sv \
	$(SRC_DIR)/flex_shifter.sv \
	$(SRC_DIR)/flex_bitassist.sv \
	$(SRC_DIR)/flex_dmem_queues.sv \
	$(SRC_DIR)/flex_pinmux.sv \
	$(SRC_DIR)/flex_host_spi.sv \
	$(SRC_DIR)/tt_um_segfault610_flexpsm.sv \
	$(FPGA_RTL)/flexpsm_harness.sv

TOPLEVEL = flexpsm_harness
COCOTB_TEST_MODULES = test_harness

include $(shell cocotb-config --makefiles)/Makefile.sim

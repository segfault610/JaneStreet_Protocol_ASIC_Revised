# Tiny Tapeout Cocotb Makefile for FlexPSM
# Supports:
#   make              -> RTL simulation (generic SRAM, fast)
#   make MACROS=1     -> RTL simulation with IHP RM_IHPSG13_1P_1024x16 behavioral SRAM models
#   GATES=yes make    -> Post-layout Gate-Level simulation (used by tt-gds-action/gl_test)
SIM ?= icarus
FST ?= -fst
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(CURDIR)/../src
SRAM_MODEL_DIR = $(CURDIR)/sram_model

PROJECT_SOURCES = \
	flex_pkg.sv \
	flex_sram.sv \
	flex_psm16_decode.sv \
	flex_psm16_alu.sv \
	flex_psm16.sv \
	flex_timer_trig.sv \
	flex_timer.sv \
	flex_shifter_lut4.sv \
	flex_shifter.sv \
	flex_crc_engine.sv \
	flex_line_codec.sv \
	flex_bitassist.sv \
	flex_dmem_queues.sv \
	flex_pinmux.sv \
	flex_sys_regs.sv \
	flex_wirefab_subsys.sv \
	flex_host_spi.sv \
	tt_um_segfault610_flexpsm.sv

ifeq ($(SIM),icarus)
COMPILE_ARGS += -g2012
endif

ifneq ($(GATES),yes)

ifeq ($(MACROS),1)
SIM_BUILD        = sim_build/macros
COMPILE_ARGS    += -DFUNCTIONAL -DSIM
VERILOG_SOURCES += $(SRAM_MODEL_DIR)/RM_IHPSG13_1P_core_behavioral_bm_bist.v
VERILOG_SOURCES += $(SRAM_MODEL_DIR)/RM_IHPSG13_1P_1024x16_c2_bm_bist.v
else
SIM_BUILD        = sim_build/rtl
COMPILE_ARGS    += -DFLEX_GENERIC_SRAM -DSIM
endif
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

# Gate level simulation (matches ttihp-verilog-template + IHP SRAM models)
SIM_BUILD        = sim_build/gl
COMPILE_ARGS    += -DGL_TEST
COMPILE_ARGS    += -DFUNCTIONAL
COMPILE_ARGS    += -DSIM
PDK ?= ihp-sg13cmos5l
PDK_CELL_PREFIX  = $(patsubst ihp-%,%,$(PDK))
PDK_LIBS_REF     = $(PDK_ROOT)/$(PDK)/libs.ref
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_io/verilog/$(PDK_CELL_PREFIX)_io.v
VERILOG_SOURCES += $(wildcard $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_udp.v)
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_stdcell.v
VERILOG_SOURCES += $(SRAM_MODEL_DIR)/RM_IHPSG13_1P_core_behavioral_bm_bist.v
VERILOG_SOURCES += $(SRAM_MODEL_DIR)/RM_IHPSG13_1P_1024x16_c2_bm_bist.v
VERILOG_SOURCES += $(CURDIR)/gate_level_netlist.v

endif

COMPILE_ARGS    += -I$(SRC_DIR)
VERILOG_SOURCES += $(CURDIR)/tb.v
TOPLEVEL         = tb
COCOTB_TEST_MODULES = test

include $(shell cocotb-config --makefiles)/Makefile.sim

# Platform Designer component: FlexPSM Chameleon96 harness on HPS LW bridge.
package require -exact qsys 16.0
set_module_property NAME flexpsm_harness
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "FlexPSM FPGA Harness"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false

add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL flexpsm_harness
foreach f {flex_pkg flex_sram flex_psm16_decode flex_psm16_alu flex_psm16
           flex_timer_trig flex_timer flex_shifter_lut4 flex_shifter
           flex_crc_engine flex_line_codec flex_bitassist flex_dmem_queues
           flex_pinmux flex_sys_regs flex_wirefab_subsys flex_host_spi
           tt_um_segfault610_flexpsm flexpsm_harness} {
    add_fileset_file $f.sv SYSTEM_VERILOG PATH ../../rtl/$f.sv
}
add_fileset_file flexpsm_harness.sdc SDC PATH ../../rtl/flexpsm_harness.sdc

add_interface clock clock end
add_interface_port clock clk clk Input 1
add_interface reset reset end
set_interface_property reset associatedClock clock
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset reset reset Input 1

add_interface s0 avalon end
set_interface_property s0 addressUnits WORDS
set_interface_property s0 associatedClock clock
set_interface_property s0 associatedReset reset
set_interface_property s0 readLatency 1
set_interface_property s0 maximumPendingReadTransactions 0
set_interface_property s0 readWaitTime 0
set_interface_property s0 writeWaitTime 0
add_interface_port s0 avs_address address Input 3
add_interface_port s0 avs_write write Input 1
add_interface_port s0 avs_writedata writedata Input 32
add_interface_port s0 avs_read read Input 1
add_interface_port s0 avs_readdata readdata Output 32

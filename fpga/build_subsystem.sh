#!/usr/bin/env bash
# Build any standalone FlexPSM subsystem or complete-system FPGA image (.rbf + .dtbo)
# for the Chameleon96 (Cyclone V 5CSEBA6U19I7) at 60 MHz.
#
# Usage:
#   ./fpga/build_subsystem.sh psm16_core
#   ./fpga/build_subsystem.sh bitassist_crc
#   ./fpga/build_subsystem.sh wirefab_shifter_timer
#   ./fpga/build_subsystem.sh flexpsm_system
#   ./fpga/build_subsystem.sh all
#
# Output images go outside git: /media/additional_space/FlexPSM_FPGA_build/images/<name>.{rbf,dtbo}
set -euo pipefail
TARGET=${1:?usage: build_subsystem.sh <psm16_core|bitassist_crc|wirefab_shifter_timer|flexpsm_system|all>}
REPO=$(cd "$(dirname "$0")/.." && pwd)
TEMPLATE=${TEMPLATE:-/media/additional_space/Chameleon96/led_blink_linux}
BASE_BUILD=${BUILD:-/media/additional_space/FlexPSM_FPGA_build}
OUT_DIR="$BASE_BUILD/images"
mkdir -p "$OUT_DIR"

if [ "$TARGET" = "all" ]; then
    for t in psm16_core bitassist_crc wirefab_shifter_timer flexpsm_system; do
        "$0" "$t"
    done
    exit 0
fi

if [ "$TARGET" = "flexpsm_system" ]; then
    TEMPLATE="$TEMPLATE" BUILD="$BASE_BUILD" "$REPO/fpga/build.sh"
    cp "$BASE_BUILD/flexpsm.rbf"  "$OUT_DIR/flexpsm_system.rbf"
    cp "$BASE_BUILD/flexpsm.dtbo" "$OUT_DIR/flexpsm_system.dtbo"
    exit 0
fi

case "$TARGET" in
    psm16_core)
        TOP="psm16_core_harness"
        SV_FILES="flex_pkg flex_sram flex_psm16_decode flex_psm16_alu flex_psm16 psm16_core_harness"
        ;;
    bitassist_crc)
        TOP="bitassist_harness"
        SV_FILES="flex_pkg flex_crc_engine flex_line_codec flex_bitassist bitassist_harness"
        ;;
    wirefab_shifter_timer)
        TOP="wirefab_harness"
        SV_FILES="flex_pkg flex_timer_trig flex_timer flex_shifter_lut4 flex_shifter flex_pinmux wirefab_harness"
        ;;
    *)
        echo "Unknown target: $TARGET"; exit 1 ;;
esac

Q=${QUARTUS_ROOTDIR:-$HOME/intelFPGA_lite/20.1/quartus}
export PATH=$Q/sopc_builder/bin:$Q/bin:$PATH
export GLIBC_TUNABLES=glibc.rtld.execstack=2

B="$BASE_BUILD/sub_$TARGET"
rm -rf "$B/QSYS/sub_ip" "$B/rtl"
mkdir -p "$B/QSYS/sub_ip" "$B/rtl"
cd "$B"
cp "$TEMPLATE"/led_blink_linux.{qpf,qsf,v} .
cp -r "$TEMPLATE"/hps_isw_handoff .
cp -r "$TEMPLATE"/QSYS/CV96_QSYS.qsys "$TEMPLATE"/QSYS/intr_capturer QSYS/
printf '\n%s\n' 'set_global_assignment -name VERILOG_MACRO "FLEX_GENERIC_SRAM=1"' >> led_blink_linux.qsf
cp "$REPO"/src/*.sv "$REPO"/fpga/subsystems/*.sv "$REPO"/fpga/rtl/flexpsm_harness.sdc rtl/

# Generate Qsys component _hw.tcl dynamically
cat > "QSYS/sub_ip/${TOP}_hw.tcl" <<EOF
package require -exact qsys 16.0
set_module_property NAME $TOP
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "$TOP"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false
add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL $TOP
foreach f {$SV_FILES} { add_fileset_file \$f.sv SYSTEM_VERILOG PATH ../../rtl/\$f.sv }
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
EOF

cat > "QSYS/add_sub.tcl" <<EOF
package require -exact qsys 16.0
load_system CV96_QSYS.qsys
add_instance pll_0 altera_pll
set_instance_parameter_value pll_0 gui_reference_clock_frequency 100.0
set_instance_parameter_value pll_0 gui_output_clock_frequency0 60.0
set_instance_parameter_value pll_0 gui_use_locked 0
add_connection hps_0.h2f_user0_clock pll_0.refclk
add_connection reset_bridge_0.out_reset pll_0.reset
add_instance sub_0 $TOP
add_connection pll_0.outclk0 sub_0.clock
add_connection reset_bridge_0.out_reset sub_0.reset
add_connection hps_0.h2f_lw_axi_master sub_0.s0
set_connection_parameter_value hps_0.h2f_lw_axi_master/sub_0.s0 baseAddress 0x00030000
save_system CV96_QSYS.qsys
EOF

SEARCH="$PWD/QSYS/sub_ip/*,\$"
(cd QSYS && qsys-script --script="add_sub.tcl" --search-path="$SEARCH")
qsys-generate QSYS/CV96_QSYS.qsys --synthesis=VERILOG --output-directory=QSYS/CV96_QSYS \
    --family="Cyclone V" --part=5CSEBA6U19I7 --search-path="$SEARCH" > qsys_gen.log 2>&1 \
    || { grep -m20 Error qsys_gen.log; exit 1; }
quartus_sh --flow compile led_blink_linux > build.log 2>&1 \
    || { grep -m20 "^Error" build.log; exit 1; }
quartus_cpf -c -o bitstream_compression=on output_files/led_blink_linux.sof "$OUT_DIR/$TARGET.rbf" >> build.log 2>&1

cat > "$B/$TARGET.dts" <<EOF
/dts-v1/;
/plugin/;
&base_fpga_region {
	firmware-name = "$TARGET.rbf";
	fpga-bridges = <&fpga_bridge0 &fpga_bridge1 &fpga_bridge2 &fpga_bridge3>;
	ranges;
};
EOF
dtc -@ -I dts -O dtb -o "$OUT_DIR/$TARGET.dtbo" "$B/$TARGET.dts"

echo "=== [$TARGET] TIMING & AREA ==="
grep -A1 "^Type" output_files/led_blink_linux.sta.summary | grep -E "Type|Slack" | paste - - | grep "divclk"
if grep -qE "^Slack : -" output_files/led_blink_linux.sta.summary; then echo "TIMING FAILED!"; exit 1; fi
grep -E "ALMs|registers|RAM Blocks" output_files/led_blink_linux.fit.summary
md5sum "$OUT_DIR/$TARGET.rbf"

#!/usr/bin/env bash
# Build FlexPSM FPGA bitstream for Chameleon96 (Cyclone V 5CSEBA6U19I7) at 60 MHz.
#   TEMPLATE=/media/additional_space/Chameleon96/led_blink_linux \
#   BUILD=/media/additional_space/FlexPSM_FPGA_build \
#   fpga/build.sh
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
: "${TEMPLATE:=/media/additional_space/Chameleon96/led_blink_linux}"
: "${BUILD:=/media/additional_space/FlexPSM_FPGA_build}"
Q=${QUARTUS_ROOTDIR:-$HOME/intelFPGA_lite/20.1/quartus}
export PATH=$Q/sopc_builder/bin:$Q/bin:$PATH
export GLIBC_TUNABLES=glibc.rtld.execstack=2

rm -rf "$BUILD/QSYS/flexpsm" "$BUILD/rtl"
mkdir -p "$BUILD/QSYS/flexpsm" "$BUILD/rtl"
cd "$BUILD"
cp "$TEMPLATE"/led_blink_linux.{qpf,qsf,v} .
cp -r "$TEMPLATE"/hps_isw_handoff .
cp -r "$TEMPLATE"/QSYS/CV96_QSYS.qsys "$TEMPLATE"/QSYS/intr_capturer QSYS/
printf '\n%s\n' 'set_global_assignment -name VERILOG_MACRO "FLEX_GENERIC_SRAM=1"' >> led_blink_linux.qsf
cp "$REPO"/src/*.sv "$REPO"/fpga/rtl/flexpsm_harness.* rtl/
cp "$REPO"/fpga/qsys/flexpsm_harness_hw.tcl QSYS/flexpsm/

SEARCH="$PWD/QSYS/flexpsm/*,\$"
(cd QSYS && qsys-script --script="$REPO/fpga/qsys/add_flexpsm.tcl" --search-path="$SEARCH")
qsys-generate QSYS/CV96_QSYS.qsys --synthesis=VERILOG --output-directory=QSYS/CV96_QSYS \
    --family="Cyclone V" --part=5CSEBA6U19I7 --search-path="$SEARCH" > qsys_gen.log 2>&1 \
    || { grep -m20 Error qsys_gen.log; exit 1; }
quartus_sh --flow compile led_blink_linux > build.log 2>&1 \
    || { grep -m20 "^Error" build.log; exit 1; }
quartus_cpf -c -o bitstream_compression=on output_files/led_blink_linux.sof flexpsm.rbf >> build.log 2>&1
dtc -@ -I dts -O dtb -o flexpsm.dtbo "$REPO/fpga/host/flexpsm.dts"

echo "=== CYCLONE V TIMING SUMMARY (every slack must be positive) ==="
grep -A1 "^Type" output_files/led_blink_linux.sta.summary | grep -E "Type|Slack" | paste - -
if grep -qE "^Slack : -" output_files/led_blink_linux.sta.summary; then
    echo "ERROR: TIMING NOT MET — do not load this image!"
    exit 1
fi
echo "=== CYCLONE V RESOURCE UTILIZATION ==="
grep -E "ALMs|registers|RAM Blocks|DSP" output_files/led_blink_linux.fit.summary
md5sum flexpsm.rbf

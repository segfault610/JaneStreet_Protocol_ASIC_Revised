#!/usr/bin/env bash
# Load FlexPSM FPGA overlay on Chameleon96 without rebooting (restorable by reboot).
# Usage: fpga/load.sh <build_dir>
# Uses SSH_ASKPASS if BOARD_PW is set in environment (never stored on disk).
set -euo pipefail
B=${1:?usage: fpga/load.sh <build folder>}
BOARD=${BOARD:-root@chameleon96.local}
HERE=$(cd "$(dirname "$0")" && pwd)

SSH_OPTS=(-o LogLevel=ERROR -o StrictHostKeyChecking=accept-new)
if [ -n "${BOARD_PW:-}" ]; then
    ASK=$(mktemp)
    trap 'rm -f "$ASK"' EXIT
    printf '#!/bin/sh\nprintf "%%s\\n" "$BOARD_PW"\n' > "$ASK"
    chmod 700 "$ASK"
    export SSH_ASKPASS="$ASK" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
fi

tar czf - -C "$B" flexpsm.rbf flexpsm.dtbo -C "$HERE/host" flexbridge.c | ssh "${SSH_OPTS[@]}" "$BOARD" '
    set -e
    cd /root && tar xzf - && gcc -O2 -Wall -o flexbridge flexbridge.c
    cp flexpsm.rbf flexpsm.dtbo /lib/firmware/
    O=/sys/kernel/config/device-tree/overlays/flexpsm
    [ ! -d "$O" ] || rmdir "$O"
    mkdir "$O" && echo flexpsm.dtbo > "$O/path"
    echo "overlay: $(cat $O/status), FPGA: $(cat /sys/class/fpga_manager/fpga0/state)"
'

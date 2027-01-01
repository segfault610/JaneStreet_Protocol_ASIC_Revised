# Chameleon96 Cyclone V SoC-FPGA Testing & Reporting Guide

Because the Chameleon96 (`5CSEBA6U19I7`) is a Cyclone V SoC-FPGA without a standalone JTAG/SignalTap setup, FlexPSM provides **four self-contained FPGA images (`.rbf`)** and **four matching standalone C test programs** that run directly on the board's dual Cortex-A9 ARM HPS via `/dev/mem` mapped to the Lightweight HPS-to-FPGA bridge at **`0xFF230000`**.

---

## 1. Available Subsystem & Full-System FPGA Images + C Tests

All harnesses share the same LW-bridge base address (`0xFF230000`) and expose an ASCII **ID register at word 0 (`0xFF230000`)** so every C test program automatically verifies the correct `.rbf` is loaded before touching any other register (preventing bus freezes).

| Image (`.rbf`) | Harness RTL | Standalone C Test | ID (`0xFF230000`) | What It Verifies on Real 60 MHz Hardware |
|---|---|---|---|---|
| `psm16_core.rbf` | `fpga/subsystems/psm16_core_harness.sv` | `fpga/host/psm16_core_test.c` | `0x50534D31` (`PSM1`) | `flex_psm16` ALU, `BITREV`, `CALL`/`RET`, `WAIT_T` sticky `M` flag, `SET_IRQ`, exact 2-cycle/instr cycle counter |
| `bitassist_crc.rbf` | `fpga/subsystems/bitassist_harness.sv` | `fpga/host/bitassist_crc_test.c` | `0x42415354` (`BAST`) | Hardware IEEE 802.3 CRC-32 (`0xCBF43926` + 64 KB random soak), USB CRC-16, CAN CRC-15 vs C reference |
| `wirefab_shifter_timer.rbf` | `fpga/subsystems/wirefab_harness.sv` | `fpga/host/wirefab_shifter_timer_test.c` | `0x57464142` (`WFAB`) | Polymorphic `LUT4` 16/16 truth-table sweep, I²C hardware clock stretching pause/resume, open-drain safety |
| `flexpsm_system.rbf` | `fpga/rtl/flexpsm_harness.sv` | `fpga/host/flexpsm_system_test.c` | `0x4650534D` (`FPSM`) | Complete unchanged ASIC `tt_um_segfault610_flexpsm`: **9 live tests** — Host SPI 15 MHz, UART 3M, SPI 5M, 10BASE-T + P0 edges, USB LS + SE0, LUT4 + Custom 16b, CAN 2.0A + bit-stuff/CRC-15, WS2812 800 kHz, Deadline `M` negative, Queue overflow/underflow guard |

---

## 2. Building the `.rbf` & `.dtbo` Images on Your PC

Build trees and `.rbf` binaries live outside Git in `/media/additional_space/FlexPSM_FPGA_build/images/`:

```bash
# Build any single image (4–5 min each) or all four:
./fpga/build_subsystem.sh psm16_core
./fpga/build_subsystem.sh bitassist_crc
./fpga/build_subsystem.sh wirefab_shifter_timer
./fpga/build_subsystem.sh flexpsm_system
# Or build all four in one command:
./fpga/build_subsystem.sh all
```

---

## 3. Loading an `.rbf` on the Chameleon96 (Two Methods)

### Method A — Live Device-Tree Overlay (Recommended: No Reboot, Takes 1 Second!)

Linux's FPGA Manager loads the `.rbf` into the Cyclone V fabric and enables the HPS-to-FPGA bridges live, without touching the SD card boot image (a reboot restores the board's default image):

```bash
# On the Chameleon96 as root (after copying <name>.rbf and <name>.dtbo to /lib/firmware/):
O=/sys/kernel/config/device-tree/overlays/flexpsm
[ ! -d "$O" ] || rmdir "$O"
mkdir "$O" && echo flexpsm_system.dtbo > "$O/path"
cat "$O/status"                                  # must print: applied
cat /sys/class/fpga_manager/fpga0/state          # must print: operating
devmem 0xFF230000 32                             # verify ID (e.g. 0x4650534D)
```

### Method B — Boot Partition `cv96.rbf` Swap + Reboot (Persistent Across Reboots)

If you prefer loading via U-Boot's `/dev/mmcblk0p1/cv96.rbf`:

```bash
# 1. Mount boot partition and ALWAYS verify a backup exists first:
mkdir -p /mnt/bp1
mount /dev/mmcblk0p1 /mnt/bp1
ls -la /mnt/bp1/cv96*.rbf
# If no backup exists yet: cp /mnt/bp1/cv96.rbf /mnt/bp1/cv96_backup.rbf

# 2. Copy your chosen compressed .rbf over cv96.rbf and reboot:
cp /root/flexpsm_tests/flexpsm_system.rbf /mnt/bp1/cv96.rbf
sync && umount /mnt/bp1 && reboot

# 3. After reboot (~90 s), verify ID register before running C tests:
devmem 0xFF230000 32

# To restore the original image anytime:
mount /dev/mmcblk0p1 /mnt/bp1 && cp /mnt/bp1/cv96_backup.rbf /mnt/bp1/cv96.rbf && sync && umount /mnt/bp1 && reboot
```

---

## 4. Compiling & Running the Standalone C Tests Directly on the Board

No Python or PC connection is required on the board — compile with the board's native `gcc`:

```bash
cd /root/flexpsm_tests
gcc -O2 -Wall -o psm16_core_test            psm16_core_test.c
gcc -O2 -Wall -o bitassist_crc_test         bitassist_crc_test.c
gcc -O2 -Wall -o wirefab_shifter_timer_test wirefab_shifter_timer_test.c
gcc -O2 -Wall -o flexpsm_system_test        flexpsm_system_test.c

# After loading the matching .rbf (via Method A overlay or Method B cv96.rbf):
./psm16_core_test
./bitassist_crc_test
./wirefab_shifter_timer_test
./flexpsm_system_test 500    # runs 500 randomized rounds per protocol!
```

---

## 5. Iterative Frontend Optimization & Standalone Image Results on Chameleon96 (60 MHz)

### 5.1 Full-System Iterative Optimization History (`flexpsm_system.rbf`)

| Build | Frontend / RTL Optimization | Slow 100°C Slack | Slow -40°C Slack | Cyclone V ALMs | M10K RAM |
|---|---|---:|---:|---:|---:|
| **Baseline** | Initial clean RTL | `-0.480 ns` (FAIL) | `-0.665 ns` (FAIL) | `4,247` (10%) | `4` |
| **Pass 1** | Shared CRC-4 + registered 1-hot MSB/mask + single Queue addr calc + 1-bit full | `+1.002 ns` (PASS) | `+0.839 ns` (PASS) | `3,981` (9%) | `4` |
| **Pass 2** | Registered `crc_in_byte` breaking `IMEM -> io_wdata -> CRC4` path | `+2.717 ns` (PASS) | `+2.746 ns` (PASS) | `3,938` (9%) | `4` |
| **Pass 3 (SRAM Timing)** | Registered `ir_reg` + `S_EXEC` IMEM pre-fetch (decouples IHP 7.5 ns SRAM read) | `+2.331 ns` (PASS) | `+2.226 ns` (PASS) | `3,954` (9%) | `4` |
| **Final (v2 Sign-Off RTL)** | Edge-blanked resync polish + `EXT_CLK` & continuous RX auto-reload fixes | **`+2.798 ns` (PASS)** | **`+3.000 ns` (PASS)** | **`3,942` (9%)** | `4` |

### 5.2 All Four Standalone Images Verified Live on Chameleon96 Hardware (`60.02 MHz`)

| Image (`.rbf`) | Slow 100°C Setup | Slow -40°C Setup | Cyclone V ALMs | Standalone C Test Result on Board |
|---|---:|---:|---:|---|
| `psm16_core.rbf` | `+5.330 ns` | `+5.325 ns` | `860` (2%) | **PASS** (`0x50534D31`, 25 cycles = 1 boot + 12×2, `Scratch0=0xE2`, `Scratch1=0x5A`, `M=1`, `IRQ=1`) |
| `bitassist_crc.rbf` | `+2.024 ns` | `+1.794 ns` | `1,025` (2%) | **PASS** (`0x42415354`, CRC-32 `0xCBF43926`, 1,000 random frames / 64 KB 0 errors, USB CRC-16 `0x118F`, CAN CRC-15 `0x5A81`) |
| `wirefab_shifter_timer.rbf` | `+6.151 ns` | `+6.085 ns` | `1,108` (3%) | **PASS** (`0x57464142`, LUT4 16/16, I²C clock stretch pause/resume, open-drain check) |
| `flexpsm_system.rbf` | `+2.798 ns` | `+3.000 ns` | `3,942` (9%) | **PASS (9/9)** (`0x4650534D`, 150 rounds each: UART 3M, SPI 5M, 10BASE-T + 74,712 P0 edges, USB LS + 13,200 SE0 cyc, LUT4/16b, CAN 2.0A + 1,560 stuffed edges, WS2812 800 kHz + 385 edges, Deadline `M=0->1->1->0`, Queue overflow/underflow guard) |

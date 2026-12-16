##############################################################################
## This file is part of 'axi-soc-ultra-plus-core'.
## It is subject to the license terms in the LICENSE.txt file found in the
## top-level directory of this distribution and at:
##    https://confluence.slac.stanford.edu/display/ppareg/LICENSE.html.
## No part of 'axi-soc-ultra-plus-core', including this file,
## may be copied, modified, propagated, or distributed except according to
## the terms contained in the LICENSE.txt file.
##############################################################################
##
## reflash_via_jtag.tcl -- JTAG-driven SD-boot reflash for the Zynq
## UltraScale+ boards in this submodule, with a documented recovery net.
##
## Usage (from an xsct/xsdb shell):
##   cd firmware/submodules/axi-soc-ultra-plus-core
##   xsdb   # or xsct on releases before Vitis 2026.1
##   source scripts/reflash_via_jtag.tcl
##   warm_inject_reflash /path/to/known-good/u-boot.elf
##
##   # Last resort only (see 2. below). The four ELFs are in the Yocto
##   # deploy directory, extracted from BOOT.BIN under boot.bin-extracted/
##   # (Yocto names bl31 arm-trusted-firmware.elf):
##   set d <build>/tmp/deploy/images/zynqmp-user/boot.bin-extracted
##   cold_recovery_reflash $d/pmufw.elf $d/fsbl.elf $d/u-boot.elf $d/arm-trusted-firmware.elf
##
## Two paths are provided, each independently bracketed by `connect` at the
## top and `disconnect` at the bottom, selecting targets only via
## `targets -set -filter {name =~ "..."}` (`-nocase` for the A53 core) --
## never a bare numeric target index.
##
## 1. warm_inject_reflash (normal path): halts the already-running APU core
##    (DDR is already initialized by the power-on FSBL) and downloads a
##    known-good u-boot.elf directly into DDR. Deliberately does not perform
##    a full system reset, which would re-sample the SD boot strap and boot
##    the OLD image, discarding the entire point of the warm inject.
##
##    Sets `configparams force-mem-accesses 1` before `stop`/`dow` --
##    without it, `dow` into a live target hits "Memory write error ...
##    MMU fault" because the debugger's memory writes go through whatever
##    address translation is currently active on the halted core; the
##    force flag routes them as raw physical-address writes instead.
##
##    Only run this against a target sitting at a single-core U-Boot
##    prompt (DDR warm, no OS loaded yet) -- not against a fully-booted
##    multi-core Linux OS. Halting only the A53 #0 core while the other
##    cores keep running an SMP kernel starves the halted core of its
##    scheduler/IPI duties and triggers RCU stalls on the still-running
##    cores. If this is attempted against a running OS by mistake, resume
##    the halted core with `con` (no `dow`, no reset) to let the kernel
##    catch back up; do not `rst -system` to "fix" it.
##
##    From the resulting JTAG-loaded U-Boot prompt, drive the actual SD write
##    over the serial console:
##      setenv serverip 10.0.0.1
##      run netdhcp
##      mmc dev 0 && mmc rescan
##      tftpboot 0x10000000 BOOT.BIN
##      fatwrite mmc 0:1 0x10000000 BOOT.BIN ${filesize}
##      tftpboot 0x10000000 image.ub
##      fatwrite mmc 0:1 0x10000000 image.ub ${filesize}
##      reset
##    The JTAG-loaded U-Boot starts with an empty ipaddr, so `run netdhcp`
##    gets one by DHCP and keeps the serverip set above (a site without DHCP
##    sets ipaddr and netmask instead).
##    `fatwrite mmc 0:1` is the FAT-partition, filename-addressed write
##    primitive -- it mirrors the read-side `fatload` the distro-boot script
##    already uses. Never use raw `mmc write`: it targets absolute LBA
##    offsets with no FAT-filesystem awareness and can corrupt the
##    partition table, image.ub, or a stray uboot.env living in the same
##    FAT partition.
##
##    CAUTION (RFSoC 4x2): `fatwrite mmc 0:1` is BROKEN on this board's
##    1 GiB FAT32 boot partition under U-Boot 2026.01 -- a corrupt FSInfo
##    free-count makes every write fail with a bogus "no space left"
##    (see NETBOOT_BRINGUP_NOTES.md Section 4). The fatwrite sequence above
##    is the generic Zynq pattern, retained for boards where it works; on
##    the RFSoC 4x2 the proven SD-write path is to boot Linux and `cp` the
##    new file onto the mounted VFAT boot partition instead. If JTAG
##    recovery leaves you at a U-Boot prompt and you cannot boot Linux to
##    run `cp`, reflash the SD card out-of-band rather than trusting
##    fatwrite.
##
## 2. cold_recovery_reflash (last-resort path): used only if
##    warm_inject_reflash cannot reach a live U-Boot prompt (DDR was never
##    initialized this power cycle -- FSBL never ran). Overrides the sampled
##    boot-mode register (no physical SD/JTAG switch access is available)
##    and drives the full PMU -> FSBL -> ATF (bl31.elf) + U-Boot download
##    chain, following the UG1137 JTAG boot sequence. The
##    jtag_mode_val override MUST be verified against UG1085's
##    CRL_APB.BOOT_MODE_USER encoding -- or empirically, by comparing the
##    mrd -force reads below before and after the override -- before this
##    path is trusted for a real recovery; do not trust a third-party value
##    blind (0x0100 has been confirmed on the RFSoC 4x2). Rehearse this path
##    once against the current known-good image before ever depending on it
##    for a real recovery.
##
##    The override survives `rst -system`, so expect a reset after the
##    recovery (including a U-Boot `reset`) to come back up in JTAG mode
##    rather than boot the SD card. Power-cycle the board, or clear the
##    override first (`mwr 0xFF5E0200 0` from xsdb on the PSU target).
##############################################################################

proc warm_inject_reflash {uboot_elf} {
    connect
    configparams force-mem-accesses 1
    targets -set -nocase -filter {name =~ "*A53*#0*"}
    stop
    dow $uboot_elf
    con
    disconnect
    puts "warm_inject_reflash: $uboot_elf loaded and running from DDR."
    puts "Drive the fatwrite reflash sequence from the serial console now (see header comment)."
}

proc cold_recovery_reflash {pmufw_elf fsbl_elf uboot_elf bl31_elf {jtag_mode_val 0x0100}} {
    connect

    targets -set -filter {name =~ "PSU"}
    stop
    set before [mrd -force 0xFF5E0200]
    puts "BOOT_MODE_USER before override = $before"
    mwr 0xFF5E0200 $jtag_mode_val
    set after [mrd -force 0xFF5E0200]
    puts "BOOT_MODE_USER after override  = $after"
    rst -system
    after 2000

    # The PMU only appears on the debug chain once the CSU JTAG security
    # gates are open (UG1137, Loading PMU Firmware in JTAG Boot Mode)
    targets -set -filter {name =~ "PSU"}
    mwr 0xffca0038 0x1ff
    after 500

    targets -set -filter {name =~ "MicroBlaze PMU"}
    dow $pmufw_elf
    con
    after 500

    # In JTAG boot mode A53 #0 is held in reset: release it and run the FSBL
    # there, then give it time to initialize DDR before halting it
    targets -set -nocase -filter {name =~ "*A53*#0*"}
    rst -processor
    dow $fsbl_elf
    con
    after 5000
    stop

    # ATF's default console is UART0 (ZYNQMP_CONSOLE=cadence0). On boards
    # whose console is UART1 (e.g. RFSoC 4x2) the FSBL leaves UART0 in reset,
    # and ATF then spins forever in its first putc. Clearing the reset is a
    # no-op on boards that already use UART0.
    targets -set -filter {name =~ "PSU"}
    mask_write 0xFF5E0238 0x2 0x0
    targets -set -nocase -filter {name =~ "*A53*#0*"}

    # U-Boot runs on top of ATF (bl31), which must be loaded too; con starts
    # at the bl31 entry point, which then hands off to U-Boot
    dow $uboot_elf
    dow $bl31_elf
    con

    disconnect
    puts "cold_recovery_reflash: PMU/FSBL/ATF/U-Boot chain loaded from JTAG. Verify at the serial console."
}

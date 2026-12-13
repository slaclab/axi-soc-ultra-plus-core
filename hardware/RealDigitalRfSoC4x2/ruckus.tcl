# Load RUCKUS environment and library
source $::env(RUCKUS_PROC_TCL)

#########################################################################################
# The RFSoC 4x2 board files are not in the Xilinx Board Store. Get them from RealDigital:
#    https://github.com/RealDigitalOrg/RFSoC4x2-BSP   (board_files/rfsoc4x2/1.0)
# then make Vivado find them, for example in your Vivado_init.tcl (see UG895):
#########################################################################################
# set_param board.repoPaths [list "<path-to>/RFSoC4x2-BSP/board_files"]
# (or copy board_files/rfsoc4x2 into <Vivado_install>/data/boards/board_files/)
#########################################################################################

#########################################################################################
# Usefule Development Notes and URLs:
#########################################################################################
# https://www.realdigital.org/hardware/rfsoc-4x2
# https://casper-toolflow.readthedocs.io/projects/tutorials/en/latest/tutorials/rfsoc/tut_getting_started.html
#########################################################################################

# Check for version 2023.1 of Vivado (or later)
if { [VersionCheck 2023.1] < 0 } {exit -1}

# Check for valid FPGA
if { $::env(PRJ_PART) != "xczu48dr-ffvg1517-2-e" } {
   puts "\n\nERROR: PRJ_PART must be either xczu48dr-ffvg1517-2-e in the Makefile\n\n"; exit -1
}

# Set the board part
set_property board_part realdigital.org:rfsoc4x2:part0:1.0 [current_project]

# Load shared source code
loadRuckusTcl "$::DIR_PATH/../../shared"
loadConstraints -dir "$::DIR_PATH/xdc"

# Load the common source code
loadSource -lib axi_soc_ultra_plus_core -dir "$::DIR_PATH/rtl"

# Load the block design
if  { $::env(VIVADO_VERSION) >= 2023.1 } {
   set bdVer "2023.1"
}
loadBlockDesign -path "$::DIR_PATH/bd/${bdVer}/AxiSocUltraPlusCpuCore.bd"
# loadBlockDesign -path "$::DIR_PATH/bd/${bdVer}/AxiSocUltraPlusCpuCore.tcl"

# Load IP cores
loadIpCore -dir "$::DIR_PATH/ip"

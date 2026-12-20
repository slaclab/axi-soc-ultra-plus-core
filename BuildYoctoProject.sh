#!/bin/bash
##############################################################################
## This file is part of 'axi-soc-ultra-plus-core'.
## It is subject to the license terms in the LICENSE.txt file found in the
## top-level directory of this distribution and at:
##    https://confluence.slac.stanford.edu/display/ppareg/LICENSE.html.
## No part of 'axi-soc-ultra-plus-core', including this file,
## may be copied, modified, propagated, or distributed except according to
## the terms contained in the LICENSE.txt file.
##############################################################################

## Clear terminal output
#echo -ne "\033c"

function show_help {
   echo "USAGE: $0 -p PATH -n NAME -h HWTYPE -x XSA -T PATH -l LANES -d DESTS -t TXCNT -r RXCNT -s BUFFSZ [-i IMAGE] [-m MODE] [-e] [-c]"
   echo ""
   echo "Required:"
   echo " -p PATH      - Path to the build dir"
   echo " -n NAME      - Target name"
   echo " -h HWTYPE    - Hardware type, must match a directory name in axi-soc-ultra-plus-core/hardware"
   echo " -x XSA       - Path to the XSA file"
   echo " -T PATH      - Path to the firmware/ directory (usually just above the build/ directory)"
   echo " -l LANES     - Number of DMA lanes"
   echo " -d DESTS     - Number of DEST per lane"
   echo " -t TXCNT     - Number of DMA TX buffers"
   echo " -r RXCNT     - Number of DMA RX buffers"
   echo " -s BUFFSZ    - DMA buffer size in bytes"
   echo ""
   echo "Optional:"
   echo " -i IMAGE     - Name of the target image (Default: petalinux-image-minimal)"
   echo " -m MODE      - U-Boot boot mode (Default: sd-only):"
   echo "                  'sd-only'   skips netboot entirely; fastest boot, no TFTP server needed"
   echo "                  'fallback'  tries TFTP first, then boots from SD if that fails"
   echo "                  'tftp-only' tries TFTP first, then halts instead of booting from SD"
   echo " -e           - Activate the Yocto environment and drop into a shell in the build dir"
   echo "                (instead of running bitbake)"
   echo " -c           - Force reconfigure if the project has already been configured"
   echo " -H           - Show this help text"
   exit 1
}

doConfigure=0
image=petalinux-image-minimal
uboot_netboot_mode=sd-only
modeExplicit=0
activateEnv=0
while getopts p:n:h:x:l:d:t:r:s:ceHT:i:m: flag
do
    case "${flag}" in
        p) path=${OPTARG};;
        n) name=${OPTARG};;
        h) hwType=${OPTARG};;
        x) xsa=${OPTARG};;
        l) numLane=${OPTARG};;
        d) numDest=${OPTARG};;
        t) dmaTxBuffCount=${OPTARG};;
        r) dmaRxBuffCount=${OPTARG};;
        s) dmaBuffSize=${OPTARG};;
        c) doConfigure=1;;
        e) activateEnv=1;;
        T) projTop=${OPTARG};;
        i) image=${OPTARG};;
        m) uboot_netboot_mode=${OPTARG}; modeExplicit=1;;
        H) show_help;;
        *) show_help;;
    esac
done

case "$uboot_netboot_mode" in
   sd-only|fallback|tftp-only) ;;
   *) echo "Invalid -m MODE '$uboot_netboot_mode' (expected 'sd-only', 'fallback' or 'tftp-only')"; show_help;;
esac

##############################################################################
# In 'tftp-only' mode U-Boot fetches the PL bitstream over TFTP and 'fpga load's
# it before booting, so the copy that meta-xilinx bakes into BOOT.BIN is dead
# weight: it makes BOOT.BIN ~34MB instead of <2MB (a large cost when flashing
# QSPI/NAND over JTAG), and because the FSBL programs it at power-on it also
# masks whether the network bitstream actually loaded. Dropping it is the
# BIF_BITSTREAM_ATTR mechanism described in docs/how-to/tftp_network_boot.rst.
#
# 'sd-only' and 'fallback' must keep the bitstream: they can boot with no
# network, and nothing else would program the PL.
##############################################################################

function setBitstreamAttr {
   local localConf=$1
   local attr="bitstream"
   if [ "$uboot_netboot_mode" = "tftp-only" ]; then
      attr=""
   fi
   if grep -q '^BIF_BITSTREAM_ATTR = ' "$localConf"; then
      sed -i "s|^BIF_BITSTREAM_ATTR = .*|BIF_BITSTREAM_ATTR = \"${attr}\"|" "$localConf"
   else
      echo "BIF_BITSTREAM_ATTR = \"${attr}\"" >> "$localConf"
   fi
   echo "BOOT.BIN bitstream: $([ -z "$attr" ] && echo "omitted (tftp-only)" || echo "embedded")"
}

if [ -z "$name" ] || [ -z "$path" ] || [ -z "$hwType" ] || [ -z "$xsa" ] || [ -z "$projTop" ] || \
   [ -z "$numLane" ] || [ -z "$numDest" ] || [ -z "$dmaTxBuffCount" ] || [ -z "$dmaRxBuffCount" ] || [ -z "$dmaBuffSize" ]
then
   echo "Missing required parameter"
   show_help
fi

# Make the path arguments absolute: they are used after cd $proj_dir
xsa=$(realpath -m "$xsa")
projTop=$(realpath -m "$projTop")
path=$(realpath -m "$path")

##############################################################################
# Generate commonly used local variables
##############################################################################

Name=$name # unmodified copy
name="${name,,}" # lower case to prevent [uppercase-pn] warning
axi_soc_ultra_plus_core=$(dirname $(readlink -f $0))
aes_stream_drivers=$(realpath $axi_soc_ultra_plus_core/../aes-stream-drivers)
hwDir=$axi_soc_ultra_plus_core/hardware/$hwType
imageDump=${xsa%.*}.linux.tar.gz
proj_dir=$(realpath -m "$path/$Name")

##############################################################################
# Check total buffer size
##############################################################################

TOTAL_BUFFER_SIZE=$(( (dmaTxBuffCount + dmaRxBuffCount) * dmaBuffSize ))
MAX_BUFFER_SIZE=$((0x60000000)) # 1.5 GB (1610612736 bytes)
if (( TOTAL_BUFFER_SIZE > MAX_BUFFER_SIZE )); then
   HUMAN_SIZE=$(numfmt --to=iec-i --suffix=B --format="%.2f" "$TOTAL_BUFFER_SIZE")
   HEX_SIZE=$(printf "0x%X" "$TOTAL_BUFFER_SIZE")
   echo "Error: Total buffer size exceeds 1.5 GB (0x60000000)."
   echo "Current size: $HUMAN_SIZE ($HEX_SIZE)"
   exit 1
fi

##############################################################################
# Check for missing system packages before we start
##############################################################################

missing=0
for tool in bash curl chrpath diffstat dtc git gzip lz4c mkimage; do
   command -v "$tool" >/dev/null 2>&1 || { echo "Missing package: $tool"; missing=1; }
done
if [ $missing -ne 0 ]; then
   echo ""
   echo "You can install the missing packages with:"
   echo "sudo apt update"
   echo "sudo apt install -y bash curl chrpath device-tree-compiler diffstat git gzip liblz4-tool u-boot-tools"
   exit 1
fi

##############################################################################
# Utils
##############################################################################

function die {
    echo "$@"
    exit 1
}

##############################################################################
# Misc. file and dir checking
##############################################################################

# Check if the directory exists
if [ ! -d "$hwDir" ]
then
   echo "hwDir=$hwDir does NOT exist"
   exit 1
fi

# Check if the Yocto zynqmp-user.conf file exists
if [ ! -f "$hwDir/Yocto/zynqmp-user.conf" ]; then
   echo "File $hwDir/Yocto/zynqmp-user.conf does NOT exist"
   exit 1
fi

# Check if the directory exists
if [ ! -d "$hwDir/Yocto/recipes-bsp" ]
then
   echo "$hwDir/Yocto/recipes-bsp does NOT exist"
   exit 1
fi

# Check if the XSA file exists and has .xsa extension
if [ ! -f "$xsa" ] || [[ "${xsa##*.}" != "xsa" ]]; then
   echo "File $xsa does NOT exist or is not a .xsa file"
   exit 1
fi

##############################################################################
# Print these variables to help with debugging
##############################################################################

echo "Build Output Path: $path";
echo "Project Name: $Name";
echo "Hardware Type: $hwType";
echo "XSA File Path: $xsa";
echo "Image File Path: $imageDump";
echo "Number of DMA lanes: $numLane";
echo "Number of DEST per lane: $numDest";
echo "Number of DMA TX Buffers: $dmaTxBuffCount";
echo "Number of DMA RX Buffers: $dmaRxBuffCount";
echo "DMA Buffer Size: $dmaBuffSize Bytes";
echo "$axi_soc_ultra_plus_core"
echo "$aes_stream_drivers"

##############################################################################
# Setup the 'repo' executable
##############################################################################

# Download the Repo script & Make it executable
repo_dir=$(realpath -m "$path/bin")
repo="$repo_dir/repo"
mkdir -p $repo_dir
if [ ! -f $repo ]
then
   curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o $repo.tmp || die "Failed to download the repo launcher"
   chmod a+x $repo.tmp
   mv $repo.tmp $repo
fi

# Add repo_dir to your $PATH
if [[ ":$PATH:" != *":$repo_dir:"* ]]; then
   export PATH="$repo_dir:$PATH"
fi

##############################################################################
# Create the Yocto project
##############################################################################

# Check for XSA mismatch
if [ -f $proj_dir/.build_stamp ]
then
   FILE=$(cat $proj_dir/.build_stamp)
   if [ "$FILE" != "$(readlink -f "$xsa")" ]
   then
      echo "XSA file does not match .build_stamp; building from scratch..."
      doConfigure=1
   fi
fi

# Configure if we haven't already, or start from scratch
if [ ! -f $proj_dir/.build_stamp ] || [ $doConfigure -eq 1 ]
then

   # Remove older build and start from clean state
   if [ -d $proj_dir ]
   then
      echo "Remove existing project if it already exists ..."
      rm -rf $proj_dir
   fi

   # Create the project
   mkdir $proj_dir && cd $proj_dir
   yes y | repo init -u https://github.com/Xilinx/yocto-manifests.git -b rel-v2026.1 || die "repo init failed"
   repo sync || die "repo sync failed"

   # Xilinx environment specific Yocto setup and automation scripts
   BDIR=build source setupsdk > /dev/null || die "source setupsdk failed"

   ##############################################################################
   # Importing Hardware Configuration
   ##############################################################################

   # Create a new layer for your custom hardware configuration
   bitbake-layers create-layer $proj_dir/sources/meta-user || die "bitbake-layers create-layer meta-user failed"
   bitbake-layers add-layer    $proj_dir/sources/meta-user || die "bitbake-layers add-layer meta-user failed"

   # Create the conf/machine/zynqmp-user.conf
   mkdir $proj_dir/sources/meta-user/conf/machine
   cp -rfL $axi_soc_ultra_plus_core/shared/Yocto/zynqmp-user.conf $proj_dir/sources/meta-user/conf/machine/zynqmp-user.conf
   cat $hwDir/Yocto/zynqmp-user.conf                           >> $proj_dir/sources/meta-user/conf/machine/zynqmp-user.conf
   echo "HDF_PATH = \"$xsa\""                                  >> $proj_dir/sources/meta-user/conf/machine/zynqmp-user.conf

   # Set the machine & hostname in conf/local.conf
   sed -i "/MACHINE ??=/c\MACHINE ??= \"zynqmp-user\"" $proj_dir/build/conf/local.conf
   echo ""                                          >> $proj_dir/build/conf/local.conf
   echo "# Custom Configurations "                  >> $proj_dir/build/conf/local.conf
   echo "hostname:pn-base-files = \"$Name\""        >> $proj_dir/build/conf/local.conf

   # Record useful variables
   echo "PROJ_TOP=\"$projTop\"" >> $proj_dir/build/conf/local.conf

   # Keep the sstate-cache in a location outside the proj_dir to make sure it is
   # not deleted when re-running the build. Use of sstate-cache allows for re-use
   # of already build components which should significantly speed up build time
   # (except for the first time).
   sstate_dir=$path
   sed -i "/^#SSTATE_DIR ?= /c\SSTATE_DIR ?= \"$sstate_dir/sstate-cache\"" $proj_dir/build/conf/local.conf

   ##############################################################################
   # Add the hardware specific BSP
   ##############################################################################

   # Copy the meta layers from local source
   ln -s $hwDir/Yocto/recipes-bsp $proj_dir/sources/meta-user/recipes-bsp

   ##############################################################################
   # Add the axi-stream-dma & axi_memory_map kernel modules
   ##############################################################################

   # Copy the meta layers from local source
   ln -s $aes_stream_drivers/Yocto/recipes-kernel $proj_dir/sources/meta-user/recipes-kernel
   if [ -d $aes_stream_drivers/Yocto/recipes-tests ]; then
      ln -s $aes_stream_drivers/Yocto/recipes-tests $proj_dir/sources/meta-user/recipes-tests

      # Install the samples/tests (provided only by the recipes-tests layer)
      echo "IMAGE_INSTALL:append = \" axidmasamples\"" >> $proj_dir/build/conf/local.conf
   fi

   # Set DMA settings in the local.conf
   echo "DMA_TX_BUFF_COUNT = \"${dmaTxBuffCount}\"" >> $proj_dir/build/conf/local.conf
   echo "DMA_RX_BUFF_COUNT = \"${dmaRxBuffCount}\"" >> $proj_dir/build/conf/local.conf
   echo "DMA_BUFF_SIZE = \"${dmaBuffSize}\""        >> $proj_dir/build/conf/local.conf

   # Set the shared U-Boot netboot hook's build-time mode in the local.conf
   echo "UBOOT_NETBOOT_MODE = \"${uboot_netboot_mode}\"" >> $proj_dir/build/conf/local.conf
   setBitstreamAttr "$proj_dir/build/conf/local.conf"

   ##############################################################################
   # Add axi-soc-ultra-plus-core's recipes-apps
   ##############################################################################

   # Copy the meta layers from local source
   ln -s $axi_soc_ultra_plus_core/shared/Yocto/recipes-apps $proj_dir/sources/meta-user/recipes-apps

   # Add the shared netboot-hooks BitBake layer (u-boot-xlnx netboot env override)
   bitbake-layers add-layer "$axi_soc_ultra_plus_core/shared/Yocto" || die "bitbake-layers add-layer $axi_soc_ultra_plus_core/shared/Yocto failed"

   # Update Application with user configuration
   echo "DMA_NUM_LANES = \"${numLane}\"" >> $proj_dir/build/conf/local.conf
   echo "DMA_NUM_DEST  = \"${numDest}\"" >> $proj_dir/build/conf/local.conf

   # Check if including RFDC utility
   if grep -q 'MACHINE_FEATURES:append = " rfsoc"' "$hwDir/Yocto/zynqmp-user.conf"; then
      echo "MACHINE_FEATURES=rfsoc detected: Including RFDC utility"
      echo "IMAGE_INSTALL:append = \" pyrfdc\"" >> $proj_dir/sources/meta-user/conf/layer.conf
   fi

   # Install common debugging tools
   echo "IMAGE_INSTALL:append = \" valgrind perf\"" >> $proj_dir/sources/meta-user/conf/layer.conf
   echo "EXTRA_IMAGE_FEATURES += \"tools-debug\"" >> $proj_dir/sources/meta-user/conf/layer.conf

   ##############################################################################
   # Add shared user provided layers
   ##############################################################################

   if [ -d "$projTop/shared/Yocto" ]
   then
      for d in "$projTop/shared/Yocto/meta-"*
      do
         if [ -d "$d" ]
         then
            echo "Adding layer $d"
            bitbake-layers add-layer "$d" || die "bitbake-layers add-layer $d failed"
         fi
      done
   fi

   ##############################################################################
   # Add user provided layers for this specific fw target
   ##############################################################################

   if [ -d "$projTop/targets/$Name" ];
   then
      for d in "$projTop/targets/$Name/meta-"*
      do
         if [ -d "$d" ]
         then
            echo "Adding layer $d"
            bitbake-layers add-layer "$d" || die "bitbake-layers add-layer $d failed"
         fi
      done
   fi

   ##############################################################################
   # Append any user-provided configuration data
   ##############################################################################
   if [ -f "$projTop/shared/Yocto/local.conf" ]
   then
      echo -e "\n#====== > $projTop/shared/Yocto/local.conf < ======#" >> "$proj_dir/build/conf/local.conf"
      cat "$projTop/shared/Yocto/local.conf" >> "$proj_dir/build/conf/local.conf"
   fi

   # Write out a build stamp with the XSA path, only once the configure steps have run
   echo "$(readlink -f "$xsa")" > $proj_dir/.build_stamp
else
   # cd to project dir in preparation for build
   cd $proj_dir

   # Xilinx environment specific Yocto setup and automation scripts
   BDIR=build source setupsdk > /dev/null || die "source setupsdk failed"
fi

##############################################################################
# Re-sync an explicitly requested -m MODE on an existing project
##############################################################################

# UBOOT_NETBOOT_MODE is only written to local.conf on a fresh/-c configure, so
# without this a plain re-run would silently ignore -m and rebuild the mode the
# project was originally configured with. Switching an already-built board to
# sd-only is exactly the case that hits this, so keep the two in sync.
#
# Gated on -m being passed explicitly: editing UBOOT_NETBOOT_MODE in local.conf
# by hand and re-running bitbake is a supported way to switch modes without a
# reconfigure, and an unconditional rewrite would silently revert it.
if [ $modeExplicit -eq 1 ]
then
   localConf="$proj_dir/build/conf/local.conf"
   if grep -q '^UBOOT_NETBOOT_MODE = ' "$localConf"
   then
      sed -i "s|^UBOOT_NETBOOT_MODE = .*|UBOOT_NETBOOT_MODE = \"${uboot_netboot_mode}\"|" "$localConf"
   else
      echo "UBOOT_NETBOOT_MODE = \"${uboot_netboot_mode}\"" >> "$localConf"
   fi
   setBitstreamAttr "$localConf"
   echo "U-Boot boot mode: ${uboot_netboot_mode}"
fi

##############################################################################
# Re-sync the -l/-d/-t/-r/-s DMA settings on every run
##############################################################################

# The DMA settings are only appended to local.conf on a fresh/-c configure, so
# without this a plain re-run would silently ignore new -l/-d/-t/-r/-s values
# and rebuild with the ones the project was originally configured with. Unlike
# -m these options are required on every invocation, so always rewrite them.
# The match tolerates extra spaces before '=' (DMA_NUM_DEST is written with two).
localConf="$proj_dir/build/conf/local.conf"
for kv in "DMA_NUM_LANES=${numLane}" "DMA_NUM_DEST=${numDest}" \
          "DMA_TX_BUFF_COUNT=${dmaTxBuffCount}" "DMA_RX_BUFF_COUNT=${dmaRxBuffCount}" \
          "DMA_BUFF_SIZE=${dmaBuffSize}"
do
   key=${kv%%=*}
   val=${kv#*=}
   if grep -q "^${key} *= " "$localConf"
   then
      oldVal=$(sed -n "s|^${key} *= *\"\(.*\)\".*|\1|p" "$localConf" | tail -1)
      [ "$oldVal" = "$val" ] || echo "Updating ${key} in local.conf: \"${oldVal}\" -> \"${val}\""
      sed -i "s|^${key} *= .*|${key} = \"${val}\"|" "$localConf"
   else
      echo "${key} = \"${val}\"" >> "$localConf"
   fi
done

##############################################################################
# Activate the environment instead of building, if -e was requested
##############################################################################

# setupsdk has been sourced by both the fresh-configure and existing-project
# paths above, so the Yocto environment is live here. exec into an interactive
# shell rather than returning: this script is a child process of the caller, so
# a plain exit could not hand back either the working directory or the
# environment, which is the whole point of -e.
if [ $activateEnv -eq 1 ]
then
   cd "$proj_dir/build"
   echo "Yocto environment active in $proj_dir/build. Type 'exit' to return."
   exec "${SHELL:-bash}" -i
fi

##############################################################################
# Build Everything!
##############################################################################

bitbake "${image}" || die "bitbake ${image} returned non-zero. Aborting."

# Resolve the deploy directory from BitBake itself (local.conf may override
# TMPDIR / DEPLOY_DIR_IMAGE). Do NOT use the shell environment's TMPDIR —
# that is the generic POSIX temp-dir variable (commonly exported by CI and
# tooling) and is unrelated to BitBake's TMPDIR.
deploy_dir=$(bitbake-getvar --value DEPLOY_DIR_IMAGE 2>/dev/null | tail -1)
if [ -z "$deploy_dir" ] || [ ! -d "$deploy_dir" ]; then
  deploy_dir="$proj_dir/build/tmp/deploy/images/zynqmp-user"
fi

# Resolve the ramdisk that image.ub packs. A -i image target (it has an
# IMGDEPLOYDIR) packs its own cpio.gz, named after IMAGE_LINK_NAME: most images
# carry the ".rootfs" IMAGE_NAME_SUFFIX, while petalinux-image-minimal and the
# initramfs images clear it. A non-image -i target keeps the default ramdisk.
ramdisk_image=petalinux-image-minimal
ramdisk_file=petalinux-image-minimal-zynqmp-user.cpio.gz
if [ -n "$(bitbake-getvar -r "${image}" --value IMGDEPLOYDIR 2>/dev/null | tail -1)" ]; then
  ramdisk_image=${image}
  ramdisk_file="$(bitbake-getvar -r "${image}" --value IMAGE_LINK_NAME 2>/dev/null | tail -1).cpio.gz"
fi

# Check if we need to manual run xilinx-bootbin
if [ ! -f "$deploy_dir/boot.bin" ]; then
    echo "boot.bin not found. Running bitbake xilinx-bootbin..."
    bitbake xilinx-bootbin || die "bitbake xilinx-bootbin returned non-zero. Aborting."
fi

##############################################################################
# The bitstream only reaches the deploy dir as a xilinx-bootbin dependency:
# that recipe builds DEPENDS from BIF_PARTITION_ATTR, mapping the 'bitstream'
# entry to virtual/bitstream. In 'tftp-only' mode BIF_BITSTREAM_ATTR is empty
# to keep the bitstream out of BOOT.BIN, which also drops virtual/bitstream
# from that dependency list, so download-<machine>.bit is never built.
#
# system.bit is still required in that mode: it is the file the TFTP server
# serves and U-Boot's loadpl_net fetches to program the PL. Build the provider
# directly so the deploy dir has it regardless of the BIF. Ask for the virtual
# target rather than a recipe name, so whichever provider the machine selects
# is used (bitstream-extraction on this XSCT-based BSP).
##############################################################################
if [ ! -f "$deploy_dir/download-zynqmp-user.bit" ]; then
    echo "download-zynqmp-user.bit not found. Running bitbake virtual/bitstream..."
    bitbake virtual/bitstream || die "bitbake virtual/bitstream returned non-zero. Aborting."
fi

##############################################################################
# Package all the images into a .tar.gz
##############################################################################

# mkdir custom image dump dir (if not existing)
mkdir -p $proj_dir/linux

# Remove the previous run's outputs, so a failed step below cannot ship a stale file
rm -f $proj_dir/linux/system.bit $proj_dir/linux/BOOT.BIN $proj_dir/linux/boot.scr \
      $proj_dir/linux/zynqmp_fsbl.elf $proj_dir/linux/image.ub $proj_dir/linux/ip

# Go to deploy image dir
cd $deploy_dir

# Copy over the .bit, BOOT.BIN, boot.scr and FSBL files
#
# The FSBL is packaged as linux/zynqmp_fsbl.elf, the path that
# program_qspi_flash.sh and program_nand_flash.sh probe when -e is not given.
# program_flash requires -fsbl for ZynqMP and has no fallback, and the generic
# FSBL that Vitis bundles carries a reference PS/DDR configuration, so on a
# custom carrier it hangs with "Timed out while waiting for FSBL to complete".
# Shipping the FSBL built from this design's .xsa is what lets JTAG flash
# programming work without the caller locating the Yocto deploy dir by hand.
cp -rfL download-zynqmp-user.bit $proj_dir/linux/system.bit
cp -rfL boot.bin                 $proj_dir/linux/BOOT.BIN
cp -rfL boot.scr                 $proj_dir/linux/boot.scr
cp -rfL fsbl-zynqmp-user.elf     $proj_dir/linux/zynqmp_fsbl.elf

# Create the image.ub
cp -rfL Image linux.bin
# Remove compressed image if exists as gzip force would have some side effects
# other than overwriting the output file
if [ -f linux.bin.gz ]; then
    rm -f linux.bin.gz
fi
gzip -k linux.bin
cp $axi_soc_ultra_plus_core/shared/Yocto/image.its .
# image.its hardcodes the default image's ramdisk: point it at the one resolved above
sed -i -e "s|description = \"petalinux-image-minimal\"|description = \"${ramdisk_image}\"|" \
       -e "s|petalinux-image-minimal-zynqmp-user.cpio.gz|${ramdisk_file}|" image.its
[ -f "${ramdisk_file}" ] || die "${ramdisk_file} not found in $deploy_dir"
mkimage -f image.its $proj_dir/linux/image.ub  > /dev/null || die "mkimage failed to build image.ub"

# Default file list
fileList="linux/system.bit linux/BOOT.BIN linux/boot.scr linux/image.ub linux/zynqmp_fsbl.elf"

if [[ -v SOC_IP_STATIC ]]; then
   # File list with static IP
   echo "$SOC_IP_STATIC" > "$proj_dir/linux/ip"
   fileList="$fileList linux/ip"
fi

# Check all files and collect missing ones
missingFiles=$(
    for file in $fileList; do
        [ ! -f "$proj_dir/$file" ] && echo "Missing: $proj_dir/$file"
    done
)

# If any files were missing, print and exit
if [ -n "$missingFiles" ]; then
    echo "$missingFiles"
    echo "Error: One or more required files are missing. Aborting."
    exit 1
fi

# Dump a compressed tarball of all the required build output files
cd $proj_dir && tar -czf $imageDump $fileList || die "Failed to write $imageDump"

echo "########################################################################"
echo "Release File List: $fileList"
echo "########################################################################"
echo "linux.tar.gz image path: $imageDump"
echo "########################################################################"

##############################################################################

# vim: et sw=3 ts=3

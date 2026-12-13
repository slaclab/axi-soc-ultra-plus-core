#
# This file is the startup-app-init recipe.
#

SUMMARY = "Simple startup-app-init application"
SECTION = "Yocto/apps"
LICENSE = "MIT"

LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

SRC_URI = "file://startup-app-init.in \
           file://startup-app-init.service \
"

S = "${WORKDIR}"

FILESEXTRAPATHS:prepend := "${THISDIR}/files:"

inherit update-rc.d systemd

RDEPENDS:${PN} += " \
   python3 \
   axiversiondump \
   roguetcpbridge \
"

INITSCRIPT_NAME = "startup-app-init"
INITSCRIPT_PARAMS = "start 99 5 ."

SYSTEMD_PACKAGES = "${PN}"
SYSTEMD_SERVICE:${PN} = "startup-app-init.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

do_install() {
        # Render the lane/tdest counts (roguetcpbridge) and driver defaults from the
        # untouched .in template, so a changed DMA_* value is applied when do_install
        # re-runs. The template is named .in so that build dirs whose WORKDIR copy was
        # consumed by the old in-place sed get a fresh do_unpack after this change.
        sed -e "s/@DMA_NUM_LANES@/${DMA_NUM_LANES}/g" \
            -e "s/@DMA_NUM_DEST@/${DMA_NUM_DEST}/g" \
            -e "s/@DMA_TX_BUFF_COUNT@/${DMA_TX_BUFF_COUNT}/g" \
            -e "s/@DMA_RX_BUFF_COUNT@/${DMA_RX_BUFF_COUNT}/g" \
            -e "s/@DMA_BUFF_SIZE@/${DMA_BUFF_SIZE}/g" \
            ${WORKDIR}/startup-app-init.in > ${B}/startup-app-init

        if ${@bb.utils.contains('DISTRO_FEATURES', 'sysvinit', 'true', 'false', d)}; then
                install -d ${D}${sysconfdir}/init.d/
                install -m 0755 ${B}/startup-app-init ${D}${sysconfdir}/init.d/
        fi

        install -d ${D}${bindir}
        install -m 0755 ${B}/startup-app-init ${D}${bindir}/
        install -d ${D}${systemd_system_unitdir}
        install -m 0644 ${WORKDIR}/startup-app-init.service ${D}${systemd_system_unitdir}
}

FILES:${PN} += "${@bb.utils.contains('DISTRO_FEATURES','sysvinit','${sysconfdir}/*', '', d)}"

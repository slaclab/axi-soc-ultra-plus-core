#-----------------------------------------------------------------------------
# This file is part of the 'axi-soc-ultra-plus-core'. It is subject to
# the license terms in the LICENSE.txt file found in the top-level directory
# of this distribution and at:
#    https://confluence.slac.stanford.edu/display/ppareg/LICENSE.html.
# No part of the 'axi-soc-ultra-plus-core', including this file, may be
# copied, modified, propagated, or distributed except according to the terms
# contained in the LICENSE.txt file.
#-----------------------------------------------------------------------------

import os
from pydm import Display
from qtpy.QtWidgets import (QVBoxLayout, QTabWidget)

from pyrogue.pydm.widgets import DebugTree
from pyrogue.pydm.widgets import SystemWindow

import axi_soc_ultra_plus_core.rfsoc_utility.gui as gui

Channel = 'rogue://0/root'

class GuiTop(Display):
    def __init__(self, parent=None, args=[], macros=None):
        super(GuiTop, self).__init__(parent=parent, args=args, macros=None)

        self.setStyleSheet("*[dirty='true']\
                           {background-color: orange;}")

        self.sizeX  = None
        self.sizeY  = None
        self.title  = None
        self.numAdcCh = None
        self.numDacCh = None

        if args is None:
            args = []

        for a in args:
            if a.startswith('sizeX='):
                self.sizeX = int(a.split('=', 1)[1])
            elif a.startswith('sizeY='):
                self.sizeY = int(a.split('=', 1)[1])
            elif a.startswith('title='):
                # runPyDM wraps the title in quotes and PyDM does not strip them.
                # Same as pyrogue.pydm._parseTitleArg (rogue >= 6.18.0), inlined
                # because conda-recipe/meta.yaml still allows slac-rogue>=6.14.0.
                title = a.split('=', 1)[1].strip()
                if len(title) >= 2 and title[0] in ("'", '"') and title[-1] == title[0]:
                    title = title[1:-1]
                self.title = title
            elif a.startswith('numAdcCh='):
                self.numAdcCh = int(a.split('=', 1)[1])
            elif a.startswith('numDacCh='):
                self.numDacCh = int(a.split('=', 1)[1])

        if self.title is None:
            self.title = "Rogue Server: {}".format(os.getenv('ROGUE_SERVERS'))

        if self.sizeX is None:
            self.sizeX = 800
        if self.sizeY is None:
            self.sizeY = 1000
        if self.numAdcCh is None:
            self.numAdcCh = 1
        if self.numDacCh is None:
            self.numDacCh = 1

        self.setWindowTitle(self.title)

        vb = QVBoxLayout()
        self.setLayout(vb)

        self.tab = QTabWidget()
        vb.addWidget(self.tab)

        # System (Tab Index=0)
        sys = SystemWindow(parent=None, init_channel=Channel)
        self.tab.addTab(sys,'System')

        # Debug Tree (Tab Index=1)
        var = DebugTree(parent=None, init_channel=Channel)
        self.tab.addTab(var,'Debug Tree')

        # ADC Live Display (Tab Index=2), only when the application has ADC ring buffers
        if self.numAdcCh > 0:
            adcDisplay = gui.LiveDisplay(parent=None, init_channel=Channel, dispType='Adc', numCh=self.numAdcCh)
            self.tab.addTab(adcDisplay,'ADC Waveforms')

        # DAC Live Display (Tab Index=3, or 2 without ADC ring buffers), only when the
        # application has DAC ring buffers
        if self.numDacCh > 0:
            dacDisplay = gui.LiveDisplay(parent=None, init_channel=Channel, dispType='Dac', numCh=self.numDacCh)
            self.tab.addTab(dacDisplay,'DAC Waveforms')

        # Set the default Tab view (the first waveform tab; ignored when there is none)
        self.tab.setCurrentIndex(2)

        # Resize the window
        self.resize(self.sizeX, self.sizeY)

    def ui_filepath(self):
        # No UI file is being used
        return None

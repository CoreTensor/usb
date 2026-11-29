# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# USB/xHCI RTL sources
ifndef USB_SOURCES_MK
USB_SOURCES_MK := 1
# Self-locating: paths below are relative to this file's directory,
# so an integration repo can include it from a submodule.
USB_DIR := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))

# xHCI PCIe IDs/BARs/capabilities (used by usb_top; compile before USB_PKGS)
USB_PCI_PKGS := $(USB_DIR)/rtl/pci_xhci_pkg.vhd

USB_PKGS := $(USB_DIR)/rtl/usb_crc_pkg.vhd \
            $(USB_DIR)/rtl/usb_ss_pkg.vhd \
            $(USB_DIR)/rtl/xhci_pkg.vhd \
            $(USB_DIR)/rtl/usb_app_isa_pkg.vhd \
            $(USB_DIR)/rtl/usb_app_dmem_pkg.vhd \
            $(USB_DIR)/rtl/usb_app_ucode_pkg.vhd

USB_RTL := $(USB_DIR)/rtl/usb_context_ram.vhd \
           $(USB_DIR)/rtl/usb_ss_phy.vhd \
           $(USB_DIR)/rtl/usb_ss_dpkt_framer.vhd \
           $(USB_DIR)/rtl/usb_ss_link_layer.vhd \
           $(USB_DIR)/rtl/usb_dma_engine.vhd \
           $(USB_DIR)/rtl/usb_dmem_dma.vhd \
           $(USB_DIR)/rtl/xhci_axi_lite_slave.vhd \
           $(USB_DIR)/rtl/usb_app_core.vhd \
           $(USB_DIR)/rtl/usb_mock_pipe_phy.vhd \
           $(USB_DIR)/rtl/usb_top.vhd

# PCIe BAR0 MMIO -> AXI4-Lite bridge for the xHCI function (not used by
# usb_top; available to integrations, tested here)
USB_PCI_RTL := $(USB_DIR)/rtl/pci_xhci_mmio_bridge.vhd
endif

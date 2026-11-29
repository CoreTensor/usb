# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# usb FPGA targets for the Lattice ECP5-5G Evaluation Board.
# Extracted from g6 boards/ecp5/Makefile.inc.  Shared board files
# (constraints, common PLL wrappers, scripts) come from
# $(ECP5_BOARD) = rtl-build/boards/ecp5; this core's tops,
# firmware and PLLs live in $(ECP5) = fpga/ecp5.

ECP5 := fpga/ecp5
include $(RTL_BUILD_DIR)/mk/ecp5.mk

# ---------------------------------------------------------------------------
# USB xHCI FPGA test harnesses (progressive validation)
# Usage:
#   make docker-usb-test-ecp5 USB_TEST=usb_regs_test    — Phase 1: Register I/F
#   make docker-usb-test-ecp5 USB_TEST=usb_phy_test     — Phase 2: PHY + loopback
#   make docker-usb-test-ecp5 USB_TEST=usb_link_test    — Phase 3: Link layer
#   make docker-usb-test-ecp5 USB_TEST=usb_core_test    — Phase 4: Core boots U0
#   make docker-usb-test-ecp5 USB_TEST=usb_dma_test     — Phase 5: DMA engine
#   make docker-usb-test-ecp5 USB_TEST=usb_megatest     — Phase 6: Full stack
#   make program-usb-test                                — Program FPGA
# ---------------------------------------------------------------------------
USB_TEST ?= usb_regs_test

# Phase 1: Register interface only
USB_TEST_SRCS_usb_regs_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd \
    $(COMMON_DIR)/rtl/axi4lite_pkg.vhd \
    rtl/xhci_pkg.vhd rtl/xhci_axi_lite_slave.vhd

# Phase 2: PHY + loopback
USB_TEST_SRCS_usb_phy_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd \
    rtl/usb_ss_pkg.vhd rtl/usb_crc_pkg.vhd \
    rtl/usb_ss_phy.vhd

# Phase 3: Link layer
USB_TEST_SRCS_usb_link_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd \
    rtl/usb_ss_pkg.vhd rtl/usb_crc_pkg.vhd \
    rtl/usb_ss_phy.vhd rtl/usb_ss_link_layer.vhd

# Phase 4-6: Full USB stack
USB_FULL_SRCS := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd $(COMMON_DIR)/rtl/axi4_pkg.vhd $(COMMON_DIR)/rtl/axi4lite_pkg.vhd \
    $(COMMON_DIR)/rtl/axi_dma_pkg.vhd $(COMMON_DIR)/rtl/rv32i_base_pkg.vhd \
    $(COMMON_DIR)/rtl/axi_burst_splitter.vhd $(COMMON_DIR)/rtl/dmem_dma_engine.vhd \
    $(COMMON_DIR)/rtl/dma_arbiter.vhd $(COMMON_DIR)/rtl/msix_engine.vhd \
    $(USB_PKGS) $(USB_RTL) \
    rtl/pci_xhci_pkg.vhd \
    $(COMMON_DIR)/rtl/eth_bram_axi_slave.vhd

# New Phase 1: PHY PIPE interface
USB_TEST_SRCS_usb_phy_pipe_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd \
    rtl/usb_ss_pkg.vhd rtl/usb_crc_pkg.vhd \
    rtl/usb_ss_phy.vhd rtl/usb_mock_pipe_phy.vhd

# New Phase 2: RX symbol classifier
USB_TEST_SRCS_usb_link_rx_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd \
    rtl/usb_ss_pkg.vhd rtl/usb_crc_pkg.vhd \
    rtl/usb_ss_dpkt_framer.vhd rtl/usb_ss_link_layer.vhd

# New Phase 3: Data packet framer
USB_TEST_SRCS_usb_dpkt_test := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd \
    rtl/usb_ss_pkg.vhd rtl/usb_crc_pkg.vhd \
    rtl/usb_ss_dpkt_framer.vhd

USB_TEST_SRCS_usb_core_test := $(USB_FULL_SRCS)
USB_TEST_SRCS_usb_dma_test := $(USB_FULL_SRCS)
USB_TEST_SRCS_usb_megatest := $(USB_FULL_SRCS)

USB_TEST_SRCS = $(USB_TEST_SRCS_$(USB_TEST)) $(ECP5)/$(USB_TEST).vhd
USB_TEST_ABS  = $(abspath $(USB_TEST_SRCS))

usb-test-ecp5: $(ECP5)/usb_test.bit

$(ECP5)/usb_test.json: $(USB_TEST_SRCS) $(ECP5_BOARD)/pll_usb_test.v
	cd $(ECP5) && $(ECP5_GHDL_PFX) yosys -m ghdl -p \
	  "ghdl --std=08 $(USB_TEST_ABS) -e $(USB_TEST); \
	   rename $(USB_TEST) spirit_ecp5_core; \
	   read_verilog $(ECP5_BOARD)/pll_usb_test.v; \
	   hierarchy -top spirit_ecp5_top; \
	   synth_ecp5 -top spirit_ecp5_top -run begin:coarse; \
	   proc; flatten; tribuf -logic; deminout; \
	   opt_expr; opt_clean; check; opt; \
	   fsm; opt; wreduce; peepopt; opt_clean; \
	   techmap -map +/cmp2lut.v -D LUT_WIDTH=4; \
	   opt_expr; opt_clean; \
	   alumacc; opt; memory -nomap; opt_clean; \
	   synth_ecp5 -top spirit_ecp5_top -run map_ram:check; \
	   hierarchy -check; stat; check -noinit; blackbox =A:whitebox; \
	   delete t:\$$assert; \
	   write_json usb_test.json"

$(ECP5)/usb_test.config: $(ECP5)/usb_test.json $(ECP5_BOARD)/spirit_ecp5.lpf
	nextpnr-ecp5 $(ECP5_DEV) --package $(ECP5_PKG) \
	  --json $< --lpf $(ECP5_BOARD)/spirit_ecp5.lpf --textcfg $@

$(ECP5)/usb_test.bit: $(ECP5)/usb_test.config
	ecppack $< $@

program-usb-test: $(ECP5)/usb_test.bit
	openFPGALoader -b $(ECP5_BRD) $<

docker-usb-test-ecp5:
	$(ECP5_DOCKER_RUN) make usb-test-ecp5 $(ECP5_DOCKER_VARS) USB_TEST=$(USB_TEST)

# Convenience: synth + program
usb-test:
	$(MAKE) docker-usb-test-ecp5 USB_TEST=$(USB_TEST)
	$(MAKE) program-usb-test

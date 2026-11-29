# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# USB build and test rules

CT_GROUP := usb

-include $(COMMON)/sources.mk
include sources.mk
include tests/skip.mk
include tests/tests.mk

USB_VHDL_ALL := $(COMMON_PKGS) $(PCI_PKGS) $(PCI_RTL) $(USB_PCI_PKGS) \
                $(USB_PKGS) $(USB_RTL) $(USB_PCI_RTL)

$(eval $(call GROUP_RULES,usb,USB,tests))

include fpga/ecp5/ecp5.mk

check: check-usb
lint: lint-usb
analyze: analyze-usb
unit-tests: unit-tests-usb

clean: clean-work clean-ecp5-board
	rm -f $(ECP5)/usb_test.json $(ECP5)/usb_test.config $(ECP5)/usb_test.bit
	rm -f $(ECP5)/*.cf $(ECP5)/*.o

help::
	@echo "usb targets:"
	@echo "  check                       Lint (--warn-error) + unit tests"
	@echo "  lint                        Lint only"
	@echo "  unit-tests                  Unit tests only"
	@echo "  docker-usb-test-ecp5 USB_TEST=<harness>   Synthesize an FPGA test harness (Docker)"
	@echo "  program-usb-test            Program the FPGA"
	@echo "  usb-test USB_TEST=<harness> Synthesize + program"
	@echo ""

.PHONY: check lint analyze unit-tests clean

# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# USB test discovery
# Auto-discover USB tests from tests/vunit/

USB_TESTS_ALL := $(patsubst tests/vunit/tb_%.vhd,%,$(wildcard tests/vunit/tb_*.vhd))
USB_TESTS_ENABLED := $(filter-out $(BROKEN_USB) $(QUIRKS_USB),$(USB_TESTS_ALL))

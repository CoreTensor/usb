<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## SuperSpeed header-packet CRC fields disagree between TX and RX

- **Cause:** in `rtl/usb_ss_link_layer.vhd`, TX sends
  `tx_data(87 downto 0) & "000" & crc5` (CRC in bits 7:0, data in 95:8),
  while RX computes CRC-5 over `rx_data(87 downto 0)` and compares it with
  bits 95:88. A packet from this TX fails this RX's check, and vice versa
  against a spec-compliant peer. USB 3.0 header packets also carry a CRC-16,
  which is not implemented.

## Suspected (found by code reading, not yet confirmed)

- **App-core watchdog during event wait:** the watchdog is cleared only in
  IDLE and at instruction writeback, so it also counts in `S_WAIT_EVT`; with
  no event for 2^24 cycles (~0.7 s at 24 MHz) the core halts with an error,
  unless some periodic event always arrives.
- **MSI-X above 4 GB:** `msix_engine` (common) is driven with 32-bit
  addresses; the upper 32 bits of MSI-X message addresses are forced to 0.

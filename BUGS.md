<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## SuperSpeed header-packet CRC fields disagree between TX and RX

- **Cause:** in `rtl/usb_ss_link_layer.vhd`, TX (line 306) sends
  `tx_data(87 downto 0) & "000" & crc5`, i.e. CRC-5 in bits 7:0 (the first
  symbol sent, since `get_hpkt_symbol` emits byte 0 first) and data in 95:8,
  with no SHP framing symbol. RX (lines 378-391) starts on SHP, stores the
  SHP K-code byte as byte 0, computes CRC-5 over `rx_data_buf(87 downto 0)`
  and compares it with bits 95:88 (line 391), which are read in the same
  cycle that byte 11 is written into them, so the comparison uses the
  previous packet's byte 11. A packet from this TX fails this RX's check.
  The data-packet framer (`rtl/usb_ss_dpkt_framer.vhd` lines 131-132, 276)
  uses a third layout (CRC-5 in bits 95:91). USB 3.0 header packets also
  carry a CRC-16, which is not implemented.

## 64-bit addressing advertised but DMA addresses are 32-bit

- **Cause:** HCCPARAMS1 reports AC64=1 (`rtl/xhci_pkg.vhd` line 229), but
  the app core's TRB-fetch, event-write and shovel addresses are 32-bit
  (`rtl/usb_app_core.vhd` lines 44, 53, 64) and `rtl/usb_top.vhd`
  zero-extends them (lines 376, 386, 717, 732). Rings, event rings or data
  buffers above 4 GB are accessed at the wrong address. Only DMEM DMA
  carries a 64-bit address. MSI-X messages are likewise 32-bit: common's
  `msix_engine` stores the upper address dword but sends only `addr_lo`
  (`common/rtl/msix_engine.vhd` line 224).

## MSI-X table overlaps the xHCI runtime registers in BAR0

- **Cause:** `XHCI_MSIX_TABLE_OFFSET` is BAR0 + 0x1000
  (`rtl/pci_xhci_pkg.vhd` line 89; also used by
  `tests/vunit/tb_pci_xhci_cfg.vhd` line 101), the same offset as RTSOFF
  (`rtl/xhci_pkg.vhd` line 233). Table entry 0 (0x1000-0x100F) aliases
  MFINDEX and the reserved runtime space before interrupter 0.

## App-core watchdog halts the core while idle in WAIT_EVT

- **Cause:** in `rtl/usb_app_core.vhd` the watchdog increments every cycle
  (line 776) and is cleared only in `S_IDLE` (line 901) and `S_WRITEBACK`
  (line 1659); `S_WAIT_EVT` (lines 1665-1672) does not clear it, and at
  0xFFFFFF the core sets its error flag and halts (lines 1788-1790). The
  main loop waits in WAIT_EVT (`rtl/usb_app_ucode_pkg.vhd` line 266), and
  its timer-expired event never fires (`evt_timer_expired` is never set to
  '1'), so with no doorbell or link event for 2^24 cycles (~0.7 s at
  24 MHz) the core halts.

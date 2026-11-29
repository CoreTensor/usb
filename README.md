<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# usb

xHCI 1.1 USB 3.0 SuperSpeed host controller in VHDL-2008, built around a
microcode-driven architecture: an embedded RV32I application processor
(USB APP) with custom opcodes handles TRB rings, commands and link
management, while small hardware blocks provide the PHY, link layer, DMA and
the standard xHCI register set for unmodified OS drivers. The controller is
exposed as a PCIe function (configuration space, BAR0, MSI-X).

More detail: [DESIGN.md](DESIGN.md).

## Blocks

| File | Entity / package | Purpose |
|---|---|---|
| `rtl/usb_top.vhd` | `usb_top` | Top level: app core, DMA arbiter + engines, link layer, PHY, xHCI registers, MSI-X; AXI4-Lite slave, two AXI4 masters, PIPE interface |
| `rtl/usb_app_core.vhd` | `usb_app_core` | USB APP: RV32I microcontroller (16 KB IMEM, 16 KB DMEM initialized at elaboration), event-driven `WAIT_EVT`, custom opcodes for TRB/event/context ops, PHY symbols, link commands, timers |
| `rtl/usb_app_isa_pkg.vhd`, `usb_app_dmem_pkg.vhd`, `usb_app_ucode_pkg.vhd` | packages | APP custom ISA, DMEM layout/initialization, microcode ROM |
| `rtl/xhci_axi_lite_slave.vhd` | `xhci_axi_lite_slave` | xHCI 1.1 capability/operational/runtime registers with doorbell BRAM |
| `rtl/xhci_pkg.vhd` | `xhci_pkg` | xHCI register offsets and TRB constants |
| `rtl/usb_dma_engine.vhd` | `usb_dma_engine` | AXI DMA "shovel": address + length + direction to AXI bursts with 4 KB boundary handling |
| `rtl/usb_dmem_dma.vhd` | `usb_dmem_dma` | Wrapper around common's `dmem_dma_engine` for exporting APP DMEM to host memory |
| `rtl/usb_context_ram.vhd` | `usb_context_ram` | Device/endpoint context RAM (256 slots x 32 endpoints x 128 bit) |
| `rtl/usb_ss_link_layer.vhd` | `usb_ss_link_layer` | SuperSpeed link-layer glue: link commands, training sets, SKP, credits |
| `rtl/usb_ss_phy.vhd` | `usb_ss_phy` | Minimal SuperSpeed PHY adapter (8b10b, scrambling), microcode controlled |
| `rtl/usb_ss_dpkt_framer.vhd` | `usb_ss_dpkt_framer` | Data packet framer TX/RX with CRC-32 |
| `rtl/usb_ss_pkg.vhd`, `usb_crc_pkg.vhd` | packages | SuperSpeed constants/types; USB CRC helpers |
| `rtl/usb_mock_pipe_phy.vhd` | `usb_mock_pipe_phy` | Smart mock PIPE PHY so the full stack can run on an FPGA without USB hardware |
| `rtl/pci_xhci_pkg.vhd` | `pci_xhci_pkg` | PCIe IDs, class code, BAR0, MSI/MSI-X capability layout for the xHCI function |
| `rtl/pci_xhci_mmio_bridge.vhd` | `pci_xhci_mmio_bridge` | BAR0 MMIO to AXI4-Lite bridge for integrations (not used inside `usb_top`) |
| `rtl/data/usb-kbd.pcap`, `usb-kbd.trace` | data | Captured USB keyboard HID traffic and the decoded report trace |
| `fpga/ecp5/usb_*_test.vhd`, `usb_megatest.vhd` | FPGA harnesses | Progressive ECP5 validation: registers, PHY, link, PIPE, data framer, DMA, full stack (phase 6 megatest) |

`sources.mk` exports `USB_PCI_PKGS`, `USB_PKGS`, `USB_RTL` and
`USB_PCI_RTL` (compile order, prefixed with `$(USB_DIR)`). Dependencies:
`common` (AXI, DMA arbiter and DMEM DMA engine, MSI-X engine,
`pci_cfg_msix`, `rv32i_base_pkg`).

## Quick start

```sh
git clone https://github.com/CoreTensor/usb.git
cd usb
make setup        # pinned rtl-build and common submodules
make check        # lint (--warn-error) + 19 unit testbenches
make unit-test MODULE=usb_top
```

Live dependency checkouts: `make check RTL_BUILD=../rtl-build COMMON=../common`.

FPGA (ECP5-5G EVN, Docker): `make docker-usb-test-ecp5 USB_TEST=usb_megatest`,
then `make program-usb-test`.

## Tests

19 self-checking testbenches in `tests/vunit/`, one per block plus
`usb_top`, the DMA arbiter and MSI engine in USB configuration, and the
PCIe configuration space / MMIO bridge. Skip lists: `tests/skip.mk`.
The FPGA megatest's progress/failure reporting and debugging tips are in
[DESIGN.md](DESIGN.md#fpga-megatest).

## Validation status

- Simulation (GHDL): 19/19 pass.
- FPGA: progressive harnesses run on the ECP5-5G EVN with the mock PIPE
  PHY (no physical USB link).
- Not silicon-validated; no real USB 3.0 PHY tested.

Known bugs: [BUGS.md](BUGS.md).

## License

Copyright 2026 CoreTensor Inc.

This source describes Open Hardware and is licensed under the CERN-OHL-S v2
(CERN Open Hardware Licence Version 2 - Strongly Reciprocal). You may
redistribute and modify this source and make products using it under the
terms of the CERN-OHL-S v2 (https://cern.ch/cern-ohl). This source is
distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING OF
MERCHANTABILITY, SATISFACTORY QUALITY AND FITNESS FOR A PARTICULAR PURPOSE.
Please see the CERN-OHL-S v2 for applicable conditions.

Source location: https://github.com/CoreTensor/usb

CoreTensor Inc. also offers alternative commercial licensing for
proprietary integration.

See [LICENSE](LICENSE).

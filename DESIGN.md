<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# USB 3.0 xHCI controller design

An xHCI v1.1 USB 3.0 SuperSpeed host controller using a microcode-driven architecture. The USB Application Core is an RV32I microcontroller with elaboration-time IMEM/DMEM initialization, event-driven execution (WAIT_EVT), and custom opcodes (CUSTOM-0..3) for TRB/event/context handling, link-layer control, PHY access, and protocol timing. TRB ring processing (command ring, transfer rings, chaining, 4 KB page splitting) is done in microcode; hardware provides a DMA arbiter for TRB fetch, event write and DMEM export, an AXI DMA "shovel" for bulk data, a SuperSpeed PHY adapter with 8b10b encoding and LFSR scrambling, and the xHCI v1.1 register set for standard OS driver compatibility.

## Major Blocks

| Block | Entity | Path | Interfaces | Notes |
|-------|--------|------|------------|-------|
| Top | `usb_top` | rtl/usb_top.vhd | AXI-L slave, 2x AXI4 master, AXI-L MSI master, PIPE | Integrator |
| App Core | `usb_app_core` | rtl/usb_app_core.vhd | ctx_ram, TRB/event DMA, shovel, link/PHY | RV32I+custom, WAIT_EVT |
| DMA Arbiter | `dma_arbiter` | common/rtl/dma_arbiter.vhd | 1 read + 2 write DMA channels, AXI4 master | Fixed priority |
| DMEM DMA | `usb_dmem_dma` | rtl/usb_dmem_dma.vhd | DMEM read port, DMA write ch | Wrapper around common's `dmem_dma_engine` |
| xHCI Regs | `xhci_axi_lite_slave` | rtl/xhci_axi_lite_slave.vhd | AXI-L slave, doorbells | v1.1 cap/op/runtime regs |
| DMA Shovel | `usb_dma_engine` | rtl/usb_dma_engine.vhd | AXI4 burst master, USB FIFO | addr+len+dir → bursts |
| Link Layer | `usb_ss_link_layer` | rtl/usb_ss_link_layer.vhd | core sym, PHY sym, credits | LCMD/TS/HPKT/DPKT/SKP mux |
| DPKT Framer | `usb_ss_dpkt_framer` | rtl/usb_ss_dpkt_framer.vhd | link layer, sym TX/RX | Instantiated in the link layer; data packet CRC-32 |
| SS PHY | `usb_ss_phy` | rtl/usb_ss_phy.vhd | PIPE, sym TX/RX | 8b10b, scrambler, FIFOs |
| Context RAM | `usb_context_ram` | rtl/usb_context_ram.vhd | rd/wr 128-bit | Device/EP context |
| MSI-X Engine | `msix_engine` | common/rtl/msix_engine.vhd | table/PBA ports, AXI-L master | 1 vector |
| Mock PIPE PHY | `usb_mock_pipe_phy` | rtl/usb_mock_pipe_phy.vhd | PIPE (device side) | FPGA/sim stand-in for a USB link partner; not part of `usb_top` |
| MMIO Bridge | `pci_xhci_mmio_bridge` | rtl/pci_xhci_mmio_bridge.vhd | BAR0 MMIO → AXI-L | For integrations; not used inside `usb_top` |

## Block Descriptions

### usb_top
Top-level integrator. Wires app core, context RAM, DMA arbiter, DMEM DMA, DMA shovel, link layer, PHY, xHCI registers and MSI-X engine. 16 link timers. Two AXI4 masters: `m_axi` (DMA arbiter: TRB read and event write with 32-bit addresses zero-extended, DMEM DMA with 64-bit addresses) and `dma_axi` (shovel; 32-bit addresses zero-extended to the 64-bit record). Shovel starts are gated by `cmd_bus_master`. The PCI configuration space is not inside `usb_top`: bus-master and MSI-X enable/mask and the MSI-X table/PBA access ports are top-level inputs, with `pci_xhci_pkg` describing the function for an integrator's `pci_cfg_msix`.

### usb_app_core
USB Application Core. RV32I microcontroller with elaboration-time IMEM (4096 words = 16 KB, from `usb_app_ucode_pkg`) and DMEM (16 KB, from `usb_app_dmem_pkg`) initialization. Event-driven execution via WAIT_EVT (stall until event bitmap matches). Custom opcodes (`usb_app_isa_pkg`):
- CUSTOM-0: FTRB/RTRB, EEVT, FEXT, LCTX/SCTX, CSRS/CSRW, SHVL start/wait, WAIT_EVT, POST_INT, DMEM_DMA, HALT
- CUSTOM-1: TXSYM/RXSYM/RXPOLL, PHYSTS/PHYCTL, TIMER, TXRDY, SCRAM
- CUSTOM-2: LFPS TX/RX, STATE, CREDIT, TS TX/RX, LCMD, SKP
- CUSTOM-3: header packet TX/RX (start, data, poll, ack, status)

External DMEM read port for DMA export. 64-entry CSR file with hardware side effects; the CTX_SCRATCH0-3 CSRs read and write the 128-bit context staging register used by LCTX/SCTX. A 24-bit watchdog counter (CSR `WATCHDOG`) increments every cycle and is cleared in IDLE and on each instruction writeback; on overflow the core sets its error flag and halts. Debug outputs `upp_halt`, `upp_dbg_pc`, `upp_dbg_instr` are brought out of `usb_top`.

### DMA arbiter (`dma_arbiter`, common)
`common`'s N-channel arbiter instantiated with fixed priority, 1 read channel (TRB fetch) and 2 write channels (event write, then DMEM DMA). Single AXI4 master output (128-bit data, 64-bit addr). The bulk-data shovel has its own AXI master and does not go through the arbiter.

### usb_dmem_dma
DMEM-to-host DMA: thin wrapper around `common`'s `dmem_dma_engine`. Reads from the core's external DMEM port and streams AXI writes through arbiter write channel 1. Dword-count trigger → beat-count conversion + partial WSTRB on last beat.

### xhci_axi_lite_slave
xHCI v1.1 registers (capability at 0x000, operational at 0x080, doorbells at 0x800, runtime at 0x1000):
- Capability: CAPLENGTH/HCIVERSION, HCSPARAMS1-3, HCCPARAMS1-2, DBOFF, RTSOFF; Supported Protocol extended capability (USB 3.0) at 0x020
- Operational: USBCMD, USBSTS, PAGESIZE, DNCTRL, CRCR, DCBAAP, CONFIG, PORTSC, PORTPMSC, PORTLI
- Runtime: MFINDEX, IMAN, IMOD, ERSTSZ, ERSTBA, ERDP (interrupter 0)
- Doorbell array (BRAM), decoded to slot/target pulses for the app core

`interrupt_req` is IMAN.IP AND IMAN.IE.

### usb_dma_engine
AXI4 burst DMA shovel: takes address + length + direction from the app core and moves data between the USB FIFO and host memory. States: IDLE → COALESCE_WAIT → {START_READ → READ_BURST | START_WRITE → WRITE_BURST → WRITE_RESP} → COMPLETE. Splits bursts at 4 KB and 64 KB boundaries. A write burst whose FIFO stays empty for 0xFFFF cycles is terminated (forced WLAST, zero strobes) and reported as a DMA error.

### usb_ss_link_layer
Link glue between core and PHY. Priority TX mux: LCMD > TS > HPKT > DPKT > SKP > raw core symbols. Credit tracking (HP/DP). TS1/TS2 RX counting. Header packets carry a CRC-5 (`crc5_header`; TX/RX field layouts disagree, see BUGS.md). RX classifier routes SLC/SHP/SDP/COM/SKP K-symbols to their handlers and passes other symbols to the core.

### usb_ss_dpkt_framer
Bidirectional data packet framer: SDP/EDB K-symbol framing and CRC-32 on TX, deframing and CRC check on RX; checks DP credits.

### usb_ss_phy
PIPE interface adapter. TX/RX symbol FIFOs (256 deep by default). 8b10b symbol handling (K vs D). Scrambler/descrambler LFSR (USB 3.0 polynomial). 4-symbol packing for the 32-bit PIPE interface. Protocol logic (LTSSM, credits, link commands) is in microcode.

### usb_context_ram
128-bit wide BRAM for device slot and endpoint contexts, addressed slot*32+ep. `CTX_ADDR_WIDTH` (default 13: 256 slots × 32 endpoints = 128 KB); the FPGA megatest uses 10.

### msix_engine (common)
`common`'s MSI-X engine with `NUM_VECTORS => 1`, driven by `interrupt_req`; table and PBA are accessed through the `msix_tbl_*`/`msix_pba_rd_data` ports, and messages are AXI4-Lite writes on `msi_axi`.

## External Interfaces

**Top-level entity:** `usb_top` (generic `CTX_ADDR_WIDTH`)

| Signal Group | Type | Description |
|--------------|------|-------------|
| `clk`, `rst` | clock/reset | Single clock domain |
| `s_axi_in/out` | AXI4-Lite slave | xHCI MMIO registers |
| `m_axi_out/in` | AXI4 master (64-bit addr record) | DMA arbiter: TRB/event (32-bit, zero-extended) and DMEM DMA |
| `dma_axi_out/in` | AXI4 master (32-bit addr, zero-extended) | DMA shovel: bulk data |
| `msi_axi_out/in` | AXI4-Lite master | MSI-X message writes |
| `cmd_bus_master`, `msix_enable`, `msix_func_mask`, `msix_tbl_*`, `msix_pba_rd_data` | from/to PCI config | Bus master gate, MSI-X control and table access |
| `pipe_*` | PIPE PHY | USB 3.0 SuperSpeed PHY |
| `usb_fifo_*` | FIFO | USB data FIFO interface (128-bit) |
| `link_state`, `interrupt_req` | status | Link state, interrupter request |
| `upp_halt`, `upp_dbg_pc`, `upp_dbg_instr` | debug | App core halted, PC, instruction |

## Shared Dependencies

```
usb_top
  ├── work.axi4_pkg, axi4lite_pkg, axi_dma_pkg, safe_numeric_pkg   (common)
  ├── work.dma_arbiter, msix_engine             (common)
  ├── work.xhci_pkg          (rtl/xhci_pkg.vhd)
  ├── work.pci_xhci_pkg      (rtl/pci_xhci_pkg.vhd)
  └── work.usb_ss_pkg        (rtl/usb_ss_pkg.vhd)

usb_app_core
  ├── work.rv32i_base_pkg    (common)
  ├── work.usb_ss_pkg
  ├── work.usb_app_isa_pkg   (rtl/usb_app_isa_pkg.vhd)
  ├── work.usb_app_dmem_pkg  (rtl/usb_app_dmem_pkg.vhd)
  └── work.usb_app_ucode_pkg (rtl/usb_app_ucode_pkg.vhd)

usb_dmem_dma
  └── work.dmem_dma_engine, axi_dma_pkg   (common; burst splitter disabled)

usb_ss_link_layer, usb_ss_dpkt_framer, usb_ss_phy
  └── work.usb_ss_pkg, safe_numeric_pkg (common)
```

Compile order: `sources.mk` (`USB_PCI_PKGS`, `USB_PKGS`, `USB_RTL`, `USB_PCI_RTL`) after `common/sources.mk`.

## Navigation

**Start here:**
- `rtl/usb_top.vhd` - Top-level, port map overview
- `rtl/xhci_pkg.vhd` - xHCI register constants, TRB types
- `rtl/usb_ss_pkg.vhd` - USB 3.0 protocol constants (LTSSM, K-codes, CRC)
- `rtl/usb_app_isa_pkg.vhd` - ISA encoding (RV32I + CUSTOM-0..3)
- `rtl/usb_app_dmem_pkg.vhd` - DMEM layout + USB descriptor pre-population
- `rtl/usb_app_ucode_pkg.vhd` - Unified microcode ROM (built by VHDL functions; branch targets are computed from `idx` offsets, so check them when editing)

**Build:**
```bash
make check                                       # lint + all testbenches (tests/vunit/)
make unit-test MODULE=usb_top                    # one testbench
make docker-usb-test-ecp5 USB_TEST=usb_megatest  # ECP5 bitstream (Docker)
make program-usb-test
```

## FPGA Harnesses

`fpga/ecp5/` holds progressive ECP5-5G-EVN harnesses (`usb_regs_test`, `usb_phy_test`, `usb_link_test`, `usb_phy_pipe_test`, `usb_link_rx_test`, `usb_dpkt_test`, `usb_core_test`, `usb_dma_test`, `usb_megatest`); source lists are in `fpga/ecp5/ecp5.mk`. All use the same LED protocol (LEDs active-low): LED7 heartbeat, LED6:0 the current test number while running, knight rider on pass.

### FPGA megatest

`usb_megatest` runs `usb_top` (`CTX_ADDR_WIDTH=10`) against `usb_mock_pipe_phy` and two 4 KB `eth_bram_axi_slave` instances from `common`: the primary BRAM is host memory for TRB/event DMA (event ring, command ring, ERST, input contexts, transfer rings), the secondary is the shovel's data target. 18 tests: boot and LTSSM to U0, capability readback, DCBAAP, MSI-X programming, No-Op through command ring/doorbell/event, IMAN.IP set, MSI-X write, ENABLE_SLOT, ADDRESS_DEV, CONFIGURE_EP (IN), Bulk IN, CONFIGURE_EP (OUT), Bulk OUT, chained TRBs, DISABLE_SLOT, ERDP/IMAN, IMAN write-to-clear, HCRST.

Progress and failure reporting:
- `test_num` is advanced only when a test's check passes, so a failure or hang leaves the failing test number on LED6:0.
- A register readback that does not match its expected value enters `ST_FAIL`; mock-PHY state polls, host-memory (BRAM) byte polls, secondary-BRAM data checks and AXI register-bit polls time out (24-bit poll counter, ~2^24 cycles) into `ST_FAIL`; a global 30 s watchdog (720M cycles at 24 MHz, counted from reset) forces `ST_FAIL` for any other hang.
- A BRAM-poll timeout in test 11 (Bulk IN) enters a diagnostic state instead: LED6 = byte at 0x040 non-zero (the test plants a 0xAA sentinel there first), LED5 = USB FIFO was read, LED4 = `upp_halt`, LED3:0 = `upp_dbg_pc[5:2]`.
- The test FSM preloads all rings and contexts through the BRAM direct-access (DA) port. The microcode processes the command ring until a cycle-bit mismatch, so only the No-Op at 0x100 is preloaded with C=1; the other command TRBs are preloaded with C=0 and tests 8-10 each arm one by writing C=1 through the DA port before ringing doorbell 0. Test 12 rewrites the TRB at 0x140 as CONFIGURE_EP (OUT) with C=1 and arms the Link TRB (TC=1); after the wrap, test 15 writes DISABLE_SLOT at 0x100 with C=0.

Debugging tips:
- In `eth_bram_axi_slave` a DA write takes priority over an AXI write in the same cycle and the AXI byte is dropped; avoid DA writes to host memory while the DUT may be DMA-writing it.
- Reproduce a hang in simulation first (`tb_usb_top`, `tb_usb_app_core`) and compare the app core PC and CSRs (DMA_STATUS, WATCHDOG, CTX_SCRATCH) with the expected microcode path; on hardware, route `upp_dbg_pc` or other state to LED6:0.
- A shovel request longer than the data present in the USB FIFO stalls WRITE_BURST until the empty-FIFO timeout; when a bulk transfer hangs, check the burst length the microcode computed (min of TRB length and bytes left in the 4 KB page).

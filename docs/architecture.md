<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# USB 3.0 xHCI Controller RTL

> Note: the DMA arbiter and MSI engine described below are now the shared
> `dma_arbiter` and `msix_engine` from the common repository (`usb_top`
> instantiates those); the testbenches `tb_usb_dma_arbiter` and
> `tb_xhci_msi_engine` exercise them in the USB configuration.

An xHCI v1.1 compliant USB 3.0 SuperSpeed host controller using a microcode-driven architecture. The USB Application Core is an RV32I microcontroller with elaboration-time IMEM/DMEM initialization, event-driven execution (WAIT_EVT), and custom opcodes (CUSTOM-0..3) for link-layer control, PHY access, and protocol timing. Key features include multi-channel DMA arbitration (TRB fetch, event write, DMEM export), a scatter-gather DMA engine for TRB ring traversal with 4KB/64KB boundary compliance, SuperSpeed PHY with 8b10b encoding and LFSR scrambling, and xHCI v1.1 register set for standard OS driver compatibility.

## Major Blocks

| Block | Entity | Path | Domain | Interfaces | Notes |
|-------|--------|------|--------|------------|-------|
| Top | usb_top | usb_top.vhd | clk/rst | AXI-L slave, 2x AXI master, PIPE | Integrator |
| App Core | usb_app_core | usb_app_core.vhd | clk/rst | ctx_ram, AXI master, PHY sym | RV32I+custom, WAIT_EVT |
| DMA Arbiter | usb_dma_arbiter | usb_dma_arbiter.vhd | clk/rst | 4-ch DMA records, AXI4 master | Priority mux |
| DMEM DMA | usb_dmem_dma | usb_dmem_dma.vhd | clk/rst | DMEM read port, DMA write ch | DMEM→host export |
| xHCI Regs | xhci_axi_lite_slave | xhci_axi_lite_slave.vhd | clk/rst | AXI-L slave, doorbells | v1.1 cap/op/runtime regs |
| DMA Engine | usb_dma_engine | usb_dma_engine.vhd | clk/rst | AXI4 burst master, FIFO | TRB s/g, 128-bit shovel |
| Link Layer | usb_ss_link_layer | usb_ss_link_layer.vhd | clk/rst | core sym, PHY sym, credits | LCMD/TS/SKP mux |
| SS PHY | usb_ss_phy | usb_ss_phy.vhd | clk/rst | PIPE, mc_tx/rx sym | 8b10b, scrambler, FIFOs |
| Context RAM | usb_context_ram | usb_context_ram.vhd | clk/rst | rd/wr 128-bit | Device/EP context |
| MSI Engine | xhci_msi_engine | xhci_msi_engine.vhd | clk/rst | AXI-L master | MSI interrupt writes |
| DPKT Framer | usb_ss_dpkt_framer | usb_ss_dpkt_framer.vhd | clk/rst | FIFO, sym TX | Data packet CRC-32 |

## Block Descriptions

### usb_top
Top-level integrator. Wires app core, DMA arbiter, DMEM DMA, DMA engine, link layer, PHY, xHCI regs, MSI engine. 16 link timers. Two AXI masters: arbiter (TRB/event/DMEM DMA) and engine (shovel). Core AXI ↔ DMA record bridging (combinational, single-beat).

### usb_app_core
USB Application Core. RV32I microcontroller with elaboration-time IMEM (8KB) and DMEM (16KB) initialization. Event-driven execution via WAIT_EVT (stall until event bitmap matches). Custom opcodes:
- CUSTOM-0: FTRB/EEVT/FEXT/LCTX/SCTX/CSRS/CSRW/SHVL/WAIT_EVT/DMEM_DMA/HALT
- CUSTOM-1: TXSYM/RXSYM/PHYSTS/TIMER
- CUSTOM-2: LFPS/STATE/CREDIT/TS/LCMD
- CUSTOM-3: HPKT TX/RX

External DMEM read port for DMA export. 64-entry CSR file with hardware side effects.

### usb_dma_arbiter
Multi-channel DMA arbitration. 4 channels (priority order): TRB read, event write, DMEM DMA write, shovel read+write. Uses DMA record types from axi_dma_pkg. Single AXI4 master output (128-bit data, 64-bit addr).

### usb_dmem_dma
DMEM-to-host DMA engine. Reads from core's external DMEM port, streams as AXI writes via DMA record interface. Dword-count trigger → beat-count conversion + partial WSTRB on last beat.

### xhci_axi_lite_slave
xHCI v1.1 registers:
- Capability: CAPLENGTH, HCSPARAMS, HCCPARAMS
- Operational: USBCMD, USBSTS, CRCR, DCBAAP, CONFIG
- Runtime: IMAN, IMOD, ERSTSZ, ERSTBA, ERDP
- Doorbell array

### usb_dma_engine
AXI4 burst DMA shovel. States: IDLE→TRB_FETCH→TRB_PARSE→{READ|WRITE}_BURST→COMPLETE. Handles TRB ring traversal, 4KB/64KB boundary compliance, USB FIFO↔RAM data transfer.

### usb_ss_link_layer
Link glue between core and PHY. Priority TX mux: LCMD > TS > HPKT > DPKT > SKP > raw symbols. Credit tracking (HP/DP). TS1/TS2 RX counting. Header packet CRC-5 calculation.

### usb_ss_phy
PIPE interface adapter. TX/RX FIFOs (256 depth). 8b10b symbol handling (K vs D). Scrambler/descrambler LFSR (USB 3.0 poly). 4-symbol packing for PIPE 32-bit interface.

### usb_context_ram
128-bit wide BRAM for device slot and endpoint contexts. 8KB capacity (slot*32+ep addressing).

### xhci_msi_engine
Generates AXI4-Lite writes to MSI target address when interrupt pending and MSI enabled.

### usb_ss_dpkt_framer
Frames data packets with SDP/EDB K-symbols and CRC-32. Reads from FIFO, checks DP credits.

## External Interfaces

**Top-level entity:** `usb_top`

| Signal Group | Type | Description |
|--------------|------|-------------|
| `clk`, `rst` | clock/reset | Single clock domain |
| `s_axi_*` | AXI4-Lite slave | xHCI MMIO registers |
| `m_axi_*` | AXI4 master (64-bit addr) | DMA arbiter: TRB/event/DMEM DMA |
| `dma_axi_*` | AXI4 master (32-bit addr) | DMA engine: bulk shovel |
| `msi_axi_*` | AXI4-Lite master | MSI interrupt writes |
| `pipe_*` | PIPE PHY | USB 3.0 SuperSpeed PHY |
| `usb_fifo_*` | FIFO | USB data FIFO interface |

## Shared Dependencies

```
usb_top
  ├── work.axi4lite_pkg      (common/rtl/axi4lite_pkg.vhd)
  ├── work.axi_dma_pkg       (common/rtl/axi_dma_pkg.vhd)
  ├── work.xhci_pkg          (rtl/xhci_pkg.vhd)
  └── work.pci_xhci_pkg      (rtl/pci_xhci_pkg.vhd)

usb_app_core
  ├── work.xhci_pkg
  ├── work.usb_app_isa_pkg   (rtl/usb_app_isa_pkg.vhd)
  ├── work.usb_app_dmem_pkg  (rtl/usb_app_dmem_pkg.vhd)
  └── work.usb_app_ucode_pkg (rtl/usb_app_ucode_pkg.vhd)

usb_dma_arbiter
  └── work.axi_dma_pkg

usb_dmem_dma
  └── work.axi_dma_pkg

usb_ss_link_layer, usb_ss_phy
  └── work.usb_ss_pkg        (rtl/usb_ss_pkg.vhd)

usb_dma_engine
  └── work.xhci_pkg
```

## Navigation

**Start here:**
- `usb_top.vhd` - Top-level, port map overview
- `xhci_pkg.vhd` - xHCI register constants, TRB types
- `usb_ss_pkg.vhd` - USB 3.0 protocol constants (LTSSM, K-codes, CRC)
- `usb_app_isa_pkg.vhd` - ISA encoding (RV32I + CUSTOM-0..3)
- `usb_app_dmem_pkg.vhd` - DMEM layout + USB descriptor pre-population
- `usb_app_ucode_pkg.vhd` - Unified microcode ROM

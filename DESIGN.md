<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# USB SuperSpeed host controller design

The controller separates xHCI control from bulk data movement. A
microcoded application processor owns ring state, endpoint contexts,
and USB transactions. Dedicated DMA masters handle descriptors and
payloads, while the SuperSpeed blocks handle framing and symbols.
The PCI and PIPE integration supplies the system-side routing and the
external electrical link.

```mermaid
flowchart TB
    HOST["Host memory"] <--> RING["TRB, event and firmware DMA"]
    HOST <--> BULK["Bulk data DMA"]
    MMIO["xHCI MMIO and doorbells"] --> APP["USB application core"]
    APP <--> CTX["Slot and endpoint RAM"]
    APP <--> RING
    APP --> BULK
    APP <--> LINK["Link state, credits and packet framing"]
    BULK <--> FIFO["Platform FIFO interface"]
    LINK <--> SYM["Symbol FIFOs and PIPE adapter"]
    SYM <--> PHY["External PIPE link partner"]
    APP --> IRQ["xHCI interrupter and MSI-X"]
```

## Integration boundary

| Interface | Contract |
| --- | --- |
| Clock and reset | One RTL clock and reset at `usb_top`. |
| Register access | AXI4-Lite xHCI slave. The integration supplies PCI configuration space and the bridge from PCI BAR access. |
| Host DMA | Two 128-bit AXI4 masters. The primary arbitrates TRB fetch, event writes and data-memory export. The other moves bulk payloads to/from an external 128-bit FIFO. |
| Interrupt | One MSI-X vector driven by xHCI interrupter state. External configuration provides enable/mask and table/PBA access. MSI-X writes use a separate AXI4-Lite master. |
| Link | PIPE status and control, 32-bit data and symbol indicators. Board-level electrical transport sits beyond PIPE. |
| Debug | Application core halt, PC and current instruction, plus link state. |

The [PCI function package](rtl/pci_xhci_pkg.vhd) defines the function
configuration. The [MMIO bridge](rtl/pci_xhci_mmio_bridge.vhd) is available
to integrations. The shovel's start input is gated by PCI Bus Master
Enable. TRB fetch, event writes and bulk payload starts use 32-bit addresses
zero-extended to the bus width. DMEM export has a 64-bit address path.
See [BUGS.md](BUGS.md) for the discrepancy with advertised AC64 and the
limited MSI-X message address.

## Host ring ownership and event delivery

1. Host software initializes the command-ring pointer and device-context
   base, and programs the event-ring segment table and dequeue pointer.
   It sets Run/Stop and publishes TRBs with the producer's cycle bit.
2. Doorbell 0 wakes command processing. Firmware fetches command TRBs
   through the fixed-priority DMA arbiter and consumes entries with the
   expected cycle bit. Link TRBs can redirect the pointer and toggle
   the expected cycle state.
3. Commands such as Enable Slot, Address Device and Configure Endpoint
   allocate or update state in a 128-bit context RAM indexed by slot
   and endpoint. The default address width is 13 bits, with 32 entries
   per slot. A slot/target doorbell selects the endpoint transfer ring.
4. Firmware fetches the relevant transfer TRBs and programs the bulk
   DMA engine with address, length and direction. The engine reads or
   writes host memory through its own AXI4 master and exposes separate
   FIFO strobes and data to the integration.
5. Firmware posts a command or transfer event and updates interrupt
   status. The event writer and firmware DMEM export share the DMA
   arbiter, with the event writer ahead of DMEM in write priority.
   The host advances ERDP as it consumes events. The xHCI interrupt
   request is IMAN.IP AND IMAN.IE.

| Register region | Offset |
| --- | --- |
| Capability and supported protocol | `0x000`, extended capability at `0x020` |
| Operational and port registers | `0x080` |
| Doorbells | `0x800` |
| Runtime and interrupter 0 | `0x1000` |

The MSI-X table is also advertised at `0x1000`, overlapping the xHCI
runtime region in the PCI integration. See [register
logic](rtl/xhci_axi_lite_slave.vhd), [host encodings](rtl/xhci_pkg.vhd)
and [BUGS.md](BUGS.md).

## Firmware and payload flow

The application core runs a fixed 4,096-word instruction ROM and has
16 KiB of data memory, initialized at elaboration. The custom ISA
provides TRB and event DMA, context RAM and CSRs, bulk DMA start/wait,
link symbol access, PHY controls, timers and header-packet operations.
WAIT_EVT lets the firmware block on a matching doorbell, link or timer
event. The watchdog can expire during a long idle wait.

The bulk engine splits bursts at 4 KiB and 64 KiB boundaries and waits
for available FIFO data or space. On a prolonged empty source during
an AXI write it takes the timeout/error path. The firmware also limits
a payload fragment by the bytes remaining in the host page. The 128-bit
arbiter path handles control-plane traffic independently of the separate
bulk master. See [firmware ROM](rtl/usb_app_ucode_pkg.vhd),
[ISA](rtl/usb_app_isa_pkg.vhd) and [bulk DMA](rtl/usb_dma_engine.vhd).

## SuperSpeed link

Firmware drives training and protocol state using link commands, LFPS,
training-sequence and PHY controls. The link layer tracks header and
data credits, classifies incoming symbols and multiplexes outgoing link
commands, training sequences, header packets, data packets, SKP and raw
symbols. The data framer supplies packet delimiters and CRC-32. The
front end handles K/D indications, a scrambling LFSR, symbol FIFOs and
four-symbol packing for PIPE.

The current header TX and RX disagree on framing and CRC-5 placement,
and CRC-16 is absent. The mock link partner exercises the internal path
with controlled traffic. See [link layer](rtl/usb_ss_link_layer.vhd),
[PHY adapter](rtl/usb_ss_phy.vhd) and [BUGS.md](BUGS.md).

## Verification

`make check` runs warning-as-error analysis and the GHDL suite.
[tb_usb_top](tests/vunit/tb_usb_top.vhd) exercises register, DMA and
protocol integration. The [source manifest](sources.mk) exports the
USB RTL and PCI integration file groups; shared AXI and DMA components
come from `common`.

```sh
make docker-usb-test-ecp5 USB_TEST=usb_megatest
make program-usb-test
```

### FPGA harnesses

`fpga/ecp5/` holds progressive ECP5-5G-EVN harnesses (`usb_regs_test`, `usb_phy_test`, `usb_link_test`, `usb_phy_pipe_test`, `usb_link_rx_test`, `usb_dpkt_test`, `usb_core_test`, `usb_dma_test`, `usb_megatest`); source lists are in `fpga/ecp5/ecp5.mk`. All use the same LED protocol (LEDs active-low): LED7 heartbeat, LED6:0 the current test number while running, knight rider on pass.

#### FPGA megatest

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

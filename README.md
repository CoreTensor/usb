<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# USB SuperSpeed xHCI host controller

This VHDL-2008 core gives the CoreTensor open-source PC an xHCI host
controller interface for USB 3.0. The host creates rings in memory and
rings doorbells. An embedded RV32I-subset application processor consumes
transfer request blocks and manages SuperSpeed protocol state, while
dedicated DMA engines move ring entries and payload data.

```mermaid
flowchart LR
    HOST["PC driver and memory"] <-->|xHCI registers and DMA| CTRL["Application processor and DMA"]
    CTRL <--> LINK["SuperSpeed link and framing"]
    LINK <--> PHY["PIPE interface"]
```

| Feature | Current RTL |
| --- | --- |
| Host programming model | xHCI 1.1 registers, command and endpoint transfer rings, context RAM, event ring and one interrupter. |
| Host transport | AXI4-Lite MMIO, separate 128-bit AXI4 masters for ring/firmware traffic and bulk payload, and a message master for MSI-X. PCI configuration resides in the integration. |
| USB path | SuperSpeed training and link commands, data packet CRC, symbol buffering and scrambling, with a 32-bit PIPE interface. The platform supplies the physical link. |
| Limits | Ring and payload addresses are effectively 32 bits. Known issues affect header packets, MSI-X register placement and long firmware idle periods. |

See [BUGS.md](BUGS.md) for the boundary between the advertised xHCI
interface and the current implementation.

## Build and verify

```sh
git clone https://github.com/CoreTensor/usb.git
cd usb
make setup
make check
make unit-test MODULE=usb_top
```

The GHDL suite has 19 benches, including the integrated controller. The
ECP5-5G EVN test harness pairs the core with a mock PIPE link partner
and BRAM-backed host memory.

See [DESIGN.md](DESIGN.md) for integration and implementation details and [CONTRIBUTING.md](CONTRIBUTING.md) for the development workflow.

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

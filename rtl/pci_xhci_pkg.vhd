-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: pci_xhci_pkg.vhd
-- Standard: VHDL-2008
-- PCIe configuration constants for xHCI USB 3.0 controller

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package pci_xhci_pkg is
    -- Vendor/Device IDs for xHCI controller
    -- Using placeholder IDs (real implementation would use assigned IDs)
    constant XHCI_VENDOR_ID      : std_logic_vector(15 downto 0) := x"1234";
    constant XHCI_DEVICE_ID      : std_logic_vector(15 downto 0) := x"0C03";  -- xHCI USB

    -- Subsystem IDs
    constant XHCI_SUBSYS_VENDOR  : std_logic_vector(15 downto 0) := x"1234";
    constant XHCI_SUBSYS_ID      : std_logic_vector(15 downto 0) := x"0001";

    -- PCI class code for xHCI: 0x0C0330
    -- Class 0x0C = Serial Bus Controller
    -- Subclass 0x03 = USB Controller
    -- Prog IF 0x30 = USB 3.0 xHCI
    constant XHCI_CLASS_CODE     : std_logic_vector(23 downto 0) := x"0C0330";
    constant XHCI_REV_ID         : std_logic_vector(7 downto 0)  := x"01";

    -- Header type (Type 0 endpoint)
    constant XHCI_HEADER_TYPE    : std_logic_vector(7 downto 0)  := x"00";

    -- BAR0: 1MB MMIO region for xHCI registers
    -- Per g6_root_complex_design.md: BAR0 @ 0x8100_0000 (1MB)
    constant XHCI_BAR0_SIZE_BYTES : natural := 16#100000#;  -- 1MB = 1048576 bytes
    constant XHCI_BAR0_SIZE_LOG2  : natural := 20;           -- log2(1MB) = 20

    -- BAR0 mask: inverted size - 1, aligned to 4KB minimum
    -- For 1MB: mask = 0xFFF00000
    constant XHCI_BAR0_MASK      : std_logic_vector(31 downto 0) := x"FFF00000";

    -- BAR0 attributes (32-bit, non-prefetchable, memory space)
    constant XHCI_BAR0_PREFETCH  : std_logic := '0';
    constant XHCI_BAR0_TYPE_64   : std_logic := '0';  -- 32-bit addressing
    constant XHCI_BAR0_IO_SPACE  : std_logic := '0';  -- Memory space

    -- Config space offsets (byte addresses)
    constant XHCI_CFG_VENDOR_DEVICE   : natural := 16#00#;
    constant XHCI_CFG_COMMAND_STATUS  : natural := 16#04#;
    constant XHCI_CFG_REV_CLASS       : natural := 16#08#;
    constant XHCI_CFG_CACHE_LAT_HDR   : natural := 16#0C#;
    constant XHCI_CFG_BAR0            : natural := 16#10#;
    constant XHCI_CFG_BAR1            : natural := 16#14#;  -- Unused
    constant XHCI_CFG_BAR2            : natural := 16#18#;  -- Unused
    constant XHCI_CFG_BAR3            : natural := 16#1C#;  -- Unused
    constant XHCI_CFG_BAR4            : natural := 16#20#;  -- Unused
    constant XHCI_CFG_BAR5            : natural := 16#24#;  -- Unused
    constant XHCI_CFG_CARDBUS_CIS     : natural := 16#28#;
    constant XHCI_CFG_SUBSYS_IDS      : natural := 16#2C#;
    constant XHCI_CFG_EXPANSION_ROM   : natural := 16#30#;
    constant XHCI_CFG_CAP_PTR         : natural := 16#34#;
    constant XHCI_CFG_RESERVED        : natural := 16#38#;
    constant XHCI_CFG_INT_LINE_PIN    : natural := 16#3C#;

    -- MSI Capability structure offset (first capability)
    constant XHCI_MSI_CAP_OFFSET : natural := 16#50#;

    -- MSI-X Capability structure offset (after MSI)
    constant XHCI_MSIX_CAP_OFFSET : natural := 16#70#;

    -- MSI Capability register offsets (relative to MSI_CAP_OFFSET)
    constant XHCI_MSI_CAP_ID          : natural := 16#00#;  -- Cap ID + Next + Control
    constant XHCI_MSI_MSG_ADDR_LO     : natural := 16#04#;  -- Message Address Low
    constant XHCI_MSI_MSG_ADDR_HI     : natural := 16#08#;  -- Message Address High (64-bit)
    constant XHCI_MSI_MSG_DATA        : natural := 16#0C#;  -- Message Data

    -- MSI Capability ID
    constant XHCI_MSI_CAP_ID_VALUE    : std_logic_vector(7 downto 0) := x"05";

    -- MSI Control register bits
    constant XHCI_MSI_CTRL_ENABLE     : natural := 0;   -- MSI Enable
    constant XHCI_MSI_CTRL_MMC        : natural := 1;   -- Multiple Message Capable (3 bits)
    constant XHCI_MSI_CTRL_MME        : natural := 4;   -- Multiple Message Enable (3 bits)
    constant XHCI_MSI_CTRL_64BIT      : natural := 7;   -- 64-bit Address Capable
    constant XHCI_MSI_CTRL_PVM        : natural := 8;   -- Per-Vector Masking Capable

    -- MSI-X capability
    constant XHCI_MSIX_CAP_ID         : std_logic_vector(7 downto 0) := x"11";
    constant XHCI_MSIX_TABLE_SIZE     : natural := 1;   -- 1 vector
    constant XHCI_MSIX_TABLE_OFFSET   : std_logic_vector(31 downto 0) := x"00001000";  -- In BAR0
    constant XHCI_MSIX_PBA_OFFSET     : std_logic_vector(31 downto 0) := x"00001800";  -- In BAR0

    -- MSI-X register offsets (relative to MSI-X cap offset)
    constant XHCI_MSIX_MSG_ADDR_LO    : natural := 4;
    constant XHCI_MSIX_MSG_ADDR_HI    : natural := 8;
    constant XHCI_MSIX_MSG_DATA       : natural := 12;

    -- Command register bits
    constant XHCI_CMD_IO_EN           : natural := 0;
    constant XHCI_CMD_MEM_EN          : natural := 1;
    constant XHCI_CMD_BUS_MASTER      : natural := 2;
    constant XHCI_CMD_SPECIAL_CYCLES  : natural := 3;
    constant XHCI_CMD_MWI_EN          : natural := 4;
    constant XHCI_CMD_VGA_PALETTE     : natural := 5;
    constant XHCI_CMD_PARITY_ERR      : natural := 6;
    constant XHCI_CMD_SERR_EN         : natural := 8;
    constant XHCI_CMD_FB2B_EN         : natural := 9;
    constant XHCI_CMD_INTX_DISABLE    : natural := 10;

    -- Status register bits
    constant XHCI_STATUS_INT_STATUS   : natural := 3;
    constant XHCI_STATUS_CAP_LIST     : natural := 4;
    constant XHCI_STATUS_66MHZ        : natural := 5;
    constant XHCI_STATUS_FB2B         : natural := 7;
    constant XHCI_STATUS_DEVSEL       : natural := 9;   -- 2 bits

    -- Default BAR0 base address (per g6_root_complex_design.md)
    constant XHCI_BAR0_DEFAULT_BASE : std_logic_vector(31 downto 0) := x"81000000";

    -- Default MSI target address (per g6_root_complex_design.md)
    constant XHCI_MSI_TARGET_ADDR   : std_logic_vector(31 downto 0) := x"A0000000";

    -- Default MSI vector (first non-exception x86 vector)
    constant XHCI_MSI_DEFAULT_VECTOR : std_logic_vector(7 downto 0) := x"20";

end package pci_xhci_pkg;

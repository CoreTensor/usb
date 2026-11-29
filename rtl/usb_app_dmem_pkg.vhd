-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_app_dmem_pkg.vhd
-- Standard: VHDL-2008
-- USB APP DMEM region constants and elaboration-time initialization
-- Pre-populated with USB descriptors, xHCI extended caps, workspace
-- Pattern: app_dmem_pkg.vhd (AHCI)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.safe_numeric_pkg.all;

package usb_app_dmem_pkg is

    constant USB_DMEM_SIZE_WORDS : positive := 4096;  -- 16KB = 4096 x 32-bit

    ---------------------------------------------------------------------------
    -- DMEM region base addresses (32-bit word addresses)
    ---------------------------------------------------------------------------
    -- USB descriptors (read-only from microcode, DMA'd to host on request)
    constant DMEM_DEV_DESC_BASE     : natural := 16#0000#;  -- Device descriptor, 5 dwords
    constant DMEM_CFG_DESC_BASE     : natural := 16#0008#;  -- Config descriptor tree, 16 dwords
    constant DMEM_HID_RPT_BASE      : natural := 16#0018#;  -- HID report descriptor, 16 dwords
    constant DMEM_STR0_BASE         : natural := 16#0028#;  -- String descriptor 0 (language), 1 dword
    constant DMEM_STR1_BASE         : natural := 16#0029#;  -- String descriptor 1 (mfg), 16 dwords
    constant DMEM_STR2_BASE         : natural := 16#0039#;  -- String descriptor 2 (product), 16 dwords
    constant DMEM_STR3_BASE         : natural := 16#0049#;  -- String descriptor 3 (serial), 8 dwords

    -- xHCI extended capability structures
    constant DMEM_XCAP_BASE         : natural := 16#0060#;  -- Extended capabilities, 16 dwords

    -- Workspace regions
    constant DMEM_EP0_SCRATCH       : natural := 16#0080#;  -- EP0 scratch, 32 dwords
    constant DMEM_EVT_SCRATCH       : natural := 16#00A0#;  -- Event scratch, 32 dwords
    constant DMEM_TRB_SCRATCH       : natural := 16#00C0#;  -- TRB processing scratch, 32 dwords
    constant DMEM_DMA_SCRATCH       : natural := 16#00E0#;  -- DMA staging scratch, 32 dwords
    constant DMEM_GENERAL_SCRATCH   : natural := 16#0100#;  -- General workspace

    -- Microcode-driven xHCI state regions
    constant DMEM_CMD_RING_STATE    : natural := 16#0140#;  -- Command ring state, 8 dwords
    constant DMEM_SLOT_BITMAP       : natural := 16#0148#;  -- 32-bit slot allocation bitmap, 1 dword
    constant DMEM_TRB_CACHE         : natural := 16#0150#;  -- TRB cache, 16 dwords (4 TRBs)
    constant DMEM_INTR_STATE        : natural := 16#0160#;  -- Interrupt moderation state, 8 dwords
    constant DMEM_XFER_WORK         : natural := 16#0170#;  -- Bulk/INT transfer scratch, 16 dwords

    type usb_dmem_t is array (0 to USB_DMEM_SIZE_WORDS-1) of std_logic_vector(31 downto 0);

    function init_usb_dmem return usb_dmem_t;

    -- Safe integer conversion for GHDL delta-0 metavalue safety
    function safe_to_int(v : unsigned) return natural;
    function safe_to_int(v : std_logic_vector) return natural;

end package usb_app_dmem_pkg;

package body usb_app_dmem_pkg is

    function init_usb_dmem return usb_dmem_t is
        variable mem : usb_dmem_t := (others => (others => '0'));
    begin
        -----------------------------------------------------------------------
        -- USB Device Descriptor (18 bytes = 5 dwords, byte-packed little-endian)
        -- bLength=18, bDescriptorType=1, bcdUSB=0x0300, bDeviceClass=0,
        -- bDeviceSubClass=0, bDeviceProtocol=0, bMaxPacketSize0=9 (2^9=512),
        -- idVendor=0x1D6B (Linux Foundation), idProduct=0x0104,
        -- bcdDevice=0x0100, iManufacturer=1, iProduct=2, iSerialNumber=3,
        -- bNumConfigurations=1
        -----------------------------------------------------------------------
        mem(DMEM_DEV_DESC_BASE + 0) := x"0300_0112"; -- bcdUSB[1:0] | bDescType | bLength
        mem(DMEM_DEV_DESC_BASE + 1) := x"0900_0000"; -- bMaxPktSz0 | bProtocol | bSubClass | bClass
        mem(DMEM_DEV_DESC_BASE + 2) := x"0104_1D6B"; -- idProduct | idVendor
        mem(DMEM_DEV_DESC_BASE + 3) := x"0201_0100"; -- iProduct | iMfg | bcdDevice
        mem(DMEM_DEV_DESC_BASE + 4) := x"0000_0103"; -- pad | bNumConfigs | iSerialNum

        -----------------------------------------------------------------------
        -- USB Configuration Descriptor tree (9+9+9+7 = 34 bytes, 9 dwords)
        -- Config desc: bLength=9, bDescType=2, wTotalLength=34, bNumInterfaces=1
        -- Interface desc: bLength=9, bDescType=4, bInterfaceNumber=0, bNumEndpoints=1
        -- HID desc: bLength=9, bDescType=0x21, bcdHID=0x0111
        -- Endpoint desc: bLength=7, bDescType=5, bEndpointAddress=0x81 (IN EP1)
        -----------------------------------------------------------------------
        -- Byte layout (34 bytes = 9 dwords, little-endian packed):
        -- Config desc  (9 bytes): 12 02 22 00 01 01 00 80 32
        -- Iface desc   (9 bytes): 09 04 00 00 01 03 00 01 00
        -- HID desc     (9 bytes): 09 21 11 01 00 01 22 00 22
        -- Endpoint desc(7 bytes): 07 05 81 03 04 00 0A
        --
        -- DW+0 bytes[ 0: 3]: 12 02 22 00  (cfg: bLen=18, bDescType=2, wTotalLen=0x0022)
        -- DW+1 bytes[ 4: 7]: 01 01 00 80  (cfg: bNumIntf=1, bConfigVal=1, iConfig=0, bmAttr=0x80)
        -- DW+2 bytes[ 8:11]: 32 09 04 00  (cfg: bMaxPwr=50 | iface: bLen=9, bDescType=4, bIntfNum=0)
        -- DW+3 bytes[12:15]: 00 01 03 00  (iface: bAltSetting=0, bNumEP=1, bIntfClass=3, bIntfSubClass=0)
        -- DW+4 bytes[16:19]: 01 00 09 21  (iface: bIntfProto=1, iInterface=0 | HID: bLen=9, bDescType=0x21)
        -- DW+5 bytes[20:23]: 11 01 00 01  (HID: bcdHID=0x0111, bCountryCode=0, bNumDesc=1)
        -- DW+6 bytes[24:27]: 22 00 22 07  (HID: bDescType=0x22, wDescLen=0x0022 | EP: bLen=7)
        -- DW+7 bytes[28:31]: 05 81 03 04  (EP: bDescType=5, bEPAddr=0x81, bmAttr=3, wMaxPktSz low=4)
        -- DW+8 bytes[32:33]: 00 0A 00 00  (EP: wMaxPktSz high=0, bInterval=10 | pad)
        mem(DMEM_CFG_DESC_BASE + 0) := x"0022_0212"; -- cfg: wTotalLen=34 | bDescType=2 | bLength=18
        mem(DMEM_CFG_DESC_BASE + 1) := x"8000_0101"; -- cfg: bmAttr=0x80 | iConfig=0 | bConfigVal=1 | bNumIntf=1
        mem(DMEM_CFG_DESC_BASE + 2) := x"0004_0932"; -- iface: bIntfNum=0 | bDescType=4 | bLength=9 | cfg: bMaxPwr=50
        mem(DMEM_CFG_DESC_BASE + 3) := x"0003_0100"; -- iface: bIntfSubClass=0 | bIntfClass=3(HID) | bNumEP=1 | bAltSetting=0
        mem(DMEM_CFG_DESC_BASE + 4) := x"2109_0001"; -- HID: bDescType=0x21 | bLength=9 | iface: iInterface=0 | bIntfProto=1
        mem(DMEM_CFG_DESC_BASE + 5) := x"0100_0111"; -- HID: bNumDesc=1 | bCountryCode=0 | bcdHID=0x0111
        mem(DMEM_CFG_DESC_BASE + 6) := x"0722_0022"; -- EP: bLength=7 | HID: wDescLen=0x0022 | bDescType=0x22
        mem(DMEM_CFG_DESC_BASE + 7) := x"0403_8105"; -- EP: wMaxPktSz_lo=4 | bmAttr=3(INT) | bEPAddr=0x81 | bDescType=5
        mem(DMEM_CFG_DESC_BASE + 8) := x"0000_0A00"; -- pad | EP: bInterval=10 | wMaxPktSz_hi=0

        -----------------------------------------------------------------------
        -- String Descriptor 0 (language ID): bLength=4, bDescType=3, wLANGID=0x0409
        -----------------------------------------------------------------------
        mem(DMEM_STR0_BASE) := x"0409_0304"; -- wLANGID | bDescType | bLength

        -- Remaining string descriptors and xHCI caps left as zero
        -- (populated by microcode or host driver at runtime)

        return mem;
    end function;

    function safe_to_int(v : unsigned) return natural is
    begin
        for i in v'range loop
            case v(i) is
                when '0' | '1' | 'L' | 'H' => null;
                when others => return 0;
            end case;
        end loop;
        return safe_to_nat(v);
    end function;

    function safe_to_int(v : std_logic_vector) return natural is
    begin
        return safe_to_int(unsigned(v));
    end function;

end package body usb_app_dmem_pkg;

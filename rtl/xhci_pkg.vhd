-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: xhci_pkg.vhd
-- Standard: VHDL-2008
-- xHCI v1.1 register offsets and TRB constants

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.safe_numeric_pkg.all;

package xhci_pkg is
    -- Common sizes
    constant XHCI_DWORD_BYTES        : integer := 4;
    constant XHCI_TRB_BYTES          : integer := 16;
    constant XHCI_DOORBELL_COUNT     : integer := 256;

    -- MFINDEX: 125μs microframe period at 125 MHz clock
    constant XHCI_MFINDEX_PRESCALE_CYCLES : natural := 15625;

    -- Capability register offsets (from CAP base)
    constant XHCI_CAP_HC_CAPBASE     : std_logic_vector(7 downto 0) := x"00";
    constant XHCI_CAP_HCSPARAMS1     : std_logic_vector(7 downto 0) := x"04";
    constant XHCI_CAP_HCSPARAMS2     : std_logic_vector(7 downto 0) := x"08";
    constant XHCI_CAP_HCSPARAMS3     : std_logic_vector(7 downto 0) := x"0C";
    constant XHCI_CAP_HCCPARAMS1     : std_logic_vector(7 downto 0) := x"10";
    constant XHCI_CAP_DBOFF          : std_logic_vector(7 downto 0) := x"14";
    constant XHCI_CAP_RTSOFF         : std_logic_vector(7 downto 0) := x"18";
    constant XHCI_CAP_HCCPARAMS2     : std_logic_vector(7 downto 0) := x"1C";

    -- Operational register offsets (from OP base)
    constant XHCI_OP_USBCMD          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#000#, 10));
    constant XHCI_OP_USBSTS          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#004#, 10));
    constant XHCI_OP_PAGESIZE        : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#008#, 10));
    constant XHCI_OP_DNCTRL          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#014#, 10));
    constant XHCI_OP_CRCR            : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#018#, 10));
    constant XHCI_OP_DCBAAP          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#030#, 10));
    constant XHCI_OP_CONFIG          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#038#, 10));

    -- Runtime register offsets (from RT base)
    constant XHCI_RT_MFINDEX         : std_logic_vector(7 downto 0) := x"00";
    constant XHCI_RT_IR0_BASE        : std_logic_vector(7 downto 0) := x"20";
    constant XHCI_RT_IR_IMAN         : std_logic_vector(5 downto 0) := std_logic_vector(to_unsigned(16#00#, 6));
    constant XHCI_RT_IR_IMOD         : std_logic_vector(5 downto 0) := std_logic_vector(to_unsigned(16#04#, 6));
    constant XHCI_RT_IR_ERSTSZ       : std_logic_vector(5 downto 0) := std_logic_vector(to_unsigned(16#08#, 6));
    constant XHCI_RT_IR_ERSTBA       : std_logic_vector(5 downto 0) := std_logic_vector(to_unsigned(16#10#, 6));
    constant XHCI_RT_IR_ERDP         : std_logic_vector(5 downto 0) := std_logic_vector(to_unsigned(16#18#, 6));

    -- Doorbell offset (from cap DBOFF, 32-bit dwords)
    constant XHCI_DB_STRIDE_BYTES   : integer := 4;

    -- USBCMD bits
    constant XHCI_USBCMD_RUN         : integer := 0;
    constant XHCI_USBCMD_HCRST       : integer := 1;
    constant XHCI_USBCMD_INTE        : integer := 2;
    constant XHCI_USBCMD_HSEE        : integer := 3;
    constant XHCI_USBCMD_LHCRST      : integer := 7;
    constant XHCI_USBCMD_CSS         : integer := 8;
    constant XHCI_USBCMD_CRS         : integer := 9;
    constant XHCI_USBCMD_EWE         : integer := 10;
    constant XHCI_USBCMD_PM_INDEX    : integer := 11;
    constant XHCI_USBCMD_ETE         : integer := 14;

    -- USBSTS bits
    constant XHCI_USBSTS_HCH         : integer := 0;
    constant XHCI_USBSTS_HSE         : integer := 2;
    constant XHCI_USBSTS_EINT        : integer := 3;
    constant XHCI_USBSTS_PCD         : integer := 4;
    constant XHCI_USBSTS_SSS         : integer := 8;
    constant XHCI_USBSTS_RSS         : integer := 9;
    constant XHCI_USBSTS_SRE         : integer := 10;
    constant XHCI_USBSTS_CNR         : integer := 11;
    constant XHCI_USBSTS_HCE         : integer := 12;

    -- CRCR bits
    constant XHCI_CRCR_RCS           : integer := 0;
    constant XHCI_CRCR_CS            : integer := 1;
    constant XHCI_CRCR_CA            : integer := 2;
    constant XHCI_CRCR_CRR           : integer := 3;
    constant XHCI_CRCR_PTR_MASK      : std_logic_vector(63 downto 0) := x"FFFFFFFFFFFFFFC0";

    -- CONFIG bits
    constant XHCI_CONFIG_MAXSLOTS_MASK : std_logic_vector(7 downto 0) := x"FF";
    constant XHCI_CONFIG_U3E          : integer := 8;
    constant XHCI_CONFIG_CIE          : integer := 9;

    -- IMAN bits
    constant XHCI_IMAN_IP            : integer := 0;
    constant XHCI_IMAN_IE            : integer := 1;

    -- ERSTSZ mask
    constant XHCI_ERSTSZ_MASK        : std_logic_vector(15 downto 0) := x"FFFF";

    -- ERSTBA/ERDP pointer masks
    constant XHCI_ERSTBA_PTR_MASK    : std_logic_vector(63 downto 0) := x"FFFFFFFFFFFFFFC0";
    constant XHCI_ERDP_PTR_MASK      : std_logic_vector(63 downto 0) := x"FFFFFFFFFFFFFFF0";
    constant XHCI_ERDP_EHB           : integer := 3;

    -- TRB common fields
    constant XHCI_TRB_CYCLE          : integer := 0;
    constant XHCI_TRB_ENT            : integer := 1;
    constant XHCI_TRB_ISP            : integer := 2;
    constant XHCI_TRB_NO_SNOOP       : integer := 3;
    constant XHCI_TRB_CHAIN          : integer := 4;
    constant XHCI_TRB_IOC            : integer := 5;
    constant XHCI_TRB_IDT            : integer := 6;
    constant XHCI_TRB_BEI            : integer := 9;

    constant XHCI_TRB_TYPE_SHIFT     : integer := 10;
    constant XHCI_TRB_TYPE_MASK      : std_logic_vector(15 downto 0) := x"FC00";

    -- Link TRB
    constant XHCI_TRB_LINK_TOGGLE    : integer := 1;

    -- TRB types
    constant XHCI_TRB_NORMAL         : integer := 1;
    constant XHCI_TRB_SETUP          : integer := 2;
    constant XHCI_TRB_DATA           : integer := 3;
    constant XHCI_TRB_STATUS         : integer := 4;
    constant XHCI_TRB_ISOC           : integer := 5;
    constant XHCI_TRB_LINK           : integer := 6;
    constant XHCI_TRB_EVENT_DATA     : integer := 7;
    constant XHCI_TRB_TR_NOOP        : integer := 8;

    constant XHCI_TRB_ENABLE_SLOT    : integer := 9;
    constant XHCI_TRB_DISABLE_SLOT   : integer := 10;
    constant XHCI_TRB_ADDR_DEV       : integer := 11;
    constant XHCI_TRB_CONFIG_EP      : integer := 12;
    constant XHCI_TRB_EVAL_CONTEXT   : integer := 13;
    constant XHCI_TRB_RESET_EP       : integer := 14;
    constant XHCI_TRB_STOP_RING      : integer := 15;
    constant XHCI_TRB_SET_DEQ        : integer := 16;
    constant XHCI_TRB_RESET_DEV      : integer := 17;
    constant XHCI_TRB_FORCE_EVENT    : integer := 18;
    constant XHCI_TRB_NEG_BANDWIDTH  : integer := 19;
    constant XHCI_TRB_SET_LT         : integer := 20;
    constant XHCI_TRB_GET_BW         : integer := 21;
    constant XHCI_TRB_FORCE_HEADER   : integer := 22;
    constant XHCI_TRB_CMD_NOOP       : integer := 23;

    constant XHCI_TRB_TRANSFER_EVENT : integer := 32;
    constant XHCI_TRB_COMMAND_COMP   : integer := 33;
    constant XHCI_TRB_PORT_STATUS    : integer := 34;
    constant XHCI_TRB_BW_EVENT       : integer := 35;
    constant XHCI_TRB_DOORBELL_EVENT : integer := 36;
    constant XHCI_TRB_HC_EVENT       : integer := 37;
    constant XHCI_TRB_DEV_NOTE       : integer := 38;
    constant XHCI_TRB_MFINDEX_WRAP   : integer := 39;

    -- TRB length field
    constant XHCI_TRB_LEN_MASK       : std_logic_vector(16 downto 0) := "11111111111111111";

    -- Event TRB completion code mask (bits 31:24)
    constant XHCI_EVENT_COMP_CODE_SHIFT : integer := 24;
    constant XHCI_EVENT_COMP_CODE_MASK  : std_logic_vector(7 downto 0) := x"FF";

    ---------------------------------------------------------------------------
    -- TRB record type for DMA engine
    ---------------------------------------------------------------------------
    type xhci_trb_t is record
        trb_param : std_logic_vector(63 downto 0);  -- TRB parameter (data pointer)
        status    : std_logic_vector(31 downto 0);  -- TRB status (length, completion)
        control   : std_logic_vector(31 downto 0);  -- TRB control (type, flags)
    end record xhci_trb_t;

    constant XHCI_TRB_INIT : xhci_trb_t := (
        trb_param => (others => '0'),
        status    => (others => '0'),
        control   => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- TRB field extraction functions
    ---------------------------------------------------------------------------
    function trb_get_type(trb : xhci_trb_t) return integer;
    function trb_get_length(trb : xhci_trb_t) return integer;
    function trb_get_addr(trb : xhci_trb_t) return std_logic_vector;
    function trb_is_ioc(trb : xhci_trb_t) return boolean;

    ---------------------------------------------------------------------------
    -- Completion codes (xHCI Table 130)
    ---------------------------------------------------------------------------
    constant XHCI_CC_INVALID         : integer := 0;
    constant XHCI_CC_SUCCESS         : integer := 1;
    constant XHCI_CC_DATA_BUFFER_ERR : integer := 2;
    constant XHCI_CC_BABBLE_ERR      : integer := 3;
    constant XHCI_CC_USB_TRANS_ERR   : integer := 4;
    constant XHCI_CC_TRB_ERR         : integer := 5;
    constant XHCI_CC_STALL_ERR       : integer := 6;
    constant XHCI_CC_RESOURCE_ERR    : integer := 7;
    constant XHCI_CC_BANDWIDTH_ERR   : integer := 8;
    constant XHCI_CC_NO_SLOTS_ERR    : integer := 9;
    constant XHCI_CC_INVALID_STREAM  : integer := 10;
    constant XHCI_CC_SLOT_NOT_ENABLED: integer := 11;
    constant XHCI_CC_EP_NOT_ENABLED  : integer := 12;
    constant XHCI_CC_SHORT_PKT       : integer := 13;
    constant XHCI_CC_RING_UNDERRUN   : integer := 14;
    constant XHCI_CC_RING_OVERRUN    : integer := 15;
    constant XHCI_CC_VF_RING_FULL    : integer := 16;
    constant XHCI_CC_PARAM_ERR       : integer := 17;
    constant XHCI_CC_BANDWIDTH_OVERRUN : integer := 18;
    constant XHCI_CC_CTX_STATE_ERR   : integer := 19;
    constant XHCI_CC_NO_PING_RESP    : integer := 20;
    constant XHCI_CC_EVENT_RING_FULL : integer := 21;
    constant XHCI_CC_INCOMPATIBLE_DEV: integer := 22;
    constant XHCI_CC_MISSED_SERVICE  : integer := 23;
    constant XHCI_CC_CMD_RING_STOPPED: integer := 24;
    constant XHCI_CC_CMD_ABORTED     : integer := 25;
    constant XHCI_CC_STOPPED         : integer := 26;
    constant XHCI_CC_STOPPED_LEN_INVALID : integer := 27;
    constant XHCI_CC_STOPPED_SHORT_PKT   : integer := 28;
    constant XHCI_CC_MAX_EXIT_LAT_TOO_BIG : integer := 29;

    ---------------------------------------------------------------------------
    -- Capability register base values (for xHCI controllers)
    ---------------------------------------------------------------------------
    -- CAPLENGTH (0x80) + RSVD (0x00) + HCIVERSION (0x0110 = xHCI 1.1)
    constant XHCI_CAP_CAPLENGTH_HCIVERSION : std_logic_vector(31 downto 0) := x"0110" & x"00" & x"80";
    -- HCSPARAMS1: MaxSlots=32, MaxIntrs=1, MaxPorts=1
    constant XHCI_CAP_HCSPARAMS1_DEFAULT   : std_logic_vector(31 downto 0) := x"01000120";
    -- HCSPARAMS2: IST=1 (1 frame isochronous scheduling threshold), no scratchpad
    constant XHCI_CAP_HCSPARAMS2_DEFAULT   : std_logic_vector(31 downto 0) := x"00000001";
    -- HCSPARAMS3: U1 device exit latency = 10μs, U2 device exit latency = 2047μs
    constant XHCI_CAP_HCSPARAMS3_DEFAULT   : std_logic_vector(31 downto 0) := x"07FF000A";
    -- HCCPARAMS1: AC64=1, CSZ=0, PPC=0, PIND=0, LHRC=0, LTC=1, NSS=1
    -- xECP=0x0008 (DWORD offset 8 = byte offset 0x20 from cap base)
    -- Bits: [31:16]=xECP=0x0008, [7]=NSS=1, [6]=LTC=1, [0]=AC64=1
    constant XHCI_CAP_HCCPARAMS1_DEFAULT   : std_logic_vector(31 downto 0) := x"000800C1";
    -- DBOFF: Doorbell array at offset 0x800 from BAR base
    constant XHCI_CAP_DBOFF_DEFAULT        : std_logic_vector(31 downto 0) := x"00000800";
    -- RTSOFF: Runtime registers at offset 0x1000 from BAR base
    constant XHCI_CAP_RTSOFF_DEFAULT       : std_logic_vector(31 downto 0) := x"00001000";
    -- HCCPARAMS2: LEC=1 (large ESIT payload capable)
    constant XHCI_CAP_HCCPARAMS2_DEFAULT   : std_logic_vector(31 downto 0) := x"00000001";

    ---------------------------------------------------------------------------
    -- Port Register constants
    ---------------------------------------------------------------------------
    -- PORTSC bit positions (xHCI 5.4.8)
    constant XHCI_PORTSC_CCS         : integer := 0;   -- Current Connect Status (RO)
    constant XHCI_PORTSC_PED         : integer := 1;   -- Port Enabled/Disabled (RW1CS)
    constant XHCI_PORTSC_OCA         : integer := 3;   -- Over-current Active (RO)
    constant XHCI_PORTSC_PR          : integer := 4;   -- Port Reset (RW1S)
    constant XHCI_PORTSC_PLS_LO      : integer := 5;   -- Port Link State [8:5] (RWS)
    constant XHCI_PORTSC_PLS_HI      : integer := 8;
    constant XHCI_PORTSC_PP          : integer := 9;   -- Port Power (RWS)
    constant XHCI_PORTSC_SPEED_LO    : integer := 10;  -- Port Speed [13:10] (RO)
    constant XHCI_PORTSC_SPEED_HI    : integer := 13;
    constant XHCI_PORTSC_LWS         : integer := 16;  -- Link Write Strobe (RW)
    constant XHCI_PORTSC_CSC         : integer := 17;  -- Connect Status Change (RW1C)
    constant XHCI_PORTSC_PEC         : integer := 18;  -- Port Enabled Change (RW1C)
    constant XHCI_PORTSC_WRC         : integer := 19;  -- Warm Port Reset Change (RW1C)
    constant XHCI_PORTSC_PRC         : integer := 21;  -- Port Reset Change (RW1C)
    constant XHCI_PORTSC_PLC         : integer := 22;  -- Port Link State Change (RW1C)
    constant XHCI_PORTSC_CEC         : integer := 23;  -- Port Config Error Change (RW1C)
    constant XHCI_PORTSC_WCE         : integer := 25;  -- Wake on Connect Enable (RWS)
    constant XHCI_PORTSC_WDE         : integer := 26;  -- Wake on Disconnect Enable (RWS)
    constant XHCI_PORTSC_DR          : integer := 30;  -- Device Removable (RO)

    -- Port speed values (USB 3.0 = SuperSpeed)
    constant XHCI_PORT_SPEED_SS      : std_logic_vector(3 downto 0) := "0100"; -- SuperSpeed

    -- PORTPMSC bit positions (xHCI 5.4.9, USB 3.0)
    constant XHCI_PORTPMSC_U1_TMO_LO : integer := 0;   -- U1 Timeout [7:0]
    constant XHCI_PORTPMSC_U1_TMO_HI : integer := 7;
    constant XHCI_PORTPMSC_U2_TMO_LO : integer := 8;   -- U2 Timeout [15:8]
    constant XHCI_PORTPMSC_U2_TMO_HI : integer := 15;
    constant XHCI_PORTPMSC_FLA       : integer := 16;   -- Force Link PM Accept

    -- PORTLI bit positions (xHCI 5.4.10)
    constant XHCI_PORTLI_ERR_CNT_LO  : integer := 0;   -- Link Error Count [15:0]
    constant XHCI_PORTLI_ERR_CNT_HI  : integer := 15;

    -- Extended Capability IDs (xHCI Table 146)
    constant XHCI_XCAP_USB_LEGACY    : integer := 1;   -- USB Legacy Support
    constant XHCI_XCAP_SUPPORTED_PROTO: integer := 2;  -- Supported Protocol

    -- Operational register offsets for port registers (per-port, port 0)
    constant XHCI_OP_PORTSC          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#100#, 10));
    constant XHCI_OP_PORTPMSC        : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#104#, 10));
    constant XHCI_OP_PORTLI          : std_logic_vector(9 downto 0) := std_logic_vector(to_unsigned(16#108#, 10));

    -- PAGESIZE: 4KB pages supported
    constant XHCI_OP_PAGESIZE_DEFAULT      : std_logic_vector(31 downto 0) := x"00000001";

    ---------------------------------------------------------------------------
    -- Address region bases (offsets from BAR0)
    ---------------------------------------------------------------------------
    constant XHCI_REG_CAP_BASE  : unsigned(31 downto 0) := x"00000000";
    constant XHCI_REG_OP_BASE   : unsigned(31 downto 0) := x"00000080";
    constant XHCI_REG_DB_BASE   : unsigned(31 downto 0) := x"00000800";
    constant XHCI_REG_RT_BASE   : unsigned(31 downto 0) := x"00001000";

    -- Helper functions
    function xhci_trb_type(val : std_logic_vector(31 downto 0)) return std_logic_vector;
end package xhci_pkg;

package body xhci_pkg is
    function xhci_trb_type(val : std_logic_vector(31 downto 0)) return std_logic_vector is
        variable t : std_logic_vector(5 downto 0);
    begin
        t := val(15 downto 10);
        return t;
    end function;

    ---------------------------------------------------------------------------
    -- TRB field extraction functions
    ---------------------------------------------------------------------------
    function trb_get_type(trb : xhci_trb_t) return integer is
        variable ctrl : std_logic_vector(31 downto 0);
    begin
        ctrl := trb.control;
        return safe_to_nat(unsigned(ctrl(15 downto 10)));
    end function;

    function trb_get_length(trb : xhci_trb_t) return integer is
        variable stat : std_logic_vector(31 downto 0);
    begin
        stat := trb.status;
        return safe_to_nat(unsigned(stat(16 downto 0)));
    end function;

    function trb_get_addr(trb : xhci_trb_t) return std_logic_vector is
    begin
        return trb.trb_param(63 downto 0);
    end function;

    function trb_is_ioc(trb : xhci_trb_t) return boolean is
    begin
        return trb.control(XHCI_TRB_IOC) = '1';
    end function;

end package body xhci_pkg;

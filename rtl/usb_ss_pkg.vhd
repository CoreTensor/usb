-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_ss_pkg.vhd
-- Standard: VHDL-2008
-- USB 3.0 SuperSpeed protocol constants and types
-- Reference: USB 3.0 Specification, Chapters 6-8

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package usb_ss_pkg is

    ---------------------------------------------------------------------------
    -- LTSSM States (USB 3.0 Spec, Section 7.5)
    ---------------------------------------------------------------------------
    constant LTSSM_SS_DISABLED     : std_logic_vector(4 downto 0) := "00000";
    constant LTSSM_SS_INACTIVE     : std_logic_vector(4 downto 0) := "00001";
    constant LTSSM_RX_DETECT_RESET : std_logic_vector(4 downto 0) := "00010";
    constant LTSSM_RX_DETECT_ACTIVE: std_logic_vector(4 downto 0) := "00011";
    constant LTSSM_POLLING_LFPS    : std_logic_vector(4 downto 0) := "00100";
    constant LTSSM_POLLING_RXEQ    : std_logic_vector(4 downto 0) := "00101";
    constant LTSSM_POLLING_ACTIVE  : std_logic_vector(4 downto 0) := "00110";
    constant LTSSM_POLLING_CONFIG  : std_logic_vector(4 downto 0) := "00111";
    constant LTSSM_POLLING_IDLE    : std_logic_vector(4 downto 0) := "01000";
    constant LTSSM_U0              : std_logic_vector(4 downto 0) := "01001";
    constant LTSSM_U1              : std_logic_vector(4 downto 0) := "01010";
    constant LTSSM_U2              : std_logic_vector(4 downto 0) := "01011";
    constant LTSSM_U3              : std_logic_vector(4 downto 0) := "01100";
    constant LTSSM_RECOVERY_ACTIVE : std_logic_vector(4 downto 0) := "01101";
    constant LTSSM_RECOVERY_CONFIG : std_logic_vector(4 downto 0) := "01110";
    constant LTSSM_RECOVERY_IDLE   : std_logic_vector(4 downto 0) := "01111";
    constant LTSSM_HOT_RESET_ACTIVE: std_logic_vector(4 downto 0) := "10000";
    constant LTSSM_HOT_RESET_EXIT  : std_logic_vector(4 downto 0) := "10001";
    constant LTSSM_LOOPBACK_ACTIVE : std_logic_vector(4 downto 0) := "10010";
    constant LTSSM_LOOPBACK_EXIT   : std_logic_vector(4 downto 0) := "10011";
    constant LTSSM_COMPLIANCE      : std_logic_vector(4 downto 0) := "10100";

    ---------------------------------------------------------------------------
    -- 8b/10b Special Symbols (K-codes)
    ---------------------------------------------------------------------------
    constant K28_0 : std_logic_vector(7 downto 0) := x"1C";  -- Used in TS1/TS2
    constant K28_1 : std_logic_vector(7 downto 0) := x"3C";  -- FTS (Fast Training Sequence)
    constant K28_2 : std_logic_vector(7 downto 0) := x"5C";  -- SDP (Start Data Packet)
    constant K28_3 : std_logic_vector(7 downto 0) := x"7C";  -- SKP (Skip)
    constant K28_5 : std_logic_vector(7 downto 0) := x"BC";  -- COM (Comma)
    constant K28_6 : std_logic_vector(7 downto 0) := x"DC";  -- SHP (Start Header Packet)
    constant K28_7 : std_logic_vector(7 downto 0) := x"FC";  -- EDB (End Bad)
    constant K23_7 : std_logic_vector(7 downto 0) := x"F7";  -- PAD
    constant K27_7 : std_logic_vector(7 downto 0) := x"FB";  -- SLC (Start Link Command)
    constant K29_7 : std_logic_vector(7 downto 0) := x"FD";  -- EPF (End Packet Framing)
    constant K30_7 : std_logic_vector(7 downto 0) := x"FE";  -- Reserved

    ---------------------------------------------------------------------------
    -- Ordered Sets (USB 3.0 Spec, Section 6.3)
    ---------------------------------------------------------------------------
    -- TS1 Ordered Set: COM + 15 bytes (link config + training control)
    -- TS2 Ordered Set: COM + 15 bytes (link config + training control)
    -- SKP Ordered Set: COM + SKP + SKP + SKP (elastic buffer management)

    -- TS1/TS2 control field bits
    constant TS_CTRL_HOT_RESET    : integer := 0;
    constant TS_CTRL_DISABLE_LINK : integer := 1;
    constant TS_CTRL_LOOPBACK     : integer := 2;
    constant TS_CTRL_DISABLE_SCRAM: integer := 3;
    constant TS_CTRL_COMPLIANCE   : integer := 4;

    -- TS1 identifier byte
    constant TS1_IDENTIFIER : std_logic_vector(7 downto 0) := x"4A";  -- D10.2
    -- TS2 identifier byte
    constant TS2_IDENTIFIER : std_logic_vector(7 downto 0) := x"45";  -- D5.2

    -- Number of TS1/TS2 required for link training
    constant TS1_COUNT_POLLING    : natural := 8;   -- Scaled for sim (spec: many more)
    constant TS2_COUNT_POLLING    : natural := 8;   -- Scaled for sim
    constant TS1_COUNT_RECOVERY   : natural := 4;   -- Scaled for sim
    constant TS2_COUNT_RECOVERY   : natural := 4;   -- Scaled for sim

    ---------------------------------------------------------------------------
    -- Ordered Set Structures (USB 3.0 Spec, Section 6.3)
    ---------------------------------------------------------------------------
    -- Ordered set lengths in symbols
    constant OS_TS1_LENGTH : natural := 16;  -- COM + 15 bytes
    constant OS_TS2_LENGTH : natural := 16;  -- COM + 15 bytes
    constant OS_SKP_LENGTH : natural := 4;   -- COM + 3 SKP symbols

    -- TS1/TS2 ordered set byte indices
    constant TS_IDX_COM        : natural := 0;   -- COM symbol (K28.5)
    constant TS_IDX_LINK_NUM   : natural := 1;   -- Link number
    constant TS_IDX_LANE_NUM   : natural := 2;   -- Lane number
    constant TS_IDX_N_FTS      : natural := 3;   -- N_FTS (# Fast Training Sequences)
    constant TS_IDX_DATA_RATE  : natural := 4;   -- Data rate identifier
    constant TS_IDX_TRAINING   : natural := 5;   -- Training control flags
    constant TS_IDX_RESERVED   : natural := 6;   -- Reserved (6-14)
    constant TS_IDX_IDENTIFIER : natural := 15;  -- TS1=0x4A, TS2=0x45

    -- SKP ordered set pattern (4 symbols: COM + SKP + SKP + SKP)
    type skp_os_t is array (0 to OS_SKP_LENGTH - 1) of std_logic_vector(8 downto 0);
    constant SKP_ORDERED_SET : skp_os_t := (
        0 => '1' & K28_5,  -- COM (K-symbol)
        1 => '1' & K28_3,  -- SKP (K-symbol)
        2 => '1' & K28_3,  -- SKP (K-symbol)
        3 => '1' & K28_3   -- SKP (K-symbol)
    );

    -- Function to build TS1 ordered set with specified parameters
    function build_ts1(
        link_num     : std_logic_vector(7 downto 0);
        lane_num     : std_logic_vector(7 downto 0);
        n_fts        : std_logic_vector(7 downto 0);
        data_rate    : std_logic_vector(7 downto 0);
        training_ctl : std_logic_vector(7 downto 0)
    ) return std_logic_vector;

    -- Function to build TS2 ordered set with specified parameters
    function build_ts2(
        link_num     : std_logic_vector(7 downto 0);
        lane_num     : std_logic_vector(7 downto 0);
        n_fts        : std_logic_vector(7 downto 0);
        data_rate    : std_logic_vector(7 downto 0);
        training_ctl : std_logic_vector(7 downto 0)
    ) return std_logic_vector;

    -- Function to detect TS1 ordered set in received data
    function is_ts1_ordered_set(
        data : std_logic_vector(127 downto 0);
        datak : std_logic_vector(15 downto 0)
    ) return boolean;

    -- Function to detect TS2 ordered set in received data
    function is_ts2_ordered_set(
        data : std_logic_vector(127 downto 0);
        datak : std_logic_vector(15 downto 0)
    ) return boolean;

    -- Function to detect SKP ordered set (first 4 symbols)
    function is_skp_ordered_set(
        data : std_logic_vector(31 downto 0);
        datak : std_logic_vector(3 downto 0)
    ) return boolean;

    ---------------------------------------------------------------------------
    -- LFPS (Low Frequency Periodic Signaling)
    ---------------------------------------------------------------------------
    -- LFPS is used for signaling when the link is in low-power states
    -- We model it as a flag rather than actual analog signaling

    constant LFPS_POLLING_BURST_CYCLES : natural := 4;   -- Scaled for sim
    constant LFPS_PING_BURST_CYCLES    : natural := 2;   -- Scaled for sim
    constant LFPS_RESET_BURST_CYCLES   : natural := 8;   -- Scaled for sim
    constant LFPS_U1_EXIT_CYCLES       : natural := 2;   -- Scaled for sim
    constant LFPS_U2_EXIT_CYCLES       : natural := 4;   -- Scaled for sim
    constant LFPS_U3_EXIT_CYCLES       : natural := 8;   -- Scaled for sim

    ---------------------------------------------------------------------------
    -- SS Packet Types (USB 3.0 Spec, Section 8.3)
    ---------------------------------------------------------------------------
    -- Link Management Packets (LMP)
    constant PKT_TYPE_LMP           : std_logic_vector(4 downto 0) := "00000";

    -- Transaction Packets (TP)
    constant PKT_TYPE_TP_ACK        : std_logic_vector(4 downto 0) := "00001";
    constant PKT_TYPE_TP_NRDY       : std_logic_vector(4 downto 0) := "00010";
    constant PKT_TYPE_TP_ERDY       : std_logic_vector(4 downto 0) := "00011";
    constant PKT_TYPE_TP_STATUS     : std_logic_vector(4 downto 0) := "00100";
    constant PKT_TYPE_TP_STALL      : std_logic_vector(4 downto 0) := "00101";
    constant PKT_TYPE_TP_DEV_NOTIF  : std_logic_vector(4 downto 0) := "00110";
    constant PKT_TYPE_TP_PING       : std_logic_vector(4 downto 0) := "00111";
    constant PKT_TYPE_TP_PING_RESP  : std_logic_vector(4 downto 0) := "01000";

    -- Data Packets (DP)
    constant PKT_TYPE_DP            : std_logic_vector(4 downto 0) := "01001";

    -- Isochronous Timestamp Packet (ITP)
    constant PKT_TYPE_ITP           : std_logic_vector(4 downto 0) := "01010";

    ---------------------------------------------------------------------------
    -- SS Packet Header Structure (12 bytes)
    ---------------------------------------------------------------------------
    -- Header format: Type(5) + DevAddr(7) + reserved + route + ...
    -- We define field positions for a 96-bit (12-byte) header

    constant HDR_TYPE_HI           : integer := 4;
    constant HDR_TYPE_LO           : integer := 0;
    constant HDR_ROUTE_STRING_HI   : integer := 24;
    constant HDR_ROUTE_STRING_LO   : integer := 5;
    constant HDR_DEVICE_ADDR_HI    : integer := 31;
    constant HDR_DEVICE_ADDR_LO    : integer := 25;
    constant HDR_SUBTYPE_HI        : integer := 35;
    constant HDR_SUBTYPE_LO        : integer := 32;
    constant HDR_ENDPOINT_HI       : integer := 39;
    constant HDR_ENDPOINT_LO       : integer := 36;
    constant HDR_NUM_PACKETS_HI    : integer := 44;
    constant HDR_NUM_PACKETS_LO    : integer := 40;
    constant HDR_SEQ_NUM_HI        : integer := 49;
    constant HDR_SEQ_NUM_LO        : integer := 45;
    constant HDR_STREAM_ID_HI      : integer := 65;
    constant HDR_STREAM_ID_LO      : integer := 50;
    constant HDR_PP_HI             : integer := 70;
    constant HDR_PP_LO             : integer := 66;
    constant HDR_LPF               : integer := 71;
    constant HDR_DATA_LEN_HI       : integer := 87;
    constant HDR_DATA_LEN_LO       : integer := 72;
    constant HDR_CRC5_HI           : integer := 95;
    constant HDR_CRC5_LO           : integer := 91;
    constant HDR_HUB_DEPTH_HI      : integer := 90;
    constant HDR_HUB_DEPTH_LO      : integer := 88;

    ---------------------------------------------------------------------------
    -- Link Command Subtypes (LMP)
    ---------------------------------------------------------------------------
    constant LMP_SET_LINK_FUNC     : std_logic_vector(3 downto 0) := x"1";
    constant LMP_U2_INACT_TIMEOUT  : std_logic_vector(3 downto 0) := x"2";
    constant LMP_VENDOR_TEST       : std_logic_vector(3 downto 0) := x"3";
    constant LMP_PORT_CAP          : std_logic_vector(3 downto 0) := x"4";
    constant LMP_PORT_CONFIG       : std_logic_vector(3 downto 0) := x"5";
    constant LMP_PORT_CONFIG_RESP  : std_logic_vector(3 downto 0) := x"6";

    ---------------------------------------------------------------------------
    -- Transaction Packet Subtypes
    ---------------------------------------------------------------------------
    constant TP_SUBTYPE_RESERVED   : std_logic_vector(3 downto 0) := x"0";
    constant TP_SUBTYPE_OUT        : std_logic_vector(3 downto 0) := x"0";  -- Direction bit
    constant TP_SUBTYPE_IN         : std_logic_vector(3 downto 0) := x"1";  -- Direction bit

    ---------------------------------------------------------------------------
    -- Link Commands (sent via K27.7 SLC framing)
    ---------------------------------------------------------------------------
    constant LCMD_LGOOD_0          : std_logic_vector(7 downto 0) := x"20";
    constant LCMD_LGOOD_1          : std_logic_vector(7 downto 0) := x"21";
    constant LCMD_LGOOD_2          : std_logic_vector(7 downto 0) := x"22";
    constant LCMD_LGOOD_3          : std_logic_vector(7 downto 0) := x"23";
    constant LCMD_LGOOD_4          : std_logic_vector(7 downto 0) := x"24";
    constant LCMD_LGOOD_5          : std_logic_vector(7 downto 0) := x"25";
    constant LCMD_LGOOD_6          : std_logic_vector(7 downto 0) := x"26";
    constant LCMD_LGOOD_7          : std_logic_vector(7 downto 0) := x"27";
    constant LCMD_LCRD_A           : std_logic_vector(7 downto 0) := x"28";
    constant LCMD_LCRD_B           : std_logic_vector(7 downto 0) := x"29";
    constant LCMD_LCRD_C           : std_logic_vector(7 downto 0) := x"2A";
    constant LCMD_LCRD_D           : std_logic_vector(7 downto 0) := x"2B";
    constant LCMD_LBAD             : std_logic_vector(7 downto 0) := x"2C";
    constant LCMD_LGO_U1           : std_logic_vector(7 downto 0) := x"30";
    constant LCMD_LGO_U2           : std_logic_vector(7 downto 0) := x"31";
    constant LCMD_LGO_U3           : std_logic_vector(7 downto 0) := x"32";
    constant LCMD_LAU              : std_logic_vector(7 downto 0) := x"38";  -- Accept U transition
    constant LCMD_LXU              : std_logic_vector(7 downto 0) := x"39";  -- Reject U transition
    constant LCMD_LPMA             : std_logic_vector(7 downto 0) := x"3A";  -- PM Accept
    constant LCMD_LUP              : std_logic_vector(7 downto 0) := x"40";  -- Link Up (Recovery exit)
    constant LCMD_LDN              : std_logic_vector(7 downto 0) := x"41";  -- Link Down

    ---------------------------------------------------------------------------
    -- USB Standard Requests (for Control EP0 transfers)
    ---------------------------------------------------------------------------
    constant USB_REQ_GET_STATUS        : std_logic_vector(7 downto 0) := x"00";
    constant USB_REQ_CLEAR_FEATURE     : std_logic_vector(7 downto 0) := x"01";
    constant USB_REQ_SET_FEATURE       : std_logic_vector(7 downto 0) := x"03";
    constant USB_REQ_SET_ADDRESS       : std_logic_vector(7 downto 0) := x"05";
    constant USB_REQ_GET_DESCRIPTOR    : std_logic_vector(7 downto 0) := x"06";
    constant USB_REQ_SET_DESCRIPTOR    : std_logic_vector(7 downto 0) := x"07";
    constant USB_REQ_GET_CONFIGURATION : std_logic_vector(7 downto 0) := x"08";
    constant USB_REQ_SET_CONFIGURATION : std_logic_vector(7 downto 0) := x"09";
    constant USB_REQ_GET_INTERFACE     : std_logic_vector(7 downto 0) := x"0A";
    constant USB_REQ_SET_INTERFACE     : std_logic_vector(7 downto 0) := x"0B";
    constant USB_REQ_SYNCH_FRAME       : std_logic_vector(7 downto 0) := x"0C";
    constant USB_REQ_SET_SEL           : std_logic_vector(7 downto 0) := x"30";
    constant USB_REQ_SET_ISOCH_DELAY   : std_logic_vector(7 downto 0) := x"31";

    ---------------------------------------------------------------------------
    -- Descriptor Types
    ---------------------------------------------------------------------------
    constant USB_DESC_DEVICE           : std_logic_vector(7 downto 0) := x"01";
    constant USB_DESC_CONFIGURATION    : std_logic_vector(7 downto 0) := x"02";
    constant USB_DESC_STRING           : std_logic_vector(7 downto 0) := x"03";
    constant USB_DESC_INTERFACE        : std_logic_vector(7 downto 0) := x"04";
    constant USB_DESC_ENDPOINT         : std_logic_vector(7 downto 0) := x"05";
    constant USB_DESC_DEVICE_QUALIFIER : std_logic_vector(7 downto 0) := x"06";
    constant USB_DESC_OTHER_SPEED_CFG  : std_logic_vector(7 downto 0) := x"07";
    constant USB_DESC_INTERFACE_POWER  : std_logic_vector(7 downto 0) := x"08";
    constant USB_DESC_OTG              : std_logic_vector(7 downto 0) := x"09";
    constant USB_DESC_BOS              : std_logic_vector(7 downto 0) := x"0F";
    constant USB_DESC_SS_EP_COMPANION  : std_logic_vector(7 downto 0) := x"30";

    ---------------------------------------------------------------------------
    -- Endpoint Types
    ---------------------------------------------------------------------------
    constant EP_TYPE_CONTROL     : std_logic_vector(1 downto 0) := "00";
    constant EP_TYPE_ISOCHRONOUS : std_logic_vector(1 downto 0) := "01";
    constant EP_TYPE_BULK        : std_logic_vector(1 downto 0) := "10";
    constant EP_TYPE_INTERRUPT   : std_logic_vector(1 downto 0) := "11";

    ---------------------------------------------------------------------------
    -- CRC Polynomials (USB 3.0)
    ---------------------------------------------------------------------------
    -- CRC-5 for headers: x^5 + x^2 + 1 (same as USB 2.0 token CRC)
    constant CRC5_POLY  : std_logic_vector(4 downto 0) := "00101";
    constant CRC5_INIT  : std_logic_vector(4 downto 0) := "11111";
    constant CRC5_CHECK : std_logic_vector(4 downto 0) := "01100";

    -- CRC-16 for link commands: x^16 + x^15 + x^2 + 1
    constant CRC16_POLY  : std_logic_vector(15 downto 0) := x"8005";
    constant CRC16_INIT  : std_logic_vector(15 downto 0) := x"FFFF";
    constant CRC16_CHECK : std_logic_vector(15 downto 0) := x"800D";

    -- CRC-32 for data packets: standard Ethernet polynomial
    constant CRC32_POLY  : std_logic_vector(31 downto 0) := x"04C11DB7";
    constant CRC32_INIT  : std_logic_vector(31 downto 0) := x"FFFFFFFF";
    constant CRC32_CHECK : std_logic_vector(31 downto 0) := x"C704DD7B";

    ---------------------------------------------------------------------------
    -- Scrambler LFSR Polynomial (USB 3.0 Spec, Section 6.5)
    ---------------------------------------------------------------------------
    -- G(X) = X^16 + X^5 + X^4 + X^3 + 1
    constant SCRAMBLER_POLY : std_logic_vector(15 downto 0) := x"0039";
    constant SCRAMBLER_INIT : std_logic_vector(15 downto 0) := x"FFFF";

    ---------------------------------------------------------------------------
    -- Timing Constants (Scaled for simulation)
    ---------------------------------------------------------------------------
    constant TIMEOUT_POLLING_LFPS   : natural := 16;   -- Scaled (spec: ~360us)
    constant TIMEOUT_POLLING_ACTIVE : natural := 32;   -- Scaled (spec: 12ms)
    constant TIMEOUT_RECOVERY       : natural := 32;   -- Scaled (spec: ~2ms)
    constant TIMEOUT_HOT_RESET      : natural := 8;    -- Scaled (spec: ~12ms)
    constant TIMEOUT_U1_EXIT        : natural := 4;    -- Scaled (spec: <1us)
    constant TIMEOUT_U2_EXIT        : natural := 8;    -- Scaled (spec: <2ms)
    constant TIMEOUT_U3_EXIT        : natural := 16;   -- Scaled (spec: varies)

    -- SKP ordered set insertion interval (scaled)
    constant SKP_INSERT_INTERVAL    : natural := 32;   -- Scaled (spec: ~354 symbols)

    ---------------------------------------------------------------------------
    -- Max packet sizes
    ---------------------------------------------------------------------------
    constant SS_MAX_PACKET_SIZE     : natural := 1024; -- SS max bulk/interrupt
    constant SS_CONTROL_MAX_PKT     : natural := 512;  -- SS control max

    ---------------------------------------------------------------------------
    -- Header packet record type
    ---------------------------------------------------------------------------
    type ss_header_t is record
        pkt_type    : std_logic_vector(4 downto 0);
        route_string: std_logic_vector(19 downto 0);
        device_addr : std_logic_vector(6 downto 0);
        pkt_subtype : std_logic_vector(3 downto 0);
        endpoint    : std_logic_vector(3 downto 0);
        num_packets : std_logic_vector(4 downto 0);
        seq_num     : std_logic_vector(4 downto 0);
        stream_id   : std_logic_vector(15 downto 0);
        pp          : std_logic_vector(4 downto 0);
        lpf         : std_logic;
        data_len    : std_logic_vector(15 downto 0);
        hub_depth   : std_logic_vector(2 downto 0);
        crc5        : std_logic_vector(4 downto 0);
    end record ss_header_t;

    constant SS_HEADER_INIT : ss_header_t := (
        pkt_type     => (others => '0'),
        route_string => (others => '0'),
        device_addr  => (others => '0'),
        pkt_subtype  => (others => '0'),
        endpoint     => (others => '0'),
        num_packets  => (others => '0'),
        seq_num      => (others => '0'),
        stream_id    => (others => '0'),
        pp           => (others => '0'),
        lpf          => '0',
        data_len     => (others => '0'),
        hub_depth    => (others => '0'),
        crc5         => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Inter-module signal record types (core <-> link layer)
    ---------------------------------------------------------------------------

    -- Header packet: core -> link layer
    type hpkt_core_out_t is record
        tx_valid : std_logic;
        tx_data  : std_logic_vector(95 downto 0);
        rx_ready : std_logic;
    end record hpkt_core_out_t;

    constant HPKT_CORE_OUT_INIT : hpkt_core_out_t := (
        tx_valid => '0',
        tx_data  => (others => '0'),
        rx_ready => '0'
    );

    -- Header packet: link layer -> core
    type hpkt_core_in_t is record
        tx_ready  : std_logic;
        tx_done   : std_logic;
        rx_valid  : std_logic;
        rx_data   : std_logic_vector(95 downto 0);
        rx_crc_ok : std_logic;
    end record hpkt_core_in_t;

    constant HPKT_CORE_IN_INIT : hpkt_core_in_t := (
        tx_ready  => '0',
        tx_done   => '0',
        rx_valid  => '0',
        rx_data   => (others => '0'),
        rx_crc_ok => '0'
    );

    -- LFPS: core -> link layer
    type lfps_core_out_t is record
        tx_req  : std_logic;
        tx_type : std_logic_vector(2 downto 0);
    end record lfps_core_out_t;

    constant LFPS_CORE_OUT_INIT : lfps_core_out_t := (
        tx_req  => '0',
        tx_type => (others => '0')
    );

    -- LFPS: link layer -> core
    type lfps_core_in_t is record
        tx_done : std_logic;
        rx_type : std_logic_vector(2 downto 0);
    end record lfps_core_in_t;

    constant LFPS_CORE_IN_INIT : lfps_core_in_t := (
        tx_done => '0',
        rx_type => (others => '0')
    );

    -- Training sequences: core -> link layer
    type ts_core_out_t is record
        tx_req          : std_logic;
        tx_type         : std_logic;
        tx_training_ctl : std_logic_vector(7 downto 0);
        rx_clear        : std_logic;
    end record ts_core_out_t;

    constant TS_CORE_OUT_INIT : ts_core_out_t := (
        tx_req          => '0',
        tx_type         => '0',
        tx_training_ctl => (others => '0'),
        rx_clear        => '0'
    );

    -- Training sequences: link layer -> core
    type ts_core_in_t is record
        tx_done      : std_logic;
        ts1_rx_count : std_logic_vector(7 downto 0);
        ts2_rx_count : std_logic_vector(7 downto 0);
    end record ts_core_in_t;

    constant TS_CORE_IN_INIT : ts_core_in_t := (
        tx_done      => '0',
        ts1_rx_count => (others => '0'),
        ts2_rx_count => (others => '0')
    );

    -- Link commands: core -> link layer
    type lcmd_core_out_t is record
        req   : std_logic;
        typ   : std_logic_vector(1 downto 0);
        param : std_logic_vector(7 downto 0);
    end record lcmd_core_out_t;

    constant LCMD_CORE_OUT_INIT : lcmd_core_out_t := (
        req   => '0',
        typ   => (others => '0'),
        param => (others => '0')
    );

    -- Link commands: link layer -> core
    type lcmd_core_in_t is record
        done : std_logic;
    end record lcmd_core_in_t;

    constant LCMD_CORE_IN_INIT : lcmd_core_in_t := (
        done => '0'
    );

    -- Data packet: core -> link layer -> framer
    type dpkt_core_out_t is record
        tx_start         : std_logic;
        tx_dph           : std_logic_vector(95 downto 0);
        tx_payload_data  : std_logic_vector(7 downto 0);
        tx_payload_valid : std_logic;
        tx_payload_last  : std_logic;
        tx_data_len      : std_logic_vector(15 downto 0);
        rx_payload_ready : std_logic;
    end record dpkt_core_out_t;

    constant DPKT_CORE_OUT_INIT : dpkt_core_out_t := (
        tx_start         => '0',
        tx_dph           => (others => '0'),
        tx_payload_data  => (others => '0'),
        tx_payload_valid => '0',
        tx_payload_last  => '0',
        tx_data_len      => (others => '0'),
        rx_payload_ready => '0'
    );

    -- Data packet: framer -> link layer -> core
    type dpkt_core_in_t is record
        tx_ready         : std_logic;
        tx_done          : std_logic;
        tx_payload_ready : std_logic;
        rx_dph           : std_logic_vector(95 downto 0);
        rx_dph_valid     : std_logic;
        rx_payload_data  : std_logic_vector(7 downto 0);
        rx_payload_valid : std_logic;
        rx_payload_last  : std_logic;
        rx_done          : std_logic;
        rx_error         : std_logic;
    end record dpkt_core_in_t;

    constant DPKT_CORE_IN_INIT : dpkt_core_in_t := (
        tx_ready         => '0',
        tx_done          => '0',
        tx_payload_ready => '0',
        rx_dph           => (others => '0'),
        rx_dph_valid     => '0',
        rx_payload_data  => (others => '0'),
        rx_payload_valid => '0',
        rx_payload_last  => '0',
        rx_done          => '0',
        rx_error         => '0'
    );

    -- Link credits: core -> link layer
    type credits_core_out_t is record
        hp  : std_logic_vector(3 downto 0);
        dp  : std_logic_vector(3 downto 0);
        wr  : std_logic;
        sel : std_logic;
    end record credits_core_out_t;

    constant CREDITS_CORE_OUT_INIT : credits_core_out_t := (
        hp  => (others => '0'),
        dp  => (others => '0'),
        wr  => '0',
        sel => '0'
    );

    -- Link credits: link layer -> core
    type credits_core_in_t is record
        hp : std_logic_vector(3 downto 0);
        dp : std_logic_vector(3 downto 0);
    end record credits_core_in_t;

    constant CREDITS_CORE_IN_INIT : credits_core_in_t := (
        hp => (others => '0'),
        dp => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Link credit tracking
    ---------------------------------------------------------------------------
    constant LINK_CREDIT_HP_INIT   : natural := 4;   -- Header packet credits
    constant LINK_CREDIT_DP_INIT   : natural := 4;   -- Data packet credits

    ---------------------------------------------------------------------------
    -- Function declarations
    ---------------------------------------------------------------------------
    function crc5_header(data : std_logic_vector) return std_logic_vector;
    function scramble_byte(data : std_logic_vector(7 downto 0);
                           lfsr : std_logic_vector(15 downto 0))
                           return std_logic_vector;
    function advance_scrambler(lfsr : std_logic_vector(15 downto 0))
                               return std_logic_vector;

end package usb_ss_pkg;

package body usb_ss_pkg is

    ---------------------------------------------------------------------------
    -- CRC-5 calculation for SS headers (11 bytes before CRC5 field)
    ---------------------------------------------------------------------------
    function crc5_header(data : std_logic_vector) return std_logic_vector is
        variable crc : std_logic_vector(4 downto 0) := CRC5_INIT;
        variable bit_val : std_logic;
    begin
        for i in data'high downto data'low loop
            bit_val := data(i) xor crc(4);
            crc := crc(3 downto 0) & '0';
            if bit_val = '1' then
                crc := crc xor CRC5_POLY;
            end if;
        end loop;
        return not crc;  -- Complement
    end function;

    ---------------------------------------------------------------------------
    -- Scramble a single byte using LFSR state
    ---------------------------------------------------------------------------
    function scramble_byte(data : std_logic_vector(7 downto 0);
                           lfsr : std_logic_vector(15 downto 0))
                           return std_logic_vector is
        variable result : std_logic_vector(7 downto 0);
    begin
        -- XOR data with LFSR bits (USB 3.0 scrambling)
        result := data xor lfsr(15 downto 8);
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Advance scrambler LFSR by 8 bits
    ---------------------------------------------------------------------------
    function advance_scrambler(lfsr : std_logic_vector(15 downto 0))
                               return std_logic_vector is
        variable next_lfsr : std_logic_vector(15 downto 0) := lfsr;
        variable feedback : std_logic;
    begin
        for i in 0 to 7 loop
            feedback := next_lfsr(15) xor next_lfsr(4) xor next_lfsr(3) xor next_lfsr(2);
            next_lfsr := next_lfsr(14 downto 0) & feedback;
        end loop;
        return next_lfsr;
    end function;

    ---------------------------------------------------------------------------
    -- Build TS1 ordered set (128 bits = 16 bytes)
    -- Format: COM + link_num + lane_num + N_FTS + rate + training + reserved(9) + identifier
    ---------------------------------------------------------------------------
    function build_ts1(
        link_num     : std_logic_vector(7 downto 0);
        lane_num     : std_logic_vector(7 downto 0);
        n_fts        : std_logic_vector(7 downto 0);
        data_rate    : std_logic_vector(7 downto 0);
        training_ctl : std_logic_vector(7 downto 0)
    ) return std_logic_vector is
        variable result : std_logic_vector(127 downto 0);
    begin
        result(7 downto 0)     := K28_5;         -- Byte 0: COM
        result(15 downto 8)    := link_num;      -- Byte 1: Link number
        result(23 downto 16)   := lane_num;      -- Byte 2: Lane number
        result(31 downto 24)   := n_fts;         -- Byte 3: N_FTS
        result(39 downto 32)   := data_rate;     -- Byte 4: Data rate
        result(47 downto 40)   := training_ctl;  -- Byte 5: Training control
        result(111 downto 48)  := (others => '0'); -- Bytes 6-13: Reserved
        result(119 downto 112) := x"00";         -- Byte 14: Reserved
        result(127 downto 120) := TS1_IDENTIFIER; -- Byte 15: TS1 ID (0x4A)
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Build TS2 ordered set (128 bits = 16 bytes)
    ---------------------------------------------------------------------------
    function build_ts2(
        link_num     : std_logic_vector(7 downto 0);
        lane_num     : std_logic_vector(7 downto 0);
        n_fts        : std_logic_vector(7 downto 0);
        data_rate    : std_logic_vector(7 downto 0);
        training_ctl : std_logic_vector(7 downto 0)
    ) return std_logic_vector is
        variable result : std_logic_vector(127 downto 0);
    begin
        result(7 downto 0)     := K28_5;         -- Byte 0: COM
        result(15 downto 8)    := link_num;      -- Byte 1: Link number
        result(23 downto 16)   := lane_num;      -- Byte 2: Lane number
        result(31 downto 24)   := n_fts;         -- Byte 3: N_FTS
        result(39 downto 32)   := data_rate;     -- Byte 4: Data rate
        result(47 downto 40)   := training_ctl;  -- Byte 5: Training control
        result(111 downto 48)  := (others => '0'); -- Bytes 6-13: Reserved
        result(119 downto 112) := x"00";         -- Byte 14: Reserved
        result(127 downto 120) := TS2_IDENTIFIER; -- Byte 15: TS2 ID (0x45)
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Detect TS1 ordered set in received data
    ---------------------------------------------------------------------------
    function is_ts1_ordered_set(
        data : std_logic_vector(127 downto 0);
        datak : std_logic_vector(15 downto 0)
    ) return boolean is
    begin
        -- Check: byte 0 is COM (K28.5 with K-flag), byte 15 is TS1 identifier
        return datak(0) = '1' and 
               data(7 downto 0) = K28_5 and
               datak(15) = '0' and
               data(127 downto 120) = TS1_IDENTIFIER;
    end function;

    ---------------------------------------------------------------------------
    -- Detect TS2 ordered set in received data
    ---------------------------------------------------------------------------
    function is_ts2_ordered_set(
        data : std_logic_vector(127 downto 0);
        datak : std_logic_vector(15 downto 0)
    ) return boolean is
    begin
        -- Check: byte 0 is COM (K28.5 with K-flag), byte 15 is TS2 identifier
        return datak(0) = '1' and 
               data(7 downto 0) = K28_5 and
               datak(15) = '0' and
               data(127 downto 120) = TS2_IDENTIFIER;
    end function;

    ---------------------------------------------------------------------------
    -- Detect SKP ordered set (first 4 symbols: COM + SKP + SKP + SKP)
    ---------------------------------------------------------------------------
    function is_skp_ordered_set(
        data : std_logic_vector(31 downto 0);
        datak : std_logic_vector(3 downto 0)
    ) return boolean is
    begin
        -- All 4 bytes must be K-symbols
        -- Byte 0: COM (K28.5), Bytes 1-3: SKP (K28.3)
        return datak = "1111" and
               data(7 downto 0) = K28_5 and
               data(15 downto 8) = K28_3 and
               data(23 downto 16) = K28_3 and
               data(31 downto 24) = K28_3;
    end function;

end package body usb_ss_pkg;

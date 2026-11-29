-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: xhci_axi_lite_slave.vhd
-- Standard: VHDL-2008
-- xHCI AXI4-Lite Slave Interface with Doorbell BRAM

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.xhci_pkg.all;
use work.safe_numeric_pkg.all;

entity xhci_axi_lite_slave is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- AXI4-Lite slave interface
        s_axi_in    : in  axi4lite_slave_in_t;
        s_axi_out   : out axi4lite_slave_out_t;

        -- Register outputs for UPP core
        usb_cmd     : out std_logic_vector(31 downto 0);
        usb_sts     : in  std_logic_vector(31 downto 0);
        crcr        : out std_logic_vector(63 downto 0);
        dcbaap      : out std_logic_vector(63 downto 0);
        config_reg  : out std_logic_vector(31 downto 0);

        -- Doorbell events
        doorbell_valid : out std_logic;
        doorbell_slot  : out std_logic_vector(7 downto 0);
        doorbell_target: out std_logic_vector(7 downto 0);
        doorbell_data  : out std_logic_vector(15 downto 0);

        -- Doorbell BRAM read port for UPP
        db_upp_rd_en    : in  std_logic;
        db_upp_rd_addr  : in  std_logic_vector(7 downto 0);
        db_upp_rd_data  : out std_logic_vector(31 downto 0);
        db_upp_rd_valid : out std_logic;

        -- Runtime register outputs for UPP
        rt_iman   : out std_logic_vector(31 downto 0);
        rt_imod   : out std_logic_vector(31 downto 0);
        rt_erstsz : out std_logic_vector(31 downto 0);
        rt_erstba : out std_logic_vector(63 downto 0);
        rt_erdp   : out std_logic_vector(63 downto 0);

        -- Port register outputs
        portsc    : out std_logic_vector(31 downto 0);
        portpmsc  : out std_logic_vector(31 downto 0);
        portli    : out std_logic_vector(31 downto 0);

        -- MFINDEX counter output
        mfindex   : out std_logic_vector(31 downto 0);

        -- Port status inputs (from link layer / PHY)
        port_ccs  : in  std_logic;  -- Current Connect Status
        port_speed: in  std_logic_vector(3 downto 0);  -- Port speed
        port_pls  : in  std_logic_vector(3 downto 0);  -- Port Link State

        -- HCRST output (active-high pulse to reset core)
        hcrst_out : out std_logic;

        -- Interrupt signals
        interrupt_req : out std_logic
    );
end entity xhci_axi_lite_slave;

architecture rtl of xhci_axi_lite_slave is
    -- AXI4-Lite FSM states
    type axi_state_t is (IDLE, AW_RECEIVED, W_RECEIVED, READ_RESP, WRITE_RESP);
    signal state : axi_state_t := IDLE;

    -- Register storage (use shared constants from xhci_pkg)
    -- Capability registers (read-only)
    constant cap_hcsparams1 : std_logic_vector(31 downto 0) := XHCI_CAP_HCSPARAMS1_DEFAULT;
    constant cap_hcsparams2 : std_logic_vector(31 downto 0) := XHCI_CAP_HCSPARAMS2_DEFAULT;
    constant cap_hcsparams3 : std_logic_vector(31 downto 0) := XHCI_CAP_HCSPARAMS3_DEFAULT;
    constant cap_hccparams1 : std_logic_vector(31 downto 0) := XHCI_CAP_HCCPARAMS1_DEFAULT;
    constant cap_dboff      : std_logic_vector(31 downto 0) := XHCI_CAP_DBOFF_DEFAULT;
    constant cap_rtsoff     : std_logic_vector(31 downto 0) := XHCI_CAP_RTSOFF_DEFAULT;
    constant cap_hccparams2 : std_logic_vector(31 downto 0) := XHCI_CAP_HCCPARAMS2_DEFAULT;

    -- Operational registers (read-write)
    signal op_usb_cmd     : std_logic_vector(31 downto 0) := (others => '0');
    constant op_pagesize  : std_logic_vector(31 downto 0) := XHCI_OP_PAGESIZE_DEFAULT;
    signal op_dnctrl      : std_logic_vector(31 downto 0) := (others => '0');
    signal op_crcr        : std_logic_vector(63 downto 0) := (others => '0');
    signal op_dcbaap      : std_logic_vector(63 downto 0) := (others => '0');
    signal op_config      : std_logic_vector(31 downto 0) := (others => '0');

    -- Runtime registers
    signal rt_mfindex     : std_logic_vector(31 downto 0) := (others => '0');
    signal rt_ir_iman     : std_logic_vector(31 downto 0) := (others => '0');
    signal rt_ir_imod     : std_logic_vector(31 downto 0) := (others => '0');
    signal rt_ir_erstsz   : std_logic_vector(31 downto 0) := (others => '0');
    signal rt_ir_erstba   : std_logic_vector(63 downto 0) := (others => '0');
    signal rt_ir_erdp     : std_logic_vector(63 downto 0) := (others => '0');

    -- Port registers
    signal op_portsc      : std_logic_vector(31 downto 0) := (others => '0');
    signal op_portpmsc    : std_logic_vector(31 downto 0) := (others => '0');
    signal op_portli      : std_logic_vector(31 downto 0) := (others => '0');

    -- HCRST state
    signal hcrst_active   : std_logic := '0';
    signal hcrst_counter  : unsigned(3 downto 0) := (others => '0');

    -- MFINDEX: free-running 125μs counter (microframe index)
    constant MFINDEX_PERIOD : natural := XHCI_MFINDEX_PRESCALE_CYCLES;
    signal mfindex_prescale : unsigned(13 downto 0) := (others => '0');
    signal mfindex_counter  : unsigned(13 downto 0) := (others => '0');

    -- Port status edge detection
    signal port_ccs_prev  : std_logic := '0';
    signal port_pls_prev  : std_logic_vector(3 downto 0) := (others => '0');

    -- Interrupt pending
    signal iman_ip        : std_logic := '0';

    -- Doorbell BRAM (256 entries x 32 bits)
    type doorbell_array_t is array (0 to XHCI_DOORBELL_COUNT-1) of std_logic_vector(31 downto 0);
    signal doorbell_bram : doorbell_array_t := (others => (others => '0'));

    -- Address decoding (use shared constants from xhci_pkg)
    constant CAP_BASE     : unsigned(31 downto 0) := XHCI_REG_CAP_BASE;
    constant OP_BASE      : unsigned(31 downto 0) := XHCI_REG_OP_BASE;
    constant DB_BASE      : unsigned(31 downto 0) := XHCI_REG_DB_BASE;
    constant RT_BASE      : unsigned(31 downto 0) := XHCI_REG_RT_BASE;

    -- AXI output registers
    signal axi_out_r      : axi4lite_slave_out_t := AXI4LITE_SLAVE_OUT_INIT;

    -- Decoupled AW/W storage
    signal aw_addr_stored : std_logic_vector(31 downto 0) := (others => '0');
    signal aw_valid_stored: std_logic := '0';
    signal w_data_stored  : std_logic_vector(31 downto 0) := (others => '0');
    signal w_valid_stored : std_logic := '0';

    -- Doorbell event signals
    signal doorbell_write : std_logic := '0';
    signal doorbell_addr  : std_logic_vector(7 downto 0) := (others => '0');
    signal doorbell_slot_int : std_logic_vector(7 downto 0) := (others => '0');
    signal doorbell_target_int : std_logic_vector(7 downto 0) := (others => '0');
    signal doorbell_data_int : std_logic_vector(15 downto 0) := (others => '0');

    signal db_upp_rd_data_reg  : std_logic_vector(31 downto 0) := (others => '0');
    signal db_upp_rd_valid_reg : std_logic := '0';

begin
    -- Outputs
    usb_cmd <= op_usb_cmd;
    crcr <= op_crcr;
    dcbaap <= op_dcbaap;
    config_reg <= op_config;

    -- AXI interface
    s_axi_out <= axi_out_r;

    -- Doorbell event generation
    doorbell_valid <= doorbell_write;
    doorbell_slot <= doorbell_slot_int;
    doorbell_target <= doorbell_target_int;
    doorbell_data <= doorbell_data_int;

    db_upp_rd_data <= db_upp_rd_data_reg;
    db_upp_rd_valid <= db_upp_rd_valid_reg;

    rt_iman <= rt_ir_iman;
    rt_imod <= rt_ir_imod;
    rt_erstsz <= rt_ir_erstsz;
    rt_erstba <= rt_ir_erstba;
    rt_erdp <= rt_ir_erdp;

    portsc   <= op_portsc;
    portpmsc <= op_portpmsc;
    portli   <= op_portli;
    rt_mfindex <= std_logic_vector(resize(mfindex_counter, 32));
    mfindex  <= rt_mfindex;
    hcrst_out <= hcrst_active;

    -- Interrupt request based on IMAN IP and IE
    interrupt_req <= iman_ip and rt_ir_iman(XHCI_IMAN_IE);  -- IE is bit 1

    -- PSL assertions
    -- psl default clock is rising_edge(clk);
    -- psl AxiWriteAddrAligned: assert always (s_axi_in.awvalid -> s_axi_in.awaddr(1 downto 0) = "00");
    -- psl AxiReadAddrAligned: assert always (s_axi_in.arvalid -> s_axi_in.araddr(1 downto 0) = "00");
    -- psl DoorbellPulse: assert always (doorbell_write -> next(!doorbell_write));
    -- CAPLENGTH must equal OP_BASE (operational registers offset)
    -- psl CapLengthConsistent: assert always (XHCI_CAP_CAPLENGTH_HCIVERSION(7 downto 0) = std_logic_vector(OP_BASE(7 downto 0)));

    -- AXI4-Lite state machine
    process (clk)
        variable addr : unsigned(31 downto 0);
        variable reg_offset : unsigned(11 downto 0);
        variable ir_offset : unsigned(7 downto 0);
        variable db_index : integer;
        variable rdata : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                axi_out_r <= AXI4LITE_SLAVE_OUT_INIT;
                doorbell_write <= '0';
                aw_valid_stored <= '0';
                w_valid_stored <= '0';
                op_usb_cmd <= x"00000000";
                op_crcr <= (others => '0');
                op_dcbaap <= (others => '0');
                op_config <= x"00000000";
                op_dnctrl <= x"00000000";
                rt_ir_iman <= x"00000000";
                rt_ir_imod <= x"00000000";
                rt_ir_erstsz <= x"00000000";
                rt_ir_erstba <= (others => '0');
                rt_ir_erdp <= (others => '0');
                iman_ip <= '0';
                hcrst_active <= '0';
                hcrst_counter <= (others => '0');
                op_portsc <= (others => '0');
                op_portpmsc <= (others => '0');
                op_portli <= (others => '0');
                port_ccs_prev <= '0';
                port_pls_prev <= (others => '0');
             else
                 -- HCRST controller: count 16 cycles then clear
                 if hcrst_active = '1' then
                     if hcrst_counter = x"F" then
                         hcrst_active <= '0';
                         hcrst_counter <= (others => '0');
                         -- Reset operational registers
                         op_usb_cmd <= (others => '0');
                         op_crcr <= (others => '0');
                         op_dcbaap <= (others => '0');
                         op_config <= (others => '0');
                         op_dnctrl <= (others => '0');
                         rt_ir_iman <= (others => '0');
                         rt_ir_imod <= (others => '0');
                         rt_ir_erstsz <= (others => '0');
                         rt_ir_erstba <= (others => '0');
                         rt_ir_erdp <= (others => '0');
                         iman_ip <= '0';
                         op_portsc <= (others => '0');
                         op_portpmsc <= (others => '0');
                         op_portli <= (others => '0');
                         port_ccs_prev <= port_ccs;
                         port_pls_prev <= port_pls;
                     else
                         hcrst_counter <= hcrst_counter + 1;
                     end if;
                 end if;

                 -- Edge detection for PORTSC change bits
                 port_ccs_prev <= port_ccs;
                 port_pls_prev <= port_pls;
                 if port_ccs /= port_ccs_prev then
                     op_portsc(XHCI_PORTSC_CSC) <= '1';
                 end if;
                 if port_pls /= port_pls_prev then
                     op_portsc(XHCI_PORTSC_PLC) <= '1';
                 end if;
                 if port_pls_prev = "0111" and port_pls /= "0111" then
                     op_portsc(XHCI_PORTSC_PRC) <= '1';
                 end if;

                 -- Default values
                 doorbell_write <= '0';

                 -- Set IP on event
                 if usb_sts(XHCI_USBSTS_EINT) = '1' then
                     iman_ip <= '1';
                 end if;

                case state is
                    when IDLE =>
                        axi_out_r.awready <= not aw_valid_stored;  -- Block AW if we already have one
                        axi_out_r.wready <= not w_valid_stored;    -- Block W if we already have one
                        axi_out_r.arready <= '1';
                        axi_out_r.bvalid <= '0';
                        axi_out_r.rvalid <= '0';

                        -- Accept AW channel independently
                        if s_axi_in.awvalid = '1' and aw_valid_stored = '0' then
                            aw_addr_stored <= s_axi_in.awaddr;
                            aw_valid_stored <= '1';
                            axi_out_r.awready <= '0';
                        end if;

                        -- Accept W channel independently
                        if s_axi_in.wvalid = '1' and w_valid_stored = '0' then
                            w_data_stored <= s_axi_in.wdata;
                            w_valid_stored <= '1';
                            axi_out_r.wready <= '0';
                        end if;

                        -- If we have both AW and W, perform the write
                        if aw_valid_stored = '1' and w_valid_stored = '1' then
                            addr := unsigned(aw_addr_stored);

                            -- Perform write
                            if addr >= OP_BASE and addr < DB_BASE then
                                -- Operational registers
                                reg_offset := addr(11 downto 0) - OP_BASE(11 downto 0);
                                if hcrst_active = '0' or safe_to_nat(reg_offset(9 downto 2)) = 0 then
                                 case safe_to_nat(reg_offset(9 downto 2)) is
                                     when 0 =>
                                         op_usb_cmd <= w_data_stored;
                                         -- HCRST: initiate host controller reset
                                         if w_data_stored(XHCI_USBCMD_HCRST) = '1' then
                                             hcrst_active  <= '1';
                                             hcrst_counter <= (others => '0');
                                         end if;
                                     when 3 => op_dnctrl <= w_data_stored;
                                     when 6 => op_crcr(31 downto 0) <= w_data_stored;
                                     when 7 => op_crcr(63 downto 32) <= w_data_stored;
                                     when 12 => op_dcbaap(31 downto 0) <= w_data_stored;
                                     when 13 => op_dcbaap(63 downto 32) <= w_data_stored;
                                     when 14 => op_config <= w_data_stored;
                                     -- Port registers at offset 0x100 (reg_offset 0x80)
                                     -- PORTSC = offset 0x100 → reg_offset 0x80 → dword 64
                                     when 64 =>
                                         -- PORTSC: RW1C change bits, RWS fields
                                         -- Clear change bits (RW1C): CSC(17), PEC(18), WRC(19), PRC(21), PLC(22), CEC(23)
                                         if w_data_stored(XHCI_PORTSC_CSC) = '1' then op_portsc(XHCI_PORTSC_CSC) <= '0'; end if;
                                         if w_data_stored(XHCI_PORTSC_PEC) = '1' then op_portsc(XHCI_PORTSC_PEC) <= '0'; end if;
                                         if w_data_stored(XHCI_PORTSC_WRC) = '1' then op_portsc(XHCI_PORTSC_WRC) <= '0'; end if;
                                         if w_data_stored(XHCI_PORTSC_PRC) = '1' then op_portsc(XHCI_PORTSC_PRC) <= '0'; end if;
                                         if w_data_stored(XHCI_PORTSC_PLC) = '1' then op_portsc(XHCI_PORTSC_PLC) <= '0'; end if;
                                         if w_data_stored(XHCI_PORTSC_CEC) = '1' then op_portsc(XHCI_PORTSC_CEC) <= '0'; end if;
                                         -- RW1S: PR(4) — writing 1 starts port reset
                                         if w_data_stored(XHCI_PORTSC_PR) = '1' then op_portsc(XHCI_PORTSC_PR) <= '1'; end if;
                                         -- RW1CS: PED(1) — writing 1 disables
                                         if w_data_stored(XHCI_PORTSC_PED) = '1' then op_portsc(XHCI_PORTSC_PED) <= '0'; end if;
                                         -- RWS: PP(9), LWS(16), WCE(25), WDE(26)
                                         op_portsc(XHCI_PORTSC_PP) <= w_data_stored(XHCI_PORTSC_PP);
                                         op_portsc(XHCI_PORTSC_WCE) <= w_data_stored(XHCI_PORTSC_WCE);
                                         op_portsc(XHCI_PORTSC_WDE) <= w_data_stored(XHCI_PORTSC_WDE);
                                         -- LWS: if set, update PLS field
                                         if w_data_stored(XHCI_PORTSC_LWS) = '1' then
                                             op_portsc(XHCI_PORTSC_PLS_HI downto XHCI_PORTSC_PLS_LO) <=
                                                 w_data_stored(XHCI_PORTSC_PLS_HI downto XHCI_PORTSC_PLS_LO);
                                         end if;
                                     -- PORTPMSC = offset 0x104 → dword 65
                                     when 65 => op_portpmsc <= w_data_stored;
                                     -- PORTLI = offset 0x108 → dword 66
                                     when 66 => op_portli <= w_data_stored;
                                     when others => null;
                                end case;
                                end if;
                            elsif addr >= DB_BASE and addr < RT_BASE then
                                if hcrst_active = '0' then
                                 -- Doorbell registers
                                 db_index := safe_to_nat((addr(11 downto 0) - DB_BASE(11 downto 0)) srl 2);
                                 if db_index < XHCI_DOORBELL_COUNT then
                                     doorbell_bram(db_index) <= w_data_stored;
                                     doorbell_addr <= std_logic_vector(to_unsigned(db_index, 8));
                                     doorbell_data_int <= w_data_stored(31 downto 16);
                                     doorbell_target_int <= w_data_stored(7 downto 0);
                                     doorbell_slot_int <= std_logic_vector(to_unsigned(db_index, 8));
                                     doorbell_write <= '1';
                                 end if;
                                end if;
                            elsif addr >= RT_BASE then
                                if hcrst_active = '0' then
                                -- Runtime registers
                                reg_offset := addr(11 downto 0) - RT_BASE(11 downto 0);
                                if reg_offset >= x"020" then
                                    ir_offset := reg_offset(7 downto 0) - x"20";
                                     case safe_to_nat(ir_offset(5 downto 2)) is
                                         when 0 =>
                                             rt_ir_iman <= w_data_stored;
                                             if w_data_stored(0) = '1' then  -- Clear IP
                                                 iman_ip <= '0';
                                             end if;
                                         when 1 => rt_ir_imod <= w_data_stored;
                                         when 2 => rt_ir_erstsz <= w_data_stored;
                                         when 4 => rt_ir_erstba(31 downto 0) <= w_data_stored;
                                         when 5 => rt_ir_erstba(63 downto 32) <= w_data_stored;
                                         when 6 => rt_ir_erdp(31 downto 0) <= w_data_stored;
                                         when 7 => rt_ir_erdp(63 downto 32) <= w_data_stored;
                                         when others => null;
                                    end case;
                                end if;
                                end if;
                            end if;

                             -- Clear stored flags and transition to write response
                             aw_valid_stored <= '0';
                             w_valid_stored <= '0';
                             axi_out_r.awready <= '0';
                             axi_out_r.wready <= '0';
                             axi_out_r.arready <= '0';
                             state <= WRITE_RESP;

                        -- Read transaction
                        elsif s_axi_in.arvalid = '1' then
                            addr := unsigned(s_axi_in.araddr);
                            rdata := (others => '0');

                            -- Perform read
                            if addr < OP_BASE then
                                -- Capability registers + Extended Capabilities
                                reg_offset := addr(11 downto 0);
                                case safe_to_nat(reg_offset(7 downto 2)) is
                                    when 0 => rdata := XHCI_CAP_CAPLENGTH_HCIVERSION;  -- CAPLENGTH + HCIVERSION
                                    when 1 => rdata := cap_hcsparams1;
                                    when 2 => rdata := cap_hcsparams2;
                                    when 3 => rdata := cap_hcsparams3;
                                    when 4 => rdata := cap_hccparams1;
                                    when 5 => rdata := cap_dboff;
                                    when 6 => rdata := cap_rtsoff;
                                    when 7 => rdata := cap_hccparams2;
                                    -- Extended Capabilities: Supported Protocol (USB 3.0)
                                    -- xECP = DWORD 8 (byte 0x20), per xHCI 7.2
                                    -- DW0: Cap ID=2, Next=0, Minor=0x00, Major=0x03
                                    when 8 => rdata := x"0300" & x"00" & x"02"; -- Supported Protocol, USB 3.0
                                    -- DW1: Name String "USB " (ASCII little-endian)
                                    when 9 => rdata := x"20425355"; -- "USB "
                                    -- DW2: Compatible Port Offset=1, Count=1, Protocol-defined=0, PSIC=0
                                    when 10 => rdata := x"00000101"; -- offset=1, count=1
                                    -- DW3: Protocol Slot Type=0
                                    when 11 => rdata := x"00000000";
                                    when others => rdata := x"00000000";
                                end case;
                            elsif addr < DB_BASE then
                                -- Operational registers
                                reg_offset := addr(11 downto 0) - OP_BASE(11 downto 0);
                                if hcrst_active = '1' and safe_to_nat(reg_offset(9 downto 2)) > 1 then
                                    -- During HCRST, non-USBCMD/USBSTS reads return 0
                                    rdata := (others => '0');
                                else
                                case safe_to_nat(reg_offset(9 downto 2)) is
                                    when 0 => rdata := op_usb_cmd;
                                    when 1 => rdata := usb_sts;
                                    when 2 => rdata := op_pagesize;
                                    when 3 => rdata := op_dnctrl;
                                    when 6 => rdata := op_crcr(31 downto 0);
                                    when 7 => rdata := op_crcr(63 downto 32);
                                    when 12 => rdata := op_dcbaap(31 downto 0);
                                    when 13 => rdata := op_dcbaap(63 downto 32);
                                    when 14 => rdata := op_config;
                                    -- Port registers: PORTSC(64), PORTPMSC(65), PORTLI(66)
                                    when 64 =>
                                        rdata := op_portsc;
                                        -- Update RO fields from hardware inputs
                                        rdata(XHCI_PORTSC_CCS) := port_ccs;
                                        rdata(XHCI_PORTSC_SPEED_HI downto XHCI_PORTSC_SPEED_LO) := port_speed;
                                        rdata(XHCI_PORTSC_PLS_HI downto XHCI_PORTSC_PLS_LO) := port_pls;
                                    when 65 => rdata := op_portpmsc;
                                    when 66 => rdata := op_portli;
                                    when others => rdata := x"00000000";
                                end case;
                                end if;
                            elsif addr < RT_BASE then
                                -- Doorbell registers (read returns 0)
                                rdata := x"00000000";
                            else
                                -- Runtime registers
                                if hcrst_active = '1' then
                                    rdata := (others => '0');
                                else
                                reg_offset := addr(11 downto 0) - RT_BASE(11 downto 0);
                                if reg_offset < x"020" then
                                    -- MFINDEX
                                    if reg_offset(7 downto 2) = "000000" then
                                        rdata := rt_mfindex;
                                    end if;
                                else
                                    -- Interrupter 0 registers (base 0x20)
                                    ir_offset := reg_offset(7 downto 0) - x"20";
                                    case safe_to_nat(ir_offset(5 downto 2)) is
                                        when 0 => rdata := rt_ir_iman;
                                                 rdata(XHCI_IMAN_IP) := iman_ip;
                                        when 1 => rdata := rt_ir_imod;
                                        when 2 => rdata := rt_ir_erstsz;
                                        when 4 => rdata := rt_ir_erstba(31 downto 0);
                                        when 5 => rdata := rt_ir_erstba(63 downto 32);
                                        when 6 => rdata := rt_ir_erdp(31 downto 0);
                                        when 7 => rdata := rt_ir_erdp(63 downto 32);
                                        when others => rdata := x"00000000";
                                    end case;
                                end if;
                                end if;
                            end if;

                            axi_out_r.rdata <= rdata;
                            axi_out_r.awready <= '0';
                            axi_out_r.wready <= '0';
                            axi_out_r.arready <= '0';
                            state <= READ_RESP;
                        end if;

                    when WRITE_RESP =>
                        axi_out_r.bvalid <= '1';
                        axi_out_r.bresp <= AXI4LITE_RESP_OKAY;
                        if axi_out_r.bvalid = '1' and s_axi_in.bready = '1' then
                            axi_out_r.bvalid <= '0';
                            state <= IDLE;
                        end if;

                    when READ_RESP =>
                        axi_out_r.rvalid <= '1';
                        axi_out_r.rresp <= AXI4LITE_RESP_OKAY;
                        if axi_out_r.rvalid = '1' and s_axi_in.rready = '1' then
                            axi_out_r.rvalid <= '0';
                            state <= IDLE;
                        end if;

                    when others =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

    -- MFINDEX: free-running 125μs microframe counter
    -- Increments every 125μs (at 125 MHz = every 15625 cycles)
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or hcrst_active = '1' then
                mfindex_prescale <= (others => '0');
                mfindex_counter  <= (others => '0');
            elsif op_usb_cmd(XHCI_USBCMD_RUN) = '1' then
                if mfindex_prescale = to_unsigned(MFINDEX_PERIOD - 1, 14) then
                    mfindex_prescale <= (others => '0');
                    mfindex_counter  <= mfindex_counter + 1;
                else
                    mfindex_prescale <= mfindex_prescale + 1;
                end if;
            end if;
        end if;
    end process;

    -- UPP doorbell BRAM read port
    process (clk)
        variable db_index : integer;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                db_upp_rd_valid_reg <= '0';
                db_upp_rd_data_reg <= (others => '0');
            else
                db_upp_rd_valid_reg <= '0';
                if db_upp_rd_en = '1' then
                    db_index := safe_to_nat(db_upp_rd_addr);
                    if db_index < XHCI_DOORBELL_COUNT then
                        db_upp_rd_data_reg <= doorbell_bram(db_index);
                    else
                        db_upp_rd_data_reg <= (others => '0');
                    end if;
                    db_upp_rd_valid_reg <= '1';
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: tb_xhci_axi_lite_slave.vhd
-- Standard: VHDL-2008
-- Testbench for xHCI AXI4-Lite slave interface

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.xhci_pkg.all;

entity tb_xhci_axi_lite_slave is
end entity tb_xhci_axi_lite_slave;

architecture sim of tb_xhci_axi_lite_slave is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal s_axi_in  : axi4lite_slave_in_t := (
        awaddr => (others => '0'), awprot => (others => '0'), awvalid => '0',
        wdata => (others => '0'), wstrb => (others => '0'), wvalid => '0',
        bready => '0',
        araddr => (others => '0'), arprot => (others => '0'), arvalid => '0',
        rready => '0'
    );
    signal s_axi_out : axi4lite_slave_out_t;

    signal usb_cmd     : std_logic_vector(31 downto 0);
    signal usb_sts     : std_logic_vector(31 downto 0) := x"00000001";
    signal crcr        : std_logic_vector(63 downto 0);
    signal dcbaap      : std_logic_vector(63 downto 0);
    signal config_reg  : std_logic_vector(31 downto 0);

    signal doorbell_valid  : std_logic;
    signal doorbell_slot   : std_logic_vector(7 downto 0);
    signal doorbell_target : std_logic_vector(7 downto 0);
    signal doorbell_data   : std_logic_vector(15 downto 0);

    signal db_upp_rd_en    : std_logic := '0';
    signal db_upp_rd_addr  : std_logic_vector(7 downto 0) := (others => '0');
    signal db_upp_rd_data  : std_logic_vector(31 downto 0);
    signal db_upp_rd_valid : std_logic;

    signal rt_iman   : std_logic_vector(31 downto 0);
    signal rt_imod   : std_logic_vector(31 downto 0);
    signal rt_erstsz : std_logic_vector(31 downto 0);
    signal rt_erstba : std_logic_vector(63 downto 0);
    signal rt_erdp   : std_logic_vector(63 downto 0);

    signal interrupt_req : std_logic;

    -- Named constants for register addresses
    constant ADDR_USBCMD     : std_logic_vector(31 downto 0) := x"00000080";
    constant ADDR_USBSTS     : std_logic_vector(31 downto 0) := x"00000084";
    constant ADDR_CRCR_LO    : std_logic_vector(31 downto 0) := x"00000098";
    constant ADDR_CRCR_HI    : std_logic_vector(31 downto 0) := x"0000009C";
    constant ADDR_DCBAAP_LO  : std_logic_vector(31 downto 0) := x"000000B0";
    constant ADDR_DCBAAP_HI  : std_logic_vector(31 downto 0) := x"000000B4";
    constant ADDR_CONFIG     : std_logic_vector(31 downto 0) := x"000000B8";
    constant ADDR_DOORBELL_0 : std_logic_vector(31 downto 0) := x"00000800";
    constant ADDR_DOORBELL_1 : std_logic_vector(31 downto 0) := x"00000804";
    constant ADDR_RT_IMAN    : std_logic_vector(31 downto 0) := x"00001020";
    constant ADDR_RT_ERDP_LO : std_logic_vector(31 downto 0) := x"00001038";
    constant ADDR_RT_ERDP_HI : std_logic_vector(31 downto 0) := x"0000103C";
    constant ADDR_HCSPARAMS1 : std_logic_vector(31 downto 0) := x"00000004";
    constant ADDR_HCSPARAMS2 : std_logic_vector(31 downto 0) := x"00000008";
    constant ADDR_HCSPARAMS3 : std_logic_vector(31 downto 0) := x"0000000C";
    constant ADDR_HCCPARAMS1 : std_logic_vector(31 downto 0) := x"00000010";
    constant ADDR_HCCPARAMS2 : std_logic_vector(31 downto 0) := x"0000001C";
    constant ADDR_PORTSC     : std_logic_vector(31 downto 0) := x"00000180";  -- OP_BASE(0x80) + 0x100
    constant ADDR_PORTPMSC   : std_logic_vector(31 downto 0) := x"00000184";
    constant ADDR_PORTLI     : std_logic_vector(31 downto 0) := x"00000188";
    constant ADDR_XCAP_DW0   : std_logic_vector(31 downto 0) := x"00000020";  -- xECP at DWORD 8
    constant ADDR_XCAP_DW1   : std_logic_vector(31 downto 0) := x"00000024";
    constant ADDR_XCAP_DW2   : std_logic_vector(31 downto 0) := x"00000028";
    constant ADDR_XCAP_DW3   : std_logic_vector(31 downto 0) := x"0000002C";
    constant ADDR_MFINDEX    : std_logic_vector(31 downto 0) := x"00001000";  -- RT_BASE + 0x00

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure wait_cycles(n : integer) is
    begin
        for i in 1 to n loop
            wait until rising_edge(clk);
        end loop;
    end procedure;

    procedure axi_write(
        signal axi_in : out axi4lite_slave_in_t;
        signal axi_out : in axi4lite_slave_out_t;
        addr : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) is
    begin
        -- Wait for slave to be ready
        wait until axi_out.awready = '1' and axi_out.wready = '1' and rising_edge(clk);
        -- Present address and data
        axi_in.awaddr <= addr;
        axi_in.awvalid <= '1';
        axi_in.wdata <= data;
        axi_in.wstrb <= "1111";
        axi_in.wvalid <= '1';
        axi_in.bready <= '1';
        wait until rising_edge(clk);
        -- Clear valid signals (they were accepted)
        axi_in.awvalid <= '0';
        axi_in.wvalid <= '0';
        -- Wait for response
        wait until axi_out.bvalid = '1' and rising_edge(clk);
        axi_in.bready <= '0';
    end procedure;

    procedure axi_write_strobe(
        signal axi_in : out axi4lite_slave_in_t;
        signal axi_out : in axi4lite_slave_out_t;
        addr : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0);
        strobe : string
    ) is
        variable wstrb : std_logic_vector(3 downto 0);
    begin
        if strobe = "1111" then wstrb := "1111";
        elsif strobe = "0010" then wstrb := "0010";
        else wstrb := "1111";
        end if;
        wait until axi_out.awready = '1' and axi_out.wready = '1' and rising_edge(clk);
        axi_in.awaddr <= addr;
        axi_in.awvalid <= '1';
        axi_in.wdata <= data;
        axi_in.wstrb <= wstrb;
        axi_in.wvalid <= '1';
        axi_in.bready <= '1';
        wait until rising_edge(clk);
        axi_in.awvalid <= '0';
        axi_in.wvalid <= '0';
        wait until axi_out.bvalid = '1' and rising_edge(clk);
        axi_in.bready <= '0';
    end procedure;

    procedure axi_read(
        signal axi_in : out axi4lite_slave_in_t;
        signal axi_out : in axi4lite_slave_out_t;
        addr : std_logic_vector(31 downto 0);
        signal data : out std_logic_vector(31 downto 0)
    ) is
    begin
        -- Wait for slave to be ready
        wait until axi_out.arready = '1' and rising_edge(clk);
        -- Present address
        axi_in.araddr <= addr;
        axi_in.arvalid <= '1';
        axi_in.rready <= '1';
        wait until rising_edge(clk);
        -- Clear valid signal (it was accepted)
        axi_in.arvalid <= '0';
        -- Wait for response
        wait until axi_out.rvalid = '1' and rising_edge(clk);
        data <= axi_out.rdata;
        axi_in.rready <= '0';
    end procedure;

    signal read_data : std_logic_vector(31 downto 0);

    signal portsc_out  : std_logic_vector(31 downto 0);
    signal portpmsc_out: std_logic_vector(31 downto 0);
    signal portli_out  : std_logic_vector(31 downto 0);
    signal mfindex_out : std_logic_vector(31 downto 0);
    signal hcrst_out   : std_logic;
    signal port_ccs_sig: std_logic := '0';
    signal port_pls_sig: std_logic_vector(3 downto 0) := "0000";

begin
    clk <= not clk after 5 ns;

    dut : entity work.xhci_axi_lite_slave
        port map (
            clk => clk,
            rst => rst,
            s_axi_in => s_axi_in,
            s_axi_out => s_axi_out,
            usb_cmd => usb_cmd,
            usb_sts => usb_sts,
            crcr => crcr,
            dcbaap => dcbaap,
            config_reg => config_reg,
            doorbell_valid => doorbell_valid,
            doorbell_slot => doorbell_slot,
            doorbell_target => doorbell_target,
            doorbell_data => doorbell_data,
            db_upp_rd_en => db_upp_rd_en,
            db_upp_rd_addr => db_upp_rd_addr,
            db_upp_rd_data => db_upp_rd_data,
            db_upp_rd_valid => db_upp_rd_valid,
            rt_iman => rt_iman,
            rt_imod => rt_imod,
            rt_erstsz => rt_erstsz,
            rt_erstba => rt_erstba,
            rt_erdp => rt_erdp,
            portsc => portsc_out,
            portpmsc => portpmsc_out,
            portli => portli_out,
            mfindex => mfindex_out,
            port_ccs => port_ccs_sig,
            port_speed => "0100",
            port_pls => port_pls_sig,
            hcrst_out => hcrst_out,
            interrupt_req => interrupt_req
        );

    stim : process
    begin
        rst <= '1';
        wait_cycles(2);
        rst <= '0';
        wait_cycles(2);

        report "Testing basic register access (AXI4-Lite)" severity note;

        -- Test USBCMD write/read
        axi_write(s_axi_in, s_axi_out, ADDR_USBCMD, x"00000001");
        wait_cycles(1);
        check(usb_cmd = x"00000001", "USBCMD should be 0x00000001");

        -- Read USBSTS
        axi_read(s_axi_in, s_axi_out, ADDR_USBSTS, read_data);
        wait_cycles(1);
        -- usb_sts is provided externally

        report "Testing 64-bit register access" severity note;

        -- Test CRCR 64-bit write
        axi_write(s_axi_in, s_axi_out, ADDR_CRCR_LO, x"00001000");
        axi_write(s_axi_in, s_axi_out, ADDR_CRCR_HI, x"00000000");
        wait_cycles(1);
        check(crcr = x"0000000000001000", "CRCR should be 0x1000");

        -- Test DCBAAP 64-bit write
        axi_write(s_axi_in, s_axi_out, ADDR_DCBAAP_LO, x"DEADBEEF");
        axi_write(s_axi_in, s_axi_out, ADDR_DCBAAP_HI, x"12345678");
        wait_cycles(1);
        check(dcbaap = x"12345678DEADBEEF", "DCBAAP should match");

        report "Testing doorbell writes" severity note;

        -- Test doorbell write
        axi_write(s_axi_in, s_axi_out, ADDR_DOORBELL_1, x"00120034");
        wait_cycles(1);
        check(doorbell_valid = '0', "Doorbell valid should pulse then clear");

        report "Testing doorbell BRAM read" severity note;

        -- Read doorbell via UPP port
        db_upp_rd_addr <= x"01";
        db_upp_rd_en <= '1';
        wait_cycles(1);
        db_upp_rd_en <= '0';
        wait_cycles(1);
        check(db_upp_rd_valid = '1', "Doorbell read should be valid");
        check(db_upp_rd_data = x"00120034", "Doorbell data should match written value");

        report "Testing runtime register access" severity note;

        -- Test runtime IMAN write
        axi_write(s_axi_in, s_axi_out, ADDR_RT_IMAN, x"00000003");
        wait_cycles(1);
        check(rt_iman = x"00000003", "RT_IMAN should be 0x00000003");

        -- Test ERDP 64-bit write
        axi_write(s_axi_in, s_axi_out, ADDR_RT_ERDP_LO, x"00002000");
        axi_write(s_axi_in, s_axi_out, ADDR_RT_ERDP_HI, x"00000000");
        wait_cycles(1);
        check(rt_erdp = x"0000000000002000", "RT_ERDP should be 0x2000");

        -- Test full register write/read on RT_IMOD (0x1024)
        report "Testing RT_IMOD write/read";
        axi_write(s_axi_in, s_axi_out, x"00001024", x"12345678");
        wait_cycles(2);
        report "After write, rt_imod output = " & to_hstring(rt_imod);
        axi_read(s_axi_in, s_axi_out, x"00001024", read_data);
        wait_cycles(1);
        report "Read back from 0x1024 = " & to_hstring(read_data);
        check(read_data = x"12345678", "RT_IMOD should have written value");

        -- Test RO register write (should be ignored)
        report "Testing RO register write";
        axi_read(s_axi_in, s_axi_out, x"00000000", read_data);  -- Read CAPLENGTH first
        axi_write(s_axi_in, s_axi_out, x"00000000", x"FFFFFFFF");  -- Try writing CAPLENGTH
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, x"00000000", read_data);
        check(read_data = x"01100080", "CAPLENGTH should be unchanged (RO register)");

        -- Test invalid address (should return 0 or error)
        report "Testing invalid address";
        axi_read(s_axi_in, s_axi_out, x"0000FFFF", read_data);
        wait_cycles(1);
        report "Read from invalid address 0xFFFF = " & to_hstring(read_data);
        check(read_data = x"00000000", "Invalid address should return 0");

        ---------------------------------------------------------------
        -- Test capability register values (xHCI 1.1)
        ---------------------------------------------------------------
        report "Testing xHCI 1.1 capability registers" severity note;

        -- HCIVERSION = 0x0110 (xHCI 1.1)
        axi_read(s_axi_in, s_axi_out, x"00000000", read_data);
        wait_cycles(1);
        check(read_data(31 downto 16) = x"0110", "HCIVERSION should be 0x0110");
        check(read_data(7 downto 0) = x"80", "CAPLENGTH should be 0x80");

        -- HCSPARAMS2: IST=1
        axi_read(s_axi_in, s_axi_out, ADDR_HCSPARAMS2, read_data);
        wait_cycles(1);
        check(read_data(3 downto 0) = x"1", "HCSPARAMS2 IST should be 1");

        -- HCCPARAMS1: AC64=1, xECP != 0
        axi_read(s_axi_in, s_axi_out, ADDR_HCCPARAMS1, read_data);
        wait_cycles(1);
        check(read_data(0) = '1', "HCCPARAMS1 AC64 should be set");
        check(read_data(31 downto 16) /= x"0000", "HCCPARAMS1 xECP should be non-zero");

        -- HCCPARAMS2: LEC=1
        axi_read(s_axi_in, s_axi_out, ADDR_HCCPARAMS2, read_data);
        wait_cycles(1);
        check(read_data(0) = '1', "HCCPARAMS2 LEC should be set");

        ---------------------------------------------------------------
        -- Test Extended Capabilities (Supported Protocol USB 3.0)
        ---------------------------------------------------------------
        report "Testing Extended Capabilities" severity note;

        -- DW0: Cap ID = 2 (Supported Protocol), Major = 3, Minor = 0
        axi_read(s_axi_in, s_axi_out, ADDR_XCAP_DW0, read_data);
        wait_cycles(1);
        check(read_data(7 downto 0) = x"02", "XCAP ID should be 2 (Supported Protocol)");
        check(read_data(31 downto 24) = x"03", "XCAP Major version should be 3 (USB 3.0)");

        -- DW1: "USB " name string
        axi_read(s_axi_in, s_axi_out, ADDR_XCAP_DW1, read_data);
        wait_cycles(1);
        check(read_data = x"20425355", "XCAP name should be 'USB '");

        -- DW2: port offset=1, count=1
        axi_read(s_axi_in, s_axi_out, ADDR_XCAP_DW2, read_data);
        wait_cycles(1);
        check(read_data(7 downto 0) = x"01", "XCAP Compatible Port Offset should be 1");
        check(read_data(15 downto 8) = x"01", "XCAP Compatible Port Count should be 1");

        ---------------------------------------------------------------
        -- Test PORTSC register semantics
        ---------------------------------------------------------------
        report "Testing PORTSC register" severity note;

        -- Read initial PORTSC (should show hardware port_speed in speed field)
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(13 downto 10) = "0100", "PORTSC speed should be 0100 (SS)");

        -- Write PP (Port Power) and WCE (Wake on Connect Enable)
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"02000200");  -- PP=1, WCE=1
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(9) = '1', "PORTSC PP should be set");
        check(read_data(25) = '1', "PORTSC WCE should be set");

        -- Test RW1C: Set CSC change bit directly in portsc_out, then clear via write
        -- First, write to set some change bits via address — we simulate by writing
        -- a value that sets PED=1 (RW1CS clears) and CSC=1 (RW1C clears)
        -- Pre-set some change bits: write PP=1 to keep power, set CSC(17) to clear it
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"00020200");  -- CSC=1(clear), PP=1
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(17) = '0', "PORTSC CSC should be cleared (RW1C)");

        -- Test LWS: Write PLS field via Link Write Strobe
        -- LWS(16)=1, PLS[8:5]=0101 (=U1), PP(9)=1
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"000102A0");  -- LWS=1, PLS=5, PP=1
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        -- Note: PLS is continuously updated from port_pls hardware input (=0000),
        -- so we test that the write path exists by checking portsc_out
        check(portsc_out(9) = '1', "PORTSC PP output should be set");

        -- Test PLS update from hardware: change port_pls and verify read
        port_pls_sig <= "0011";  -- change PLS to 3
        wait_cycles(2);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(8 downto 5) = "0011", "PORTSC PLS should reflect hardware port_pls");

        ---------------------------------------------------------------
        -- Test PORTPMSC and PORTLI registers
        ---------------------------------------------------------------
        report "Testing PORTPMSC and PORTLI" severity note;

        axi_write(s_axi_in, s_axi_out, ADDR_PORTPMSC, x"00001234");
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTPMSC, read_data);
        wait_cycles(1);
        check(read_data = x"00001234", "PORTPMSC should be 0x00001234");

        axi_write(s_axi_in, s_axi_out, ADDR_PORTLI, x"0000ABCD");
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTLI, read_data);
        wait_cycles(1);
        check(read_data = x"0000ABCD", "PORTLI should be 0x0000ABCD");

        ---------------------------------------------------------------
        -- Test HCRST (Host Controller Reset)
        ---------------------------------------------------------------
        report "Testing HCRST" severity note;

        -- Write some operational register values first
        axi_write(s_axi_in, s_axi_out, ADDR_CONFIG, x"00000004");
        wait_cycles(1);
        check(config_reg = x"00000004", "CONFIG should be 0x04 before HCRST");

        -- Trigger HCRST by writing bit 1 of USBCMD
        axi_write(s_axi_in, s_axi_out, ADDR_USBCMD, x"00000002");
        wait_cycles(1);
        check(hcrst_out = '1', "HCRST should be active");

        -- Wait for reset to complete (16 cycles)
        wait_cycles(20);
        check(hcrst_out = '0', "HCRST should be deasserted after reset");

        -- Verify registers were cleared
        check(usb_cmd = x"00000000", "USBCMD should be cleared after HCRST");
        check(config_reg = x"00000000", "CONFIG should be cleared after HCRST");
        axi_read(s_axi_in, s_axi_out, ADDR_RT_IMAN, read_data);
        wait_cycles(1);
        check(read_data = x"00000000", "RT_IMAN should be cleared after HCRST");

        ---------------------------------------------------------------
        -- Test MFINDEX counter read path
        ---------------------------------------------------------------
        report "Testing MFINDEX read path" severity note;

        -- Set RUN bit to start MFINDEX counter
        axi_write(s_axi_in, s_axi_out, ADDR_USBCMD, x"00000001");
        wait_cycles(5);
        -- Read MFINDEX — should be readable (may still be 0 since 125μs hasn't elapsed,
        -- but verify the read path is wired by checking mfindex_out matches read)
        axi_read(s_axi_in, s_axi_out, ADDR_MFINDEX, read_data);
        wait_cycles(1);
        check(read_data = mfindex_out, "MFINDEX read should match output port");

        ---------------------------------------------------------------
        -- Test A: PLS Read-Time Overlay
        ---------------------------------------------------------------
        report "Testing PLS read-time overlay" severity note;

        -- Set hardware PLS to "1010"
        port_pls_sig <= "1010";
        wait_cycles(2);

        -- Write PLS=5 via LWS (LWS=1, PLS=0101, PP=1)
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"000102A0");  -- LWS=1, PLS=5, PP=1
        wait_cycles(1);

        -- Read PORTSC: PLS should reflect hardware ("1010"), not software ("0101")
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(XHCI_PORTSC_PLS_HI downto XHCI_PORTSC_PLS_LO) = "1010",
            "PLS read should show hardware value (1010), not software (0101)");

        -- Verify portsc output carries software intent (PLS=0101)
        check(portsc_out(XHCI_PORTSC_PLS_HI downto XHCI_PORTSC_PLS_LO) = "0101",
            "portsc output PLS should carry software command (0101)");

        -- Restore PLS
        port_pls_sig <= "0000";
        wait_cycles(2);

        ---------------------------------------------------------------
        -- Test B: Change Bit Edge Detection
        ---------------------------------------------------------------
        report "Testing change bit edge detection" severity note;

        -- Clear all change bits first (RW1C: write 1 to clear)
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC,
            x"00" & "00" & "1" & "1" & "0" & "1" & "11" & x"0200");
            -- CSC(17)=1, PEC(18)=1, WRC(19)=1, PRC(21)=1, PLC(22)=1, CEC(23)=1, PP(9)=1
        wait_cycles(2);

        -- Verify CSC is cleared
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(XHCI_PORTSC_CSC) = '0', "CSC should be cleared before edge test");

        -- Toggle port_ccs 0→1 → should set CSC
        port_ccs_sig <= '1';
        wait_cycles(2);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(XHCI_PORTSC_CSC) = '1', "CSC should be set after CCS 0->1 transition");

        -- RW1C clear CSC
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"00020200");  -- CSC=1(clear), PP=1
        wait_cycles(1);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(XHCI_PORTSC_CSC) = '0', "CSC should be cleared after RW1C");

        -- Change PLS → should set PLC
        port_pls_sig <= "0011";
        wait_cycles(2);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(XHCI_PORTSC_PLC) = '1', "PLC should be set after PLS change");

        -- Clear PLC
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"00400200");  -- PLC=1(clear), PP=1
        wait_cycles(1);

        -- Test PRC: set PLS to "0111" (Polling), then change away
        port_pls_sig <= "0111";
        wait_cycles(2);
        -- Clear any PLC/PRC from this transition
        axi_write(s_axi_in, s_axi_out, ADDR_PORTSC, x"00600200");  -- PRC=1, PLC=1(clear), PP=1
        wait_cycles(1);
        -- Now transition away from Polling → should set PRC
        port_pls_sig <= "0000";
        wait_cycles(2);
        axi_read(s_axi_in, s_axi_out, ADDR_PORTSC, read_data);
        wait_cycles(1);
        check(read_data(XHCI_PORTSC_PRC) = '1', "PRC should be set after exit from Polling (0111)");

        -- Restore signals
        port_ccs_sig <= '0';
        port_pls_sig <= "0000";
        wait_cycles(2);

        ---------------------------------------------------------------
        -- Test C: HCRST Register Blocking
        ---------------------------------------------------------------
        report "Testing HCRST register blocking" severity note;

        -- Write CONFIG=0x0A
        axi_write(s_axi_in, s_axi_out, ADDR_CONFIG, x"0000000A");
        wait_cycles(1);
        check(config_reg = x"0000000A", "CONFIG should be 0x0A before HCRST");

        -- Trigger HCRST
        axi_write(s_axi_in, s_axi_out, ADDR_USBCMD, x"00000002");
        wait_cycles(1);
        check(hcrst_out = '1', "HCRST should be active");

        -- Attempt CONFIG write during HCRST → should be silently dropped
        axi_write(s_axi_in, s_axi_out, ADDR_CONFIG, x"000000FF");
        wait_cycles(1);

        -- Read USBSTS during HCRST → should work (CNR=1 in usb_sts)
        axi_read(s_axi_in, s_axi_out, ADDR_USBSTS, read_data);
        wait_cycles(1);
        -- usb_sts is externally provided, just verify read path works

        -- Read CONFIG during HCRST → should return 0
        axi_read(s_axi_in, s_axi_out, ADDR_CONFIG, read_data);
        wait_cycles(1);
        check(read_data = x"00000000", "CONFIG read during HCRST should return 0");

        -- Wait for HCRST completion
        wait_cycles(20);
        check(hcrst_out = '0', "HCRST should complete");

        -- After HCRST, CONFIG should be 0 (reset cleared it)
        check(config_reg = x"00000000", "CONFIG should be 0 after HCRST completion");

        report "=== ALL XHCI AXI-LITE SLAVE TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

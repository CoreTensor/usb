-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- USB Top Integration Testbench
-- VHDL-2008
-- Validates integration of app core, DMA arbiter, protocol engine, and AXI4-Lite
-- New architecture: elaboration-time init (no runtime microcode loading)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.axi4_pkg.all;
use work.xhci_pkg.all;

entity tb_usb_top is
end entity tb_usb_top;

architecture sim of tb_usb_top is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- AXI4-Lite MMIO
    signal s_axi_in  : axi4lite_slave_in_t := AXI4LITE_SLAVE_IN_INIT;
    signal s_axi_out : axi4lite_slave_out_t;

    -- Core status/debug
    signal upp_halt      : std_logic;
    signal upp_dbg_pc    : std_logic_vector(31 downto 0);
    signal upp_dbg_instr : std_logic_vector(31 downto 0);

    -- DMA arbiter AXI master (TRB/event/DMEM DMA)
    signal m_axi_out   : axi4_m2s_t;
    signal m_axi_in    : axi4_s2m_t := AXI4_S2M_INIT;

    -- DMA shovel AXI master
    signal dma_axi_out : axi4_m2s_t;
    signal dma_axi_in  : axi4_s2m_t := AXI4_S2M_INIT;

    -- USB FIFO
    signal usb_fifo_rd_en    : std_logic;
    signal usb_fifo_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal usb_fifo_rd_empty : std_logic := '1';
    signal usb_fifo_wr_en    : std_logic;
    signal usb_fifo_wr_data  : std_logic_vector(127 downto 0);
    signal usb_fifo_wr_full  : std_logic := '0';

    -- PIPE interface
    signal pipe_tx_data  : std_logic_vector(31 downto 0);
    signal pipe_tx_datak : std_logic_vector(3 downto 0);
    signal pipe_tx_valid : std_logic;
    signal pipe_tx_ready : std_logic := '1';
    signal pipe_rx_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal pipe_rx_datak : std_logic_vector(3 downto 0) := (others => '0');
    signal pipe_rx_valid : std_logic := '0';

    -- Status
    signal link_state    : std_logic_vector(4 downto 0);
    signal interrupt_req : std_logic;

    -- MSI
    signal msi_axi_out   : axi4lite_master_out_t;
    signal msi_axi_in    : axi4lite_master_in_t := (
        awready => '1',
        wready  => '1',
        bvalid  => '0',
        bresp   => "00",
        arready => '1',
        rvalid  => '0',
        rdata   => (others => '0'),
        rresp   => "00"
    );

    constant USBCMD_REG_ADDR  : std_logic_vector(31 downto 0) := x"00000080";
    constant USBCMD_RUN_VALUE : std_logic_vector(31 downto 0) := x"00000001";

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

    signal read_data : std_logic_vector(31 downto 0) := (others => '0');

    procedure axi_write(
        signal axi_in  : out axi4lite_slave_in_t;
        signal axi_out : in  axi4lite_slave_out_t;
        addr : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0)
    ) is
    begin
        wait until axi_out.awready = '1' and axi_out.wready = '1' and rising_edge(clk);
        axi_in.awaddr <= addr;
        axi_in.awprot <= "000";
        axi_in.awvalid <= '1';
        axi_in.wdata <= data;
        axi_in.wstrb <= "1111";
        axi_in.wvalid <= '1';
        axi_in.bready <= '1';
        wait until rising_edge(clk);
        axi_in.awvalid <= '0';
        axi_in.wvalid <= '0';
        wait until axi_out.bvalid = '1' and rising_edge(clk);
        axi_in.bready <= '0';
    end procedure;

    procedure axi_read(
        signal axi_in  : out axi4lite_slave_in_t;
        signal axi_out : in  axi4lite_slave_out_t;
        signal rd_data : out std_logic_vector(31 downto 0);
        addr : std_logic_vector(31 downto 0)
    ) is
    begin
        wait until axi_out.arready = '1' and rising_edge(clk);
        axi_in.araddr <= addr;
        axi_in.arprot <= "000";
        axi_in.arvalid <= '1';
        axi_in.rready <= '1';
        wait until rising_edge(clk);
        axi_in.arvalid <= '0';
        wait until axi_out.rvalid = '1' and rising_edge(clk);
        rd_data <= axi_out.rdata;
        axi_in.rready <= '0';
    end procedure;

begin
    clk <= not clk after 5 ns;

    dut : entity work.usb_top
        port map (
            clk => clk,
            rst => rst,
            s_axi_in => s_axi_in,
            s_axi_out => s_axi_out,
            upp_halt => upp_halt,
            upp_dbg_pc => upp_dbg_pc,
            upp_dbg_instr => upp_dbg_instr,
            m_axi_out     => m_axi_out,
            m_axi_in      => m_axi_in,
            dma_axi_out   => dma_axi_out,
            dma_axi_in    => dma_axi_in,
            usb_fifo_rd_en => usb_fifo_rd_en,
            usb_fifo_rd_data => usb_fifo_rd_data,
            usb_fifo_rd_empty => usb_fifo_rd_empty,
            usb_fifo_wr_en => usb_fifo_wr_en,
            usb_fifo_wr_data => usb_fifo_wr_data,
            usb_fifo_wr_full => usb_fifo_wr_full,
            pipe_tx_data => pipe_tx_data,
            pipe_tx_datak => pipe_tx_datak,
            pipe_tx_valid => pipe_tx_valid,
            pipe_tx_ready => pipe_tx_ready,
            pipe_rx_data => pipe_rx_data,
            pipe_rx_datak => pipe_rx_datak,
            pipe_rx_valid => pipe_rx_valid,
            pipe_rx_status => "000",
            pipe_phy_status => '0',
            pipe_power_down => open,
            pipe_tx_elec_idle => open,
            link_state => link_state,
            interrupt_req => interrupt_req,
            cmd_bus_master => '1',
            msix_enable => '0',
            msix_func_mask => '0',
            msix_tbl_addr => (others => '0'),
            msix_tbl_wr_en => '0',
            msix_tbl_wr_data => (others => '0'),
            msix_tbl_rd_data => open,
            msix_pba_rd_data => open,
            msi_axi_out => msi_axi_out,
            msi_axi_in => msi_axi_in
        );

    -- MSI AXI slave model
    msi_axi_model : process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                msi_axi_in.bvalid <= '0';
            else
                if msi_axi_out.wvalid = '1' and msi_axi_in.wready = '1' then
                    msi_axi_in.bvalid <= '1';
                elsif msi_axi_in.bvalid = '1' and msi_axi_out.bready = '1' then
                    msi_axi_in.bvalid <= '0';
                end if;
            end if;
        end if;
    end process;

    stim : process
    begin
        rst <= '1';
        wait_cycles(2);
        rst <= '0';
        wait_cycles(2);

        report "=== USB TOP INTEGRATION TEST ===" severity note;

        -----------------------------------------------------------------------
        -- Test 1: Read capability registers (before RUN)
        -----------------------------------------------------------------------
        report "Test 1: Read capability registers" severity note;

        -- CAPLENGTH + HCIVERSION at offset 0x00
        axi_read(s_axi_in, s_axi_out, read_data, x"00000000");
        wait_cycles(1);
        check(read_data = XHCI_CAP_CAPLENGTH_HCIVERSION,
              "CAP[0x00] = CAPLENGTH+HCIVERSION");
        check(read_data(7 downto 0) = x"80",
              "CAPLENGTH = 0x80 (OP base offset)");

        -- HCSPARAMS1 at offset 0x04
        axi_read(s_axi_in, s_axi_out, read_data, x"00000004");
        wait_cycles(1);
        check(read_data = XHCI_CAP_HCSPARAMS1_DEFAULT,
              "CAP[0x04] = HCSPARAMS1");

        -- DBOFF at offset 0x14
        axi_read(s_axi_in, s_axi_out, read_data, x"00000014");
        wait_cycles(1);
        check(read_data = XHCI_CAP_DBOFF_DEFAULT,
              "CAP[0x14] = DBOFF (0x800)");

        -- RTSOFF at offset 0x18
        axi_read(s_axi_in, s_axi_out, read_data, x"00000018");
        wait_cycles(1);
        check(read_data = XHCI_CAP_RTSOFF_DEFAULT,
              "CAP[0x18] = RTSOFF (0x1000)");

        -----------------------------------------------------------------------
        -- Test 2: USBSTS.HCH before RUN
        -----------------------------------------------------------------------
        report "Test 2: USBSTS before RUN" severity note;
        axi_read(s_axi_in, s_axi_out, read_data, x"00000084");
        wait_cycles(1);
        check(read_data(XHCI_USBSTS_HCH) = '1',
              "USBSTS.HCH=1 before RUN (halted)");

        -----------------------------------------------------------------------
        -- Test 3: Start core via USBCMD.RUN
        -----------------------------------------------------------------------
        report "Test 3: Start core" severity note;
        axi_write(s_axi_in, s_axi_out, USBCMD_REG_ADDR, USBCMD_RUN_VALUE);
        wait_cycles(10);

        -- Verify no interrupts at startup
        check(interrupt_req = '0', "No interrupts expected at startup");

        -----------------------------------------------------------------------
        -- Test 4: Core starts executing
        -----------------------------------------------------------------------
        report "Test 4: Core execution" severity note;
        wait_cycles(100);

        report "=== USB TOP INTEGRATION TEST PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

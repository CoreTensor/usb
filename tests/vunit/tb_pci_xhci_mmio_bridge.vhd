-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: tb_pci_xhci_mmio_bridge.vhd
-- Standard: VHDL-2008
-- Testbench for PCIe BAR0 to AXI4-Lite bridge

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.pci_xhci_pkg.all;

entity tb_pci_xhci_mmio_bridge is
end entity tb_pci_xhci_mmio_bridge;

architecture sim of tb_pci_xhci_mmio_bridge is
    signal clk : std_logic := '0';
    signal rst : std_logic := '0';

    signal mmio_valid : std_logic := '0';
    signal mmio_write : std_logic := '0';
    signal mmio_addr  : std_logic_vector(31 downto 0) := (others => '0');
    signal mmio_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal mmio_wstrb : std_logic_vector(3 downto 0) := (others => '0');
    signal mmio_rdata : std_logic_vector(31 downto 0);
    signal mmio_ready : std_logic;

    signal bar0_base  : std_logic_vector(31 downto 0) := x"81000000";

    signal m_axi_out  : axi4lite_master_out_t;
    signal m_axi_in   : axi4lite_master_in_t := (
        awready => '0',
        wready  => '0',
        bvalid  => '0',
        bresp   => AXI4LITE_RESP_OKAY,
        arready => '0',
        rvalid  => '0',
        rdata   => (others => '0'),
        rresp   => AXI4LITE_RESP_OKAY
    );

    signal last_awaddr : std_logic_vector(31 downto 0) := (others => '0');
    signal last_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal last_wstrb  : std_logic_vector(3 downto 0) := (others => '0');
    signal last_araddr : std_logic_vector(31 downto 0) := (others => '0');

    -- MSI-X interface signals
    signal msix_table_addr  : std_logic_vector(31 downto 0);
    signal msix_table_we    : std_logic;
    signal msix_table_wdata : std_logic_vector(31 downto 0);
    signal msix_table_rdata : std_logic_vector(31 downto 0) := (others => '0');
    signal msix_pba_addr    : std_logic_vector(31 downto 0);
    signal msix_pba_rdata   : std_logic_vector(31 downto 0) := (others => '0');

    constant MMIO_BAR_OFFSET   : std_logic_vector(31 downto 0) := x"00000040";
    constant MMIO_ADDR_CONST   : std_logic_vector(31 downto 0) := x"81000040";
    constant MMIO_RDATA_CONST  : std_logic_vector(31 downto 0) := x"CAFEBABE";
    constant MMIO_WDATA_CONST  : std_logic_vector(31 downto 0) := x"DEADBEEF";
    constant MMIO_WSTRB_CONST  : std_logic_vector(3 downto 0) := "1111";
    constant OUTSIDE_ADDR_CONST : std_logic_vector(31 downto 0) := x"82000000";

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure wait_cycles(n : natural) is
    begin
        for i in 1 to n loop
            wait until rising_edge(clk);
        end loop;
    end procedure;
begin
    clk <= not clk after 5 ns;

    dut : entity work.pci_xhci_mmio_bridge
        port map (
            clk => clk,
            rst => rst,
            mmio_valid => mmio_valid,
            mmio_write => mmio_write,
            mmio_addr => mmio_addr,
            mmio_wdata => mmio_wdata,
            mmio_wstrb => mmio_wstrb,
            mmio_rdata => mmio_rdata,
            mmio_ready => mmio_ready,
            bar0_base => bar0_base,
            cmd_mem_en => '1',
            msix_table_addr => msix_table_addr,
            msix_table_we => msix_table_we,
            msix_table_wdata => msix_table_wdata,
            msix_table_rdata => msix_table_rdata,
            msix_pba_addr => msix_pba_addr,
            msix_pba_rdata => msix_pba_rdata,
            m_axi_out => m_axi_out,
            m_axi_in => m_axi_in
        );

    -- Simple AXI4-Lite responder
    axi_slave : process (clk)
    begin
        if rising_edge(clk) then
            m_axi_in.awready <= '0';
            m_axi_in.wready <= '0';
            m_axi_in.bvalid <= '0';
            m_axi_in.arready <= '0';
            m_axi_in.rvalid <= '0';

            if m_axi_out.awvalid = '1' then
                m_axi_in.awready <= '1';
                last_awaddr <= m_axi_out.awaddr;
            end if;

            if m_axi_out.wvalid = '1' then
                m_axi_in.wready <= '1';
                last_wdata <= m_axi_out.wdata;
                last_wstrb <= m_axi_out.wstrb;
            end if;

            if m_axi_out.bready = '1' then
                m_axi_in.bvalid <= '1';
            end if;

            if m_axi_out.arvalid = '1' then
                m_axi_in.arready <= '1';
                last_araddr <= m_axi_out.araddr;
            end if;

            if m_axi_out.rready = '1' then
                m_axi_in.rvalid <= '1';
                m_axi_in.rdata <= MMIO_RDATA_CONST;
            end if;
        end if;
    end process;

    stim : process
    begin
        rst <= '1';
        wait_cycles(2);
        rst <= '0';
        wait_cycles(2);

        -- Write MMIO
        mmio_addr  <= MMIO_ADDR_CONST;
        mmio_wdata <= MMIO_WDATA_CONST;
        mmio_wstrb <= MMIO_WSTRB_CONST;
        mmio_write <= '1';
        mmio_valid <= '1';
        wait until mmio_ready = '1';
        mmio_valid <= '0';
        mmio_write <= '0';
        wait_cycles(1);

        check(last_awaddr = MMIO_BAR_OFFSET, "Write address should be BAR-relative");
        check(last_wdata = MMIO_WDATA_CONST, "Write data should match");
        check(last_wstrb = MMIO_WSTRB_CONST, "Write strobe should match");

        -- Read MMIO
        mmio_addr  <= MMIO_ADDR_CONST;
        mmio_write <= '0';
        mmio_valid <= '1';
        wait until mmio_ready = '1';
        mmio_valid <= '0';
        wait_cycles(1);

        check(last_araddr = MMIO_BAR_OFFSET, "Read address should be BAR-relative");
        check(mmio_rdata = MMIO_RDATA_CONST, "Read data should match");

        -- Out-of-range
        mmio_addr  <= OUTSIDE_ADDR_CONST;
        mmio_valid <= '1';
        wait until mmio_ready = '1';
        mmio_valid <= '0';
        wait_cycles(1);

        check(mmio_rdata = x"00000000", "Out-of-range reads should be zero");

        report "=== ALL PCI XHCI MMIO BRIDGE TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;
end architecture sim;

-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: tb_xhci_msi_engine.vhd
-- Standard: VHDL-2008
-- Testbench for msix_engine (xHCI config, 1 vector)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.pci_xhci_pkg.all;

entity tb_xhci_msi_engine is
end entity tb_xhci_msi_engine;

architecture sim of tb_xhci_msi_engine is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- MSI-X configuration
    signal msix_enable    : std_logic := '0';
    signal msix_func_mask : std_logic := '0';

    -- Table MMIO
    signal tbl_addr     : std_logic_vector(7 downto 0) := (others => '0');
    signal tbl_wr_en    : std_logic := '0';
    signal tbl_wr_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal tbl_rd_data  : std_logic_vector(31 downto 0);
    signal pba_rd_data  : std_logic_vector(31 downto 0);

    -- Interrupt interface
    signal irq_req : std_logic_vector(0 downto 0) := "0";
    signal irq_ack : std_logic_vector(0 downto 0);

    -- AXI master interface
    signal m_axi_out   : axi4lite_master_out_t;
    signal m_axi_in    : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- Test capture signals
    signal captured_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal captured_data : std_logic_vector(31 downto 0) := (others => '0');
    signal write_count   : natural := 0;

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

    procedure tbl_write(
        signal s_addr    : out std_logic_vector(7 downto 0);
        signal s_wr_en   : out std_logic;
        signal s_wr_data : out std_logic_vector(31 downto 0);
        constant entry_idx : in natural;
        constant field     : in natural;
        constant data      : in std_logic_vector(31 downto 0);
        signal s_clk       : in std_logic
    ) is
    begin
        s_addr    <= std_logic_vector(to_unsigned(entry_idx * 16 + field * 4, 8));
        s_wr_data <= data;
        s_wr_en   <= '1';
        wait until rising_edge(s_clk);
        s_wr_en   <= '0';
        wait_cycles(1);
    end procedure;

begin
    clk <= not clk after 5 ns;

    dut : entity work.msix_engine
        generic map (
            NUM_VECTORS => 1
        )
        port map (
            clk            => clk,
            rst            => rst,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            tbl_addr       => tbl_addr,
            tbl_wr_en      => tbl_wr_en,
            tbl_wr_data    => tbl_wr_data,
            tbl_rd_data    => tbl_rd_data,
            pba_rd_data    => pba_rd_data,
            irq_req        => irq_req,
            irq_ack        => irq_ack,
            m_axi_out      => m_axi_out,
            m_axi_in       => m_axi_in
        );

    -- AXI slave model
    axi_slave : process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_in.awready <= '0';
                m_axi_in.wready <= '0';
                m_axi_in.bvalid <= '0';
                captured_addr <= (others => '0');
                captured_data <= (others => '0');
                write_count <= 0;
            else
                m_axi_in.awready <= '0';
                m_axi_in.wready <= '0';

                -- Address phase
                if m_axi_out.awvalid = '1' and m_axi_in.awready = '0' then
                    m_axi_in.awready <= '1';
                    captured_addr <= m_axi_out.awaddr;
                end if;

                -- Data phase
                if m_axi_out.wvalid = '1' and m_axi_in.wready = '0' then
                    m_axi_in.wready <= '1';
                    captured_data <= m_axi_out.wdata;
                    write_count <= write_count + 1;
                end if;

                -- Response phase
                if m_axi_in.wready = '1' then
                    m_axi_in.bvalid <= '1';
                elsif m_axi_out.bready = '1' and m_axi_in.bvalid = '1' then
                    m_axi_in.bvalid <= '0';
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

        -- Program MSI-X table entry 0
        report "Programming MSI-X table entry 0" severity note;
        tbl_write(tbl_addr, tbl_wr_en, tbl_wr_data, 0, 0, x"A0000000", clk);  -- addr_lo
        tbl_write(tbl_addr, tbl_wr_en, tbl_wr_data, 0, 1, x"00000000", clk);  -- addr_hi
        tbl_write(tbl_addr, tbl_wr_en, tbl_wr_data, 0, 2, x"00000020", clk);  -- data (vector 0x20)
        tbl_write(tbl_addr, tbl_wr_en, tbl_wr_data, 0, 3, x"00000000", clk);  -- unmask

        -- Verify readback
        tbl_addr <= x"00";
        wait_cycles(2);
        check(tbl_rd_data = x"A0000000", "addr_lo readback");
        tbl_addr <= x"08";
        wait_cycles(2);
        check(tbl_rd_data = x"00000020", "data readback");
        tbl_addr <= x"0C";
        wait_cycles(2);
        check(tbl_rd_data(0) = '0', "vector 0 should be unmasked");

        report "Testing MSI-X disabled - no write" severity note;
        msix_enable <= '0';
        irq_req(0) <= '1';
        wait_cycles(1);
        irq_req(0) <= '0';
        wait_cycles(10);
        check(write_count = 0, "No MSI-X write when disabled");
        -- PBA should show pending
        check(pba_rd_data(0) = '1', "PBA bit 0 set when disabled");

        report "Testing MSI-X enabled - single interrupt" severity note;
        msix_enable <= '1';
        wait_cycles(15);

        -- Pending IRQ from above should deliver when enabled
        check(write_count = 1, "Should have one MSI-X write");
        check(captured_addr = x"A0000000",
              "MSI-X address should be 0xA0000000, got 0x" & to_hstring(captured_addr));
        check(captured_data = x"00000020",
              "MSI-X data should be 0x00000020, got 0x" & to_hstring(captured_data));

        report "Testing multiple interrupts" severity note;
        -- First interrupt
        irq_req(0) <= '1';
        wait_cycles(1);
        irq_req(0) <= '0';
        wait_cycles(15);
        check(write_count = 2, "Should have two MSI-X writes");

        -- Second interrupt
        irq_req(0) <= '1';
        wait_cycles(1);
        irq_req(0) <= '0';
        wait_cycles(15);
        check(write_count = 3, "Should have three MSI-X writes");

        report "Testing different MSI-X data" severity note;
        tbl_write(tbl_addr, tbl_wr_en, tbl_wr_data, 0, 2, x"00000025", clk);  -- Change data
        irq_req(0) <= '1';
        wait_cycles(1);
        irq_req(0) <= '0';
        wait_cycles(15);
        check(captured_data = x"00000025",
              "MSI-X data should be 0x00000025, got 0x" & to_hstring(captured_data));

        report "Testing function mask" severity note;
        msix_func_mask <= '1';
        wait_cycles(1);
        irq_req(0) <= '1';
        wait_cycles(1);
        irq_req(0) <= '0';
        wait_cycles(10);
        check(pba_rd_data(0) = '1', "PBA bit set while func masked");
        -- Expect no new write
        check(write_count = 4, "No new write while func masked");

        -- Clear function mask, should deliver pending
        msix_func_mask <= '0';
        wait_cycles(15);
        check(write_count = 5, "Should deliver after func mask cleared");

        report "=== ALL XHCI MSI-X ENGINE TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

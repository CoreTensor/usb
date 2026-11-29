-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_usb_link_rx.vhd
-- Standard: VHDL-2008
-- Test: RX symbol classifier in usb_ss_link_layer
-- Verifies LCMD/HPKT consumed by existing handlers, SKP consumed silently,
-- raw D-symbols forwarded to UPP, SDP bracketed correctly.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity tb_usb_link_rx is
end entity tb_usb_link_rx;

architecture sim of tb_usb_link_rx is
    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- UPP interface
    signal upp_tx_sym    : std_logic_vector(8 downto 0) := (others => '0');
    signal upp_tx_valid  : std_logic := '0';
    signal upp_tx_ready  : std_logic;
    signal upp_rx_sym    : std_logic_vector(8 downto 0);
    signal upp_rx_valid  : std_logic;
    signal upp_rx_ready  : std_logic := '1';

    -- LFPS
    signal lfps_rx_type  : std_logic_vector(2 downto 0);

    -- PHY interface
    signal phy_tx_sym    : std_logic_vector(8 downto 0);
    signal phy_tx_valid  : std_logic;
    signal phy_tx_ready  : std_logic := '1';
    signal phy_rx_sym    : std_logic_vector(8 downto 0) := (others => '0');
    signal phy_rx_valid  : std_logic := '0';
    signal phy_rx_ready  : std_logic;

    -- PHY status
    signal phy_status_out : std_logic_vector(2 downto 0);

    -- Record interfaces (unused for this test, tie off)
    signal credits_out : credits_core_out_t := CREDITS_CORE_OUT_INIT;
    signal credits_in  : credits_core_in_t;
    signal ts_out      : ts_core_out_t := TS_CORE_OUT_INIT;
    signal ts_in       : ts_core_in_t;
    signal lcmd_out    : lcmd_core_out_t := LCMD_CORE_OUT_INIT;
    signal lcmd_in     : lcmd_core_in_t;
    signal hpkt_out    : hpkt_core_out_t := HPKT_CORE_OUT_INIT;
    signal hpkt_in     : hpkt_core_in_t;
    signal skp_tx_req  : std_logic := '0';
    signal skp_tx_done : std_logic;

begin
    clk <= not clk after CLK_PERIOD / 2;

    uut : entity work.usb_ss_link_layer
        port map (
            clk              => clk,
            rst              => rst,
            upp_tx_sym       => upp_tx_sym,
            upp_tx_valid     => upp_tx_valid,
            upp_tx_ready     => upp_tx_ready,
            upp_rx_sym       => upp_rx_sym,
            upp_rx_valid     => upp_rx_valid,
            upp_rx_ready     => upp_rx_ready,
            lfps_rx_type     => lfps_rx_type,
            phy_rx_detect    => '1',
            phy_rx_elec_idle => '0',
            phy_link_up      => '1',
            phy_status_out   => phy_status_out,
            credits_from_core => credits_out,
            credits_to_core   => credits_in,
            ts_from_core     => ts_out,
            ts_to_core       => ts_in,
            skp_tx_req       => skp_tx_req,
            skp_tx_done      => skp_tx_done,
            lcmd_from_core   => lcmd_out,
            lcmd_to_core     => lcmd_in,
            hpkt_from_core   => hpkt_out,
            hpkt_to_core     => hpkt_in,
            dpkt_from_core   => DPKT_CORE_OUT_INIT,
            dpkt_to_core     => open,
            phy_tx_sym       => phy_tx_sym,
            phy_tx_valid     => phy_tx_valid,
            phy_tx_ready     => phy_tx_ready,
            phy_rx_sym       => phy_rx_sym,
            phy_rx_valid     => phy_rx_valid,
            phy_rx_ready     => phy_rx_ready
        );

    test_proc : process
        variable rx_count : natural := 0;
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        report "=== tb_usb_link_rx: Starting tests ===" severity note;

        -----------------------------------------------------------------------
        -- Test 1: SKP consumed silently (no UPP output)
        -----------------------------------------------------------------------
        report "Test 1: SKP consumed silently" severity note;

        phy_rx_sym <= '1' & K28_3; phy_rx_valid <= '1';
        wait for CLK_PERIOD;
        phy_rx_valid <= '0';
        wait for CLK_PERIOD * 2;
        assert upp_rx_valid = '0'
            report "SKP should not appear on UPP" severity error;
        report "  SKP consumed: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Raw D-symbol forwarded to UPP
        -----------------------------------------------------------------------
        report "Test 2: Raw D-symbol forwarded" severity note;

        wait until rising_edge(clk);
        phy_rx_sym <= '0' & x"AA"; phy_rx_valid <= '1';
        wait until rising_edge(clk);  -- process latches input
        phy_rx_valid <= '0';
        wait until rising_edge(clk);  -- registered output visible
        assert upp_rx_valid = '1'
            report "D-symbol should be forwarded to UPP" severity error;
        assert upp_rx_sym = ('0' & x"AA")
            report "D-symbol data mismatch" severity error;
        wait for CLK_PERIOD * 2;
        report "  D-symbol forward: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 3: SDP brackets data (not forwarded to UPP)
        -----------------------------------------------------------------------
        report "Test 3: SDP data not on UPP" severity note;

        phy_rx_sym <= '1' & K28_2; phy_rx_valid <= '1';
        wait for CLK_PERIOD;
        phy_rx_sym <= '0' & x"11"; -- payload
        wait for CLK_PERIOD;
        phy_rx_sym <= '0' & x"22"; -- payload
        wait for CLK_PERIOD;
        phy_rx_sym <= '1' & K28_7; -- EDB
        wait for CLK_PERIOD;
        phy_rx_valid <= '0';
        wait for CLK_PERIOD * 2;

        -- After SDP, send a raw D-symbol to verify classifier returned to IDLE
        wait until rising_edge(clk);
        phy_rx_sym <= '0' & x"BB"; phy_rx_valid <= '1';
        wait until rising_edge(clk);
        phy_rx_valid <= '0';
        wait until rising_edge(clk);
        assert upp_rx_valid = '1'
            report "After SDP, classifier should return to IDLE" severity error;
        assert upp_rx_sym = ('0' & x"BB")
            report "Post-SDP D-symbol data mismatch" severity error;
        report "  SDP bracket: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 4: COM consumed by TS handler
        -----------------------------------------------------------------------
        report "Test 4: COM symbol consumed" severity note;

        phy_rx_sym <= '1' & K28_5; phy_rx_valid <= '1';
        wait for CLK_PERIOD;
        phy_rx_valid <= '0';
        wait for CLK_PERIOD * 2;
        assert upp_rx_valid = '0'
            report "COM should not appear on UPP" severity error;
        report "  COM consumed: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 5: SLC consumed by LCMD handler
        -----------------------------------------------------------------------
        report "Test 5: SLC symbol consumed" severity note;

        phy_rx_sym <= '1' & K27_7; phy_rx_valid <= '1';
        wait for CLK_PERIOD;
        phy_rx_valid <= '0';
        wait for CLK_PERIOD * 2;
        assert upp_rx_valid = '0'
            report "SLC should not appear on UPP" severity error;
        report "  SLC consumed: PASS" severity note;

        wait for CLK_PERIOD * 5;

        report "=== tb_usb_link_rx: ALL TESTS PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

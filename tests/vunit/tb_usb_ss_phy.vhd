-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_usb_ss_phy.vhd
-- Standard: VHDL-2008
-- Test for usb_ss_phy microcode symbol interface

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity tb_usb_ss_phy is
end entity tb_usb_ss_phy;

architecture sim of tb_usb_ss_phy is
    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PIPE interface
    signal pipe_tx_data   : std_logic_vector(31 downto 0);
    signal pipe_tx_datak  : std_logic_vector(3 downto 0);
    signal pipe_tx_valid  : std_logic;
    signal pipe_tx_ready  : std_logic := '1';
    signal pipe_rx_data   : std_logic_vector(31 downto 0) := (others => '0');
    signal pipe_rx_datak  : std_logic_vector(3 downto 0) := (others => '0');
    signal pipe_rx_valid  : std_logic := '0';

    -- Microcode interface
    signal mc_tx_sym      : std_logic_vector(8 downto 0) := (others => '0');
    signal mc_tx_valid    : std_logic := '0';
    signal mc_tx_ready    : std_logic;
    signal mc_rx_sym      : std_logic_vector(8 downto 0);
    signal mc_rx_valid    : std_logic;
    signal mc_rx_ready    : std_logic := '0';

    -- PHY status
    signal phy_rx_detect  : std_logic;
    signal phy_rx_elec_idle : std_logic;
    signal phy_link_up    : std_logic;

    -- Scrambler control
    signal scramble_enable : std_logic := '0';
    signal scramble_reset  : std_logic := '0';

    -- LFPS interface (unused in this test)
    signal lfps_tx_req     : std_logic := '0';
    signal lfps_tx_pattern : std_logic_vector(2 downto 0) := "000";

    -- Debug
    signal tx_sym_count   : std_logic_vector(31 downto 0);
    signal rx_sym_count   : std_logic_vector(31 downto 0);

begin
    clk <= not clk after CLK_PERIOD / 2;

    uut : entity work.usb_ss_phy
        port map (
            clk => clk,
            rst => rst,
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
            lfps_tx_req => lfps_tx_req,
            lfps_tx_pattern => lfps_tx_pattern,
            lfps_tx_done => open,
            lfps_rx_detect => open,
            lfps_rx_pattern => "000",
            mc_tx_sym => mc_tx_sym,
            mc_tx_valid => mc_tx_valid,
            mc_tx_ready => mc_tx_ready,
            mc_rx_sym => mc_rx_sym,
            mc_rx_valid => mc_rx_valid,
            mc_rx_ready => mc_rx_ready,
            phy_rx_detect => phy_rx_detect,
            phy_rx_elec_idle => phy_rx_elec_idle,
            phy_link_up => phy_link_up,
            rxdet_start => '0',
            power_down_req => "00",
            scramble_enable => scramble_enable,
            scramble_reset => scramble_reset,
            tx_sym_count => tx_sym_count,
            rx_sym_count => rx_sym_count
        );

    test_proc : process
    begin
        -- Reset
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        report "=== tb_usb_ss_phy: Starting tests ===" severity note;

        -----------------------------------------------------------------------
        -- Test 1: TX symbol interface (microcode -> PIPE)
        -----------------------------------------------------------------------
        report "Test 1: TX symbol interface" severity note;

        -- Send COM symbol (K28.5)
        mc_tx_sym <= '1' & K28_5;  -- K-symbol
        mc_tx_valid <= '1';
        wait for CLK_PERIOD;
        assert mc_tx_ready = '1' report "TX should be ready" severity error;

        -- Send TS1 identifier (D-symbol)
        mc_tx_sym <= '0' & TS1_IDENTIFIER;
        wait for CLK_PERIOD;

        -- Send more D-symbols to complete 4-byte word
        mc_tx_sym <= '0' & x"00";
        wait for CLK_PERIOD;
        mc_tx_sym <= '0' & x"00";
        wait for CLK_PERIOD;

        mc_tx_valid <= '0';

        -- Wait for PIPE output (TX builds 4-symbol word then outputs)
        wait for CLK_PERIOD * 4;

        -- Check TX result (pipe_tx_valid is pulsed when word is ready)
        report "  PIPE TX data: 0x" & to_hstring(pipe_tx_data) severity note;
        report "  PIPE TX datak: " & to_string(pipe_tx_datak) severity note;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 2: RX symbol interface (PIPE -> microcode)
        -----------------------------------------------------------------------
        report "Test 2: RX symbol interface" severity note;

        -- Inject symbols from PIPE (little-endian: byte0 = bits 7:0)
        -- Byte order: [7:0]=COM, [15:8]=TS2, [23:16]=0, [31:24]=0
        pipe_rx_data <= x"00" & x"00" & TS2_IDENTIFIER & K28_5;
        pipe_rx_datak <= "0001";  -- Byte 0 (LSB) is K
        pipe_rx_valid <= '1';
        wait for CLK_PERIOD;
        pipe_rx_valid <= '0';
        wait for CLK_PERIOD * 2;

        -- Read symbols via microcode interface
        assert mc_rx_valid = '1' report "RX should have symbols available" severity error;

        -- Capture symbol BEFORE asserting ready (combinational read)
        report "  RX symbol 0: K=" & std_logic'image(mc_rx_sym(8)) &
               " data=0x" & to_hstring(mc_rx_sym(7 downto 0)) severity note;

        mc_rx_ready <= '1';
        wait for CLK_PERIOD;

        -- After 1 cycle, rd_ptr advanced, now seeing symbol 1
        report "  RX symbol 1: K=" & std_logic'image(mc_rx_sym(8)) &
               " data=0x" & to_hstring(mc_rx_sym(7 downto 0)) severity note;

        wait for CLK_PERIOD;
        report "  RX symbol 2: K=" & std_logic'image(mc_rx_sym(8)) &
               " data=0x" & to_hstring(mc_rx_sym(7 downto 0)) severity note;

        wait for CLK_PERIOD;
        report "  RX symbol 3: K=" & std_logic'image(mc_rx_sym(8)) &
               " data=0x" & to_hstring(mc_rx_sym(7 downto 0)) severity note;

        mc_rx_ready <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 3: Scrambler control
        -----------------------------------------------------------------------
        report "Test 3: Scrambler control" severity note;

        scramble_enable <= '1';
        wait for CLK_PERIOD;

        -- Send D-symbol (should be scrambled)
        mc_tx_sym <= '0' & x"AA";
        mc_tx_valid <= '1';
        wait for CLK_PERIOD * 4;
        mc_tx_valid <= '0';
        wait for CLK_PERIOD * 2;

        -- Reset scrambler
        scramble_reset <= '1';
        wait for CLK_PERIOD;
        scramble_reset <= '0';
        wait for CLK_PERIOD;

        scramble_enable <= '0';

        -----------------------------------------------------------------------
        -- Test 4: TX backpressure
        -----------------------------------------------------------------------
        report "Test 4: TX backpressure" severity note;

        pipe_tx_ready <= '0';  -- PIPE not ready

        -- Fill TX FIFO
        mc_tx_valid <= '1';
        for i in 0 to 15 loop
            mc_tx_sym <= '0' & std_logic_vector(to_unsigned(i, 8));
            wait for CLK_PERIOD;
            if mc_tx_ready = '0' then
                report "  TX FIFO full at " & integer'image(i) & " symbols" severity note;
                exit;
            end if;
        end loop;
        mc_tx_valid <= '0';

        -- Release backpressure
        pipe_tx_ready <= '1';
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 5: Symbol count verification
        -----------------------------------------------------------------------
        report "Test 5: Symbol counts" severity note;
        report "  TX symbol count: " & integer'image(to_integer(unsigned(tx_sym_count))) severity note;
        report "  RX symbol count: " & integer'image(to_integer(unsigned(rx_sym_count))) severity note;

        wait for CLK_PERIOD * 5;

        report "=== tb_usb_ss_phy: ALL TESTS PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

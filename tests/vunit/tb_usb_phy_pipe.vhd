-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_usb_phy_pipe.vhd
-- Standard: VHDL-2008
-- Test: PIPE control signals — RX detect FSM, power state transitions,
-- LFPS detect round-trip via mock PHY

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity tb_usb_phy_pipe is
end entity tb_usb_phy_pipe;

architecture sim of tb_usb_phy_pipe is
    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PIPE interface (PHY ↔ mock)
    signal pipe_tx_data      : std_logic_vector(31 downto 0);
    signal pipe_tx_datak     : std_logic_vector(3 downto 0);
    signal pipe_tx_valid     : std_logic;
    signal pipe_tx_ready     : std_logic;
    signal pipe_rx_data      : std_logic_vector(31 downto 0);
    signal pipe_rx_datak     : std_logic_vector(3 downto 0);
    signal pipe_rx_valid     : std_logic;

    -- PIPE control (PHY ↔ mock)
    signal pipe_rx_status    : std_logic_vector(2 downto 0);
    signal pipe_phy_status   : std_logic;
    signal pipe_power_down   : std_logic_vector(1 downto 0);
    signal pipe_tx_elec_idle : std_logic;

    -- PHY microcode interface
    signal mc_tx_sym         : std_logic_vector(8 downto 0) := (others => '0');
    signal mc_tx_valid       : std_logic := '0';
    signal mc_tx_ready       : std_logic;
    signal mc_rx_sym         : std_logic_vector(8 downto 0);
    signal mc_rx_valid       : std_logic;
    signal mc_rx_ready       : std_logic := '0';

    -- PHY status
    signal phy_rx_detect     : std_logic;
    signal phy_rx_elec_idle  : std_logic;
    signal phy_link_up       : std_logic;

    -- LFPS
    signal lfps_tx_req       : std_logic := '0';
    signal lfps_tx_pattern   : std_logic_vector(2 downto 0) := "000";
    signal lfps_tx_done      : std_logic;
    signal lfps_rx_detect    : std_logic;

    -- Control
    signal scramble_enable   : std_logic := '0';
    signal scramble_reset    : std_logic := '0';
    signal rxdet_start       : std_logic := '0';
    signal power_down_req    : std_logic_vector(1 downto 0) := "00";

    -- Mock status
    signal mock_state        : std_logic_vector(3 downto 0);
    signal mock_link_up      : std_logic;

begin
    clk <= not clk after CLK_PERIOD / 2;

    -- DUT: USB SS PHY
    u_phy : entity work.usb_ss_phy
        generic map (
            G_TX_FIFO_DEPTH => 16,
            G_RX_FIFO_DEPTH => 16
        )
        port map (
            clk             => clk,
            rst             => rst,
            pipe_tx_data    => pipe_tx_data,
            pipe_tx_datak   => pipe_tx_datak,
            pipe_tx_valid   => pipe_tx_valid,
            pipe_tx_ready   => pipe_tx_ready,
            pipe_rx_data    => pipe_rx_data,
            pipe_rx_datak   => pipe_rx_datak,
            pipe_rx_valid   => pipe_rx_valid,
            pipe_rx_status  => pipe_rx_status,
            pipe_phy_status => pipe_phy_status,
            pipe_power_down => pipe_power_down,
            pipe_tx_elec_idle => pipe_tx_elec_idle,
            lfps_tx_req     => lfps_tx_req,
            lfps_tx_pattern => lfps_tx_pattern,
            lfps_tx_done    => lfps_tx_done,
            lfps_rx_detect  => lfps_rx_detect,
            lfps_rx_pattern => "000",
            mc_tx_sym       => mc_tx_sym,
            mc_tx_valid     => mc_tx_valid,
            mc_tx_ready     => mc_tx_ready,
            mc_rx_sym       => mc_rx_sym,
            mc_rx_valid     => mc_rx_valid,
            mc_rx_ready     => mc_rx_ready,
            phy_rx_detect   => phy_rx_detect,
            phy_rx_elec_idle => phy_rx_elec_idle,
            phy_link_up     => phy_link_up,
            scramble_enable => scramble_enable,
            scramble_reset  => scramble_reset,
            rxdet_start     => rxdet_start,
            power_down_req  => power_down_req,
            tx_sym_count    => open,
            rx_sym_count    => open
        );

    -- Mock PIPE PHY
    u_mock : entity work.usb_mock_pipe_phy
        port map (
            clk             => clk,
            rst             => rst,
            pipe_tx_data    => pipe_tx_data,
            pipe_tx_datak   => pipe_tx_datak,
            pipe_tx_valid   => pipe_tx_valid,
            pipe_tx_ready   => pipe_tx_ready,
            pipe_rx_data    => pipe_rx_data,
            pipe_rx_datak   => pipe_rx_datak,
            pipe_rx_valid   => pipe_rx_valid,
            pipe_rx_status  => pipe_rx_status,
            pipe_phy_status => pipe_phy_status,
            pipe_power_down => pipe_power_down,
            pipe_tx_elec_idle => pipe_tx_elec_idle,
            mock_state      => mock_state,
            mock_link_up    => mock_link_up
        );

    test_proc : process
    begin
        -- Reset
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        report "=== tb_usb_phy_pipe: Starting tests ===" severity note;

        -----------------------------------------------------------------------
        -- Test 1: RX detect FSM — trigger detection, verify mock responds
        -----------------------------------------------------------------------
        report "Test 1: RX detect FSM" severity note;

        -- Initially rx_detect should be 0 (not yet detected)
        assert phy_rx_detect = '0'
            report "rx_detect should be 0 before detection" severity error;

        -- Trigger RX detect
        rxdet_start <= '1';
        wait for CLK_PERIOD;
        rxdet_start <= '0';

        -- Wait for FSM: P3 (8 cycles) + P2 wait + mock response (8 cycles) + sample
        wait for CLK_PERIOD * 30;

        -- Verify receiver detected
        assert phy_rx_detect = '1'
            report "rx_detect should be 1 after mock responds" severity error;
        report "  RX detect: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Power state via microcode control
        -----------------------------------------------------------------------
        report "Test 2: Power state control" severity note;

        -- Set P2 via power_down_req
        power_down_req <= "10";
        wait for CLK_PERIOD * 2;
        assert pipe_power_down = "10"
            report "pipe_power_down should be '10' (P2)" severity error;

        -- Set P0 via power_down_req
        power_down_req <= "00";
        wait for CLK_PERIOD * 2;
        assert pipe_power_down = "00"
            report "pipe_power_down should be '00' (P0)" severity error;

        report "  Power state: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 3: LFPS TX triggers mock LFPS detect response
        -----------------------------------------------------------------------
        report "Test 3: LFPS TX round-trip" severity note;

        -- Trigger LFPS Polling TX
        lfps_tx_req <= '1';
        lfps_tx_pattern <= "001";  -- Polling
        wait for CLK_PERIOD;

        -- Wait for burst to start (pipe_tx_elec_idle should go high)
        wait for CLK_PERIOD * 5;
        -- Mock should have seen elec_idle='1' and set rx_status="011"
        assert pipe_rx_status = "011"
            report "Mock should report LFPS detected (rx_status=011)" severity error;

        -- Wait for LFPS done
        wait until lfps_tx_done = '1' for CLK_PERIOD * 300;
        lfps_tx_req <= '0';
        wait for CLK_PERIOD * 2;

        report "  LFPS round-trip: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 4: RX detect during active power state
        -----------------------------------------------------------------------
        report "Test 4: RX detect overrides power_down_req" severity note;

        power_down_req <= "01";  -- P1
        wait for CLK_PERIOD;

        -- During rxdet, FSM should override power_down
        rxdet_start <= '1';
        wait for CLK_PERIOD;
        rxdet_start <= '0';
        wait for CLK_PERIOD * 2;  -- Should be in RXDET_P3 now

        -- pipe_power_down should be "11" (P3) from FSM, not "01" from req
        assert pipe_power_down = "11"
            report "rxdet FSM should override power_down to P3" severity error;

        -- Wait for FSM to complete
        wait for CLK_PERIOD * 30;

        -- After FSM done, should return to power_down_req
        assert pipe_power_down = "01"
            report "After rxdet, power_down should return to req value" severity error;

        power_down_req <= "00";
        wait for CLK_PERIOD * 2;

        report "  RX detect override: PASS" severity note;

        wait for CLK_PERIOD * 5;

        report "=== tb_usb_phy_pipe: ALL TESTS PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

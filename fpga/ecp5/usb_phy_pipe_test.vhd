-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_phy_pipe_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: PIPE control signals — RX detect FSM, power state
-- transitions, LFPS detect round-trip via mock PHY
--
-- DUT: usb_ss_phy + usb_mock_pipe_phy wired together
--
-- Tests (4):
--   1: RX detect FSM (rxdet_start → rx_detect_reg goes high via mock)
--   2: Power state via power_down_req ("10" → pipe_power_down output)
--   3: LFPS TX round-trip (lfps_tx → mock detects → pipe_rx_status="011")
--   4: RX detect during active power state (FSM overrides power_down_req)
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity usb_phy_pipe_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_phy_pipe_test;

architecture rtl of usb_phy_pipe_test is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    ---------------------------------------------------------------------------
    -- PIPE interface (PHY ↔ mock)
    ---------------------------------------------------------------------------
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

    ---------------------------------------------------------------------------
    -- PHY control signals from test FSM
    ---------------------------------------------------------------------------
    signal lfps_tx_req_r     : std_logic := '0';
    signal lfps_tx_pattern_r : std_logic_vector(2 downto 0) := "000";
    signal lfps_tx_done      : std_logic;
    signal lfps_rx_detect    : std_logic;

    signal mc_tx_sym_r       : std_logic_vector(8 downto 0) := (others => '0');
    signal mc_tx_valid_r     : std_logic := '0';
    signal mc_rx_ready_r     : std_logic := '1';

    signal phy_rx_detect     : std_logic;
    signal phy_rx_elec_idle  : std_logic;

    signal scramble_enable_r : std_logic := '0';
    signal scramble_reset_r  : std_logic := '0';
    signal rxdet_start_r     : std_logic := '0';
    signal power_down_req_r  : std_logic_vector(1 downto 0) := "00";

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    type state_t is (
        ST_RESET_WAIT,
        ST_DISPATCH,
        ST_DELAY,
        ST_POLL_SIGNAL,
        ST_PASS,
        ST_FAIL
    );
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait  : unsigned(7 downto 0) := (others => '0');
    signal test_num  : unsigned(6 downto 0) := "0000001";
    signal seq       : unsigned(4 downto 0) := (others => '0');

    signal delay_cnt   : unsigned(23 downto 0) := (others => '0');
    constant DELAY_SHORT : unsigned(23 downto 0) := to_unsigned(500 - 1, 24);
    constant DELAY_RXDET : unsigned(23 downto 0) := to_unsigned(2000 - 1, 24);
    signal delay_max_r   : unsigned(23 downto 0) := DELAY_SHORT;

    signal poll_cnt    : unsigned(23 downto 0) := (others => '0');

    -- Heartbeat
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');

    -- Knight rider
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_dir : std_logic := '0';

    -- Watchdog (30s at 24 MHz)
    signal wdog_cnt : unsigned(29 downto 0) := (others => '0');
    constant WDOG_MAX : unsigned(29 downto 0) :=
        to_unsigned(720_000_000 - 1, 30);

begin

    ---------------------------------------------------------------------------
    -- Reset synchronizer
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            rst_sr <= rst_sr(2 downto 0) & (not pll_lock);
        end if;
    end process;
    rst <= rst_sr(3);

    ---------------------------------------------------------------------------
    -- Heartbeat
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            hb_cnt <= hb_cnt + 1;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- DUT: USB SS PHY
    ---------------------------------------------------------------------------
    u_phy : entity work.usb_ss_phy
        generic map (
            G_TX_FIFO_DEPTH => 16,
            G_RX_FIFO_DEPTH => 16
        )
        port map (
            clk              => sys_clk,
            rst              => rst,
            pipe_tx_data     => pipe_tx_data,
            pipe_tx_datak    => pipe_tx_datak,
            pipe_tx_valid    => pipe_tx_valid,
            pipe_tx_ready    => pipe_tx_ready,
            pipe_rx_data     => pipe_rx_data,
            pipe_rx_datak    => pipe_rx_datak,
            pipe_rx_valid    => pipe_rx_valid,
            pipe_rx_status   => pipe_rx_status,
            pipe_phy_status  => pipe_phy_status,
            pipe_power_down  => pipe_power_down,
            pipe_tx_elec_idle => pipe_tx_elec_idle,
            lfps_tx_req      => lfps_tx_req_r,
            lfps_tx_pattern  => lfps_tx_pattern_r,
            lfps_tx_done     => lfps_tx_done,
            lfps_rx_detect   => lfps_rx_detect,
            lfps_rx_pattern  => "000",
            mc_tx_sym        => mc_tx_sym_r,
            mc_tx_valid      => mc_tx_valid_r,
            mc_tx_ready      => open,
            mc_rx_sym        => open,
            mc_rx_valid      => open,
            mc_rx_ready      => mc_rx_ready_r,
            phy_rx_detect    => phy_rx_detect,
            phy_rx_elec_idle => phy_rx_elec_idle,
            phy_link_up      => open,
            scramble_enable  => scramble_enable_r,
            scramble_reset   => scramble_reset_r,
            rxdet_start      => rxdet_start_r,
            power_down_req   => power_down_req_r,
            tx_sym_count     => open,
            rx_sym_count     => open
        );

    ---------------------------------------------------------------------------
    -- Mock PIPE PHY
    ---------------------------------------------------------------------------
    u_mock : entity work.usb_mock_pipe_phy
        port map (
            clk              => sys_clk,
            rst              => rst,
            pipe_tx_data     => pipe_tx_data,
            pipe_tx_datak    => pipe_tx_datak,
            pipe_tx_valid    => pipe_tx_valid,
            pipe_tx_ready    => pipe_tx_ready,
            pipe_rx_data     => pipe_rx_data,
            pipe_rx_datak    => pipe_rx_datak,
            pipe_rx_valid    => pipe_rx_valid,
            pipe_rx_status   => pipe_rx_status,
            pipe_phy_status  => pipe_phy_status,
            pipe_power_down  => pipe_power_down,
            pipe_tx_elec_idle => pipe_tx_elec_idle,
            mock_state       => open,
            mock_link_up     => open
        );

    ---------------------------------------------------------------------------
    -- LED output
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if state = ST_PASS then
                kr_cnt <= kr_cnt + 1;
                if kr_cnt = 0 then
                    if kr_dir = '0' then
                        kr_reg <= kr_reg(5 downto 0) & '0';
                        if kr_reg(5) = '1' then kr_dir <= '1'; end if;
                    else
                        kr_reg <= '0' & kr_reg(6 downto 1);
                        if kr_reg(1) = '1' then kr_dir <= '0'; end if;
                    end if;
                end if;
                led_o <= not (hb_cnt(24) & kr_reg);
            else
                led_o <= not (hb_cnt(24) & std_logic_vector(test_num));
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Watchdog
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' or state = ST_PASS then
                wdog_cnt <= (others => '0');
            elsif wdog_cnt /= WDOG_MAX then
                wdog_cnt <= wdog_cnt + 1;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state           <= ST_RESET_WAIT;
                rst_wait        <= (others => '0');
                test_num        <= "0000001";
                seq             <= (others => '0');
                poll_cnt        <= (others => '0');
                rxdet_start_r   <= '0';
                power_down_req_r <= "00";
                lfps_tx_req_r   <= '0';
                lfps_tx_pattern_r <= "000";
            else
                -- Defaults
                rxdet_start_r <= '0';  -- one-shot

                case state is
                    when ST_RESET_WAIT =>
                        rst_wait <= rst_wait + 1;
                        if rst_wait = x"FF" then
                            state <= ST_DISPATCH;
                        end if;

                    when ST_DELAY =>
                        delay_cnt <= delay_cnt + 1;
                        if delay_cnt = delay_max_r then
                            delay_cnt <= (others => '0');
                            seq       <= seq + 1;
                            state     <= ST_DISPATCH;
                        end if;

                    when ST_POLL_SIGNAL =>
                        poll_cnt <= poll_cnt + 1;
                        if poll_cnt = x"FFFFFF" then
                            state <= ST_FAIL;
                        end if;

                    when ST_DISPATCH =>
                        case to_integer(test_num) is

                            ---------------------------------------------------
                            -- Test 1: RX detect FSM
                            ---------------------------------------------------
                            when 1 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Trigger RX detect
                                        rxdet_start_r <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Wait for FSM completion
                                        delay_cnt   <= (others => '0');
                                        delay_max_r <= DELAY_RXDET;
                                        state       <= ST_DELAY;
                                    when 2 =>
                                        -- Check result
                                        if phy_rx_detect = '1' then
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0000010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 2: Power state via power_down_req
                            ---------------------------------------------------
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        power_down_req_r <= "10";
                                        delay_cnt   <= (others => '0');
                                        delay_max_r <= DELAY_SHORT;
                                        state       <= ST_DELAY;
                                    when 1 =>
                                        if pipe_power_down = "10" then
                                            power_down_req_r <= "00";
                                            delay_cnt   <= (others => '0');
                                            delay_max_r <= DELAY_SHORT;
                                            state       <= ST_DELAY;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when 2 =>
                                        if pipe_power_down = "00" then
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0000011";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 3: LFPS TX round-trip
                            ---------------------------------------------------
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        lfps_tx_req_r     <= '1';
                                        lfps_tx_pattern_r <= "001";
                                        delay_cnt   <= (others => '0');
                                        delay_max_r <= DELAY_SHORT;
                                        state       <= ST_DELAY;
                                    when 1 =>
                                        -- Mock should have seen elec_idle toggle
                                        if pipe_rx_status = "011" then
                                            lfps_tx_req_r <= '0';
                                            seq <= seq + 1;
                                        else
                                            -- Wait longer
                                            poll_cnt <= (others => '0');
                                            state    <= ST_POLL_SIGNAL;
                                        end if;
                                    when others =>
                                        test_num <= "0000100";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 4: RX detect overrides power_down_req
                            ---------------------------------------------------
                            when 4 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        power_down_req_r <= "01";
                                        rxdet_start_r    <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Wait for FSM + verify
                                        delay_cnt   <= (others => '0');
                                        delay_max_r <= DELAY_RXDET;
                                        state       <= ST_DELAY;
                                    when 2 =>
                                        -- After FSM, power_down should return to req
                                        if pipe_power_down = "01" then
                                            power_down_req_r <= "00";
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        state <= ST_PASS;
                                end case;

                            when others =>
                                state <= ST_PASS;
                        end case;

                    when ST_PASS =>
                        null;

                    when ST_FAIL =>
                        null;
                end case;

                -- ST_POLL_SIGNAL inline checks
                if state = ST_POLL_SIGNAL then
                    case to_integer(test_num) is
                        when 3 =>
                            if pipe_rx_status = "011" then
                                lfps_tx_req_r <= '0';
                                seq      <= seq + 1;
                                state    <= ST_DISPATCH;
                                poll_cnt <= (others => '0');
                            end if;
                        when others =>
                            null;
                    end case;
                end if;

                -- Watchdog
                if wdog_cnt = WDOG_MAX and state /= ST_PASS then
                    state <= ST_FAIL;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

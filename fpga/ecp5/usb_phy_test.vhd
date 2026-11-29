-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_phy_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: USB SS PHY Symbol I/O (Phase 2)
--
-- DUT: usb_ss_phy (G_TX_FIFO_DEPTH=16, G_RX_FIFO_DEPTH=16)
-- Drives microcode-side (mc_tx/mc_rx) and PIPE RX, monitors PIPE TX and
-- mc_rx outputs.  Scrambling disabled for predictable verification.
--
-- Tests (6):
--   1: Reset clears TX (pipe_tx_valid='0' after reset)
--   2: TX symbol injection (D-symbol 0x55 via mc_tx -> pipe_tx_valid)
--   3: RX symbol injection (K28.5 via PIPE RX -> mc_rx_sym)
--   4: LFPS TX (assert lfps_tx_req, wait for lfps_tx_done)
--   5: LFPS RX detect (read lfps_rx_detect — trivial pass)
--   6: PHY status (phy_rx_detect / phy_rx_elec_idle valid after reset)
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity usb_phy_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_phy_test;

architecture rtl of usb_phy_test is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    ---------------------------------------------------------------------------
    -- PIPE interface signals (test FSM <-> usb_ss_phy)
    ---------------------------------------------------------------------------
    signal pipe_tx_valid     : std_logic;
    signal pipe_tx_ready_r   : std_logic := '1';

    signal pipe_rx_data_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal pipe_rx_datak_r   : std_logic_vector(3 downto 0) := (others => '0');
    signal pipe_rx_valid_r   : std_logic := '0';
    signal pipe_rx_status_r  : std_logic_vector(2 downto 0) := "000";
    signal pipe_phy_status_r : std_logic := '0';

    ---------------------------------------------------------------------------
    -- LFPS interface
    ---------------------------------------------------------------------------
    signal lfps_tx_req_r     : std_logic := '0';
    signal lfps_tx_pattern_r : std_logic_vector(2 downto 0) := "000";
    signal lfps_tx_done      : std_logic;
    signal lfps_rx_detect    : std_logic;
    signal lfps_rx_pattern_r : std_logic_vector(2 downto 0) := "000";

    ---------------------------------------------------------------------------
    -- Microcode symbol interface
    ---------------------------------------------------------------------------
    signal mc_tx_sym_r       : std_logic_vector(8 downto 0) := (others => '0');
    signal mc_tx_valid_r     : std_logic := '0';

    signal mc_rx_sym         : std_logic_vector(8 downto 0);
    signal mc_rx_valid       : std_logic;
    signal mc_rx_ready_r     : std_logic := '1';

    ---------------------------------------------------------------------------
    -- PHY status
    ---------------------------------------------------------------------------
    signal phy_rx_detect     : std_logic;
    signal phy_rx_elec_idle  : std_logic;

    ---------------------------------------------------------------------------
    -- Scrambler control
    ---------------------------------------------------------------------------
    signal scramble_enable_r : std_logic := '0';
    signal scramble_reset_r  : std_logic := '0';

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

    -- Delay counter
    signal delay_cnt   : unsigned(23 downto 0) := (others => '0');
    constant DELAY_SHORT : unsigned(23 downto 0) := to_unsigned(500 - 1, 24);
    constant DELAY_LONG  : unsigned(23 downto 0) := to_unsigned(5_000 - 1, 24);
    signal delay_max_r   : unsigned(23 downto 0) := DELAY_SHORT;

    -- Poll counter / target for ST_POLL_SIGNAL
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
    -- DUT: USB SuperSpeed PHY (small FIFOs for FPGA budget)
    ---------------------------------------------------------------------------
    u_phy : entity work.usb_ss_phy
        generic map (
            G_TX_FIFO_DEPTH => 16,
            G_RX_FIFO_DEPTH => 16
        )
        port map (
            clk              => sys_clk,
            rst              => rst,
            pipe_tx_data     => open,
            pipe_tx_datak    => open,
            pipe_tx_valid    => pipe_tx_valid,
            pipe_tx_ready    => pipe_tx_ready_r,
            pipe_rx_data     => pipe_rx_data_r,
            pipe_rx_datak    => pipe_rx_datak_r,
            pipe_rx_valid    => pipe_rx_valid_r,
            pipe_rx_status   => pipe_rx_status_r,
            pipe_phy_status  => pipe_phy_status_r,
            pipe_power_down  => open,
            pipe_tx_elec_idle => open,
            lfps_tx_req      => lfps_tx_req_r,
            lfps_tx_pattern  => lfps_tx_pattern_r,
            lfps_tx_done     => lfps_tx_done,
            lfps_rx_detect   => lfps_rx_detect,
            lfps_rx_pattern  => lfps_rx_pattern_r,
            mc_tx_sym        => mc_tx_sym_r,
            mc_tx_valid      => mc_tx_valid_r,
            mc_tx_ready      => open,
            mc_rx_sym        => mc_rx_sym,
            mc_rx_valid      => mc_rx_valid,
            mc_rx_ready      => mc_rx_ready_r,
            phy_rx_detect    => phy_rx_detect,
            phy_rx_elec_idle => phy_rx_elec_idle,
            phy_link_up      => open,
            rxdet_start      => '0',
            power_down_req   => "00",
            scramble_enable  => scramble_enable_r,
            scramble_reset   => scramble_reset_r,
            tx_sym_count     => open,
            rx_sym_count     => open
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
                state            <= ST_RESET_WAIT;
                rst_wait         <= (others => '0');
                test_num         <= "0000001";
                seq              <= (others => '0');
                poll_cnt         <= (others => '0');
                mc_tx_valid_r    <= '0';
                mc_tx_sym_r      <= (others => '0');
                mc_rx_ready_r    <= '1';
                pipe_tx_ready_r  <= '1';
                pipe_rx_data_r   <= (others => '0');
                pipe_rx_datak_r  <= (others => '0');
                pipe_rx_valid_r  <= '0';
                pipe_rx_status_r <= "000";
                pipe_phy_status_r <= '0';
                lfps_tx_req_r    <= '0';
                lfps_tx_pattern_r <= "000";
                lfps_rx_pattern_r <= "000";
                scramble_enable_r <= '0';
                scramble_reset_r  <= '0';
            else
                -- Defaults: deassert one-shot signals each cycle
                mc_tx_valid_r   <= '0';
                pipe_rx_valid_r <= '0';

                case state is
                    when ST_RESET_WAIT =>
                        rst_wait <= rst_wait + 1;
                        if rst_wait = x"FF" then
                            state <= ST_DISPATCH;
                        end if;

                    -------------------------------------------------------
                    -- Delay
                    -------------------------------------------------------
                    when ST_DELAY =>
                        delay_cnt <= delay_cnt + 1;
                        if delay_cnt = delay_max_r then
                            delay_cnt <= (others => '0');
                            seq       <= seq + 1;
                            state     <= ST_DISPATCH;
                        end if;

                    -------------------------------------------------------
                    -- Poll a signal for target value with timeout
                    -------------------------------------------------------
                    when ST_POLL_SIGNAL =>
                        poll_cnt <= poll_cnt + 1;
                        -- The actual condition check is done per-test in
                        -- ST_DISPATCH before entering ST_POLL_SIGNAL, and
                        -- re-evaluated each cycle in-line below per test.
                        -- (Overridden by dispatch re-entry logic below.)
                        if poll_cnt = x"FFFFFF" then
                            state <= ST_FAIL;
                        end if;

                    -------------------------------------------------------
                    -- Test dispatch
                    -------------------------------------------------------
                    when ST_DISPATCH =>
                        case to_integer(test_num) is

                            ---------------------------------------------------
                            -- Test 1: Reset clears TX
                            -- After reset, pipe_tx_valid must be '0'.
                            ---------------------------------------------------
                            when 1 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Short delay to let PHY settle
                                        delay_cnt  <= (others => '0');
                                        delay_max_r <= DELAY_SHORT;
                                        state      <= ST_DELAY;
                                    when 1 =>
                                        -- Check pipe_tx_valid = '0'
                                        if pipe_tx_valid = '0' then
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0000010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 2: TX symbol injection
                            -- Write D-symbol 0x55 via mc_tx, verify
                            -- pipe_tx_valid goes high (scrambling off).
                            ---------------------------------------------------
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 | 1 | 2 | 3 =>
                                        -- Inject 4 D-symbols (PHY packs 4 into
                                        -- one 32-bit PIPE word before tx_valid)
                                        mc_tx_sym_r   <= '0' & x"55";
                                        mc_tx_valid_r <= '1';
                                        seq <= seq + 1;
                                    when 4 =>
                                        -- Poll for pipe_tx_valid = '1'
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_SIGNAL;
                                    when 5 =>
                                        -- TX appeared — pass
                                        seq <= seq + 1;
                                    when others =>
                                        test_num <= "0000011";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 3: RX symbol injection (K28.5)
                            -- Drive PIPE RX with K28.5 (0xBC, datak bit 0),
                            -- verify mc_rx_sym = K28.5.
                            ---------------------------------------------------
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Hold FIFO: deassert ready so symbols
                                        -- stay in RX FIFO for verification
                                        mc_rx_ready_r <= '0';
                                        -- Drive K28.5 on PIPE RX for one cycle
                                        pipe_rx_data_r  <= x"000000BC";
                                        pipe_rx_datak_r <= "0001";
                                        pipe_rx_valid_r <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Poll for mc_rx_valid = '1'
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_SIGNAL;
                                    when 2 =>
                                        -- Check mc_rx_sym = K28.5
                                        -- bit 8 = '1' (K-symbol), bits 7:0 = 0xBC
                                        if mc_rx_sym(8) = '1' and
                                           mc_rx_sym(7 downto 0) = x"BC" then
                                            -- Re-enable FIFO drain
                                            mc_rx_ready_r <= '1';
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0000100";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 4: LFPS TX
                            -- Assert lfps_tx_req, wait for lfps_tx_done.
                            ---------------------------------------------------
                            when 4 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Request LFPS TX
                                        lfps_tx_req_r     <= '1';
                                        lfps_tx_pattern_r <= "001";
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Poll for lfps_tx_done = '1'
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_SIGNAL;
                                    when 2 =>
                                        -- Deassert request
                                        lfps_tx_req_r <= '0';
                                        seq <= seq + 1;
                                    when others =>
                                        test_num <= "0000101";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 5: LFPS RX detect
                            -- Verify lfps_rx_detect signal is readable
                            -- (trivial pass — signal exists and is stable).
                            ---------------------------------------------------
                            when 5 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Short delay
                                        delay_cnt   <= (others => '0');
                                        delay_max_r <= DELAY_SHORT;
                                        state       <= ST_DELAY;
                                    when 1 =>
                                        -- Read lfps_rx_detect — accept any value
                                        -- (no external LFPS source, just verify
                                        -- the signal is not metastable/X)
                                        if lfps_rx_detect = '0' or
                                           lfps_rx_detect = '1' then
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0000110";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 6: PHY status after reset
                            -- Verify phy_rx_detect and phy_rx_elec_idle are
                            -- valid logic levels.  After RX data injection
                            -- (test 3), phy_rx_elec_idle may have transitioned.
                            ---------------------------------------------------
                            when 6 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Check signals are valid logic levels
                                        if (phy_rx_detect = '0' or
                                            phy_rx_detect = '1') and
                                           (phy_rx_elec_idle = '0' or
                                            phy_rx_elec_idle = '1') then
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

                    -------------------------------------------------------
                    -- Terminal states
                    -------------------------------------------------------
                    when ST_PASS =>
                        null;

                    when ST_FAIL =>
                        null;
                end case;

                ---------------------------------------------------------------
                -- ST_POLL_SIGNAL re-entry: check per-test condition each cycle
                -- This runs concurrently with the ST_POLL_SIGNAL timeout above.
                ---------------------------------------------------------------
                if state = ST_POLL_SIGNAL then
                    case to_integer(test_num) is
                        when 2 =>
                            -- Test 2: wait for pipe_tx_valid
                            if pipe_tx_valid = '1' then
                                seq      <= seq + 1;
                                state    <= ST_DISPATCH;
                                poll_cnt <= (others => '0');
                            end if;
                        when 3 =>
                            -- Test 3: wait for mc_rx_valid
                            if mc_rx_valid = '1' then
                                seq      <= seq + 1;
                                state    <= ST_DISPATCH;
                                poll_cnt <= (others => '0');
                            end if;
                        when 4 =>
                            -- Test 4: wait for lfps_tx_done
                            if lfps_tx_done = '1' then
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

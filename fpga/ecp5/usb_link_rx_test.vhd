-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_link_rx_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: RX symbol classifier in usb_ss_link_layer
--
-- Tests (4):
--   1: SKP consumed silently (inject K28.3, verify no UPP output)
--   2: Raw D-symbol forwarded to UPP
--   3: SDP brackets data (SDP..EDB consumed, post-SDP D forwarded)
--   4: COM consumed by TS handler
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity usb_link_rx_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_link_rx_test;

architecture rtl of usb_link_rx_test is

    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- UPP interface
    signal upp_rx_sym    : std_logic_vector(8 downto 0);
    signal upp_rx_valid  : std_logic;

    -- PHY interface
    signal phy_rx_sym_r  : std_logic_vector(8 downto 0) := (others => '0');
    signal phy_rx_valid_r: std_logic := '0';

    -- Record interfaces (tie off)
    signal credits_out : credits_core_out_t := CREDITS_CORE_OUT_INIT;
    signal ts_out      : ts_core_out_t := TS_CORE_OUT_INIT;
    signal lcmd_out    : lcmd_core_out_t := LCMD_CORE_OUT_INIT;
    signal hpkt_out    : hpkt_core_out_t := HPKT_CORE_OUT_INIT;

    -- Test FSM
    type state_t is (ST_RESET_WAIT, ST_DISPATCH, ST_DELAY, ST_CHECK, ST_PASS, ST_FAIL);
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait  : unsigned(7 downto 0) := (others => '0');
    signal test_num  : unsigned(6 downto 0) := "0000001";
    signal seq       : unsigned(4 downto 0) := (others => '0');
    signal delay_cnt : unsigned(15 downto 0) := (others => '0');
    signal saved_valid : std_logic := '0';

    -- LED
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_dir : std_logic := '0';

    signal wdog_cnt : unsigned(29 downto 0) := (others => '0');
    constant WDOG_MAX : unsigned(29 downto 0) := to_unsigned(720_000_000 - 1, 30);

begin

    process(sys_clk) begin
        if rising_edge(sys_clk) then
            rst_sr <= rst_sr(2 downto 0) & (not pll_lock);
        end if;
    end process;
    rst <= rst_sr(3);

    process(sys_clk) begin
        if rising_edge(sys_clk) then hb_cnt <= hb_cnt + 1; end if;
    end process;

    u_link : entity work.usb_ss_link_layer
        port map (
            clk              => sys_clk,
            rst              => rst,
            upp_tx_sym       => (others => '0'),
            upp_tx_valid     => '0',
            upp_tx_ready     => open,
            upp_rx_sym       => upp_rx_sym,
            upp_rx_valid     => upp_rx_valid,
            upp_rx_ready     => '1',
            lfps_rx_type     => open,
            phy_rx_detect    => '1',
            phy_rx_elec_idle => '0',
            phy_link_up      => '1',
            phy_status_out   => open,
            credits_from_core => credits_out,
            credits_to_core   => open,
            ts_from_core     => ts_out,
            ts_to_core       => open,
            skp_tx_req       => '0',
            skp_tx_done      => open,
            lcmd_from_core   => lcmd_out,
            lcmd_to_core     => open,
            hpkt_from_core   => hpkt_out,
            hpkt_to_core     => open,
            dpkt_from_core   => DPKT_CORE_OUT_INIT,
            dpkt_to_core     => open,
            phy_tx_sym       => open,
            phy_tx_valid     => open,
            phy_tx_ready     => '1',
            phy_rx_sym       => phy_rx_sym_r,
            phy_rx_valid     => phy_rx_valid_r,
            phy_rx_ready     => open
        );

    -- LED
    process(sys_clk) begin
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

    -- Watchdog
    process(sys_clk) begin
        if rising_edge(sys_clk) then
            if rst = '1' or state = ST_PASS then
                wdog_cnt <= (others => '0');
            elsif wdog_cnt /= WDOG_MAX then
                wdog_cnt <= wdog_cnt + 1;
            end if;
        end if;
    end process;

    -- Test FSM
    process(sys_clk) begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state          <= ST_RESET_WAIT;
                rst_wait       <= (others => '0');
                test_num       <= "0000001";
                seq            <= (others => '0');
                delay_cnt      <= (others => '0');
                phy_rx_sym_r   <= (others => '0');
                phy_rx_valid_r <= '0';
                saved_valid    <= '0';
            else
                phy_rx_valid_r <= '0';  -- default: one-shot

                case state is
                    when ST_RESET_WAIT =>
                        rst_wait <= rst_wait + 1;
                        if rst_wait = x"FF" then state <= ST_DISPATCH; end if;

                    when ST_DELAY =>
                        delay_cnt <= delay_cnt + 1;
                        -- Sample valid during delay
                        if upp_rx_valid = '1' then saved_valid <= '1'; end if;
                        if delay_cnt = x"001F" then
                            delay_cnt <= (others => '0');
                            seq <= seq + 1;
                            state <= ST_DISPATCH;
                        end if;

                    when ST_CHECK =>
                        -- Single cycle check, then advance
                        seq <= seq + 1;
                        state <= ST_DISPATCH;

                    when ST_DISPATCH =>
                        case to_integer(test_num) is
                            -- Test 1: SKP consumed
                            when 1 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        phy_rx_sym_r <= '1' & K28_3;
                                        phy_rx_valid_r <= '1';
                                        saved_valid <= '0';
                                        state <= ST_DELAY;
                                    when 1 =>
                                        if saved_valid = '0' then
                                            seq <= (others => '0');
                                            test_num <= "0000010";
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others => null;
                                end case;

                            -- Test 2: D-symbol forwarded
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        phy_rx_sym_r <= '0' & x"AA";
                                        phy_rx_valid_r <= '1';
                                        saved_valid <= '0';
                                        state <= ST_DELAY;
                                    when 1 =>
                                        if saved_valid = '1' then
                                            seq <= (others => '0');
                                            test_num <= "0000011";
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others => null;
                                end case;

                            -- Test 3: SDP bracket
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        phy_rx_sym_r <= '1' & K28_2;  -- SDP
                                        phy_rx_valid_r <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        phy_rx_sym_r <= '0' & x"11";
                                        phy_rx_valid_r <= '1';
                                        seq <= seq + 1;
                                    when 2 =>
                                        phy_rx_sym_r <= '1' & K28_7;  -- EDB
                                        phy_rx_valid_r <= '1';
                                        saved_valid <= '0';
                                        state <= ST_DELAY;
                                    when 3 =>
                                        -- Now send D-symbol, should forward
                                        phy_rx_sym_r <= '0' & x"BB";
                                        phy_rx_valid_r <= '1';
                                        saved_valid <= '0';
                                        state <= ST_DELAY;
                                    when 4 =>
                                        if saved_valid = '1' then
                                            seq <= (others => '0');
                                            test_num <= "0000100";
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others => null;
                                end case;

                            -- Test 4: COM consumed
                            when 4 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        phy_rx_sym_r <= '1' & K28_5;
                                        phy_rx_valid_r <= '1';
                                        saved_valid <= '0';
                                        state <= ST_DELAY;
                                    when 1 =>
                                        if saved_valid = '0' then
                                            state <= ST_PASS;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others => null;
                                end case;

                            when others => state <= ST_PASS;
                        end case;

                    when ST_PASS | ST_FAIL => null;
                end case;

                if wdog_cnt = WDOG_MAX and state /= ST_PASS then
                    state <= ST_FAIL;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

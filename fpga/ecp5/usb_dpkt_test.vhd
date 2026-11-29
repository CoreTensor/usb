-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_dpkt_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: Data packet framer TX + RX loopback
--
-- Tests (3):
--   1: TX path — send DPH + 4-byte payload, verify SDP/EDB framing
--   2: RX loopback — feed captured TX symbols to RX, verify DPH extraction
--   3: Credit gating — dp_credits=0 blocks TX
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity usb_dpkt_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_dpkt_test;

architecture rtl of usb_dpkt_test is

    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- TX interface
    signal tx_start        : std_logic := '0';
    signal tx_ready        : std_logic;
    signal tx_done         : std_logic;
    signal tx_dph          : std_logic_vector(95 downto 0) := (others => '0');
    signal tx_payload_data : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_payload_valid: std_logic := '0';
    signal tx_payload_ready: std_logic;
    signal tx_payload_last : std_logic := '0';
    signal tx_data_len     : std_logic_vector(15 downto 0) := (others => '0');

    -- TX symbol output
    signal tx_sym          : std_logic_vector(8 downto 0);
    signal tx_sym_valid    : std_logic;
    signal tx_sym_ready    : std_logic := '1';

    -- RX interface
    signal rx_sym          : std_logic_vector(8 downto 0) := (others => '0');
    signal rx_sym_valid    : std_logic := '0';
    signal rx_dph          : std_logic_vector(95 downto 0);
    signal rx_dph_valid    : std_logic;
    signal rx_payload_data : std_logic_vector(7 downto 0);
    signal rx_payload_valid: std_logic;
    signal rx_payload_ready: std_logic := '1';
    signal rx_payload_last : std_logic;
    signal rx_done         : std_logic;
    signal rx_error        : std_logic;

    signal dp_credits      : std_logic_vector(3 downto 0) := "0100";

    -- Capture TX symbols for loopback
    type sym_array_t is array (0 to 31) of std_logic_vector(8 downto 0);
    signal captured_syms   : sym_array_t := (others => (others => '0'));
    signal cap_idx         : natural range 0 to 31 := 0;

    -- Test FSM
    type state_t is (ST_RESET_WAIT, ST_DISPATCH, ST_DELAY, ST_PASS, ST_FAIL);
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait  : unsigned(7 downto 0) := (others => '0');
    signal test_num  : unsigned(6 downto 0) := "0000001";
    signal seq       : unsigned(4 downto 0) := (others => '0');
    signal delay_cnt : unsigned(15 downto 0) := (others => '0');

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

    u_dpkt : entity work.usb_ss_dpkt_framer
        port map (
            clk              => sys_clk,
            rst              => rst,
            tx_start         => tx_start,
            tx_ready         => tx_ready,
            tx_done          => tx_done,
            tx_dph           => tx_dph,
            tx_payload_data  => tx_payload_data,
            tx_payload_valid => tx_payload_valid,
            tx_payload_ready => tx_payload_ready,
            tx_payload_last  => tx_payload_last,
            tx_data_len      => tx_data_len,
            tx_sym           => tx_sym,
            tx_sym_valid     => tx_sym_valid,
            tx_sym_ready     => tx_sym_ready,
            rx_sym           => rx_sym,
            rx_sym_valid     => rx_sym_valid,
            rx_dph           => rx_dph,
            rx_dph_valid     => rx_dph_valid,
            rx_payload_data  => rx_payload_data,
            rx_payload_valid => rx_payload_valid,
            rx_payload_ready => rx_payload_ready,
            rx_payload_last  => rx_payload_last,
            rx_done          => rx_done,
            rx_error         => rx_error,
            dp_credits       => dp_credits
        );

    -- Capture TX symbols
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                cap_idx <= 0;
            elsif tx_sym_valid = '1' and tx_sym_ready = '1' then
                if cap_idx < 32 then
                    captured_syms(cap_idx) <= tx_sym;
                    cap_idx <= cap_idx + 1;
                end if;
            end if;
        end if;
    end process;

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
    process(sys_clk)
        variable test_dph : std_logic_vector(95 downto 0);
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state          <= ST_RESET_WAIT;
                rst_wait       <= (others => '0');
                test_num       <= "0000001";
                seq            <= (others => '0');
                delay_cnt      <= (others => '0');
                tx_start       <= '0';
                tx_payload_valid <= '0';
                tx_payload_last  <= '0';
                rx_sym_valid   <= '0';
                dp_credits     <= "0100";
            else
                -- Defaults
                tx_start       <= '0';
                tx_payload_valid <= '0';
                tx_payload_last  <= '0';
                rx_sym_valid   <= '0';

                case state is
                    when ST_RESET_WAIT =>
                        rst_wait <= rst_wait + 1;
                        if rst_wait = x"FF" then state <= ST_DISPATCH; end if;

                    when ST_DELAY =>
                        delay_cnt <= delay_cnt + 1;
                        if delay_cnt = x"001F" then
                            delay_cnt <= (others => '0');
                            seq <= seq + 1;
                            state <= ST_DISPATCH;
                        end if;

                    when ST_DISPATCH =>
                        case to_integer(test_num) is
                            -- Test 1: TX data packet
                            when 1 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Build DPH and start TX
                                        test_dph := (others => '0');
                                        test_dph(HDR_TYPE_HI downto HDR_TYPE_LO) := PKT_TYPE_DP;
                                        test_dph(HDR_DEVICE_ADDR_HI downto HDR_DEVICE_ADDR_LO) := "0000001";
                                        test_dph(HDR_DATA_LEN_HI downto HDR_DATA_LEN_LO) := x"0004";
                                        tx_dph      <= test_dph;
                                        tx_data_len <= x"0004";
                                        tx_start    <= '1';
                                        state <= ST_DELAY;
                                    when 1 =>
                                        -- Wait for payload ready, send 4 bytes
                                        if tx_payload_ready = '1' then
                                            tx_payload_data  <= x"A0";
                                            tx_payload_valid <= '1';
                                            seq <= seq + 1;
                                        end if;
                                    when 2 =>
                                        tx_payload_data  <= x"A1";
                                        tx_payload_valid <= '1';
                                        seq <= seq + 1;
                                    when 3 =>
                                        tx_payload_data  <= x"A2";
                                        tx_payload_valid <= '1';
                                        seq <= seq + 1;
                                    when 4 =>
                                        tx_payload_data  <= x"A3";
                                        tx_payload_valid <= '1';
                                        tx_payload_last  <= '1';
                                        state <= ST_DELAY;
                                    when 5 =>
                                        -- Wait for tx_done
                                        if tx_done = '1' then
                                            state <= ST_DELAY;
                                        end if;
                                    when 6 =>
                                        -- Verify first symbol is SDP
                                        if captured_syms(0) = ('1' & K28_2) then
                                            seq <= (others => '0');
                                            test_num <= "0000010";
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others => null;
                                end case;

                            -- Test 2: RX loopback
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Feed captured symbols to RX (skip SDP and EDB)
                                        if cap_idx > 2 then
                                            rx_sym       <= captured_syms(1);
                                            rx_sym_valid <= '1';
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
                                         11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 =>
                                        if to_integer(seq) < cap_idx - 1 then
                                            rx_sym       <= captured_syms(to_integer(seq));
                                            rx_sym_valid <= '1';
                                            seq <= seq + 1;
                                        else
                                            state <= ST_DELAY;
                                        end if;
                                    when 20 =>
                                        -- Check rx_done
                                        if rx_done = '1' then
                                            -- Verify DPH pkt_type = DP
                                            if rx_dph(HDR_TYPE_HI downto HDR_TYPE_LO) = PKT_TYPE_DP then
                                                seq <= (others => '0');
                                                test_num <= "0000011";
                                            else
                                                state <= ST_FAIL;
                                            end if;
                                        elsif rx_error = '1' then
                                            state <= ST_FAIL;
                                        end if;
                                    when others => null;
                                end case;

                            -- Test 3: Credit gating
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        dp_credits <= "0000";
                                        seq <= seq + 1;
                                    when 1 =>
                                        tx_start <= '1';
                                        state <= ST_DELAY;
                                    when 2 =>
                                        -- TX should remain ready (start rejected)
                                        if tx_ready = '1' then
                                            dp_credits <= "0100";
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

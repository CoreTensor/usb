-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_usb_ss_dpkt_framer.vhd
-- Standard: VHDL-2008
-- Test: USB 3.0 data packet framer TX + RX paths

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity tb_usb_ss_dpkt_framer is
end entity tb_usb_ss_dpkt_framer;

architecture sim of tb_usb_ss_dpkt_framer is
    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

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

    -- Capture TX symbols for loopback to RX
    type sym_array_t is array (0 to 63) of std_logic_vector(8 downto 0);
    signal captured_syms   : sym_array_t := (others => (others => '0'));
    signal cap_idx         : natural := 0;

begin
    clk <= not clk after CLK_PERIOD / 2;

    uut : entity work.usb_ss_dpkt_framer
        port map (
            clk              => clk,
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
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                cap_idx <= 0;
            elsif tx_sym_valid = '1' and tx_sym_ready = '1' then
                if cap_idx < 64 then
                    captured_syms(cap_idx) <= tx_sym;
                    cap_idx <= cap_idx + 1;
                end if;
            end if;
        end if;
    end process;

    test_proc : process
        -- Build a simple DPH: pkt_type=DP (9), dev_addr=1, data_len=4
        variable test_dph : std_logic_vector(95 downto 0) := (others => '0');
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        report "=== tb_usb_ss_dpkt_framer: Starting tests ===" severity note;

        -----------------------------------------------------------------------
        -- Test 1: TX path — Send DPH + 4-byte payload
        -----------------------------------------------------------------------
        report "Test 1: TX data packet" severity note;

        -- Build DPH
        test_dph := (others => '0');
        test_dph(HDR_TYPE_HI downto HDR_TYPE_LO) := PKT_TYPE_DP;
        test_dph(HDR_DEVICE_ADDR_HI downto HDR_DEVICE_ADDR_LO) := "0000001";
        test_dph(HDR_DATA_LEN_HI downto HDR_DATA_LEN_LO) := x"0004";

        tx_dph      <= test_dph;
        tx_data_len <= x"0004";  -- 4 bytes payload
        tx_start    <= '1';
        wait until rising_edge(clk);
        tx_start    <= '0';

        -- Wait for TX_PAYLOAD state, then provide payload
        wait until tx_payload_ready = '1' for CLK_PERIOD * 30;
        assert tx_payload_ready = '1'
            report "TX should request payload" severity error;

        -- Send 4 payload bytes
        for i in 0 to 3 loop
            tx_payload_data  <= std_logic_vector(to_unsigned(16#A0# + i, 8));
            tx_payload_valid <= '1';
            if i = 3 then
                tx_payload_last <= '1';
            end if;
            wait until rising_edge(clk);
        end loop;
        tx_payload_valid <= '0';
        tx_payload_last  <= '0';

        -- Wait for tx_done
        wait until tx_done = '1' for CLK_PERIOD * 30;
        assert tx_done = '1'
            report "TX should complete" severity error;

        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Verify captured symbols
        -- Symbol 0: SDP (K28.2)
        assert captured_syms(0) = ('1' & K28_2)
            report "First symbol should be SDP" severity error;

        -- Symbols 1-12: DPH bytes (12 bytes)
        -- Last symbol before payload should be DPH byte 11

        -- Check cap_idx: should be 1(SDP) + 12(DPH) + 4(payload) + 4(CRC) + 1(EDB) = 22
        report "  Captured " & integer'image(cap_idx) & " symbols" severity note;
        assert cap_idx = 22
            report "Expected 22 symbols, got " & integer'image(cap_idx) severity error;

        -- Last symbol: EDB
        assert captured_syms(cap_idx - 1) = ('1' & K28_7)
            report "Last symbol should be EDB" severity error;

        report "  TX packet: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 2: RX path — Feed captured symbols back
        -----------------------------------------------------------------------
        report "Test 2: RX data packet (loopback)" severity note;

        -- Feed captured symbols to RX (skip SDP, which is stripped by classifier)
        for i in 1 to cap_idx - 2 loop  -- Skip SDP (0) and EDB (last)
            wait until rising_edge(clk);
            rx_sym       <= captured_syms(i);
            rx_sym_valid <= '1';
        end loop;
        wait until rising_edge(clk);
        rx_sym_valid <= '0';

        -- Wait for rx_done or rx_error
        wait until (rx_done = '1' or rx_error = '1') for CLK_PERIOD * 30;

        assert rx_done = '1'
            report "RX should complete without error" severity error;
        assert rx_error = '0'
            report "RX should not flag error" severity error;

        -- Verify DPH was extracted (check pkt_type field)
        assert rx_dph(HDR_TYPE_HI downto HDR_TYPE_LO) = PKT_TYPE_DP
            report "RX DPH pkt_type should be DP" severity error;

        report "  RX loopback: PASS" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Credit gating — dp_credits=0 should block TX
        -----------------------------------------------------------------------
        report "Test 3: Credit gating" severity note;

        dp_credits <= "0000";
        wait until rising_edge(clk);

        tx_start <= '1';
        wait until rising_edge(clk);
        tx_start <= '0';
        wait for CLK_PERIOD * 5;

        assert tx_ready = '1'
            report "TX should remain ready (start rejected)" severity error;

        dp_credits <= "0100";
        wait for CLK_PERIOD * 2;

        report "  Credit gating: PASS" severity note;

        wait for CLK_PERIOD * 5;

        report "=== tb_usb_ss_dpkt_framer: ALL TESTS PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: tb_usb_ss_link_layer.vhd
-- Standard: VHDL-2008
-- Testbench for USB 3.0 SuperSpeed link layer

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity tb_usb_ss_link_layer is
end entity tb_usb_ss_link_layer;

architecture sim of tb_usb_ss_link_layer is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- UPP interface
    signal upp_tx_sym : std_logic_vector(8 downto 0) := (others => '0');
    signal upp_tx_valid : std_logic := '0';
    signal upp_tx_ready : std_logic;
    signal upp_rx_sym : std_logic_vector(8 downto 0);
    signal upp_rx_valid : std_logic;
    signal upp_rx_ready : std_logic := '1';

    -- LCMD interface
    signal lcmd_from_core : lcmd_core_out_t := LCMD_CORE_OUT_INIT;
    signal lcmd_to_core   : lcmd_core_in_t;

    -- LFPS interface
    signal lfps_rx_type : std_logic_vector(2 downto 0);

    -- Header interface
    signal hpkt_from_core : hpkt_core_out_t := HPKT_CORE_OUT_INIT;
    signal hpkt_to_core   : hpkt_core_in_t;

    -- PHY interface
    signal phy_tx_sym : std_logic_vector(8 downto 0);
    signal phy_tx_valid : std_logic;
    signal phy_tx_ready : std_logic := '1';
    signal phy_rx_sym : std_logic_vector(8 downto 0) := (others => '0');
    signal phy_rx_valid : std_logic := '0';
    signal phy_rx_ready : std_logic;
    signal phy_link_up : std_logic := '1';
    signal phy_status_out : std_logic_vector(2 downto 0);

    -- Credit interface
    signal credits_from_core : credits_core_out_t := CREDITS_CORE_OUT_INIT;
    signal credits_to_core   : credits_core_in_t;

    -- TS interface
    signal ts_from_core : ts_core_out_t := TS_CORE_OUT_INIT;
    signal ts_to_core   : ts_core_in_t;

    signal phy_rx_detect : std_logic := '0';
    signal phy_rx_elec_idle : std_logic := '0';
    signal skp_tx_req : std_logic := '0';
    signal skp_tx_done : std_logic;

    -- Symbol capture
    type sym_array_t is array (natural range <>) of std_logic_vector(8 downto 0);
    signal tx_syms : sym_array_t(0 to 63);
    signal tx_sym_count : natural := 0;
    signal tx_sym_reset : std_logic := '0';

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

    dut : entity work.usb_ss_link_layer
        port map (
            clk => clk,
            rst => rst,
            upp_tx_sym => upp_tx_sym,
            upp_tx_valid => upp_tx_valid,
            upp_tx_ready => upp_tx_ready,
            upp_rx_sym => upp_rx_sym,
            upp_rx_valid => upp_rx_valid,
            upp_rx_ready => upp_rx_ready,
            lfps_rx_type => lfps_rx_type,
            credits_from_core => credits_from_core,
            credits_to_core => credits_to_core,
            ts_from_core => ts_from_core,
            ts_to_core => ts_to_core,
            skp_tx_req => skp_tx_req,
            skp_tx_done => skp_tx_done,
            lcmd_from_core => lcmd_from_core,
            lcmd_to_core => lcmd_to_core,
            hpkt_from_core => hpkt_from_core,
            hpkt_to_core => hpkt_to_core,
            dpkt_from_core => DPKT_CORE_OUT_INIT,
            dpkt_to_core => open,
            phy_tx_sym => phy_tx_sym,
            phy_tx_valid => phy_tx_valid,
            phy_tx_ready => phy_tx_ready,
            phy_rx_sym => phy_rx_sym,
            phy_rx_valid => phy_rx_valid,
            phy_rx_ready => phy_rx_ready,
            phy_rx_detect => phy_rx_detect,
            phy_rx_elec_idle => phy_rx_elec_idle,
            phy_link_up => phy_link_up,
            phy_status_out => phy_status_out
        );

    -- Symbol capture process
    sym_cap : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or tx_sym_reset = '1' then
                tx_sym_count <= 0;
            elsif phy_tx_valid = '1' and phy_tx_ready = '1' then
                if tx_sym_count < tx_syms'length then
                    tx_syms(tx_sym_count) <= phy_tx_sym;
                    tx_sym_count <= tx_sym_count + 1;
                end if;
            end if;
        end if;
    end process;

    stim : process
    begin
        rst <= '1';
        wait_cycles(5);
        rst <= '0';
        wait_cycles(5);

        -----------------------------------------------------------------------
        -- Test 1: LCMD TX — verify SLC + command byte + pad symbols
        -----------------------------------------------------------------------
        report "Test 1: LCMD TX symbol sequence" severity note;
        tx_sym_reset <= '1';
        wait_cycles(1);
        tx_sym_reset <= '0';
        wait_cycles(1);

        lcmd_from_core.req <= '1';
        lcmd_from_core.typ <= "10";  -- LBAD
        lcmd_from_core.param <= x"00";
        wait until lcmd_to_core.done = '1';
        lcmd_from_core.req <= '0';
        wait_cycles(2);

        -- LCMD: 4 symbols (SLC + cmd_byte + pad + pad)
        check(tx_sym_count = 4, "LCMD TX should emit 4 symbols");
        check(tx_syms(0) = ('1' & K27_7), "LCMD sym[0] = SLC (K27.7)");
        check(tx_syms(1)(8) = '0', "LCMD sym[1] is data symbol");
        check(tx_syms(1)(7 downto 0) = LCMD_LBAD, "LCMD sym[1] = LBAD byte");

        -----------------------------------------------------------------------
        -- Test 2: TS1 TX — verify 16 symbols emitted
        -----------------------------------------------------------------------
        report "Test 2: TS1 TX symbol output" severity note;
        tx_sym_reset <= '1';
        wait_cycles(1);
        tx_sym_reset <= '0';
        wait_cycles(1);

        ts_from_core.tx_req <= '1';
        ts_from_core.tx_type <= '0';  -- TS1
        ts_from_core.tx_training_ctl <= x"00";
        wait until ts_to_core.tx_done = '1';
        ts_from_core.tx_req <= '0';
        wait_cycles(2);

        check(tx_sym_count = 16, "TS1 TX should emit 16 symbols");
        -- First symbol is COM (K28.5) with K-flag
        check(tx_syms(0) = ('1' & K28_5), "TS1 sym[0] = COM");

        -----------------------------------------------------------------------
        -- Test 3: SKP TX — verify COM + 3 SKP symbols
        -----------------------------------------------------------------------
        report "Test 3: SKP TX symbol output" severity note;
        tx_sym_reset <= '1';
        wait_cycles(1);
        tx_sym_reset <= '0';
        wait_cycles(1);

        skp_tx_req <= '1';
        wait until skp_tx_done = '1';
        skp_tx_req <= '0';
        wait_cycles(2);

        check(tx_sym_count = 4, "SKP TX should emit 4 symbols");
        check(tx_syms(0) = ('1' & K28_5), "SKP sym[0] = COM");
        check(tx_syms(1) = ('1' & K28_3), "SKP sym[1] = SKP");
        check(tx_syms(2) = ('1' & K28_3), "SKP sym[2] = SKP");
        check(tx_syms(3) = ('1' & K28_3), "SKP sym[3] = SKP");

        -----------------------------------------------------------------------
        -- Test 4: Header packet TX
        -----------------------------------------------------------------------
        report "Test 4: Header packet TX" severity note;
        tx_sym_reset <= '1';
        wait_cycles(1);
        tx_sym_reset <= '0';
        wait_cycles(1);

        hpkt_from_core.tx_data <= x"123456789ABCDEF012345678";
        hpkt_from_core.tx_valid <= '1';
        wait until hpkt_to_core.tx_done = '1';
        hpkt_from_core.tx_valid <= '0';
        wait_cycles(2);

        -- Header packet: 12 symbols (12 bytes)
        check(tx_sym_count = 12, "HPKT TX should emit 12 symbols");
        -- First byte is data symbol
        check(tx_syms(0)(8) = '0', "HPKT sym[0] is data symbol");

        -----------------------------------------------------------------------
        -- Test 5: Header packet RX
        -----------------------------------------------------------------------
        report "Test 5: Header packet RX" severity note;
        phy_rx_valid <= '1';
        for i in 0 to 11 loop
            case i is
                when 0 => phy_rx_sym <= "1" & K28_6;  -- SHP (Start Header Packet)
                when 1 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(15 downto 8);
                when 2 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(23 downto 16);
                when 3 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(31 downto 24);
                when 4 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(39 downto 32);
                when 5 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(47 downto 40);
                when 6 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(55 downto 48);
                when 7 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(63 downto 56);
                when 8 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(71 downto 64);
                when 9 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(79 downto 72);
                when 10 => phy_rx_sym <= "0" & hpkt_from_core.tx_data(87 downto 80);
                when others => phy_rx_sym <= "0" & hpkt_from_core.tx_data(95 downto 88);
            end case;
            wait_cycles(1);
        end loop;
        phy_rx_valid <= '0';
        wait until hpkt_to_core.rx_valid = '1' for 1 us;
        check(hpkt_to_core.rx_valid = '1', "Header RX should be valid");

        -----------------------------------------------------------------------
        -- Test 6: Credit tracking — initial credits
        -----------------------------------------------------------------------
        report "Test 6: Credit tracking" severity note;
        check(credits_to_core.hp = "0100", "Initial HP credits = 4");
        check(credits_to_core.dp = "0100", "Initial DP credits = 4");

        -- Write new HP credit value
        credits_from_core.hp <= "0010";
        credits_from_core.sel <= '0';  -- HP
        credits_from_core.wr <= '1';
        wait_cycles(1);
        credits_from_core.wr <= '0';
        wait_cycles(1);
        check(credits_to_core.hp = "0010", "HP credits updated to 2");

        -- Write new DP credit value
        credits_from_core.dp <= "0011";
        credits_from_core.sel <= '1';  -- DP
        credits_from_core.wr <= '1';
        wait_cycles(1);
        credits_from_core.wr <= '0';
        wait_cycles(1);
        check(credits_to_core.dp = "0011", "DP credits updated to 3");

        -----------------------------------------------------------------------
        -- Test 7: PHY status passthrough
        -----------------------------------------------------------------------
        report "Test 7: PHY status passthrough" severity note;
        phy_rx_detect <= '1';
        phy_rx_elec_idle <= '0';
        -- phy_link_up already '1'
        wait_cycles(1);
        check(phy_status_out = "101", "PHY status = link_up & !elec_idle & rx_detect");

        report "=== USB SS LINK LAYER TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

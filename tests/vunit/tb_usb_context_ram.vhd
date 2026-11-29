-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- USB Context RAM Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_usb_context_ram is
end entity tb_usb_context_ram;

architecture sim of tb_usb_context_ram is
    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';

    signal rd_en    : std_logic := '0';
    signal rd_addr  : std_logic_vector(12 downto 0) := (others => '0');
    signal rd_valid : std_logic;
    signal rd_data  : std_logic_vector(127 downto 0);

    signal wr_en    : std_logic := '0';
    signal wr_addr  : std_logic_vector(12 downto 0) := (others => '0');
    signal wr_data  : std_logic_vector(127 downto 0) := (others => '0');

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

begin
    clk <= not clk after 5 ns;

    uut : entity work.usb_context_ram
        generic map (
            ADDR_WIDTH => 13,
            DATA_WIDTH => 128
        )
        port map (
            clk     => clk,
            rst     => rst,
            rd_en   => rd_en,
            rd_addr => rd_addr,
            rd_valid => rd_valid,
            rd_data => rd_data,
            wr_en   => wr_en,
            wr_addr => wr_addr,
            wr_data => wr_data
        );

    stim : process
    begin
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Test 1: Write then read same address
        report "Test 1: Write then read address 0" severity note;
        wr_en   <= '1';
        wr_addr <= std_logic_vector(to_unsigned(0, 13));
        wr_data <= x"DEADBEEF_12345678_AABBCCDD_11223344";
        wait until rising_edge(clk);
        wr_en <= '0';

        -- Read back (1-cycle latency)
        rd_en   <= '1';
        rd_addr <= std_logic_vector(to_unsigned(0, 13));
        wait until rising_edge(clk);
        rd_en <= '0';
        wait until rising_edge(clk);
        check(rd_valid = '1', "rd_valid should be 1");
        check(rd_data = x"DEADBEEF_12345678_AABBCCDD_11223344",
              "Read data mismatch at addr 0");

        -- Test 2: Write and read different addresses (slot 0 EP 0, slot 1 EP 3)
        report "Test 2: Multiple addresses" severity note;
        -- Slot 0, EP 0 = addr 0 (already written)
        -- Slot 1, EP 3 = addr 1*32 + 3 = 35
        wr_en   <= '1';
        wr_addr <= std_logic_vector(to_unsigned(35, 13));
        wr_data <= x"CAFEBABE_FACE1234_5678ABCD_EF009876";
        wait until rising_edge(clk);
        wr_en <= '0';

        -- Read addr 35
        rd_en   <= '1';
        rd_addr <= std_logic_vector(to_unsigned(35, 13));
        wait until rising_edge(clk);
        rd_en <= '0';
        wait until rising_edge(clk);
        check(rd_valid = '1', "rd_valid for addr 35");
        check(rd_data = x"CAFEBABE_FACE1234_5678ABCD_EF009876",
              "Read data mismatch at addr 35");

        -- Verify addr 0 still intact
        rd_en   <= '1';
        rd_addr <= std_logic_vector(to_unsigned(0, 13));
        wait until rising_edge(clk);
        rd_en <= '0';
        wait until rising_edge(clk);
        check(rd_valid = '1', "rd_valid for addr 0 re-read");
        check(rd_data = x"DEADBEEF_12345678_AABBCCDD_11223344",
              "Addr 0 data should be unchanged");

        -- Test 3: Boundary address (max = 8191)
        report "Test 3: Boundary address (max)" severity note;
        wr_en   <= '1';
        wr_addr <= std_logic_vector(to_unsigned(8191, 13));
        wr_data <= x"FFFFFFFF_EEEEEEEE_DDDDDDDD_CCCCCCCC";
        wait until rising_edge(clk);
        wr_en <= '0';

        rd_en   <= '1';
        rd_addr <= std_logic_vector(to_unsigned(8191, 13));
        wait until rising_edge(clk);
        rd_en <= '0';
        wait until rising_edge(clk);
        check(rd_valid = '1', "rd_valid for max addr");
        check(rd_data = x"FFFFFFFF_EEEEEEEE_DDDDDDDD_CCCCCCCC",
              "Read data mismatch at max addr");

        -- Test 4: Overwrite existing address
        report "Test 4: Overwrite" severity note;
        wr_en   <= '1';
        wr_addr <= std_logic_vector(to_unsigned(0, 13));
        wr_data <= x"00000000_00000000_00000000_00000001";
        wait until rising_edge(clk);
        wr_en <= '0';

        rd_en   <= '1';
        rd_addr <= std_logic_vector(to_unsigned(0, 13));
        wait until rising_edge(clk);
        rd_en <= '0';
        wait until rising_edge(clk);
        check(rd_valid = '1', "rd_valid for overwrite");
        check(rd_data = x"00000000_00000000_00000000_00000001",
              "Overwrite data mismatch");

        -- Test 5: Read with no prior enable gives rd_valid = 0
        report "Test 5: rd_valid deasserts when not reading" severity note;
        wait until rising_edge(clk);
        check(rd_valid = '0', "rd_valid should be 0 when no read issued");

        -- Test 6: Back-to-back reads
        report "Test 6: Back-to-back reads" severity note;
        rd_en   <= '1';
        rd_addr <= std_logic_vector(to_unsigned(0, 13));
        wait until rising_edge(clk);
        rd_addr <= std_logic_vector(to_unsigned(35, 13));
        wait until rising_edge(clk);
        rd_en <= '0';
        -- First read result
        check(rd_valid = '1', "Back-to-back read 1 valid");
        check(rd_data = x"00000000_00000000_00000000_00000001",
              "Back-to-back read 1 data (addr 0)");
        wait until rising_edge(clk);
        -- Second read result
        check(rd_valid = '1', "Back-to-back read 2 valid");
        check(rd_data = x"CAFEBABE_FACE1234_5678ABCD_EF009876",
              "Back-to-back read 2 data (addr 35)");

        report "All context RAM tests passed" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

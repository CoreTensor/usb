-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: usb_context_ram.vhd
-- Standard: VHDL-2008
-- USB Context RAM: 256 slots x 32 endpoints x 128-bit contexts
-- Total: 8192 x 128-bit = 128 KB

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.safe_numeric_pkg.all;

entity usb_context_ram is
    generic (
        -- Address width: 13 bits = 8192 entries (slot*32 + ep)
        ADDR_WIDTH : natural := 13;
        DATA_WIDTH : natural := 128
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- Read port (for LCTX instruction)
        rd_en       : in  std_logic;
        rd_addr     : in  std_logic_vector(ADDR_WIDTH-1 downto 0);
        rd_valid    : out std_logic;
        rd_data     : out std_logic_vector(DATA_WIDTH-1 downto 0);

        -- Write port (for SCTX instruction)
        wr_en       : in  std_logic;
        wr_addr     : in  std_logic_vector(ADDR_WIDTH-1 downto 0);
        wr_data     : in  std_logic_vector(DATA_WIDTH-1 downto 0)
    );
end entity usb_context_ram;

architecture rtl of usb_context_ram is
    -- Memory array: 8192 entries of 128 bits
    constant MEM_DEPTH : natural := 2**ADDR_WIDTH;
    type mem_t is array (0 to MEM_DEPTH-1) of std_logic_vector(DATA_WIDTH-1 downto 0);
    signal mem : mem_t := (others => (others => '0'));

    -- Read pipeline
    signal rd_valid_r : std_logic := '0';
    signal rd_data_r  : std_logic_vector(DATA_WIDTH-1 downto 0) := (others => '0');

begin
    rd_valid <= rd_valid_r;
    rd_data <= rd_data_r;

    -- Synchronous write
    process (clk)
    begin
        if rising_edge(clk) then
            if wr_en = '1' then
                mem(safe_to_nat(unsigned(wr_addr))) <= wr_data;
            end if;
        end if;
    end process;

    -- Synchronous read (unconditional for BRAM inference)
    process (clk)
    begin
        if rising_edge(clk) then
            rd_data_r <= mem(safe_to_nat(unsigned(rd_addr)));
            if rst = '1' then
                rd_valid_r <= '0';
            else
                rd_valid_r <= rd_en;
            end if;
        end if;
    end process;

end architecture rtl;

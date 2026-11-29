-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: usb_crc_pkg.vhd
-- Standard: VHDL-2008
-- CRC helpers for USB protocol blocks

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package usb_crc_pkg is
    -- CRC-16 calculation (USB polynomial 0x1021, MSB-first)
    function crc16_update(
        crc_in  : std_logic_vector(15 downto 0);
        data_in : std_logic_vector(7 downto 0)
    ) return std_logic_vector;

    -- CRC-32 calculation (MPEG-2 polynomial 0x04C11DB7, MSB-first)
    function crc32_update(
        crc_in  : std_logic_vector(31 downto 0);
        data_in : std_logic_vector(7 downto 0)
    ) return std_logic_vector;

    -- CRC-5 calculation (polynomial x^5 + x^2 + 1, MSB-first)
    function crc5_update(
        crc_in : std_logic_vector(4 downto 0);
        bit_in : std_logic
    ) return std_logic_vector;
end package usb_crc_pkg;

package body usb_crc_pkg is
    function crc16_update(
        crc_in  : std_logic_vector(15 downto 0);
        data_in : std_logic_vector(7 downto 0)
    ) return std_logic_vector is
        variable crc_work  : std_logic_vector(15 downto 0) := crc_in;
        variable data_work : std_logic_vector(7 downto 0) := data_in;
    begin
        for i in 0 to 7 loop
            if (crc_work(15) xor data_work(7)) = '1' then
                crc_work := (crc_work(14 downto 0) & '0') xor x"1021";
            else
                crc_work := crc_work(14 downto 0) & '0';
            end if;
            data_work := data_work(6 downto 0) & '0';
        end loop;
        return crc_work;
    end function;

    function crc32_update(
        crc_in  : std_logic_vector(31 downto 0);
        data_in : std_logic_vector(7 downto 0)
    ) return std_logic_vector is
        variable crc_work  : std_logic_vector(31 downto 0) := crc_in;
        variable data_work : std_logic_vector(7 downto 0) := data_in;
    begin
        for i in 0 to 7 loop
            if (crc_work(31) xor data_work(7)) = '1' then
                crc_work := (crc_work(30 downto 0) & '0') xor x"04C11DB7";
            else
                crc_work := crc_work(30 downto 0) & '0';
            end if;
            data_work := data_work(6 downto 0) & '0';
        end loop;
        return crc_work;
    end function;

    function crc5_update(
        crc_in : std_logic_vector(4 downto 0);
        bit_in : std_logic
    ) return std_logic_vector is
        variable crc_work : std_logic_vector(4 downto 0) := crc_in;
        variable bit_work : std_logic := bit_in;
    begin
        if (crc_work(4) xor bit_work) = '1' then
            crc_work := (crc_work(3 downto 0) & '0') xor "00101";
        else
            crc_work := crc_work(3 downto 0) & '0';
        end if;
        return crc_work;
    end function;
end package body usb_crc_pkg;

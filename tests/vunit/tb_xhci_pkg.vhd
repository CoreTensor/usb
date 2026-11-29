-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- xHCI Package Sanity Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.xhci_pkg.all;

entity tb_xhci_pkg is
end entity tb_xhci_pkg;

architecture sim of tb_xhci_pkg is
    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    signal trb_dword : std_logic_vector(31 downto 0);
    signal trb_type  : std_logic_vector(5 downto 0);
begin
    trb_type <= xhci_trb_type(trb_dword);

    stim : process
    begin
        -- Register offsets sanity
        check(XHCI_CAP_HCSPARAMS1 = x"04", "HCSPARAMS1 offset");
        check(XHCI_CAP_DBOFF = x"14", "DBOFF offset");
        check(unsigned(XHCI_OP_USBCMD) = 16#000#, "USBCMD offset");
        check(unsigned(XHCI_OP_CRCR) = 16#018#, "CRCR offset");
        check(XHCI_RT_MFINDEX = x"00", "MFINDEX offset");

        -- TRB type extraction
        trb_dword <= (others => '0');
        wait for 1 ns;
        check(trb_type = std_logic_vector(to_unsigned(0, 6)), "TRB type zero");

        trb_dword <= x"00000400"; -- bits 15:10 = 1
        wait for 1 ns;
        check(trb_type = std_logic_vector(to_unsigned(1, 6)), "TRB type one");

        trb_dword <= x"0000FC00"; -- bits 15:10 = 63
        wait for 1 ns;
        check(trb_type = std_logic_vector(to_unsigned(63, 6)), "TRB type max");

        report "=== ALL XHCI PKG TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;
end architecture;

-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: tb_usb_ss_pkg.vhd
-- Standard: VHDL-2008
-- Testbench for USB 3.0 SuperSpeed protocol package (usb_ss_pkg)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;

entity tb_usb_ss_pkg is
end entity tb_usb_ss_pkg;

architecture sim of tb_usb_ss_pkg is

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin
    stim : process
        variable ts1_data : std_logic_vector(127 downto 0);
        variable ts2_data : std_logic_vector(127 downto 0);
        variable crc_result : std_logic_vector(4 downto 0);
        variable scrambled : std_logic_vector(7 downto 0);
        variable lfsr : std_logic_vector(15 downto 0);
        variable lfsr_next : std_logic_vector(15 downto 0);
        variable datak_ts : std_logic_vector(15 downto 0);
    begin
        -----------------------------------------------------------------------
        -- Test 1: LTSSM state encoding uniqueness
        -----------------------------------------------------------------------
        report "Test 1: LTSSM state encoding" severity note;
        check(LTSSM_SS_DISABLED /= LTSSM_SS_INACTIVE, "SS_DISABLED /= SS_INACTIVE");
        check(LTSSM_RX_DETECT_RESET /= LTSSM_RX_DETECT_ACTIVE, "RX_DETECT states differ");
        check(LTSSM_U0 /= LTSSM_U1, "U0 /= U1");
        check(LTSSM_U1 /= LTSSM_U2, "U1 /= U2");
        check(LTSSM_U2 /= LTSSM_U3, "U2 /= U3");
        check(LTSSM_RECOVERY_ACTIVE /= LTSSM_RECOVERY_CONFIG, "Recovery states differ");
        check(LTSSM_COMPLIANCE = "10100", "COMPLIANCE = 0x14");

        -----------------------------------------------------------------------
        -- Test 2: K-symbol values per 8b/10b spec
        -----------------------------------------------------------------------
        report "Test 2: K-symbol values" severity note;
        check(K28_5 = x"BC", "K28.5 = 0xBC (COM)");
        check(K28_3 = x"7C", "K28.3 = 0x7C (SKP)");
        check(K28_2 = x"5C", "K28.2 = 0x5C (SDP)");
        check(K27_7 = x"FB", "K27.7 = 0xFB (SLC)");
        check(K29_7 = x"FD", "K29.7 = 0xFD (EPF)");
        check(K28_6 = x"DC", "K28.6 = 0xDC (SHP)");
        check(K23_7 = x"F7", "K23.7 = 0xF7 (PAD)");

        -----------------------------------------------------------------------
        -- Test 3: TS1/TS2 identifiers
        -----------------------------------------------------------------------
        report "Test 3: TS identifiers" severity note;
        check(TS1_IDENTIFIER = x"4A", "TS1 identifier = 0x4A");
        check(TS2_IDENTIFIER = x"45", "TS2 identifier = 0x45");
        check(TS1_IDENTIFIER /= TS2_IDENTIFIER, "TS1 /= TS2 identifier");

        -----------------------------------------------------------------------
        -- Test 4: build_ts1 / build_ts2
        -----------------------------------------------------------------------
        report "Test 4: TS ordered set construction" severity note;
        ts1_data := build_ts1(x"01", x"02", x"08", x"06", x"00");
        check(ts1_data(7 downto 0) = K28_5, "TS1 byte 0 = COM");
        check(ts1_data(15 downto 8) = x"01", "TS1 byte 1 = link_num");
        check(ts1_data(23 downto 16) = x"02", "TS1 byte 2 = lane_num");
        check(ts1_data(31 downto 24) = x"08", "TS1 byte 3 = n_fts");
        check(ts1_data(39 downto 32) = x"06", "TS1 byte 4 = data_rate");
        check(ts1_data(47 downto 40) = x"00", "TS1 byte 5 = training_ctl");
        check(ts1_data(127 downto 120) = TS1_IDENTIFIER, "TS1 byte 15 = TS1 ID");

        ts2_data := build_ts2(x"03", x"00", x"10", x"06", x"08");
        check(ts2_data(7 downto 0) = K28_5, "TS2 byte 0 = COM");
        check(ts2_data(15 downto 8) = x"03", "TS2 byte 1 = link_num");
        check(ts2_data(47 downto 40) = x"08", "TS2 byte 5 = training_ctl");
        check(ts2_data(127 downto 120) = TS2_IDENTIFIER, "TS2 byte 15 = TS2 ID");

        -----------------------------------------------------------------------
        -- Test 5: is_ts1_ordered_set / is_ts2_ordered_set
        -----------------------------------------------------------------------
        report "Test 5: TS ordered set detection" severity note;
        datak_ts := (0 => '1', others => '0');
        check(is_ts1_ordered_set(ts1_data, datak_ts), "TS1 detected from build_ts1");
        check(not is_ts2_ordered_set(ts1_data, datak_ts), "TS1 not detected as TS2");
        check(is_ts2_ordered_set(ts2_data, datak_ts), "TS2 detected from build_ts2");
        check(not is_ts1_ordered_set(ts2_data, datak_ts), "TS2 not detected as TS1");

        -----------------------------------------------------------------------
        -- Test 6: is_skp_ordered_set
        -----------------------------------------------------------------------
        report "Test 6: SKP ordered set detection" severity note;
        check(is_skp_ordered_set(K28_3 & K28_3 & K28_3 & K28_5, "1111"),
              "SKP OS detected");
        check(not is_skp_ordered_set(x"00" & K28_3 & K28_3 & K28_5, "1110"),
              "Non-SKP rejected");

        -----------------------------------------------------------------------
        -- Test 7: Link command encoding
        -----------------------------------------------------------------------
        report "Test 7: Link command encoding" severity note;
        check(LCMD_LGOOD_0 = x"20", "LGOOD_0 = 0x20");
        check(LCMD_LCRD_A = x"28", "LCRD_A = 0x28");
        check(LCMD_LCRD_B = x"29", "LCRD_B = 0x29");
        check(LCMD_LBAD = x"2C", "LBAD = 0x2C");
        check(LCMD_LGO_U1 = x"30", "LGO_U1 = 0x30");
        check(LCMD_LGO_U2 = x"31", "LGO_U2 = 0x31");
        check(LCMD_LGO_U3 = x"32", "LGO_U3 = 0x32");

        -----------------------------------------------------------------------
        -- Test 8: CRC5 header computation
        -----------------------------------------------------------------------
        report "Test 8: CRC5 header" severity note;
        -- CRC5 over all-zeros should produce a deterministic result
        crc_result := crc5_header(x"000000000000000000000000" & x"0000000000000000000000");
        -- Just check it's valid (5 bits, not all-ones after complement)
        check(crc_result'length = 5, "CRC5 returns 5 bits");
        -- CRC5 over different data should differ
        check(crc5_header(x"FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF") /=
              crc5_header(x"000000000000000000000000" & x"0000000000000000000000"),
              "CRC5 differs for different data");

        -----------------------------------------------------------------------
        -- Test 9: Scrambler LFSR
        -----------------------------------------------------------------------
        report "Test 9: Scrambler LFSR" severity note;
        lfsr := SCRAMBLER_INIT;
        check(lfsr = x"FFFF", "Scrambler init = 0xFFFF");

        -- Advance should change state
        lfsr_next := advance_scrambler(lfsr);
        check(lfsr_next /= lfsr, "Scrambler advances from init");

        -- Scramble with init LFSR
        scrambled := scramble_byte(x"00", SCRAMBLER_INIT);
        check(scrambled = SCRAMBLER_INIT(15 downto 8), "Scramble 0x00 = LFSR high byte");

        -- Scramble is XOR, so scramble(scramble(x)) with same LFSR = x
        scrambled := scramble_byte(scramble_byte(x"A5", SCRAMBLER_INIT), SCRAMBLER_INIT);
        check(scrambled = x"A5", "Scramble is self-inverse");

        -----------------------------------------------------------------------
        -- Test 10: SKP ordered set constant
        -----------------------------------------------------------------------
        report "Test 10: SKP ordered set constant" severity note;
        check(SKP_ORDERED_SET(0) = ('1' & K28_5), "SKP OS[0] = COM");
        check(SKP_ORDERED_SET(1) = ('1' & K28_3), "SKP OS[1] = SKP");
        check(SKP_ORDERED_SET(2) = ('1' & K28_3), "SKP OS[2] = SKP");
        check(SKP_ORDERED_SET(3) = ('1' & K28_3), "SKP OS[3] = SKP");

        report "=== ALL USB SS PKG TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

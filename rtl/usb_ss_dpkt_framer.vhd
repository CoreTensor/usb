-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_ss_dpkt_framer.vhd
-- Standard: VHDL-2008
-- Bidirectional data packet framer for USB 3.0 SuperSpeed
-- Reference: USB 3.0 Specification, Section 8.4 (Data Packet)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;
use work.safe_numeric_pkg.all;

entity usb_ss_dpkt_framer is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- TX: core -> framer -> TX mux
        tx_start        : in  std_logic;
        tx_ready        : out std_logic;
        tx_done         : out std_logic;
        tx_dph          : in  std_logic_vector(95 downto 0);   -- 12-byte DPH
        tx_payload_data : in  std_logic_vector(7 downto 0);
        tx_payload_valid: in  std_logic;
        tx_payload_ready: out std_logic;
        tx_payload_last : in  std_logic;
        tx_data_len     : in  std_logic_vector(15 downto 0);

        -- TX symbol output (to link layer TX mux)
        tx_sym          : out std_logic_vector(8 downto 0);
        tx_sym_valid    : out std_logic;
        tx_sym_ready    : in  std_logic;

        -- RX: classifier -> deframer -> core
        rx_sym          : in  std_logic_vector(8 downto 0);
        rx_sym_valid    : in  std_logic;
        rx_dph          : out std_logic_vector(95 downto 0);
        rx_dph_valid    : out std_logic;
        rx_payload_data : out std_logic_vector(7 downto 0);
        rx_payload_valid: out std_logic;
        rx_payload_ready: in  std_logic;
        rx_payload_last : out std_logic;
        rx_done         : out std_logic;
        rx_error        : out std_logic;

        -- Credit gate
        dp_credits      : in  std_logic_vector(3 downto 0)
    );
end entity;

architecture rtl of usb_ss_dpkt_framer is

    ---------------------------------------------------------------------------
    -- CRC-32 update function (Ethernet polynomial, MSB-first)
    ---------------------------------------------------------------------------
    function crc32_update_byte(crc  : std_logic_vector(31 downto 0);
                               data : std_logic_vector(7 downto 0))
                               return std_logic_vector is
        variable c  : std_logic_vector(31 downto 0) := crc;
        variable d  : std_logic_vector(7 downto 0)  := data;
        variable fb : std_logic;
    begin
        for i in 0 to 7 loop
            fb := c(31) xor d(7 - i);
            c  := c(30 downto 0) & '0';
            if fb = '1' then
                c := c xor CRC32_POLY;
            end if;
        end loop;
        return c;
    end function;

    ---------------------------------------------------------------------------
    -- TX state machine
    ---------------------------------------------------------------------------
    type tx_state_t is (TX_IDLE, TX_SDP, TX_HDR, TX_PAYLOAD, TX_CRC32, TX_EDB);
    signal tx_state    : tx_state_t := TX_IDLE;
    signal tx_byte_idx : natural range 0 to 15 := 0;
    signal tx_crc      : std_logic_vector(31 downto 0) := CRC32_INIT;
    signal tx_dph_buf  : std_logic_vector(95 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- RX state machine
    ---------------------------------------------------------------------------
    type rx_state_t is (RX_IDLE, RX_HDR, RX_PAYLOAD, RX_CHECK);
    signal rx_state    : rx_state_t := RX_IDLE;
    signal rx_byte_idx : natural range 0 to 4095 := 0;
    signal rx_crc      : std_logic_vector(31 downto 0) := CRC32_INIT;
    signal rx_dph_buf  : std_logic_vector(95 downto 0) := (others => '0');
    signal rx_data_len : unsigned(15 downto 0) := (others => '0');
    signal rx_pay_cnt  : unsigned(15 downto 0) := (others => '0');
    signal rx_crc_cnt  : natural range 0 to 3 := 0;

begin

    ---------------------------------------------------------------------------
    -- TX datapath
    ---------------------------------------------------------------------------
    process(clk)
        variable calculated_crc5 : std_logic_vector(4 downto 0);
        variable dph_with_crc5   : std_logic_vector(95 downto 0);
        variable tx_byte         : std_logic_vector(7 downto 0);
        variable crc_compl       : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                tx_state       <= TX_IDLE;
                tx_byte_idx    <= 0;
                tx_crc         <= CRC32_INIT;
                tx_dph_buf     <= (others => '0');
                tx_sym         <= (others => '0');
                tx_sym_valid   <= '0';
                tx_ready       <= '1';
                tx_done        <= '0';
                tx_payload_ready <= '0';
            else
                -- Defaults
                tx_done        <= '0';
                tx_sym_valid   <= '0';
                tx_payload_ready <= '0';

                case tx_state is

                    when TX_IDLE =>
                        tx_ready <= '1';
                        if tx_start = '1' and unsigned(dp_credits) > 0 then
                            -- Latch DPH with CRC-5 inserted
                            calculated_crc5 := crc5_header(tx_dph(87 downto 0));
                            dph_with_crc5 := (calculated_crc5 & "000") & tx_dph(87 downto 0);
                            tx_dph_buf  <= dph_with_crc5;
                            tx_crc      <= CRC32_INIT;
                            tx_byte_idx <= 0;
                            tx_ready    <= '0';
                            tx_state    <= TX_SDP;
                        end if;

                    when TX_SDP =>
                        -- Emit SDP framing symbol (K28.2)
                        tx_sym       <= '1' & K28_2;
                        tx_sym_valid <= '1';
                        if tx_sym_ready = '1' then
                            tx_byte_idx <= 0;
                            tx_state    <= TX_HDR;
                        end if;

                    when TX_HDR =>
                        -- Emit 12 DPH bytes, LSB first
                        tx_byte := tx_dph_buf(tx_byte_idx * 8 + 7 downto tx_byte_idx * 8);
                        tx_sym       <= '0' & tx_byte;
                        tx_sym_valid <= '1';
                        if tx_sym_ready = '1' then
                            tx_crc <= crc32_update_byte(tx_crc, tx_byte);
                            if tx_byte_idx = 11 then
                                tx_byte_idx <= 0;
                                tx_state    <= TX_PAYLOAD;
                            else
                                tx_byte_idx <= tx_byte_idx + 1;
                            end if;
                        end if;

                    when TX_PAYLOAD =>
                        -- Stream payload bytes from core
                        tx_payload_ready <= tx_sym_ready;
                        if tx_payload_valid = '1' then
                            tx_sym       <= '0' & tx_payload_data;
                            tx_sym_valid <= '1';
                            if tx_sym_ready = '1' then
                                tx_crc <= crc32_update_byte(tx_crc, tx_payload_data);
                                if tx_payload_last = '1' then
                                    tx_byte_idx <= 0;
                                    tx_state    <= TX_CRC32;
                                end if;
                            end if;
                        end if;

                    when TX_CRC32 =>
                        -- Emit 4 complemented CRC-32 bytes, MSB first
                        crc_compl := not tx_crc;
                        case tx_byte_idx is
                            when 0 => tx_byte := crc_compl(31 downto 24);
                            when 1 => tx_byte := crc_compl(23 downto 16);
                            when 2 => tx_byte := crc_compl(15 downto 8);
                            when others => tx_byte := crc_compl(7 downto 0);
                        end case;
                        tx_sym       <= '0' & tx_byte;
                        tx_sym_valid <= '1';
                        if tx_sym_ready = '1' then
                            if tx_byte_idx = 3 then
                                tx_state <= TX_EDB;
                            else
                                tx_byte_idx <= tx_byte_idx + 1;
                            end if;
                        end if;

                    when TX_EDB =>
                        -- Emit EDB framing symbol (K28.7)
                        tx_sym       <= '1' & K28_7;
                        tx_sym_valid <= '1';
                        if tx_sym_ready = '1' then
                            tx_done  <= '1';
                            tx_state <= TX_IDLE;
                        end if;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- RX datapath
    ---------------------------------------------------------------------------
    process(clk)
        variable rx_byte        : std_logic_vector(7 downto 0);
        variable calc_crc5      : std_logic_vector(4 downto 0);
        variable rx_crc5_field  : std_logic_vector(4 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_state        <= RX_IDLE;
                rx_byte_idx     <= 0;
                rx_crc          <= CRC32_INIT;
                rx_dph_buf      <= (others => '0');
                rx_data_len     <= (others => '0');
                rx_pay_cnt      <= (others => '0');
                rx_crc_cnt      <= 0;
                rx_dph          <= (others => '0');
                rx_dph_valid    <= '0';
                rx_payload_data <= (others => '0');
                rx_payload_valid <= '0';
                rx_payload_last <= '0';
                rx_done         <= '0';
                rx_error        <= '0';
            else
                -- Defaults
                rx_dph_valid     <= '0';
                rx_payload_valid <= '0';
                rx_payload_last  <= '0';
                rx_done          <= '0';
                rx_error         <= '0';

                case rx_state is

                    when RX_IDLE =>
                        -- Wait for first data symbol (SDP already stripped by classifier)
                        if rx_sym_valid = '1' then
                            rx_byte := rx_sym(7 downto 0);
                            rx_dph_buf(7 downto 0) <= rx_byte;
                            rx_crc      <= crc32_update_byte(CRC32_INIT, rx_byte);
                            rx_byte_idx <= 1;
                            rx_state    <= RX_HDR;
                        end if;

                    when RX_HDR =>
                        -- Accumulate 12 DPH bytes (byte 0 already captured)
                        if rx_sym_valid = '1' then
                            rx_byte := rx_sym(7 downto 0);
                            rx_dph_buf(rx_byte_idx * 8 + 7 downto rx_byte_idx * 8) <= rx_byte;
                            rx_crc <= crc32_update_byte(rx_crc, rx_byte);

                            if rx_byte_idx = 11 then
                                -- All 12 DPH bytes received — verify CRC-5
                                -- CRC-5 is computed over bits 87:0, stored in bits 95:91
                                -- We need the full buffer including byte 11
                                -- Byte 11 is being written this cycle, so construct
                                -- the complete header inline
                                calc_crc5 := crc5_header(
                                    rx_dph_buf(87 downto 8) & rx_byte  -- bits 87:8 from buf, 7:0 from current
                                );
                                -- Actually bits 87:0 spans bytes 0-10 fully + nothing from byte 11
                                -- Byte 11 = bits 95:88 which holds hub_depth + CRC5
                                -- So CRC5 is over bits 87:0 = bytes 0..10
                                calc_crc5 := crc5_header(rx_dph_buf(87 downto 0));
                                rx_crc5_field := rx_byte(7 downto 3);  -- bits 95:91 of header

                                if calc_crc5 = rx_crc5_field then
                                    -- Extract data_len from bits 87:72 (bytes 9-10)
                                    rx_data_len <= unsigned(rx_dph_buf(HDR_DATA_LEN_HI downto HDR_DATA_LEN_LO));
                                    -- Output complete DPH (with byte 11 inserted)
                                    rx_dph(87 downto 0) <= rx_dph_buf(87 downto 0);
                                    rx_dph(95 downto 88) <= rx_byte;
                                    rx_dph_valid <= '1';
                                    rx_pay_cnt   <= (others => '0');
                                    rx_crc_cnt   <= 0;
                                    rx_state     <= RX_PAYLOAD;
                                else
                                    -- CRC-5 mismatch
                                    rx_error <= '1';
                                    rx_state <= RX_IDLE;
                                end if;
                            else
                                rx_byte_idx <= rx_byte_idx + 1;
                            end if;
                        end if;

                    when RX_PAYLOAD =>
                        -- Forward payload bytes, counting down data_len
                        if rx_sym_valid = '1' then
                            rx_byte := rx_sym(7 downto 0);
                            rx_crc <= crc32_update_byte(rx_crc, rx_byte);

                            if rx_pay_cnt < rx_data_len then
                                -- Payload byte
                                rx_payload_data  <= rx_byte;
                                rx_payload_valid <= '1';
                                if rx_pay_cnt = rx_data_len - 1 then
                                    rx_payload_last <= '1';
                                    rx_crc_cnt      <= 0;
                                    rx_state        <= RX_CHECK;
                                end if;
                                rx_pay_cnt <= rx_pay_cnt + 1;
                            else
                                -- Zero-length payload: go straight to CRC check
                                rx_crc_cnt <= 1;
                                rx_state   <= RX_CHECK;
                            end if;
                        end if;

                    when RX_CHECK =>
                        -- Receive 4 CRC-32 bytes and verify residue
                        if rx_sym_valid = '1' then
                            rx_byte := rx_sym(7 downto 0);
                            rx_crc <= crc32_update_byte(rx_crc, rx_byte);

                            if rx_crc_cnt = 3 then
                                -- All 4 CRC bytes received — check residue
                                -- After feeding data + CRC through the CRC engine,
                                -- the residue should equal CRC32_CHECK
                                if crc32_update_byte(rx_crc, rx_byte) = CRC32_CHECK then
                                    rx_done <= '1';
                                else
                                    rx_error <= '1';
                                end if;
                                rx_state <= RX_IDLE;
                            else
                                rx_crc_cnt <= rx_crc_cnt + 1;
                            end if;
                        end if;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;

-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_mock_pipe_phy.vhd
-- Standard: VHDL-2008
-- Smart mock PIPE PHY for ECP5 FPGA testing without real USB hardware.
-- Responds to LTSSM negotiation (TS1/TS2 exchange) so controller reaches U0.
-- After link-up: sends initial LCRDs, responds to LGOOD with LCRD,
-- responds to SHP with LGOOD_0.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;
use work.safe_numeric_pkg.all;

entity usb_mock_pipe_phy is
    generic (
        G_TS1_SEND_COUNT  : natural := 10;
        G_TS2_SEND_COUNT  : natural := 10;
        G_LCRD_INIT_COUNT : natural := 4
    );
    port (
        clk, rst         : in  std_logic;
        -- PIPE TX (from controller, mock absorbs)
        pipe_tx_data     : in  std_logic_vector(31 downto 0);
        pipe_tx_datak    : in  std_logic_vector(3 downto 0);
        pipe_tx_valid    : in  std_logic;
        pipe_tx_ready    : out std_logic;
        -- PIPE RX (to controller, mock injects)
        pipe_rx_data     : out std_logic_vector(31 downto 0);
        pipe_rx_datak    : out std_logic_vector(3 downto 0);
        pipe_rx_valid    : out std_logic;
        -- PIPE control signals
        pipe_rx_status   : out std_logic_vector(2 downto 0);
        pipe_phy_status  : out std_logic;
        pipe_power_down  : in  std_logic_vector(1 downto 0);
        pipe_tx_elec_idle: in  std_logic;

        -- Status
        mock_state       : out std_logic_vector(3 downto 0);
        mock_link_up     : out std_logic
    );
end entity;

architecture rtl of usb_mock_pipe_phy is

    type state_t is (
        ST_IDLE,
        ST_TS1_DETECT,
        ST_TS1_SEND,
        ST_TS2_DETECT,
        ST_TS2_SEND,
        ST_U0_IDLE,
        ST_LCMD_SEND
    );
    signal state : state_t := ST_IDLE;

    -- TS ordered set generation (4 PIPE words per TS)
    signal ts_word_idx  : unsigned(1 downto 0) := "00";
    signal ts_set_count : unsigned(7 downto 0) := (others => '0');

    -- TS detection: count consecutive TS1/TS2 seen on pipe_tx
    signal ts1_rx_count : unsigned(7 downto 0) := (others => '0');
    signal ts2_rx_count : unsigned(7 downto 0) := (others => '0');
    signal tx_word_idx  : unsigned(1 downto 0) := "00";  -- track TX word position

    -- U0 state
    signal lcrd_sent    : unsigned(3 downto 0) := (others => '0');
    signal lcmd_pending : std_logic := '0';
    signal lcmd_data    : std_logic_vector(7 downto 0) := (others => '0');

    -- LCMD word counter (SLC + cmd + cmd + CRC16 = 4 words at byte level,
    -- but PIPE is 32-bit wide, so 1 word: SLC + cmd + ~cmd + 00)
    signal lcmd_word_idx : unsigned(1 downto 0) := "00";

    -- Idle counter for ST_IDLE
    signal idle_cnt : unsigned(7 downto 0) := (others => '0');

    -- PIPE control responder
    signal prev_power_down  : std_logic_vector(1 downto 0) := "00";
    signal phy_status_cnt   : unsigned(3 downto 0) := (others => '0');
    signal phy_status_pulse : std_logic := '0';
    signal rx_status_reg    : std_logic_vector(2 downto 0) := "000";

    -- TS1 ordered set data (4 PIPE words = 16 bytes)
    -- Word 0: COM(K28.5) + link=0 + lane=0 + n_fts=0
    -- Word 1: rate=0x06(Gen1) + training_ctl=0 + reserved + reserved
    -- Word 2: reserved x4
    -- Word 3: reserved x3 + TS1_ID(0x4A)
    constant TS1_W0 : std_logic_vector(31 downto 0) := x"00000000" or
        (x"000000" & K28_5);  -- will fix below
    constant TS1_DATAK_W0 : std_logic_vector(3 downto 0) := "0001";  -- byte 0 is K

    constant TS2_ID_BYTE : std_logic_vector(7 downto 0) := TS2_IDENTIFIER;

    -- Helper: build TS word
    function ts_word(word_idx : unsigned(1 downto 0);
                     is_ts2  : boolean) return std_logic_vector is
        variable w : std_logic_vector(31 downto 0) := (others => '0');
    begin
        case safe_to_nat(word_idx) is
            when 0 =>
                w(7 downto 0)   := K28_5;   -- COM
                w(15 downto 8)  := x"00";   -- link_num
                w(23 downto 16) := x"00";   -- lane_num
                w(31 downto 24) := x"04";   -- n_fts = 4
            when 1 =>
                w(7 downto 0)   := x"06";   -- rate (Gen1 5Gbps)
                w(15 downto 8)  := x"00";   -- training_ctl
                w(23 downto 16) := x"00";   -- reserved
                w(31 downto 24) := x"00";   -- reserved
            when 2 =>
                w := (others => '0');        -- reserved x4
            when 3 =>
                w(7 downto 0)   := x"00";   -- reserved
                w(15 downto 8)  := x"00";   -- reserved
                w(23 downto 16) := x"00";   -- reserved
                if is_ts2 then
                    w(31 downto 24) := TS2_IDENTIFIER;
                else
                    w(31 downto 24) := TS1_IDENTIFIER;
                end if;
            when others =>
                w := (others => '0');
        end case;
        return w;
    end function;

    function ts_datak(word_idx : unsigned(1 downto 0)) return std_logic_vector is
    begin
        if word_idx = "00" then
            return "0001";  -- byte 0 is K28.5
        else
            return "0000";
        end if;
    end function;

    -- Detect TS1 in a single 32-bit PIPE word (word 0: COM + link + lane + nfts)
    function is_ts1_word0(data : std_logic_vector(31 downto 0);
                          datak : std_logic_vector(3 downto 0)) return boolean is
    begin
        return datak(0) = '1' and data(7 downto 0) = K28_5;
    end function;

    -- Build LCMD word: SLC(K27.7) + cmd + ~cmd + 0x00
    function lcmd_word(cmd : std_logic_vector(7 downto 0))
        return std_logic_vector is
    begin
        return x"00" & (not cmd) & cmd & K27_7;
    end function;

begin

    pipe_tx_ready  <= '1';  -- always absorb TX data
    pipe_rx_status <= rx_status_reg;
    pipe_phy_status <= phy_status_pulse;

    mock_link_up <= '1' when state = ST_U0_IDLE or state = ST_LCMD_SEND else '0';

    mock_state <= x"0" when state = ST_IDLE else
                  x"1" when state = ST_TS1_DETECT else
                  x"2" when state = ST_TS1_SEND else
                  x"3" when state = ST_TS2_DETECT else
                  x"4" when state = ST_TS2_SEND else
                  x"5" when state = ST_U0_IDLE else
                  x"6" when state = ST_LCMD_SEND else
                  x"F";

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state       <= ST_IDLE;
                idle_cnt    <= (others => '0');
                ts_word_idx <= "00";
                ts_set_count <= (others => '0');
                ts1_rx_count <= (others => '0');
                ts2_rx_count <= (others => '0');
                tx_word_idx  <= "00";
                lcrd_sent   <= (others => '0');
                lcmd_pending <= '0';
                pipe_rx_data  <= (others => '0');
                pipe_rx_datak <= (others => '0');
                pipe_rx_valid <= '0';
            else
                -- Default: no RX data
                pipe_rx_valid <= '0';

                -- Track TX word position within a TS (4 words per TS)
                if pipe_tx_valid = '1' then
                    if is_ts1_word0(pipe_tx_data, pipe_tx_datak) then
                        tx_word_idx <= "01";  -- just saw word 0
                    else
                        tx_word_idx <= tx_word_idx + 1;
                    end if;
                end if;

                case state is
                    when ST_IDLE =>
                        -- Inject idle PIPE words to clear PHY elec_idle_reg
                        pipe_rx_data  <= (others => '0');
                        pipe_rx_datak <= (others => '0');
                        pipe_rx_valid <= '1';

                        idle_cnt <= idle_cnt + 1;
                        if idle_cnt = x"1F" then
                            state <= ST_TS1_DETECT;
                            ts1_rx_count <= (others => '0');
                        end if;

                    when ST_TS1_DETECT =>
                        -- Watch for TS1 on pipe_tx (word 3 has identifier)
                        if pipe_tx_valid = '1' and tx_word_idx = "11" then
                            if pipe_tx_data(31 downto 24) = TS1_IDENTIFIER then
                                ts1_rx_count <= ts1_rx_count + 1;
                            end if;
                        end if;
                        -- After seeing enough TS1, start sending TS1 back
                        if ts1_rx_count >= 2 then
                            state        <= ST_TS1_SEND;
                            ts_word_idx  <= "00";
                            ts_set_count <= (others => '0');
                        end if;

                    when ST_TS1_SEND =>
                        pipe_rx_data  <= ts_word(ts_word_idx, false);
                        pipe_rx_datak <= ts_datak(ts_word_idx);
                        pipe_rx_valid <= '1';
                        ts_word_idx   <= ts_word_idx + 1;
                        if ts_word_idx = "11" then
                            ts_set_count <= ts_set_count + 1;
                            if ts_set_count = to_unsigned(G_TS1_SEND_COUNT - 1, 8) then
                                state        <= ST_TS2_DETECT;
                                ts2_rx_count <= (others => '0');
                            end if;
                        end if;

                    when ST_TS2_DETECT =>
                        -- Send TS2 while waiting for TS2 from controller
                        pipe_rx_data  <= ts_word(ts_word_idx, true);
                        pipe_rx_datak <= ts_datak(ts_word_idx);
                        pipe_rx_valid <= '1';
                        ts_word_idx   <= ts_word_idx + 1;

                        -- Watch for TS2 on pipe_tx
                        if pipe_tx_valid = '1' and tx_word_idx = "11" then
                            if pipe_tx_data(31 downto 24) = TS2_IDENTIFIER then
                                ts2_rx_count <= ts2_rx_count + 1;
                            end if;
                        end if;
                        if ts2_rx_count >= 2 then
                            state        <= ST_TS2_SEND;
                            ts_word_idx  <= "00";
                            ts_set_count <= (others => '0');
                        end if;

                    when ST_TS2_SEND =>
                        pipe_rx_data  <= ts_word(ts_word_idx, true);
                        pipe_rx_datak <= ts_datak(ts_word_idx);
                        pipe_rx_valid <= '1';
                        ts_word_idx   <= ts_word_idx + 1;
                        if ts_word_idx = "11" then
                            ts_set_count <= ts_set_count + 1;
                            if ts_set_count = to_unsigned(G_TS2_SEND_COUNT - 1, 8) then
                                state     <= ST_U0_IDLE;
                                lcrd_sent <= (others => '0');
                            end if;
                        end if;

                    when ST_U0_IDLE =>
                        -- Send initial LCRDs
                        if lcrd_sent < G_LCRD_INIT_COUNT then
                            pipe_rx_data  <= lcmd_word(LCMD_LCRD_A);
                            pipe_rx_datak <= "0001";  -- SLC is K-symbol
                            pipe_rx_valid <= '1';
                            lcrd_sent     <= lcrd_sent + 1;
                        end if;

                        -- Monitor pipe_tx for link commands and header packets
                        if pipe_tx_valid = '1' then
                            -- Detect SLC (K27.7) — link command from controller
                            if pipe_tx_datak(0) = '1' and pipe_tx_data(7 downto 0) = K27_7 then
                                -- Extract LCMD type from byte 1
                                if pipe_tx_data(15 downto 12) = x"2" then
                                    -- LGOOD_x or LCRD_x — respond with LCRD_A
                                    lcmd_pending <= '1';
                                    lcmd_data    <= LCMD_LCRD_A;
                                end if;
                            end if;

                            -- Detect SHP (K28.6) — header packet from controller
                            if pipe_tx_datak(0) = '1' and pipe_tx_data(7 downto 0) = K28_6 then
                                -- Respond with LGOOD_0
                                lcmd_pending <= '1';
                                lcmd_data    <= LCMD_LGOOD_0;
                            end if;
                        end if;

                        -- Send pending LCMD response
                        if lcmd_pending = '1' and lcrd_sent >= G_LCRD_INIT_COUNT then
                            state        <= ST_LCMD_SEND;
                            lcmd_pending <= '0';
                        end if;

                    when ST_LCMD_SEND =>
                        pipe_rx_data  <= lcmd_word(lcmd_data);
                        pipe_rx_datak <= "0001";
                        pipe_rx_valid <= '1';
                        state         <= ST_U0_IDLE;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PIPE control responder: emulates PHY power state transitions
    -- On P3→P2 transition: wait 8 clk, pulse pipe_phy_status, drive
    -- pipe_rx_status <= "001" (receiver detected)
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                prev_power_down  <= "00";
                phy_status_cnt   <= (others => '0');
                phy_status_pulse <= '0';
                rx_status_reg    <= "000";
            else
                phy_status_pulse <= '0';  -- default: one-shot

                -- Detect P3→P2 transition (rxdet sequence)
                if prev_power_down = "11" and pipe_power_down = "10" then
                    phy_status_cnt <= to_unsigned(8, 4);  -- countdown
                end if;

                -- Countdown and pulse
                if phy_status_cnt > 0 then
                    phy_status_cnt <= phy_status_cnt - 1;
                    if phy_status_cnt = 1 then
                        phy_status_pulse <= '1';
                        rx_status_reg    <= "001";  -- receiver detected
                    end if;
                end if;

                -- Detect LFPS TX activity (pipe_tx_elec_idle toggling)
                if pipe_tx_elec_idle = '1' then
                    rx_status_reg <= "011";  -- LFPS detected
                end if;

                prev_power_down <= pipe_power_down;
            end if;
        end if;
    end process;

end architecture rtl;

-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: usb_ss_link_layer.vhd
-- Standard: VHDL-2008
-- USB 3.0 link-layer glue between UPP and symbol PHY

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;



entity usb_ss_link_layer is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- UPP raw symbol interface (CUSTOM-1)
        upp_tx_sym      : in  std_logic_vector(8 downto 0);
        upp_tx_valid    : in  std_logic;
        upp_tx_ready    : out std_logic;
        upp_rx_sym      : out std_logic_vector(8 downto 0);
        upp_rx_valid    : out std_logic;
        upp_rx_ready    : in  std_logic;

         -- LFPS interface (CUSTOM-2)
         lfps_rx_type    : out std_logic_vector(2 downto 0);

         -- PHY status interface (for realistic link state management)
         phy_rx_detect   : in  std_logic;
         phy_rx_elec_idle: in  std_logic;
         phy_link_up     : in  std_logic;
         phy_status_out  : out std_logic_vector(2 downto 0);  -- [0]=rx_det, [1]=elec_idle, [2]=link_up

         -- Link credits interface
        credits_from_core : in  credits_core_out_t;
        credits_to_core   : out credits_core_in_t;

        -- TS ordered set interface
        ts_from_core    : in  ts_core_out_t;
        ts_to_core      : out ts_core_in_t;

        -- SKP ordered set interface
        skp_tx_req      : in  std_logic;
        skp_tx_done     : out std_logic;

        -- Link command interface
        lcmd_from_core  : in  lcmd_core_out_t;
        lcmd_to_core    : out lcmd_core_in_t;

         -- Header packet TX/RX interface
         hpkt_from_core  : in  hpkt_core_out_t;
         hpkt_to_core    : out hpkt_core_in_t;

        -- Data packet TX/RX interface
        dpkt_from_core  : in  dpkt_core_out_t;
        dpkt_to_core    : out dpkt_core_in_t;

        -- Symbol PHY interface
        phy_tx_sym      : out std_logic_vector(8 downto 0);
        phy_tx_valid    : out std_logic;
        phy_tx_ready    : in  std_logic;
        phy_rx_sym      : in  std_logic_vector(8 downto 0);
        phy_rx_valid    : in  std_logic;
        phy_rx_ready    : out std_logic
    );
end entity usb_ss_link_layer;

architecture rtl of usb_ss_link_layer is
    -- TX state machines (priority: LCMD > TS > SKP > normal symbols)
    signal lcmd_tx_active : std_logic := '0';
    signal lcmd_tx_state : natural range 0 to 3 := 0;
    signal lcmd_tx_cmd_byte : std_logic_vector(7 downto 0) := (others => '0');

    signal ts_tx_active : std_logic := '0';
    signal ts_tx_state : natural range 0 to 15 := 0;
    signal ts_tx_data : std_logic_vector(127 downto 0) := (others => '0');

    signal skp_tx_active : std_logic := '0';
    signal skp_tx_state : natural range 0 to 3 := 0;

    -- Credit tracking
    signal hp_credits : unsigned(3 downto 0) := to_unsigned(4, 4);
    signal dp_credits : unsigned(3 downto 0) := to_unsigned(4, 4);

    -- LCMD RX state
    signal lcmd_rx_state : natural range 0 to 2 := 0;
    signal lcmd_rx_param : std_logic_vector(7 downto 0);

    -- Header packet TX/RX
    signal hpkt_tx_active : std_logic := '0';
    signal hpkt_tx_state : natural range 0 to 11 := 0;
    signal hpkt_tx_data_with_crc : std_logic_vector(95 downto 0) := (others => '0');
    signal hpkt_rx_active : std_logic := '0';
    signal hpkt_rx_count : natural range 0 to 11 := 0;
    signal hpkt_rx_data_buf : std_logic_vector(95 downto 0) := (others => '0');
    signal hpkt_rx_crc_ok_i : std_logic := '1';

    -- Record output construction signals
    signal hpkt_tx_ready_i  : std_logic := '1';
    signal hpkt_tx_done_i   : std_logic := '1';
    signal hpkt_rx_valid_i  : std_logic := '0';
    signal ts_tx_done_i     : std_logic := '1';
    signal lcmd_tx_done_i   : std_logic := '1';

    -- Data packet framer TX symbol output
    signal dpkt_framer_sym_data  : std_logic_vector(8 downto 0);
    signal dpkt_framer_sym_valid : std_logic;
    signal dpkt_framer_sym_ready : std_logic;

    -- Data packet framer RX symbol input (from RX classifier)
    signal dpkt_rx_sym       : std_logic_vector(8 downto 0);
    signal dpkt_rx_sym_valid : std_logic;

    -- TS RX counters
    signal ts1_count : unsigned(7 downto 0) := (others => '0');
    signal ts2_count : unsigned(7 downto 0) := (others => '0');

    -- RX classifier state
    type rx_class_t is (RXC_IDLE, RXC_SDP_ACTIVE, RXC_SKP_ACTIVE);
    signal rx_class_state : rx_class_t := RXC_IDLE;
    signal upp_rx_sym_r   : std_logic_vector(8 downto 0) := (others => '0');
    signal upp_rx_valid_r : std_logic := '0';

    -- LFPS RX burst detection
    signal lfps_burst_cnt : unsigned(15 downto 0) := (others => '0');
    signal lfps_prev_idle : std_logic := '1';

    -- Helper function to get LCMD symbol
    function get_lcmd_symbol(cmd_byte : std_logic_vector(7 downto 0); idx : natural) return std_logic_vector is
        variable result : std_logic_vector(8 downto 0);
    begin
        case idx is
            when 0 => result := '1' & K27_7;  -- SLC (Start Link Command)
            when 1 => result := '0' & cmd_byte;  -- Command byte
            when others => result := '0' & x"00";  -- Padding
        end case;
        return result;
    end function;

    -- Helper function to get SKP symbol
    function get_skp_symbol(idx : natural) return std_logic_vector is
        variable result : std_logic_vector(8 downto 0);
    begin
        case idx is
            when 0 => result := '1' & K28_5;  -- COM
            when others => result := '1' & K28_3;  -- SKP
        end case;
        return result;
    end function;

    -- Helper function to extract symbol from TS data
    function get_ts_symbol(data : std_logic_vector(127 downto 0); idx : natural) return std_logic_vector is
        variable byte_idx : natural := idx * 8;
        variable result : std_logic_vector(8 downto 0);
    begin
        result(7 downto 0) := data(byte_idx + 7 downto byte_idx);
        result(8) := '0';  -- Data symbols (not K-symbols except COM)
        if idx = 0 then
            result(8) := '1';  -- COM is K-symbol
        end if;
        return result;
    end function;

    -- Helper function to check if received symbol sequence is TS1
    function is_ts1_rx(rx_history : std_logic_vector(127 downto 0)) return boolean is
    begin
        -- Simplified check: look for TS1 identifier in first byte
        return rx_history(7 downto 0) = TS1_IDENTIFIER;
    end function;

    -- Helper function to check if received symbol sequence is TS2
    function is_ts2_rx(rx_history : std_logic_vector(127 downto 0)) return boolean is
    begin
        -- Simplified check: look for TS2 identifier in first byte
        return rx_history(7 downto 0) = TS2_IDENTIFIER;
    end function;

    -- Helper function to extract symbol from header packet data
    function get_hpkt_symbol(data : std_logic_vector(95 downto 0); idx : natural) return std_logic_vector is
        variable byte_idx : natural := idx * 8;
        variable result : std_logic_vector(8 downto 0);
    begin
        result(7 downto 0) := data(byte_idx + 7 downto byte_idx);
        result(8) := '0';  -- Header packet data symbols are not K-symbols
        return result;
    end function;

begin
    -- LCMD TX state machine (highest priority)
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                lcmd_tx_active <= '0';
                lcmd_tx_state <= 0;
                lcmd_tx_done_i <= '1';
            else
                if lcmd_from_core.req = '1' and lcmd_tx_active = '0' then
                    -- Start LCMD transmission
                    lcmd_tx_active <= '1';
                    lcmd_tx_state <= 0;
                    lcmd_tx_done_i <= '0';
                    -- Determine command byte based on type
                    case lcmd_from_core.typ is
                        when "00" => lcmd_tx_cmd_byte <= LCMD_LGOOD_0;  -- LGOOD
                        when "01" => lcmd_tx_cmd_byte <= LCMD_LCRD_A;   -- LCRD
                        when "10" => lcmd_tx_cmd_byte <= LCMD_LBAD;    -- LBAD
                        when others => lcmd_tx_cmd_byte <= LCMD_LGOOD_0;
                    end case;
                elsif lcmd_tx_active = '1' and phy_tx_ready = '1' then
                    if lcmd_tx_state = 3 then
                        -- Transmission complete
                        lcmd_tx_active <= '0';
                        lcmd_tx_done_i <= '1';
                    else
                        lcmd_tx_state <= lcmd_tx_state + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- TS TX state machine (medium priority)
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                ts_tx_active <= '0';
                ts_tx_state <= 0;
                ts_tx_done_i <= '1';
            else
                if ts_from_core.tx_req = '1' and ts_tx_active = '0' and lcmd_tx_active = '0' then
                    -- Start TS transmission
                    ts_tx_active <= '1';
                    ts_tx_state <= 0;
                    ts_tx_done_i <= '0';
                    -- Build the ordered set
                    if ts_from_core.tx_type = '0' then
                        ts_tx_data <= build_ts1(x"00", x"00", x"00", x"00", ts_from_core.tx_training_ctl);
                    else
                        ts_tx_data <= build_ts2(x"00", x"00", x"00", x"00", ts_from_core.tx_training_ctl);
                    end if;
                elsif ts_tx_active = '1' and phy_tx_ready = '1' and lcmd_tx_active = '0' then
                    if ts_tx_state = 15 then
                        -- Transmission complete
                        ts_tx_active <= '0';
                        ts_tx_done_i <= '1';
                    else
                        ts_tx_state <= ts_tx_state + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- SKP TX state machine (low priority)
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                skp_tx_active <= '0';
                skp_tx_state <= 0;
                skp_tx_done <= '1';
            else
                if skp_tx_req = '1' and skp_tx_active = '0' and lcmd_tx_active = '0' and ts_tx_active = '0' and hpkt_tx_active = '0' and dpkt_framer_sym_valid = '0' then
                    -- Start SKP transmission
                    skp_tx_active <= '1';
                    skp_tx_state <= 0;
                    skp_tx_done <= '0';
                elsif skp_tx_active = '1' and phy_tx_ready = '1' and lcmd_tx_active = '0' and ts_tx_active = '0' and hpkt_tx_active = '0' and dpkt_framer_sym_valid = '0' then
                    if skp_tx_state = 3 then
                        -- Transmission complete
                        skp_tx_active <= '0';
                        skp_tx_done <= '1';
                    else
                        skp_tx_state <= skp_tx_state + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Header packet TX state machine
    process (clk)
        variable calculated_crc5 : std_logic_vector(4 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                hpkt_tx_active <= '0';
                hpkt_tx_state <= 0;
                hpkt_tx_done_i <= '1';
                hpkt_tx_ready_i <= '1';
            else
                if hpkt_from_core.tx_valid = '1' and hpkt_tx_active = '0' then
                    -- Start header packet transmission
                    hpkt_tx_active <= '1';
                    hpkt_tx_state <= 0;
                    hpkt_tx_done_i <= '0';
                    hpkt_tx_ready_i <= '0';
                    -- Calculate CRC5 over first 88 bits (11 bytes) and insert into last 8 bits
                    calculated_crc5 := crc5_header(hpkt_from_core.tx_data(87 downto 0));
                    hpkt_tx_data_with_crc <= hpkt_from_core.tx_data(87 downto 0) & "000" & calculated_crc5;
                elsif hpkt_tx_active = '1' and phy_tx_ready = '1' then
                    if hpkt_tx_state = 11 then
                        -- Transmission complete
                        hpkt_tx_active <= '0';
                        hpkt_tx_done_i <= '1';
                        hpkt_tx_ready_i <= '1';
                    else
                        hpkt_tx_state <= hpkt_tx_state + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Credit tracking process
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                hp_credits <= to_unsigned(4, 4);
                dp_credits <= to_unsigned(4, 4);
            else
                -- Credit updates from UPP
                if credits_from_core.wr = '1' then
                    if credits_from_core.sel = '0' then
                        hp_credits <= unsigned(credits_from_core.hp);
                    else
                        dp_credits <= unsigned(credits_from_core.dp);
                    end if;
                end if;

                -- LCMD RX processing (3 states: 0=wait SLC, 1=capture param, 2=parse)
                if lcmd_rx_state = 2 then
                    -- Parse captured parameter (1 clock after capture)
                    lcmd_rx_state <= 0;
                    case lcmd_rx_param is
                        when LCMD_LCRD_A =>
                            if hp_credits < 4 then
                                hp_credits <= hp_credits + 1;
                            end if;
                        when LCMD_LCRD_B =>
                            if hp_credits < 4 then
                                hp_credits <= hp_credits + 2;
                            end if;
                        when others =>
                            null;
                    end case;
                elsif phy_rx_valid = '1' then
                    if phy_rx_sym = '1' & K27_7 then  -- SLC detected
                        lcmd_rx_state <= 1;
                    elsif lcmd_rx_state = 1 then
                        lcmd_rx_param <= phy_rx_sym(7 downto 0);
                        lcmd_rx_state <= 2;  -- parse on next clock
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Header packet RX process
    process (clk)
        variable calculated_crc5 : std_logic_vector(4 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                hpkt_rx_active <= '0';
                hpkt_rx_count <= 0;
                hpkt_rx_valid_i <= '0';
            elsif hpkt_rx_valid_i = '1' and hpkt_from_core.rx_ready = '1' then
                -- Clear valid when consumed
                hpkt_rx_valid_i <= '0';
            elsif phy_rx_valid = '1' and hpkt_rx_active = '0' and
                  phy_rx_sym = ('1' & K28_6) then
                -- Start accumulating header packet on SHP (Start Header Packet)
                hpkt_rx_active <= '1';
                hpkt_rx_count <= 1;
                hpkt_rx_data_buf(7 downto 0) <= phy_rx_sym(7 downto 0);
            elsif hpkt_rx_active = '1' and phy_rx_valid = '1' then
                -- Continue accumulating
                hpkt_rx_data_buf((hpkt_rx_count * 8) + 7 downto hpkt_rx_count * 8) <= phy_rx_sym(7 downto 0);

                if hpkt_rx_count = 11 then
                    -- Complete header received, check CRC5
                    calculated_crc5 := crc5_header(hpkt_rx_data_buf(87 downto 0));
                    hpkt_rx_crc_ok_i <= '1' when ("000" & calculated_crc5) = hpkt_rx_data_buf(95 downto 88) else '0';
                    hpkt_rx_valid_i <= '1';
                    hpkt_rx_active <= '0';
                    hpkt_rx_count <= 0;
                else
                    hpkt_rx_count <= hpkt_rx_count + 1;
                end if;
            end if;
        end if;
    end process;

    -- Record output aggregate assignments
    hpkt_to_core <= (tx_ready  => hpkt_tx_ready_i,
                     tx_done   => hpkt_tx_done_i,
                     rx_valid  => hpkt_rx_valid_i,
                     rx_data   => hpkt_rx_data_buf,
                     rx_crc_ok => hpkt_rx_crc_ok_i);

    -- TS/LCMD RX counter process
    process (clk)
        variable rx_history : std_logic_vector(127 downto 0) := (others => '0');
        variable rx_count : natural := 0;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                ts1_count <= (others => '0');
                ts2_count <= (others => '0');
                rx_history := (others => '0');
                rx_count := 0;
            elsif ts_from_core.rx_clear = '1' then
                ts1_count <= (others => '0');
                ts2_count <= (others => '0');
            elsif phy_rx_valid = '1' and hpkt_rx_active = '0' then
                -- Only process TS when not receiving header packets
                rx_history := rx_history(119 downto 0) & phy_rx_sym(7 downto 0);
                rx_count := rx_count + 1;

                if rx_count >= 16 then
                    -- Check if we have a complete TS ordered set
                    if is_ts1_rx(rx_history) then
                        ts1_count <= ts1_count + 1;
                    elsif is_ts2_rx(rx_history) then
                        ts2_count <= ts2_count + 1;
                    end if;
                    rx_count := 0;  -- Reset for next detection
                end if;
            end if;
        end if;
    end process;

    ts_to_core <= (tx_done      => ts_tx_done_i,
                   ts1_rx_count => std_logic_vector(ts1_count),
                   ts2_rx_count => std_logic_vector(ts2_count));

    lcmd_to_core <= (done => lcmd_tx_done_i);

    credits_to_core <= (hp => std_logic_vector(hp_credits),
                        dp => std_logic_vector(dp_credits));

    -- Symbol multiplexing: LCMD > TS > HPKT > DPKT > SKP > normal symbols
    phy_tx_sym <= get_lcmd_symbol(lcmd_tx_cmd_byte, lcmd_tx_state) when lcmd_tx_active = '1' else
                  get_ts_symbol(ts_tx_data, ts_tx_state) when ts_tx_active = '1' else
                  get_hpkt_symbol(hpkt_tx_data_with_crc, hpkt_tx_state) when hpkt_tx_active = '1' else
                  dpkt_framer_sym_data when dpkt_framer_sym_valid = '1' else
                  get_skp_symbol(skp_tx_state) when skp_tx_active = '1' else
                  upp_tx_sym;

    phy_tx_valid <= '1' when (lcmd_tx_active = '1' or ts_tx_active = '1' or hpkt_tx_active = '1' or dpkt_framer_sym_valid = '1' or skp_tx_active = '1') else upp_tx_valid;

    upp_tx_ready <= '0' when (lcmd_tx_active = '1' or ts_tx_active = '1' or hpkt_tx_active = '1' or dpkt_framer_sym_valid = '1' or skp_tx_active = '1') else phy_tx_ready;

    -- Data packet framer instance
    u_dpkt_framer : entity work.usb_ss_dpkt_framer
        port map (
            clk              => clk,
            rst              => rst,
            tx_start         => dpkt_from_core.tx_start,
            tx_ready         => dpkt_to_core.tx_ready,
            tx_done          => dpkt_to_core.tx_done,
            tx_dph           => dpkt_from_core.tx_dph,
            tx_payload_data  => dpkt_from_core.tx_payload_data,
            tx_payload_valid => dpkt_from_core.tx_payload_valid,
            tx_payload_ready => dpkt_to_core.tx_payload_ready,
            tx_payload_last  => dpkt_from_core.tx_payload_last,
            tx_data_len      => dpkt_from_core.tx_data_len,
            tx_sym           => dpkt_framer_sym_data,
            tx_sym_valid     => dpkt_framer_sym_valid,
            tx_sym_ready     => dpkt_framer_sym_ready,
            rx_sym           => dpkt_rx_sym,
            rx_sym_valid     => dpkt_rx_sym_valid,
            rx_dph           => dpkt_to_core.rx_dph,
            rx_dph_valid     => dpkt_to_core.rx_dph_valid,
            rx_payload_data  => dpkt_to_core.rx_payload_data,
            rx_payload_valid => dpkt_to_core.rx_payload_valid,
            rx_payload_ready => dpkt_from_core.rx_payload_ready,
            rx_payload_last  => dpkt_to_core.rx_payload_last,
            rx_done          => dpkt_to_core.rx_done,
            rx_error         => dpkt_to_core.rx_error,
            dp_credits       => std_logic_vector(dp_credits)
        );

    -- Dpkt framer TX ready: allow TX when higher-priority engines are idle
    dpkt_framer_sym_ready <= phy_tx_ready when
        (lcmd_tx_active = '0' and ts_tx_active = '0' and hpkt_tx_active = '0') else '0';

    -- PHY status outputs (realistic status from actual PHY)
    phy_status_out <= phy_link_up & phy_rx_elec_idle & phy_rx_detect;

    ---------------------------------------------------------------------------
    -- RX symbol classifier
    -- Routes incoming PHY symbols to the appropriate handler:
    --   K27.7 (SLC)  → existing LCMD RX (snoops independently above)
    --   K28.6 (SHP)  → existing HPKT RX (snoops independently above)
    --   K28.2 (SDP)  → route to sdp_rx (for future dpkt deframer)
    --   K28.5 (COM)  → existing TS detector (snoops independently above)
    --   K28.3 (SKP)  → consume silently
    --   Other        → UPP passthrough (upp_rx_sym/valid)
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_class_state    <= RXC_IDLE;
                upp_rx_sym_r      <= (others => '0');
                upp_rx_valid_r    <= '0';
                dpkt_rx_sym       <= (others => '0');
                dpkt_rx_sym_valid <= '0';
            else
                -- Default: no UPP or dpkt output this cycle
                upp_rx_valid_r    <= '0';
                dpkt_rx_sym_valid <= '0';

                if phy_rx_valid = '1' then
                    case rx_class_state is
                        when RXC_IDLE =>
                            if phy_rx_sym(8) = '1' then
                                -- K-symbol: classify
                                case phy_rx_sym(7 downto 0) is
                                    when K27_7 =>
                                        -- SLC: LCMD RX handles independently
                                        null;
                                    when K28_6 =>
                                        -- SHP: HPKT RX handles independently
                                        null;
                                    when K28_2 =>
                                        -- SDP: enter SDP accumulation mode
                                        rx_class_state <= RXC_SDP_ACTIVE;
                                    when K28_5 =>
                                        -- COM: TS detector handles independently
                                        null;
                                    when K28_3 =>
                                        -- SKP: consume silently
                                        null;
                                    when others =>
                                        -- Unknown K-symbol: forward to UPP
                                        upp_rx_sym_r   <= phy_rx_sym;
                                        upp_rx_valid_r <= '1';
                                end case;
                            else
                                -- D-symbol: forward to UPP passthrough
                                upp_rx_sym_r   <= phy_rx_sym;
                                upp_rx_valid_r <= '1';
                            end if;

                        when RXC_SDP_ACTIVE =>
                            -- Forward all symbols to dpkt framer until EDB
                            if phy_rx_sym = ('1' & K28_7) then
                                rx_class_state <= RXC_IDLE;
                            else
                                dpkt_rx_sym       <= phy_rx_sym;
                                dpkt_rx_sym_valid <= '1';
                            end if;

                        when RXC_SKP_ACTIVE =>
                            -- Consume SKP symbols until non-SKP
                            if phy_rx_sym /= ('1' & K28_3) then
                                rx_class_state <= RXC_IDLE;
                            end if;
                    end case;
                end if;
            end if;
        end if;
    end process;

    upp_rx_sym   <= upp_rx_sym_r;
    upp_rx_valid <= upp_rx_valid_r;
    phy_rx_ready <= '1';  -- Always ready for RX

    ---------------------------------------------------------------------------
    -- LFPS RX type detection
    -- Monitor phy_rx_elec_idle transitions to classify LFPS burst patterns.
    -- Count burst duration (elec_idle='0' cycles), then classify on burst end.
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                lfps_rx_type    <= "000";
                lfps_burst_cnt  <= (others => '0');
                lfps_prev_idle  <= '1';
            else
                lfps_prev_idle <= phy_rx_elec_idle;

                if phy_rx_elec_idle = '0' then
                    -- In burst: count duration
                    lfps_burst_cnt <= lfps_burst_cnt + 1;
                elsif lfps_prev_idle = '0' and phy_rx_elec_idle = '1' then
                    -- Burst ended: classify by duration
                    if lfps_burst_cnt < 10 then
                        lfps_rx_type <= "010";  -- Ping
                    elsif lfps_burst_cnt < 50 then
                        lfps_rx_type <= "001";  -- Polling
                    elsif lfps_burst_cnt < 2000 then
                        lfps_rx_type <= "100";  -- U1 exit
                    else
                        lfps_rx_type <= "011";  -- Warm Reset / U2/U3
                    end if;
                    lfps_burst_cnt <= (others => '0');
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

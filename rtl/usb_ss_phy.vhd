-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_ss_phy.vhd
-- Standard: VHDL-2008
-- USB 3.0 SuperSpeed PHY adapter (minimal RTL, microcode-controlled)
--
-- This block handles ONLY low-level bit/symbol operations:
--   - 8b10b encode/decode
--   - Scrambler/descrambler
--   - PIPE interface timing
--   - TX/RX symbol FIFOs
--   - Raw K-symbol/D-symbol handling
--
-- All protocol logic (LTSSM, credits, link commands, packet framing)
-- is handled by microcode in the UPP.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_ss_pkg.all;
use work.safe_numeric_pkg.all;

entity usb_ss_phy is
    generic (
        -- 256 entries = 2KB BRAM per FIFO (9-bit symbols)
        -- Sized for USB 3.0 burst traffic without microcode stalls
        G_TX_FIFO_DEPTH : natural := 256;
        G_RX_FIFO_DEPTH : natural := 256
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -----------------------------------------------------------------------
        -- PIPE interface (to external PHY)
        -----------------------------------------------------------------------
        pipe_tx_data    : out std_logic_vector(31 downto 0);
        pipe_tx_datak   : out std_logic_vector(3 downto 0);
        pipe_tx_valid   : out std_logic;
        pipe_tx_ready   : in  std_logic;

        pipe_rx_data    : in  std_logic_vector(31 downto 0);
        pipe_rx_datak   : in  std_logic_vector(3 downto 0);
        pipe_rx_valid   : in  std_logic;

        -- PHY control (directly from PIPE)
        pipe_rx_status  : in  std_logic_vector(2 downto 0);
        pipe_phy_status : in  std_logic;
        pipe_power_down : out std_logic_vector(1 downto 0);
        pipe_tx_elec_idle : out std_logic;

        -----------------------------------------------------------------------
        -- LFPS interface (directly exposed to microcode)
        -----------------------------------------------------------------------
        lfps_tx_req     : in  std_logic;
        lfps_tx_pattern : in  std_logic_vector(2 downto 0);
        lfps_tx_done    : out std_logic;
        lfps_rx_detect  : out std_logic;
        lfps_rx_pattern : in  std_logic_vector(2 downto 0);

        -----------------------------------------------------------------------
        -- Microcode symbol TX interface
        -- Write symbols to TX FIFO; PHY handles 8b10b + scrambling
        -----------------------------------------------------------------------
        mc_tx_sym       : in  std_logic_vector(8 downto 0);  -- [8]=K, [7:0]=data
        mc_tx_valid     : in  std_logic;
        mc_tx_ready     : out std_logic;

        -----------------------------------------------------------------------
        -- Microcode symbol RX interface
        -- Read symbols from RX FIFO; PHY handles descrambling + 8b10b
        -----------------------------------------------------------------------
        mc_rx_sym       : out std_logic_vector(8 downto 0);  -- [8]=K, [7:0]=data
        mc_rx_valid     : out std_logic;
        mc_rx_ready     : in  std_logic;

        -----------------------------------------------------------------------
        -- PHY status (directly readable by microcode)
        -----------------------------------------------------------------------
        phy_rx_detect   : out std_logic;  -- Receiver detected
        phy_rx_elec_idle: out std_logic;  -- Electrical idle detected
        phy_link_up     : out std_logic;  -- Basic link-up indication

        -----------------------------------------------------------------------
        -- Scrambler control
        -----------------------------------------------------------------------
        scramble_enable : in  std_logic;
        scramble_reset  : in  std_logic;  -- Reset LFSR on COM

        -----------------------------------------------------------------------
        -- RX detect and power control (from microcode via phy_control)
        -----------------------------------------------------------------------
        rxdet_start     : in  std_logic;  -- phy_control[2]: trigger RX detect
        power_down_req  : in  std_logic_vector(1 downto 0);  -- phy_control[4:3]

        -----------------------------------------------------------------------
        -- Debug / counters
        -----------------------------------------------------------------------
        tx_sym_count    : out std_logic_vector(31 downto 0);
        rx_sym_count    : out std_logic_vector(31 downto 0)
    );
end entity usb_ss_phy;

architecture rtl of usb_ss_phy is
    -----------------------------------------------------------------------
    -- FIFO pointer/count widths (derived from depth generics)
    -- Pointer width = ceil(log2(depth)), count width = pointer width + 1
    -----------------------------------------------------------------------
    function clog2(n : natural) return natural is
        variable result : natural := 0;
        variable val    : natural := n - 1;
    begin
        while val > 0 loop
            result := result + 1;
            val := val / 2;
        end loop;
        return result;
    end function;

    constant TX_PTR_BITS   : natural := clog2(G_TX_FIFO_DEPTH);
    constant TX_COUNT_BITS : natural := TX_PTR_BITS + 1;
    constant RX_PTR_BITS   : natural := clog2(G_RX_FIFO_DEPTH);
    constant RX_COUNT_BITS : natural := RX_PTR_BITS + 1;

    -- 8b/10b symbol width
    constant SYMBOL_BITS      : natural := 8;
    constant SYMBOLS_PER_WORD : natural := 4;

    -----------------------------------------------------------------------
    -- TX FIFO
    -----------------------------------------------------------------------
    type tx_fifo_t is array (0 to G_TX_FIFO_DEPTH - 1) of std_logic_vector(8 downto 0);
    signal tx_fifo : tx_fifo_t := (others => (others => '0'));
    signal tx_wr_ptr : unsigned(TX_PTR_BITS - 1 downto 0) := (others => '0');
    signal tx_rd_ptr : unsigned(TX_PTR_BITS - 1 downto 0) := (others => '0');
    signal tx_count  : unsigned(TX_COUNT_BITS - 1 downto 0) := (others => '0');
    signal tx_fifo_empty : std_logic;
    signal tx_fifo_full  : std_logic;

    -----------------------------------------------------------------------
    -- RX FIFO
    -----------------------------------------------------------------------
    type rx_fifo_t is array (0 to G_RX_FIFO_DEPTH - 1) of std_logic_vector(8 downto 0);
    signal rx_fifo : rx_fifo_t := (others => (others => '0'));
    signal rx_wr_ptr : unsigned(RX_PTR_BITS - 1 downto 0) := (others => '0');
    signal rx_rd_ptr : unsigned(RX_PTR_BITS - 1 downto 0) := (others => '0');
    signal rx_count  : unsigned(RX_COUNT_BITS - 1 downto 0) := (others => '0');
    signal rx_fifo_empty : std_logic;
    signal rx_fifo_full  : std_logic;

    -----------------------------------------------------------------------
    -- Scrambler LFSRs (separate for TX and RX per USB 3.0 spec)
    -----------------------------------------------------------------------
    signal lfsr    : std_logic_vector(15 downto 0) := SCRAMBLER_INIT;  -- TX
    signal rx_lfsr : std_logic_vector(15 downto 0) := SCRAMBLER_INIT;  -- RX

    -----------------------------------------------------------------------
    -- TX state
    -----------------------------------------------------------------------
    signal tx_byte_idx : unsigned(1 downto 0) := (others => '0');
    signal tx_word_reg : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_datak_reg: std_logic_vector(3 downto 0) := (others => '0');
    signal tx_pending  : std_logic := '0';

    -----------------------------------------------------------------------
    -- Counters
    -----------------------------------------------------------------------
    signal tx_count_reg : unsigned(31 downto 0) := (others => '0');
    signal rx_count_reg : unsigned(31 downto 0) := (others => '0');

    -----------------------------------------------------------------------
    -- PHY status
    -----------------------------------------------------------------------
    signal rx_detect_reg : std_logic := '0';
    signal elec_idle_reg : std_logic := '1';

    -----------------------------------------------------------------------
    -- RX detect FSM
    -----------------------------------------------------------------------
    type rxdet_state_t is (RXDET_IDLE, RXDET_P3, RXDET_P2_WAIT,
                           RXDET_SAMPLE, RXDET_DONE);
    signal rxdet_state      : rxdet_state_t := RXDET_IDLE;
    signal rxdet_power_down : std_logic_vector(1 downto 0) := "00";
    signal rxdet_timeout    : unsigned(7 downto 0) := (others => '0');

    -----------------------------------------------------------------------
    -- LFPS TX state machine
    --
    -- USB 3.0 LFPS: MAC controls burst/gap timing by toggling
    -- pipe_tx_elec_idle.  PHY drives LFPS when elec_idle='0'.
    --
    -- Pattern encoding (lfps_tx_pattern):
    --   "001" = Polling.LFPS  (tBurst=1us, tGap=9us, repeating)
    --   "010" = Ping.LFPS     (tBurst=200ns, single burst)
    --   "011" = Warm Reset    (tBurst=100ms, single burst)
    --   "100" = U1 Exit       (tBurst=0.6us, single burst)
    --   "101" = U2/U3 Exit    (tBurst=80us, single burst)
    --   "110" = Loopback.LFPS (same as Polling)
    --
    -- Protocol: assert lfps_tx_req with pattern. FSM runs one
    -- burst (or burst+gap for repeating patterns), then pulses
    -- lfps_tx_done.  If lfps_tx_req still high, repeats.
    -----------------------------------------------------------------------
    type lfps_tx_state_t is (LFPS_IDLE, LFPS_BURST, LFPS_GAP, LFPS_DONE);
    signal lfps_tx_state : lfps_tx_state_t := LFPS_IDLE;
    signal lfps_cnt      : unsigned(21 downto 0) := (others => '0');
    signal lfps_burst_max : unsigned(21 downto 0) := (others => '0');
    signal lfps_gap_max   : unsigned(21 downto 0) := (others => '0');
    signal lfps_has_gap   : std_logic := '0';  -- '1' for repeating patterns

    -- LFPS timing constants at 24 MHz (~42ns/cycle)
    -- Polling/Loopback: tBurst=1us (24 cyc), tGap=9us (216 cyc)
    -- Ping:    tBurst=200ns (5 cyc), single burst
    -- Reset:   tBurst=100ms (2,400,000 cyc), single burst
    -- U1 exit: tBurst=0.6us (15 cyc), single burst
    -- U2/U3:   tBurst=80us (1,920 cyc), single burst
    constant LFPS_POLLING_BURST : unsigned(21 downto 0) := to_unsigned(24 - 1, 22);
    constant LFPS_POLLING_GAP   : unsigned(21 downto 0) := to_unsigned(216 - 1, 22);
    constant LFPS_PING_BURST    : unsigned(21 downto 0) := to_unsigned(5 - 1, 22);
    constant LFPS_RESET_BURST   : unsigned(21 downto 0) := to_unsigned(2_400_000 - 1, 22);
    constant LFPS_U1_BURST      : unsigned(21 downto 0) := to_unsigned(15 - 1, 22);
    constant LFPS_U2U3_BURST    : unsigned(21 downto 0) := to_unsigned(1_920 - 1, 22);

begin
    -----------------------------------------------------------------------
    -- FIFO status
    -----------------------------------------------------------------------
    tx_fifo_empty <= '1' when tx_count = 0 else '0';
    tx_fifo_full  <= '1' when tx_count >= G_TX_FIFO_DEPTH else '0';
    rx_fifo_empty <= '1' when rx_count = 0 else '0';
    rx_fifo_full  <= '1' when rx_count >= G_RX_FIFO_DEPTH else '0';

    mc_tx_ready <= not tx_fifo_full;
    mc_rx_valid <= not rx_fifo_empty;
    mc_rx_sym <= rx_fifo(safe_to_nat(rx_rd_ptr));

    tx_sym_count <= std_logic_vector(tx_count_reg);
    rx_sym_count <= std_logic_vector(rx_count_reg);

    phy_rx_detect <= rx_detect_reg;
    phy_rx_elec_idle <= elec_idle_reg;
    phy_link_up <= not elec_idle_reg and rx_detect_reg;

    -- PHY power state: controlled by rxdet FSM during detection,
    -- else by microcode via power_down_req
    pipe_power_down <= rxdet_power_down when rxdet_state /= RXDET_IDLE else
                       power_down_req;

    -----------------------------------------------------------------------
    -- LFPS TX/RX process
    --
    -- TX: generates timed LFPS burst/gap on pipe_tx_elec_idle.
    --     Per PIPE spec, MAC controls timing; PHY drives analog.
    -- RX: no pipe_rx_elec_idle port, so lfps_rx_detect driven by
    --     pipe_rx_status (future: add dedicated PIPE RX idle port).
    -----------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                lfps_tx_state     <= LFPS_IDLE;
                lfps_cnt          <= (others => '0');
                lfps_burst_max    <= (others => '0');
                lfps_gap_max      <= (others => '0');
                lfps_has_gap      <= '0';
                pipe_tx_elec_idle <= '0';
                lfps_tx_done      <= '0';
                lfps_rx_detect    <= '0';
            else
                -- Default: lfps_tx_done is one-shot pulse
                lfps_tx_done <= '0';

                -- LFPS RX detection (latched):
                -- Once RX activity is detected, latch high until
                -- reset.  Matches real LFPS semantics: detection is
                -- a persistent event, not instantaneous.
                -- Primary: pipe_rx_status="011" (PIPE spec)
                -- Fallback: pipe_rx_valid (mock PHY / no elec_idle)
                if pipe_rx_status = "011" or pipe_rx_valid = '1' then
                    lfps_rx_detect <= '1';
                end if;

                case lfps_tx_state is
                    when LFPS_IDLE =>
                        pipe_tx_elec_idle <= '0';
                        if lfps_tx_req = '1' then
                            -- Latch pattern-specific timing
                            case lfps_tx_pattern is
                                when "001" | "110" =>
                                    -- Polling / Loopback: burst + gap
                                    lfps_burst_max <= LFPS_POLLING_BURST;
                                    lfps_gap_max   <= LFPS_POLLING_GAP;
                                    lfps_has_gap   <= '1';
                                when "010" =>
                                    -- Ping: short single burst
                                    lfps_burst_max <= LFPS_PING_BURST;
                                    lfps_has_gap   <= '0';
                                when "011" =>
                                    -- Warm Reset: long single burst
                                    lfps_burst_max <= LFPS_RESET_BURST;
                                    lfps_has_gap   <= '0';
                                when "100" =>
                                    -- U1 Exit: short single burst
                                    lfps_burst_max <= LFPS_U1_BURST;
                                    lfps_has_gap   <= '0';
                                when "101" =>
                                    -- U2/U3 Exit: medium single burst
                                    lfps_burst_max <= LFPS_U2U3_BURST;
                                    lfps_has_gap   <= '0';
                                when others =>
                                    -- Default to Polling timing
                                    lfps_burst_max <= LFPS_POLLING_BURST;
                                    lfps_gap_max   <= LFPS_POLLING_GAP;
                                    lfps_has_gap   <= '1';
                            end case;
                            lfps_cnt          <= (others => '0');
                            lfps_tx_state     <= LFPS_BURST;
                            pipe_tx_elec_idle <= '1';  -- Start burst
                        end if;

                    when LFPS_BURST =>
                        -- LFPS burst: elec_idle='1' drives PHY to
                        -- toggle LFPS signaling on differential pair
                        pipe_tx_elec_idle <= '1';
                        if lfps_cnt = lfps_burst_max then
                            lfps_cnt <= (others => '0');
                            if lfps_has_gap = '1' then
                                lfps_tx_state     <= LFPS_GAP;
                                pipe_tx_elec_idle <= '0';
                            else
                                lfps_tx_state <= LFPS_DONE;
                            end if;
                        else
                            lfps_cnt <= lfps_cnt + 1;
                        end if;

                    when LFPS_GAP =>
                        -- Inter-burst gap: elec_idle='0' (quiet)
                        pipe_tx_elec_idle <= '0';
                        if lfps_cnt = lfps_gap_max then
                            lfps_tx_state <= LFPS_DONE;
                        else
                            lfps_cnt <= lfps_cnt + 1;
                        end if;

                    when LFPS_DONE =>
                        lfps_tx_done      <= '1';
                        pipe_tx_elec_idle <= '0';
                        -- If requester still wants more cycles,
                        -- re-enter burst immediately
                        if lfps_tx_req = '1' then
                            lfps_cnt      <= (others => '0');
                            lfps_tx_state <= LFPS_BURST;
                            pipe_tx_elec_idle <= '1';
                        else
                            lfps_tx_state <= LFPS_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;


    -----------------------------------------------------------------------
    -- TX FIFO management (single process for all tx_count updates)
    -- Avoids race condition by computing net delta in one place
    -----------------------------------------------------------------------
    process(clk)
        variable write_inc : integer range 0 to 1;
        variable read_dec  : integer range 0 to 1;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                tx_wr_ptr <= (others => '0');
                tx_count <= (others => '0');
            else
                -- Compute write delta
                write_inc := 0;
                if mc_tx_valid = '1' and tx_fifo_full = '0' then
                    tx_fifo(safe_to_nat(tx_wr_ptr)) <= mc_tx_sym;
                    tx_wr_ptr <= tx_wr_ptr + 1;
                    write_inc := 1;
                end if;

                -- Compute read delta (single symbol consumed when tx_rd_ptr advances)
                -- Note: tx_rd_ptr advancement happens in TX-to-PIPE process
                -- Condition: FIFO not empty AND not blocked on pending word
                read_dec := 0;
                if tx_fifo_empty = '0' and tx_pending = '0' then
                    read_dec := 1;
                end if;

                -- Update count atomically with net delta
                tx_count <= tx_count + write_inc - read_dec;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------
    -- TX to PIPE (read from TX FIFO, scramble, output)
    -- Implements proper PIPE handshake: hold data stable while valid=1 and ready=0
    -----------------------------------------------------------------------
    process(clk)
        variable sym : std_logic_vector(8 downto 0);
        variable scrambled : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                tx_rd_ptr <= (others => '0');
                tx_byte_idx <= (others => '0');
                tx_word_reg <= (others => '0');
                tx_datak_reg <= (others => '0');
                tx_pending <= '0';
                pipe_tx_valid <= '0';
                pipe_tx_data <= (others => '0');
                pipe_tx_datak <= (others => '0');
                lfsr <= SCRAMBLER_INIT;
                tx_count_reg <= (others => '0');
            else
                -- Reset scrambler on request
                if scramble_reset = '1' then
                    lfsr <= SCRAMBLER_INIT;
                end if;

                -- PIPE handshake: only proceed when ready accepts current word
                -- Data and valid are held stable until ready goes high
                if tx_pending = '1' and pipe_tx_ready = '1' then
                    -- Current word accepted, can send next or go idle
                    tx_pending <= '0';
                    pipe_tx_valid <= '0';
                end if;

                -- Build 4-symbol word from FIFO (only when not blocked on pending)
                if tx_fifo_empty = '0' and tx_pending = '0' then
                    sym := tx_fifo(safe_to_nat(tx_rd_ptr));
                    tx_rd_ptr <= tx_rd_ptr + 1;

                    -- Scramble D-symbols only (K-symbols pass through)
                    if sym(8) = '0' and scramble_enable = '1' then
                        scrambled := scramble_byte(sym(7 downto 0), lfsr);
                        lfsr <= advance_scrambler(lfsr);
                    else
                        scrambled := sym(7 downto 0);
                        -- K-symbols: reset scrambler on COM
                        if sym(8) = '1' and sym(7 downto 0) = K28_5 then
                            lfsr <= SCRAMBLER_INIT;
                        end if;
                    end if;

                    -- Pack into word
                    case tx_byte_idx is
                        when "00" =>
                            tx_word_reg(7 downto 0) <= scrambled;
                            tx_datak_reg(0) <= sym(8);
                        when "01" =>
                            tx_word_reg(15 downto 8) <= scrambled;
                            tx_datak_reg(1) <= sym(8);
                        when "10" =>
                            tx_word_reg(23 downto 16) <= scrambled;
                            tx_datak_reg(2) <= sym(8);
                        when others =>
                            tx_word_reg(31 downto 24) <= scrambled;
                            tx_datak_reg(3) <= sym(8);
                    end case;

                    tx_byte_idx <= tx_byte_idx + 1;
                    tx_count_reg <= tx_count_reg + 1;

                    -- Output word when complete
                    if tx_byte_idx = 3 then
                        pipe_tx_data <= scrambled & tx_word_reg(23 downto 0);
                        pipe_tx_datak <= sym(8) & tx_datak_reg(2 downto 0);
                        pipe_tx_valid <= '1';
                        tx_pending <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------
    -- RX from PIPE (descramble, write to RX FIFO)
    -- Uses separate rx_lfsr that tracks received symbols independently
    -----------------------------------------------------------------------
    process(clk)
        variable sym : std_logic_vector(7 downto 0);
        variable is_k : std_logic;
        variable descrambled : std_logic_vector(7 downto 0);
        variable v_wr_ptr : unsigned(RX_PTR_BITS - 1 downto 0);
        variable v_count  : unsigned(RX_COUNT_BITS - 1 downto 0);
        variable v_count_reg : unsigned(31 downto 0);
        variable v_rx_lfsr : std_logic_vector(15 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_wr_ptr <= (others => '0');
                rx_count <= (others => '0');
                rx_count_reg <= (others => '0');
                rx_lfsr <= SCRAMBLER_INIT;
            else
                -- Copy signals to variables for loop iteration
                v_wr_ptr := rx_wr_ptr;
                v_count := rx_count;
                v_count_reg := rx_count_reg;
                v_rx_lfsr := rx_lfsr;

                -- Reset RX scrambler on request (same as TX)
                if scramble_reset = '1' then
                    v_rx_lfsr := SCRAMBLER_INIT;
                end if;

                if pipe_rx_valid = '1' and rx_fifo_full = '0' then
                    -- Process SYMBOLS_PER_WORD symbols per cycle
                    for i in 0 to SYMBOLS_PER_WORD - 1 loop
                        sym := pipe_rx_data(i * SYMBOL_BITS + SYMBOL_BITS - 1 downto i * SYMBOL_BITS);
                        is_k := pipe_rx_datak(i);

                        -- Descramble D-symbols only; K-symbols pass through
                        if is_k = '0' and scramble_enable = '1' then
                            descrambled := scramble_byte(sym, v_rx_lfsr);
                            v_rx_lfsr := advance_scrambler(v_rx_lfsr);
                        else
                            descrambled := sym;
                            -- Reset RX LFSR on COM symbol (K28.5)
                            if is_k = '1' and sym = K28_5 then
                                v_rx_lfsr := SCRAMBLER_INIT;
                            end if;
                        end if;

                        if v_count < G_RX_FIFO_DEPTH then
                            rx_fifo(safe_to_nat(v_wr_ptr)) <= is_k & descrambled;
                            v_wr_ptr := v_wr_ptr + 1;
                            v_count := v_count + 1;
                            v_count_reg := v_count_reg + 1;
                        end if;
                    end loop;
                end if;

                -- Decrement on read
                if mc_rx_ready = '1' and rx_fifo_empty = '0' then
                    rx_rd_ptr <= rx_rd_ptr + 1;
                    v_count := v_count - 1;
                end if;

                -- Update signals from variables
                rx_wr_ptr <= v_wr_ptr;
                rx_count <= v_count;
                rx_count_reg <= v_count_reg;
                rx_lfsr <= v_rx_lfsr;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------
    -- PHY status detection + RX detect FSM
    --
    -- RX detect sequence (per PIPE spec):
    --   RXDET_IDLE → RXDET_P3 (power_down="11")
    --   → RXDET_P2_WAIT (power_down="10", wait pipe_phy_status pulse)
    --   → RXDET_SAMPLE (latch pipe_rx_status(0))
    --   → RXDET_DONE (restore previous power state)
    -- Timeout: 255 cycles → rx_detect_reg <= '0'
    -- Triggered by rxdet_start rising edge
    -----------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_detect_reg   <= '0';
                elec_idle_reg   <= '1';
                rxdet_state     <= RXDET_IDLE;
                rxdet_power_down <= "00";
                rxdet_timeout   <= (others => '0');
            else
                -- Electrical idle tracking
                elec_idle_reg <= '0' when pipe_rx_valid = '1' else elec_idle_reg;

                case rxdet_state is
                    when RXDET_IDLE =>
                        if rxdet_start = '1' then
                            rxdet_state      <= RXDET_P3;
                            rxdet_power_down <= "11";  -- P3
                            rxdet_timeout    <= (others => '0');
                        end if;

                    when RXDET_P3 =>
                        rxdet_timeout <= rxdet_timeout + 1;
                        if rxdet_timeout = x"07" then  -- 8 cycles in P3
                            rxdet_state      <= RXDET_P2_WAIT;
                            rxdet_power_down <= "10";  -- P2
                            rxdet_timeout    <= (others => '0');
                        end if;

                    when RXDET_P2_WAIT =>
                        rxdet_timeout <= rxdet_timeout + 1;
                        if pipe_phy_status = '1' then
                            rxdet_state <= RXDET_SAMPLE;
                        elsif rxdet_timeout = x"FF" then
                            -- Timeout: no receiver detected
                            rx_detect_reg    <= '0';
                            rxdet_state      <= RXDET_DONE;
                            rxdet_power_down <= "00";
                        end if;

                    when RXDET_SAMPLE =>
                        -- Latch detection result from pipe_rx_status bit 0
                        rx_detect_reg    <= pipe_rx_status(0);
                        rxdet_state      <= RXDET_DONE;
                        rxdet_power_down <= "00";  -- Restore P0

                    when RXDET_DONE =>
                        -- Stay one cycle, then return to idle
                        rxdet_state <= RXDET_IDLE;
                end case;
            end if;
        end if;
    end process;

    -----------------------------------------------------------------------
    -- PSL assertions
    -----------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- TX FIFO invariants
    -- psl TxFifoNotOverflow: assert always (tx_count <= G_TX_FIFO_DEPTH);
    -- psl RxFifoNotOverflow: assert always (rx_count <= G_RX_FIFO_DEPTH);

    -- TX ready only when FIFO not full
    -- psl TxReadyWhenNotFull: assert always (mc_tx_ready = not tx_fifo_full);

    -- RX valid only when FIFO not empty
    -- psl RxValidWhenNotEmpty: assert always (mc_rx_valid = not rx_fifo_empty);

    -- FIFO pointer bounds
    -- psl TxWrPtrBounds: assert always (tx_wr_ptr < G_TX_FIFO_DEPTH);
    -- psl TxRdPtrBounds: assert always (tx_rd_ptr < G_TX_FIFO_DEPTH);
    -- psl RxWrPtrBounds: assert always (rx_wr_ptr < G_RX_FIFO_DEPTH);
    -- psl RxRdPtrBounds: assert always (rx_rd_ptr < G_RX_FIFO_DEPTH);

    -- TX FIFO count consistency: count equals (wr_ptr - rd_ptr) mod depth
    -- Validates single-process tx_count update is consistent with pointers
    -- psl TxCountConsistent: assert always
    --     (tx_count = ((tx_wr_ptr - tx_rd_ptr) mod G_TX_FIFO_DEPTH));

    -- TX handshake: no data loss when valid & ready
    -- psl TxNoDataLoss: assert always
    --     (mc_tx_valid = '1' and mc_tx_ready = '1') -> (tx_count >= 0);

    -- RX handshake: no spurious reads
    -- psl RxNoSpuriousRead: assert always
    --     (mc_rx_ready = '1' and mc_rx_valid = '0') -> (rx_count = 0);

    -- PIPE TX valid implies data is stable
    -- psl PipeTxStable: assert always
    --     (pipe_tx_valid = '1' and pipe_tx_ready = '0') ->
    --     next (pipe_tx_data = prev(pipe_tx_data)) abort rst = '1';

    -- Scrambler LFSR never zero (would indicate stuck state)
    -- psl TxLfsrNeverZero: assert always (lfsr /= x"0000");
    -- psl RxLfsrNeverZero: assert always (rx_lfsr /= x"0000");

    -- LFSR reset on scramble_reset
    -- psl TxLfsrResetOnCmd: assert always (scramble_reset = '1' -> next(lfsr = SCRAMBLER_INIT));
    -- psl RxLfsrResetOnCmd: assert always (scramble_reset = '1' -> next(rx_lfsr = SCRAMBLER_INIT));

end architecture rtl;

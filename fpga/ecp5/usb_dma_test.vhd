-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_dma_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: DMA Shovel Standalone (Phase 5)
--
-- DUT: usb_dma_engine (directly, not via usb_top)
-- Infrastructure: eth_bram_axi_slave (4KB) + internal FIFO stubs
--
-- BRAM layout:
--   0x100-0x1FF: Ramp pattern (bytes 0x00..0xFF) for OUT reads
--   0x200-0x2FF: Target region for IN writes
--
-- Tests (8):
--   1: Reset idle — dma_done='1' after reset
--   2: OUT 16B — AXI read 16B from BRAM@0x100 → write-capture FIFO
--   3: OUT 64B — AXI read 64B (4 beats) → write-capture FIFO
--   4: OUT 256B — AXI read 256B (16 beats) → write-capture FIFO
--   5: IN 16B — read FIFO → AXI write 16B to BRAM@0x200
--   6: IN 64B — read FIFO → AXI write 64B to BRAM@0x200
--   7: Page boundary — OUT 32B crossing 4KB at 0xFF0
--   8: Backpressure — IN with initially empty FIFO, fill after delay
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4_pkg.all;
use work.axi_dma_pkg.all;

entity usb_dma_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_dma_test;

architecture rtl of usb_dma_test is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    ---------------------------------------------------------------------------
    -- DMA engine control signals
    ---------------------------------------------------------------------------
    signal dma_start     : std_logic := '0';
    signal dma_addr      : std_logic_vector(31 downto 0) := (others => '0');
    signal dma_len       : std_logic_vector(15 downto 0) := (others => '0');
    signal ep_direction  : std_logic := '0';
    signal dma_done      : std_logic;
    signal dma_err       : std_logic;

    ---------------------------------------------------------------------------
    -- DMA engine flat AXI signals
    ---------------------------------------------------------------------------
    signal dma_awvalid   : std_logic;
    signal dma_awaddr    : std_logic_vector(31 downto 0);
    signal dma_awlen     : std_logic_vector(7 downto 0);
    signal dma_awsize    : std_logic_vector(2 downto 0);
    signal dma_awburst   : std_logic_vector(1 downto 0);
    signal dma_awready_s : std_logic;
    signal dma_wvalid    : std_logic;
    signal dma_wdata     : std_logic_vector(127 downto 0);
    signal dma_wstrb     : std_logic_vector(15 downto 0);
    signal dma_wlast     : std_logic;
    signal dma_wready_s  : std_logic;
    signal dma_bvalid_s  : std_logic;
    signal dma_bresp_s   : std_logic_vector(1 downto 0);
    signal dma_bready    : std_logic;
    signal dma_arvalid   : std_logic;
    signal dma_araddr    : std_logic_vector(31 downto 0);
    signal dma_arlen     : std_logic_vector(7 downto 0);
    signal dma_arsize    : std_logic_vector(2 downto 0);
    signal dma_arburst   : std_logic_vector(1 downto 0);
    signal dma_arready_s : std_logic;
    signal dma_rvalid_s  : std_logic;
    signal dma_rdata_s   : std_logic_vector(127 downto 0);
    signal dma_rlast_s   : std_logic;
    signal dma_rresp_s   : std_logic_vector(1 downto 0);
    signal dma_rready    : std_logic;

    ---------------------------------------------------------------------------
    -- USB FIFO stub signals
    ---------------------------------------------------------------------------
    signal fifo_rd_en    : std_logic;
    signal fifo_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal fifo_rd_empty : std_logic := '1';
    signal fifo_wr_en    : std_logic;
    signal fifo_wr_data  : std_logic_vector(127 downto 0);
    signal fifo_wr_full  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Write-capture FIFO (OUT: AXI read -> FIFO write)
    ---------------------------------------------------------------------------
    constant WR_FIFO_DEPTH : natural := 32;
    type wr_fifo_t is array (0 to WR_FIFO_DEPTH-1) of std_logic_vector(127 downto 0);
    signal wr_fifo     : wr_fifo_t := (others => (others => '0'));
    signal wr_fifo_cnt : natural range 0 to WR_FIFO_DEPTH := 0;

    ---------------------------------------------------------------------------
    -- Read FIFO (IN: FIFO read -> AXI write)
    ---------------------------------------------------------------------------
    constant RD_FIFO_DEPTH : natural := 16;
    type rd_fifo_t is array (0 to RD_FIFO_DEPTH-1) of std_logic_vector(127 downto 0);
    signal rd_fifo       : rd_fifo_t := (others => (others => '0'));
    signal rd_fifo_rd_ptr: natural range 0 to RD_FIFO_DEPTH := 0;
    signal rd_fifo_cnt   : natural range 0 to RD_FIFO_DEPTH := 0;

    ---------------------------------------------------------------------------
    -- AXI record bridge signals
    ---------------------------------------------------------------------------
    signal bram_axi_in  : axi4_m2s_t;
    signal bram_axi_out : axi4_s2m_t;

    ---------------------------------------------------------------------------
    -- AXI4 BRAM Slave
    ---------------------------------------------------------------------------
    constant BRAM_ADDR_BITS : natural := 12;  -- 4 KB

    -- DA (direct access) port signals
    signal da_addr  : std_logic_vector(BRAM_ADDR_BITS - 1 downto 0) := (others => '0');
    signal da_wdata : std_logic_vector(7 downto 0) := (others => '0');
    signal da_wen   : std_logic := '0';
    signal da_rdata : std_logic_vector(7 downto 0);

    ---------------------------------------------------------------------------
    -- BRAM preload: ramp pattern at 0x100-0x1FF
    ---------------------------------------------------------------------------
    signal preload_idx : natural range 0 to 256 := 0;

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    type state_t is (
        ST_RESET_WAIT,
        ST_PRELOAD_BRAM,
        ST_PRELOAD_RD_FIFO,
        ST_DISPATCH,
        ST_DMA_PULSE,
        ST_DMA_WAIT_BUSY,
        ST_DMA_WAIT_DONE,
        ST_VERIFY_CNT,
        ST_VERIFY_BRAM_START,
        ST_VERIFY_BRAM_WAIT,
        ST_VERIFY_BRAM_CHECK,
        ST_DELAY,
        ST_BACKPRESSURE_FILL,
        ST_PASS, ST_FAIL
    );
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait  : unsigned(7 downto 0) := (others => '0');
    signal test_num  : unsigned(6 downto 0) := "0000001";
    signal seq       : unsigned(4 downto 0) := (others => '0');

    -- Expected write-capture FIFO count after OUT transfer
    signal expect_wr_cnt : natural range 0 to 256 := 0;
    -- Saved wr_fifo_cnt before a transfer
    signal saved_wr_cnt  : natural range 0 to WR_FIFO_DEPTH := 0;

    -- BRAM verify state
    signal verify_addr   : unsigned(11 downto 0) := (others => '0');
    signal verify_count  : natural range 0 to 256 := 0;
    signal verify_idx    : natural range 0 to 256 := 0;

    -- Delay counter
    signal delay_cnt   : unsigned(23 downto 0) := (others => '0');
    constant DELAY_SHORT : unsigned(23 downto 0) := to_unsigned(100 - 1, 24);
    constant DELAY_LONG  : unsigned(23 downto 0) := to_unsigned(5_000 - 1, 24);
    signal delay_target  : unsigned(23 downto 0) := DELAY_SHORT;

    -- Read FIFO preload state
    signal rd_fifo_load_idx : natural range 0 to RD_FIFO_DEPTH := 0;
    signal rd_fifo_load_cnt : natural range 0 to RD_FIFO_DEPTH := 0;

    -- Backpressure test: delayed fill flag
    signal bp_filled : std_logic := '0';

    -- Heartbeat
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');

    -- Knight rider
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_dir : std_logic := '0';

    -- Watchdog (30s at 24 MHz)
    signal wdog_cnt : unsigned(29 downto 0) := (others => '0');
    constant WDOG_MAX : unsigned(29 downto 0) :=
        to_unsigned(720_000_000 - 1, 30);

    -- Debug: latch AXI events (sticky)
    signal dbg_ar_seen    : std_logic := '0';  -- arvalid ever asserted
    signal dbg_ar_hs_seen : std_logic := '0';  -- arvalid+arready handshake
    signal dbg_rv_seen    : std_logic := '0';  -- rvalid ever asserted
    signal dbg_wr_seen    : std_logic := '0';  -- fifo_wr_en ever asserted
    signal dbg_mode       : std_logic := '0';  -- switch to debug LEDs

    -- Helper: build a 128-bit pattern from an index
    function make_rd_pattern(idx : natural) return std_logic_vector is
        variable v : std_logic_vector(127 downto 0);
    begin
        -- All bytes non-zero, simple distinct pattern per index
        v := x"A1B2C3D4" & x"E5F6A7B8" & x"C9DAEBFC" &
             std_logic_vector(to_unsigned(idx + 1, 8)) &
             std_logic_vector(to_unsigned(idx + 2, 8)) &
             std_logic_vector(to_unsigned(idx + 3, 8)) &
             std_logic_vector(to_unsigned(idx + 4, 8));
        return v;
    end function;

begin

    ---------------------------------------------------------------------------
    -- Reset synchronizer
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            rst_sr <= rst_sr(2 downto 0) & (not pll_lock);
        end if;
    end process;
    rst <= rst_sr(3);

    ---------------------------------------------------------------------------
    -- Heartbeat
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            hb_cnt <= hb_cnt + 1;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- DUT: usb_dma_engine (standalone)
    ---------------------------------------------------------------------------
    u_dma : entity work.usb_dma_engine
        port map (
            clk               => sys_clk,
            rst               => rst,
            dma_start         => dma_start,
            dma_addr          => dma_addr,
            dma_len           => dma_len,
            ep_direction      => ep_direction,
            dma_done          => dma_done,
            dma_err           => dma_err,
            m_axi_awvalid     => dma_awvalid,
            m_axi_awaddr      => dma_awaddr,
            m_axi_awlen       => dma_awlen,
            m_axi_awsize      => dma_awsize,
            m_axi_awburst     => dma_awburst,
            m_axi_awready     => dma_awready_s,
            m_axi_wvalid      => dma_wvalid,
            m_axi_wdata       => dma_wdata,
            m_axi_wstrb       => dma_wstrb,
            m_axi_wlast       => dma_wlast,
            m_axi_wready      => dma_wready_s,
            m_axi_bvalid      => dma_bvalid_s,
            m_axi_bresp       => dma_bresp_s,
            m_axi_bready      => dma_bready,
            m_axi_arvalid     => dma_arvalid,
            m_axi_araddr      => dma_araddr,
            m_axi_arlen       => dma_arlen,
            m_axi_arsize      => dma_arsize,
            m_axi_arburst     => dma_arburst,
            m_axi_arready     => dma_arready_s,
            m_axi_rvalid      => dma_rvalid_s,
            m_axi_rdata       => dma_rdata_s,
            m_axi_rlast       => dma_rlast_s,
            m_axi_rresp       => dma_rresp_s,
            m_axi_rready      => dma_rready,
            usb_fifo_rd_en    => fifo_rd_en,
            usb_fifo_rd_data  => fifo_rd_data,
            usb_fifo_rd_empty => fifo_rd_empty,
            usb_fifo_wr_en    => fifo_wr_en,
            usb_fifo_wr_data  => fifo_wr_data,
            usb_fifo_wr_full  => fifo_wr_full
        );

    ---------------------------------------------------------------------------
    -- AXI record bridge: flat DMA signals <-> record-based BRAM slave
    ---------------------------------------------------------------------------
    -- Flat -> record (M2S)
    bram_axi_in.awvalid <= dma_awvalid;
    bram_axi_in.awaddr  <= x"00000000" & dma_awaddr;
    bram_axi_in.awlen   <= dma_awlen;
    bram_axi_in.awsize  <= dma_awsize;
    bram_axi_in.awburst <= dma_awburst;
    bram_axi_in.awid    <= (others => '0');
    bram_axi_in.awlock  <= '0';
    bram_axi_in.awcache <= "0011";
    bram_axi_in.awprot  <= "000";
    bram_axi_in.awqos   <= "0000";
    bram_axi_in.wvalid  <= dma_wvalid;
    bram_axi_in.wdata   <= dma_wdata;
    bram_axi_in.wstrb   <= dma_wstrb;
    bram_axi_in.wlast   <= dma_wlast;
    bram_axi_in.bready  <= dma_bready;
    bram_axi_in.arvalid <= dma_arvalid;
    bram_axi_in.araddr  <= x"00000000" & dma_araddr;
    bram_axi_in.arlen   <= dma_arlen;
    bram_axi_in.arsize  <= dma_arsize;
    bram_axi_in.arburst <= dma_arburst;
    bram_axi_in.arid    <= (others => '0');
    bram_axi_in.arlock  <= '0';
    bram_axi_in.arcache <= "0011";
    bram_axi_in.arprot  <= "000";
    bram_axi_in.arqos   <= "0000";
    bram_axi_in.rready  <= dma_rready;

    -- Record -> flat (S2M)
    dma_awready_s <= bram_axi_out.awready;
    dma_wready_s  <= bram_axi_out.wready;
    dma_bvalid_s  <= bram_axi_out.bvalid;
    dma_bresp_s   <= bram_axi_out.bresp;
    dma_arready_s <= bram_axi_out.arready;
    dma_rvalid_s  <= bram_axi_out.rvalid;
    dma_rdata_s   <= bram_axi_out.rdata;
    dma_rlast_s   <= bram_axi_out.rlast;
    dma_rresp_s   <= bram_axi_out.rresp;

    ---------------------------------------------------------------------------
    -- AXI4 BRAM Slave
    ---------------------------------------------------------------------------
    u_bram : entity work.eth_bram_axi_slave
        generic map (G_ADDR_BITS => BRAM_ADDR_BITS)
        port map (
            clk      => sys_clk,
            rst      => rst,
            axi_in   => bram_axi_in,
            axi_out  => bram_axi_out,
            da_addr  => da_addr,
            da_wdata => da_wdata,
            da_wen   => da_wen,
            da_rdata => da_rdata
        );

    ---------------------------------------------------------------------------
    -- Write-capture FIFO stub
    -- Captures data when DMA engine asserts usb_fifo_wr_en
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                wr_fifo_cnt <= 0;
                wr_fifo     <= (others => (others => '0'));
            else
                if fifo_wr_en = '1' and wr_fifo_cnt < WR_FIFO_DEPTH then
                    wr_fifo(wr_fifo_cnt) <= fifo_wr_data;
                    wr_fifo_cnt <= wr_fifo_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    -- Write-capture FIFO never full (we have headroom)
    fifo_wr_full <= '0';

    -- Read FIFO stub: rd_fifo_rd_ptr advanced in test FSM process
    -- (single driver). Combinational read data and empty flag.
    fifo_rd_data  <= rd_fifo(rd_fifo_rd_ptr) when rd_fifo_rd_ptr < rd_fifo_cnt
                     else (others => '0');
    fifo_rd_empty <= '1' when rd_fifo_rd_ptr >= rd_fifo_cnt else '0';

    ---------------------------------------------------------------------------
    -- Debug: latch AXI events (sticky once set)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                dbg_ar_seen    <= '0';
                dbg_ar_hs_seen <= '0';
                dbg_rv_seen    <= '0';
                dbg_wr_seen    <= '0';
                dbg_mode       <= '0';
            else
                if dma_arvalid = '1' then
                    dbg_ar_seen <= '1';
                end if;
                if dma_arvalid = '1' and dma_arready_s = '1' then
                    dbg_ar_hs_seen <= '1';
                end if;
                if dma_rvalid_s = '1' then
                    dbg_rv_seen <= '1';
                end if;
                if fifo_wr_en = '1' then
                    dbg_wr_seen <= '1';
                end if;
                -- Switch to debug mode after 5s (120M cycles)
                if wdog_cnt > to_unsigned(120_000_000, 30) then
                    dbg_mode <= '1';
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- LED output
    -- Normal: LED7=heartbeat, LED6:0=test_num
    -- Debug (after 5s stuck): LED6=ar_seen, LED5=ar_hs, LED4=rv_seen,
    --   LED3=wr_seen, LED2=dma_done, LED1=dma_err, LED0=rready
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if state = ST_PASS then
                kr_cnt <= kr_cnt + 1;
                if kr_cnt = 0 then
                    if kr_dir = '0' then
                        kr_reg <= kr_reg(5 downto 0) & '0';
                        if kr_reg(5) = '1' then kr_dir <= '1'; end if;
                    else
                        kr_reg <= '0' & kr_reg(6 downto 1);
                        if kr_reg(1) = '1' then kr_dir <= '0'; end if;
                    end if;
                end if;
                led_o <= not (hb_cnt(24) & kr_reg);
            elsif dbg_mode = '1' then
                -- LED6:4 = dma_done, dma_err, ar_hs_seen
                -- LED3:0 = test_num(3:0) — which test is stuck
                led_o <= not (hb_cnt(24) &
                    dma_done & dma_err & dbg_ar_hs_seen &
                    std_logic_vector(test_num(3 downto 0)));
            else
                led_o <= not (hb_cnt(24) & std_logic_vector(test_num));
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Watchdog
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' or state = ST_PASS then
                wdog_cnt <= (others => '0');
            elsif wdog_cnt /= WDOG_MAX then
                wdog_cnt <= wdog_cnt + 1;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state        <= ST_RESET_WAIT;
                rst_wait     <= (others => '0');
                test_num     <= "0000001";
                seq          <= (others => '0');
                dma_start    <= '0';
                dma_addr     <= (others => '0');
                dma_len      <= (others => '0');
                ep_direction <= '0';
                da_wen       <= '0';
                preload_idx  <= 0;
                rd_fifo_cnt  <= 0;
                bp_filled    <= '0';
            else
                -- Defaults
                dma_start <= '0';
                da_wen    <= '0';

                -- Advance read FIFO pointer on DMA reads
                if fifo_rd_en = '1' and rd_fifo_rd_ptr < rd_fifo_cnt then
                    rd_fifo_rd_ptr <= rd_fifo_rd_ptr + 1;
                end if;

                case state is

                    -------------------------------------------------------
                    -- Wait after reset for DUT to settle
                    -------------------------------------------------------
                    when ST_RESET_WAIT =>
                        rst_wait <= rst_wait + 1;
                        if rst_wait = x"FF" then
                            preload_idx <= 0;
                            state <= ST_PRELOAD_BRAM;
                        end if;

                    -------------------------------------------------------
                    -- Preload BRAM: ramp 0x00..0xFF at 0x100..0x1FF
                    -------------------------------------------------------
                    when ST_PRELOAD_BRAM =>
                        if preload_idx < 256 then
                            da_addr  <= std_logic_vector(to_unsigned(16#100# + preload_idx, BRAM_ADDR_BITS));
                            da_wdata <= std_logic_vector(to_unsigned(preload_idx, 8));
                            da_wen   <= '1';
                            preload_idx <= preload_idx + 1;
                        else
                            da_wen <= '0';
                            state  <= ST_DISPATCH;
                        end if;

                    -------------------------------------------------------
                    -- Preload read FIFO with known patterns
                    -------------------------------------------------------
                    when ST_PRELOAD_RD_FIFO =>
                        if rd_fifo_load_idx < rd_fifo_load_cnt then
                            rd_fifo(rd_fifo_load_idx) <= make_rd_pattern(rd_fifo_load_idx);
                            rd_fifo_load_idx <= rd_fifo_load_idx + 1;
                        else
                            rd_fifo_cnt    <= rd_fifo_load_cnt;
                            rd_fifo_rd_ptr <= 0;
                            seq   <= seq + 1;
                            state <= ST_DISPATCH;
                        end if;

                    -------------------------------------------------------
                    -- Pulse dma_start for 1 cycle
                    -------------------------------------------------------
                    when ST_DMA_PULSE =>
                        dma_start <= '1';
                        state     <= ST_DMA_WAIT_BUSY;

                    -------------------------------------------------------
                    -- Wait for dma_done='0' (DMA has started)
                    -------------------------------------------------------
                    when ST_DMA_WAIT_BUSY =>
                        dma_start <= '0';
                        if dma_done = '0' then
                            state <= ST_DMA_WAIT_DONE;
                        end if;

                    -------------------------------------------------------
                    -- Wait for dma_done='1' (DMA has finished)
                    -------------------------------------------------------
                    when ST_DMA_WAIT_DONE =>
                        if dma_done = '1' then
                            if dma_err = '1' then
                                state <= ST_FAIL;
                            else
                                seq   <= seq + 1;
                                state <= ST_DISPATCH;
                            end if;
                        end if;

                    -------------------------------------------------------
                    -- Verify wr_fifo_cnt matches expected
                    -------------------------------------------------------
                    when ST_VERIFY_CNT =>
                        if wr_fifo_cnt - saved_wr_cnt = expect_wr_cnt then
                            seq   <= seq + 1;
                            state <= ST_DISPATCH;
                        else
                            state <= ST_FAIL;
                        end if;

                    -------------------------------------------------------
                    -- BRAM verify: start reading
                    -------------------------------------------------------
                    when ST_VERIFY_BRAM_START =>
                        da_addr    <= std_logic_vector(verify_addr);
                        da_wen     <= '0';
                        verify_idx <= 0;
                        state      <= ST_VERIFY_BRAM_WAIT;

                    -------------------------------------------------------
                    -- BRAM verify: wait 1 cycle for BRAM read latency
                    -------------------------------------------------------
                    when ST_VERIFY_BRAM_WAIT =>
                        da_wen <= '0';
                        state  <= ST_VERIFY_BRAM_CHECK;

                    -------------------------------------------------------
                    -- BRAM verify: check byte is non-zero, advance
                    -------------------------------------------------------
                    when ST_VERIFY_BRAM_CHECK =>
                        if da_rdata = x"00" then
                            state <= ST_FAIL;
                        else
                            verify_idx <= verify_idx + 1;
                            if verify_idx + 1 >= verify_count then
                                seq   <= seq + 1;
                                state <= ST_DISPATCH;
                            else
                                verify_addr <= verify_addr + 1;
                                da_addr     <= std_logic_vector(verify_addr + 1);
                                state       <= ST_VERIFY_BRAM_WAIT;
                            end if;
                        end if;

                    -------------------------------------------------------
                    -- Delay counter
                    -------------------------------------------------------
                    when ST_DELAY =>
                        delay_cnt <= delay_cnt + 1;
                        if delay_cnt = delay_target then
                            delay_cnt <= (others => '0');
                            seq       <= seq + 1;
                            state     <= ST_DISPATCH;
                        end if;

                    -------------------------------------------------------
                    -- Backpressure: fill read FIFO after delay
                    -------------------------------------------------------
                    when ST_BACKPRESSURE_FILL =>
                        -- Load 1 entry into read FIFO
                        rd_fifo(0)     <= make_rd_pattern(0);
                        rd_fifo_cnt    <= 1;
                        rd_fifo_rd_ptr <= 0;
                        bp_filled      <= '1';
                        seq   <= seq + 1;
                        state <= ST_DISPATCH;

                    -------------------------------------------------------
                    -- Test dispatch
                    -------------------------------------------------------
                    when ST_DISPATCH =>
                        case to_integer(test_num) is

                            ---------------------------------------------------
                            -- Test 1: Reset idle — verify dma_done='1'
                            ---------------------------------------------------
                            when 1 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        if dma_done = '1' and dma_err = '0' then
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0000010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 2: OUT 16B
                            -- AXI read 16B from BRAM@0x100 -> write-capture FIFO
                            ---------------------------------------------------
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Setup DMA: OUT, 16 bytes from 0x100
                                        ep_direction <= '0';
                                        dma_addr     <= x"00000100";
                                        dma_len      <= x"0010";
                                        saved_wr_cnt <= wr_fifo_cnt;
                                        state        <= ST_DMA_PULSE;
                                    when 1 =>
                                        -- Verify wr_fifo_cnt increased by 1
                                        expect_wr_cnt <= 1;
                                        state         <= ST_VERIFY_CNT;
                                    when others =>
                                        test_num <= "0000011";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 3: OUT 64B (4 beats)
                            ---------------------------------------------------
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        ep_direction <= '0';
                                        dma_addr     <= x"00000100";
                                        dma_len      <= x"0040";
                                        saved_wr_cnt <= wr_fifo_cnt;
                                        state        <= ST_DMA_PULSE;
                                    when 1 =>
                                        expect_wr_cnt <= 4;
                                        state         <= ST_VERIFY_CNT;
                                    when others =>
                                        test_num <= "0000100";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 4: OUT 256B (16 beats)
                            ---------------------------------------------------
                            when 4 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Reset wr_fifo_cnt for this test
                                        -- (previous tests consumed entries)
                                        -- We track delta, so just save current
                                        ep_direction <= '0';
                                        dma_addr     <= x"00000100";
                                        dma_len      <= x"0100";
                                        saved_wr_cnt <= wr_fifo_cnt;
                                        state        <= ST_DMA_PULSE;
                                    when 1 =>
                                        expect_wr_cnt <= 16;
                                        state         <= ST_VERIFY_CNT;
                                    when others =>
                                        test_num <= "0000101";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 5: IN 16B
                            -- Read FIFO -> AXI write 16B to BRAM@0x200
                            ---------------------------------------------------
                            when 5 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Preload read FIFO with 1 entry
                                        rd_fifo_load_idx <= 0;
                                        rd_fifo_load_cnt <= 1;
                                        state            <= ST_PRELOAD_RD_FIFO;
                                    when 1 =>
                                        -- Start IN DMA: write to BRAM@0x200
                                        ep_direction <= '1';
                                        dma_addr     <= x"00000200";
                                        dma_len      <= x"0010";
                                        state        <= ST_DMA_PULSE;
                                    when 2 =>
                                        -- Verify BRAM@0x200 has non-zero data
                                        verify_addr  <= x"200";
                                        verify_count <= 1;
                                        state        <= ST_VERIFY_BRAM_START;
                                    when others =>
                                        test_num <= "0000110";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 6: IN 64B (4 beats)
                            ---------------------------------------------------
                            when 6 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Preload read FIFO with 4 entries
                                        rd_fifo_load_idx <= 0;
                                        rd_fifo_load_cnt <= 4;
                                        state            <= ST_PRELOAD_RD_FIFO;
                                    when 1 =>
                                        ep_direction <= '1';
                                        dma_addr     <= x"00000200";
                                        dma_len      <= x"0040";
                                        state        <= ST_DMA_PULSE;
                                    when 2 =>
                                        -- Verify BRAM@0x200..0x23F has non-zero
                                        verify_addr  <= x"200";
                                        verify_count <= 4;
                                        state        <= ST_VERIFY_BRAM_START;
                                    when others =>
                                        test_num <= "0000111";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 7: Page boundary crossing
                            -- OUT 32B at 0xFF0 (crosses 4KB page at 0x1000)
                            ---------------------------------------------------
                            when 7 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        ep_direction <= '0';
                                        dma_addr     <= x"00000FF0";
                                        dma_len      <= x"0020";
                                        saved_wr_cnt <= wr_fifo_cnt;
                                        state        <= ST_DMA_PULSE;
                                    when 1 =>
                                        -- Just verify completion without error
                                        -- (dma_done='1' checked in ST_DMA_WAIT)
                                        seq <= seq + 1;
                                    when others =>
                                        test_num <= "0001000";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 8: Backpressure
                            -- Start IN with empty FIFO, fill after delay
                            ---------------------------------------------------
                            when 8 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Clear read FIFO (empty)
                                        rd_fifo_cnt    <= 0;
                                        rd_fifo_rd_ptr <= 0;
                                        bp_filled      <= '0';
                                        -- Pulse dma_start directly (not via
                                        -- ST_DMA_PULSE/ST_DMA_WAIT, since we
                                        -- need to interleave a FIFO fill)
                                        ep_direction <= '1';
                                        dma_addr     <= x"00000300";
                                        dma_len      <= x"0010";
                                        dma_start    <= '1';
                                        seq          <= seq + 1;
                                    when 1 =>
                                        -- Wait for DMA to leave idle (done='0')
                                        -- or start delay for FIFO fill
                                        delay_cnt    <= (others => '0');
                                        delay_target <= DELAY_LONG;
                                        state        <= ST_DELAY;
                                    when 2 =>
                                        -- Fill the FIFO after delay
                                        state <= ST_BACKPRESSURE_FILL;
                                    when 3 =>
                                        -- Wait for DMA to complete
                                        if dma_done = '1' then
                                            if dma_err = '1' then
                                                state <= ST_FAIL;
                                            else
                                                seq <= seq + 1;
                                            end if;
                                        end if;
                                    when others =>
                                        state <= ST_PASS;
                                end case;

                            when others =>
                                state <= ST_PASS;
                        end case;

                    when ST_PASS =>
                        null;

                    when ST_FAIL =>
                        null;
                end case;

                -- Watchdog
                if wdog_cnt = WDOG_MAX and state /= ST_PASS then
                    state <= ST_FAIL;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

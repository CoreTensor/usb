-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_core_test.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: Full USB xHCI stack + extended commands (Phase 4)
--
-- DUT: usb_top (CTX_ADDR_WIDTH=10) + usb_mock_pipe_phy + AXI4 BRAM slave.
-- Tests No-Op, Enable Slot, and Disable Slot command TRBs with event ring
-- polling, ERDP advance, and HCRST verification.
--
-- BRAM layout:
--   0x000: Event ring area (initially zeros, receives event TRBs)
--   0x100: No-Op Command TRB (type=23, C=1)
--   0x110: Enable Slot TRB (type=9, C=1)
--   0x120: Disable Slot TRB (type=10, slot_id=1, C=1)
--
-- Tests (10):
--   1: Boot + LTSSM -> U0 (write USBCMD R/S=1, poll mock_state=0x5)
--   2: CRCR -> 0x100, doorbell 0 -> No-Op
--   3: Poll event ring for No-Op completion (BRAM 0x000)
--   4: Doorbell 0 -> Enable Slot (auto-advance to 0x110)
--   5: Poll event ring for Enable Slot completion (BRAM 0x010)
--   6: Doorbell 0 -> Disable Slot (auto-advance to 0x120)
--   7: Poll event ring for Disable Slot completion (BRAM 0x020)
--   8: ERDP advance + IMAN IP clear
--   9: MSI-X enable (simple)
--  10: HCRST + verify
--
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4_pkg.all;
use work.axi4lite_pkg.all;
use work.axi_dma_pkg.all;
use work.xhci_pkg.all;
use work.pci_xhci_pkg.all;
use work.usb_ss_pkg.all;

entity usb_core_test is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_core_test;

architecture rtl of usb_core_test is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- AXI-Lite to usb_top
    signal axi_m2s : axi4lite_master_out_t := AXIL_MASTER_OUT_INIT;
    signal axi_s2m : axi4lite_slave_out_t;

    -- AXI4 master (DMA arbiter -> BRAM slave)
    signal m_axi_out   : axi4_m2s_t;
    signal m_axi_in    : axi4_s2m_t := AXI4_S2M_INIT;

    -- AXI4 master stubs (DMA shovel -- not tested here)
    signal dma_axi_out : axi4_m2s_t;
    signal dma_axi_in  : axi4_s2m_t := AXI4_S2M_INIT;

    -- PIPE interface (usb_top <-> mock PHY)
    signal pipe_tx_data  : std_logic_vector(31 downto 0);
    signal pipe_tx_datak : std_logic_vector(3 downto 0);
    signal pipe_tx_valid : std_logic;
    signal pipe_tx_ready : std_logic;
    signal pipe_rx_data      : std_logic_vector(31 downto 0);
    signal pipe_rx_datak     : std_logic_vector(3 downto 0);
    signal pipe_rx_valid     : std_logic;
    signal pipe_rx_status    : std_logic_vector(2 downto 0);
    signal pipe_phy_status   : std_logic;
    signal pipe_power_down   : std_logic_vector(1 downto 0);
    signal pipe_tx_elec_idle : std_logic;

    -- Mock PHY status
    signal mock_state   : std_logic_vector(3 downto 0);
    signal mock_link_up : std_logic;

    -- usb_top status (directly connected to open in port map)

    -- MSI-X (simple enable, no detailed test)
    signal msix_en_r    : std_logic := '0';
    signal msix_fmask_r : std_logic := '1';

    ---------------------------------------------------------------------------
    -- AXI4 BRAM Slave
    ---------------------------------------------------------------------------
    constant BRAM_ADDR_BITS : natural := 12;  -- 4 KB

    -- DA (direct access) port signals
    signal da_addr  : std_logic_vector(BRAM_ADDR_BITS - 1 downto 0) := (others => '0');
    signal da_wdata : std_logic_vector(7 downto 0) := (others => '0');
    signal da_wen   : std_logic := '0';
    signal da_rdata : std_logic_vector(7 downto 0);

    -- Pre-load ROM: 3 TRBs at 0x100, 0x110, 0x120
    type preload_entry_t is record
        addr : std_logic_vector(11 downto 0);
        data : std_logic_vector(7 downto 0);
    end record;
    type preload_rom_t is array (natural range <>) of preload_entry_t;
    constant PRELOAD_ROM : preload_rom_t(0 to 6) := (
        -- No-Op TRB at 0x100 (type=23, C=1)
        (addr => x"10C", data => x"01"),  -- DW3 byte 0: C=1
        (addr => x"10D", data => x"5C"),  -- DW3 byte 1: type=23
        -- Enable Slot TRB at 0x110 (type=9, C=1)
        (addr => x"11C", data => x"01"),  -- DW3 byte 0: C=1
        (addr => x"11D", data => x"24"),  -- DW3 byte 1: type=9
        -- Disable Slot TRB at 0x120 (type=10, slot_id=1, C=1)
        (addr => x"12C", data => x"01"),  -- DW3 byte 0: C=1
        (addr => x"12D", data => x"28"),  -- DW3 byte 1: type=10
        (addr => x"12F", data => x"01")   -- DW3 byte 3: slot_id=1
    );
    signal preload_idx : natural range 0 to PRELOAD_ROM'length := 0;

    ---------------------------------------------------------------------------
    -- Test FSM
    ---------------------------------------------------------------------------
    type state_t is (
        ST_RESET_WAIT,
        ST_PRELOAD,
        -- AXI-Lite subroutines
        AXI_RD_ADDR, AXI_RD_WAIT, AXI_RD_DONE,
        AXI_WR_ADDR, AXI_WR_WAIT, AXI_WR_DONE,
        -- Test dispatch
        ST_DISPATCH,
        -- Poll mock_state
        ST_POLL_MOCK,
        -- Poll BRAM DA port for non-zero byte
        ST_POLL_BRAM,
        -- Delay counter
        ST_DELAY,
        -- Poll AXI read until bit match
        ST_POLL_AXI_BIT,
        ST_PASS, ST_FAIL
    );
    signal state : state_t := ST_RESET_WAIT;

    signal rst_wait  : unsigned(7 downto 0) := (others => '0');
    signal test_num  : unsigned(6 downto 0) := "0000001";
    signal seq       : unsigned(4 downto 0) := (others => '0');

    -- AXI-Lite transaction registers
    signal axi_addr   : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_rdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal expect_val : std_logic_vector(31 downto 0) := (others => '1');
    signal expect_mask: std_logic_vector(31 downto 0) := (others => '1');
    signal do_check   : std_logic := '0';

    -- Poll counter for mock_state / BRAM / AXI bit poll
    signal poll_cnt    : unsigned(23 downto 0) := (others => '0');
    signal poll_target : std_logic_vector(3 downto 0) := (others => '0');

    -- AXI bit poll: read register, check (rdata and mask) = expect
    signal poll_axi_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal poll_axi_mask : std_logic_vector(31 downto 0) := (others => '0');
    signal poll_axi_exp  : std_logic_vector(31 downto 0) := (others => '0');

    -- Delay counter
    signal delay_cnt   : unsigned(23 downto 0) := (others => '0');
    constant DELAY_MAX : unsigned(23 downto 0) := to_unsigned(2_000 - 1, 24);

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

    -- xHCI register addresses
    constant ADDR_USBCMD     : std_logic_vector(31 downto 0) := x"00000080";
    constant ADDR_USBSTS     : std_logic_vector(31 downto 0) := x"00000084";
    constant ADDR_CRCR_LO    : std_logic_vector(31 downto 0) := x"00000098";
    constant ADDR_CRCR_HI    : std_logic_vector(31 downto 0) := x"0000009C";
    constant ADDR_DCBAAP_LO  : std_logic_vector(31 downto 0) := x"000000B0";
    constant ADDR_DB0        : std_logic_vector(31 downto 0) := x"00000800";
    constant ADDR_IMAN       : std_logic_vector(31 downto 0) := x"00001020";
    constant ADDR_ERDP_LO    : std_logic_vector(31 downto 0) := x"00001038";
    constant ADDR_HCSPARAMS1 : std_logic_vector(31 downto 0) := x"00000004";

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
    -- DUT: USB Top (CTX_ADDR_WIDTH=10 for FPGA BRAM budget)
    ---------------------------------------------------------------------------
    u_top : entity work.usb_top
        generic map (
            CTX_ADDR_WIDTH => 10
        )
        port map (
            clk             => sys_clk,
            rst             => rst,
            s_axi_in        => axi_m2s,
            s_axi_out       => axi_s2m,
            upp_halt        => open,
            upp_dbg_pc      => open,
            upp_dbg_instr   => open,
            m_axi_out       => m_axi_out,
            m_axi_in        => m_axi_in,
            dma_axi_out     => dma_axi_out,
            dma_axi_in      => dma_axi_in,
            usb_fifo_rd_data  => (others => '0'),
            usb_fifo_rd_empty => '1',
            usb_fifo_rd_en    => open,
            usb_fifo_wr_full  => '0',
            usb_fifo_wr_en    => open,
            usb_fifo_wr_data  => open,
            pipe_tx_data    => pipe_tx_data,
            pipe_tx_datak   => pipe_tx_datak,
            pipe_tx_valid   => pipe_tx_valid,
            pipe_tx_ready   => pipe_tx_ready,
            pipe_rx_data    => pipe_rx_data,
            pipe_rx_datak   => pipe_rx_datak,
            pipe_rx_valid   => pipe_rx_valid,
            pipe_rx_status  => pipe_rx_status,
            pipe_phy_status => pipe_phy_status,
            pipe_power_down => pipe_power_down,
            pipe_tx_elec_idle => pipe_tx_elec_idle,
            link_state      => open,
            interrupt_req   => open,
            cmd_bus_master  => '0',
            msix_enable     => msix_en_r,
            msix_func_mask  => msix_fmask_r,
            msix_tbl_addr   => (others => '0'),
            msix_tbl_wr_en  => '0',
            msix_tbl_wr_data => (others => '0'),
            msix_tbl_rd_data => open,
            msix_pba_rd_data => open,
            msi_axi_out     => open,
            msi_axi_in      => AXIL_MASTER_IN_INIT
        );

    ---------------------------------------------------------------------------
    -- Mock PIPE PHY
    ---------------------------------------------------------------------------
    u_mock : entity work.usb_mock_pipe_phy
        port map (
            clk           => sys_clk,
            rst           => rst,
            pipe_tx_data  => pipe_tx_data,
            pipe_tx_datak => pipe_tx_datak,
            pipe_tx_valid => pipe_tx_valid,
            pipe_tx_ready => pipe_tx_ready,
            pipe_rx_data  => pipe_rx_data,
            pipe_rx_datak => pipe_rx_datak,
            pipe_rx_valid => pipe_rx_valid,
            pipe_rx_status    => pipe_rx_status,
            pipe_phy_status   => pipe_phy_status,
            pipe_power_down   => pipe_power_down,
            pipe_tx_elec_idle => pipe_tx_elec_idle,
            mock_state    => mock_state,
            mock_link_up  => mock_link_up
        );

    ---------------------------------------------------------------------------
    -- AXI4 BRAM Slave
    ---------------------------------------------------------------------------
    u_bram : entity work.eth_bram_axi_slave
        generic map (G_ADDR_BITS => BRAM_ADDR_BITS)
        port map (
            clk      => sys_clk,
            rst      => rst,
            axi_in   => m_axi_out,
            axi_out  => m_axi_in,
            da_addr  => da_addr,
            da_wdata => da_wdata,
            da_wen   => da_wen,
            da_rdata => da_rdata
        );

    ---------------------------------------------------------------------------
    -- AXI4 Master Stub: DMA shovel (accept-and-drop, not tested)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                dma_axi_in <= AXI4_S2M_INIT;
            else
                dma_axi_in.arready <= '0';
                dma_axi_in.rvalid  <= '0';
                dma_axi_in.awready <= '0';
                dma_axi_in.wready  <= '0';
                dma_axi_in.bvalid  <= '0';

                if dma_axi_out.arvalid = '1' then
                    dma_axi_in.arready <= '1';
                    dma_axi_in.rvalid  <= '1';
                    dma_axi_in.rdata   <= (others => '0');
                    dma_axi_in.rresp   <= "00";
                    dma_axi_in.rlast   <= '1';
                    dma_axi_in.rid     <= dma_axi_out.arid;
                end if;
                if dma_axi_out.awvalid = '1' then
                    dma_axi_in.awready <= '1';
                end if;
                if dma_axi_out.wvalid = '1' then
                    dma_axi_in.wready <= '1';
                    dma_axi_in.bvalid <= '1';
                    dma_axi_in.bresp  <= "00";
                    dma_axi_in.bid    <= dma_axi_out.awid;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- LED output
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
                state     <= ST_RESET_WAIT;
                rst_wait  <= (others => '0');
                test_num  <= "0000001";
                seq       <= (others => '0');
                axi_m2s   <= AXIL_MASTER_OUT_INIT;
                do_check  <= '0';
                poll_cnt  <= (others => '0');
                msix_en_r    <= '0';
                msix_fmask_r <= '1';
            else
                -- Defaults
                axi_m2s.arvalid <= '0';
                axi_m2s.rready  <= '0';
                axi_m2s.awvalid <= '0';
                axi_m2s.wvalid  <= '0';
                axi_m2s.bready  <= '0';

                case state is
                    when ST_RESET_WAIT =>
                        da_wen <= '0';
                        rst_wait <= rst_wait + 1;
                        if rst_wait = x"FF" then
                            preload_idx <= 0;
                            state <= ST_PRELOAD;
                        end if;

                    when ST_PRELOAD =>
                        if preload_idx < PRELOAD_ROM'length then
                            da_addr  <= PRELOAD_ROM(preload_idx).addr;
                            da_wdata <= PRELOAD_ROM(preload_idx).data;
                            da_wen   <= '1';
                            preload_idx <= preload_idx + 1;
                        else
                            da_wen <= '0';
                            state  <= ST_DISPATCH;
                        end if;

                    -----------------------------------------------------------
                    -- AXI-Lite read subroutine
                    -----------------------------------------------------------
                    when AXI_RD_ADDR =>
                        axi_m2s.araddr  <= axi_addr;
                        axi_m2s.arvalid <= '1';
                        axi_m2s.arprot  <= "000";
                        axi_m2s.rready  <= '1';
                        if axi_s2m.arready = '1' then
                            state <= AXI_RD_WAIT;
                        end if;

                    when AXI_RD_WAIT =>
                        axi_m2s.rready <= '1';
                        if axi_s2m.rvalid = '1' then
                            axi_rdata <= axi_s2m.rdata;
                            state <= AXI_RD_DONE;
                        end if;

                    when AXI_RD_DONE =>
                        if do_check = '1' then
                            do_check <= '0';
                            if (axi_rdata and expect_mask) /= (expect_val and expect_mask) then
                                state <= ST_FAIL;
                            else
                                seq   <= seq + 1;
                                state <= ST_DISPATCH;
                            end if;
                        else
                            seq   <= seq + 1;
                            state <= ST_DISPATCH;
                        end if;

                    -----------------------------------------------------------
                    -- AXI-Lite write subroutine
                    -----------------------------------------------------------
                    when AXI_WR_ADDR =>
                        axi_m2s.awaddr  <= axi_addr;
                        axi_m2s.awvalid <= '1';
                        axi_m2s.awprot  <= "000";
                        axi_m2s.wdata   <= axi_wdata;
                        axi_m2s.wstrb   <= "1111";
                        axi_m2s.wvalid  <= '1';
                        if axi_s2m.awready = '1' and axi_s2m.wready = '1' then
                            state <= AXI_WR_WAIT;
                        end if;

                    when AXI_WR_WAIT =>
                        axi_m2s.bready <= '1';
                        if axi_s2m.bvalid = '1' then
                            state <= AXI_WR_DONE;
                        end if;

                    when AXI_WR_DONE =>
                        seq   <= seq + 1;
                        state <= ST_DISPATCH;

                    -----------------------------------------------------------
                    -- Poll mock_state until target value reached
                    -----------------------------------------------------------
                    when ST_POLL_MOCK =>
                        poll_cnt <= poll_cnt + 1;
                        if mock_state = poll_target then
                            seq      <= seq + 1;
                            state    <= ST_DISPATCH;
                            poll_cnt <= (others => '0');
                        elsif poll_cnt = x"FFFFFF" then
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Poll BRAM DA port for non-zero byte
                    -----------------------------------------------------------
                    when ST_POLL_BRAM =>
                        da_wen <= '0';
                        poll_cnt <= poll_cnt + 1;
                        if poll_cnt >= 2 and da_rdata /= x"00" then
                            seq      <= seq + 1;
                            state    <= ST_DISPATCH;
                            poll_cnt <= (others => '0');
                        elsif poll_cnt = x"FFFFFF" then
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Delay
                    -----------------------------------------------------------
                    when ST_DELAY =>
                        delay_cnt <= delay_cnt + 1;
                        if delay_cnt = DELAY_MAX then
                            delay_cnt <= (others => '0');
                            seq       <= seq + 1;
                            state     <= ST_DISPATCH;
                        end if;

                    -----------------------------------------------------------
                    -- Poll AXI register until (rdata and mask) = expect
                    -----------------------------------------------------------
                    when ST_POLL_AXI_BIT =>
                        poll_cnt <= poll_cnt + 1;
                        case to_integer(poll_cnt(1 downto 0)) is
                            when 0 =>
                                -- Issue read
                                axi_m2s.araddr  <= poll_axi_addr;
                                axi_m2s.arvalid <= '1';
                                axi_m2s.arprot  <= "000";
                                axi_m2s.rready  <= '1';
                            when 1 =>
                                -- Wait for arready
                                axi_m2s.araddr  <= poll_axi_addr;
                                axi_m2s.arvalid <= '1';
                                axi_m2s.arprot  <= "000";
                                axi_m2s.rready  <= '1';
                                if axi_s2m.arready = '1' then
                                    poll_cnt(1 downto 0) <= "10";
                                else
                                    poll_cnt(1 downto 0) <= "01";  -- stay
                                    poll_cnt(23 downto 2) <= poll_cnt(23 downto 2);
                                end if;
                            when 2 =>
                                -- Wait for rvalid
                                axi_m2s.rready <= '1';
                                if axi_s2m.rvalid = '1' then
                                    if (axi_s2m.rdata and poll_axi_mask) = (poll_axi_exp and poll_axi_mask) then
                                        seq      <= seq + 1;
                                        state    <= ST_DISPATCH;
                                        poll_cnt <= (others => '0');
                                    else
                                        poll_cnt(1 downto 0) <= "00";  -- retry
                                    end if;
                                else
                                    poll_cnt(1 downto 0) <= "10";  -- stay
                                    poll_cnt(23 downto 2) <= poll_cnt(23 downto 2);
                                end if;
                            when others =>
                                poll_cnt(1 downto 0) <= "00";
                        end case;
                        if poll_cnt(23 downto 2) = (21 downto 0 => '1') then
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- Test dispatch
                    -----------------------------------------------------------
                    when ST_DISPATCH =>
                        case to_integer(test_num) is

                            ---------------------------------------------------
                            -- Test 1: Boot + LTSSM -> U0
                            ---------------------------------------------------
                            when 1 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Write USBCMD R/S=1
                                        axi_addr  <= ADDR_USBCMD;
                                        axi_wdata <= x"00000001";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        -- Poll mock_state for U0 (0x5)
                                        poll_target <= x"5";
                                        poll_cnt    <= (others => '0');
                                        state       <= ST_POLL_MOCK;
                                    when 2 =>
                                        -- Brief delay for link settle
                                        delay_cnt <= (others => '0');
                                        state     <= ST_DELAY;
                                    when others =>
                                        test_num <= "0000010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 2: CRCR -> 0x100, doorbell 0 -> No-Op
                            ---------------------------------------------------
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Write CRCR_LO = 0x101 (addr=0x100, RCS=1)
                                        axi_addr  <= ADDR_CRCR_LO;
                                        axi_wdata <= x"00000101";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        -- Write CRCR_HI = 0
                                        axi_addr  <= ADDR_CRCR_HI;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        -- Ring doorbell 0 (host controller command)
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when others =>
                                        test_num <= "0000011";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 3: Poll event ring for No-Op completion
                            ---------------------------------------------------
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Poll BRAM byte 0x000 for event TRB
                                        da_addr  <= x"000";
                                        da_wen   <= '0';
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0000100";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 4: Doorbell 0 -> Enable Slot
                            -- evt_ring_size=0, so all events write to 0x000.
                            -- Clear event area first, then ring doorbell.
                            ---------------------------------------------------
                            when 4 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Clear event byte at 0x000
                                        da_addr  <= x"000";
                                        da_wdata <= x"00";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        da_wen <= '0';
                                        -- Ring doorbell 0 (command ring advances to 0x110)
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when others =>
                                        test_num <= "0000101";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 5: Poll event for Enable Slot completion
                            ---------------------------------------------------
                            when 5 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Poll BRAM byte 0x000 for event TRB
                                        da_addr  <= x"000";
                                        da_wen   <= '0';
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0000110";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 6: Doorbell 0 -> Disable Slot
                            ---------------------------------------------------
                            when 6 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Clear event byte at 0x000
                                        da_addr  <= x"000";
                                        da_wdata <= x"00";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        da_wen <= '0';
                                        -- Ring doorbell 0 (command ring advances to 0x120)
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when others =>
                                        test_num <= "0000111";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 7: Poll event for Disable Slot completion
                            ---------------------------------------------------
                            when 7 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Poll BRAM byte 0x000 for event TRB
                                        da_addr  <= x"000";
                                        da_wen   <= '0';
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0001000";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 8: ERDP advance + IMAN W1C IP clear
                            ---------------------------------------------------
                            when 8 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Write ERDP_LO = event ring base
                                        axi_addr  <= ADDR_ERDP_LO;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        -- Write IMAN with bit 0 = 1 (W1C clears IP)
                                        axi_addr  <= ADDR_IMAN;
                                        axi_wdata <= x"00000001";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        -- Read IMAN, expect IP (bit 0) = 0
                                        axi_addr    <= ADDR_IMAN;
                                        do_check    <= '1';
                                        expect_val  <= x"00000000";
                                        expect_mask <= x"00000001";  -- check bit 0 only
                                        state       <= AXI_RD_ADDR;
                                    when others =>
                                        test_num <= "0001001";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 9: MSI-X enable (simple)
                            ---------------------------------------------------
                            when 9 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Enable MSI-X, unmask
                                        msix_en_r    <= '1';
                                        msix_fmask_r <= '0';
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Write IMAN IE=1 (bit 1)
                                        axi_addr  <= ADDR_IMAN;
                                        axi_wdata <= x"00000002";
                                        state     <= AXI_WR_ADDR;
                                    when others =>
                                        test_num <= "0001010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 10: HCRST + verify
                            ---------------------------------------------------
                            when 10 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Write USBCMD HCRST=1
                                        axi_addr  <= ADDR_USBCMD;
                                        axi_wdata <= x"00000002";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        -- Poll USBSTS until CNR (bit 11) = 0
                                        poll_axi_addr <= ADDR_USBSTS;
                                        poll_axi_mask <= x"00000800";  -- bit 11
                                        poll_axi_exp  <= x"00000000";  -- CNR=0
                                        poll_cnt      <= (others => '0');
                                        state         <= ST_POLL_AXI_BIT;
                                    when 2 =>
                                        -- Read DCBAAP_LO, expect cleared
                                        axi_addr    <= ADDR_DCBAAP_LO;
                                        do_check    <= '1';
                                        expect_val  <= x"00000000";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
                                    when 3 =>
                                        -- Read HCSPARAMS1, expect unchanged
                                        axi_addr    <= ADDR_HCSPARAMS1;
                                        do_check    <= '1';
                                        expect_val  <= x"01000120";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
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

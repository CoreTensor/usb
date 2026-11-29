-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_megatest.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: Full USB xHCI integration (Phase 6 Enhanced)
--
-- DUT: usb_top (CTX_ADDR_WIDTH=10) + usb_mock_pipe_phy + 2x AXI4 BRAM slave.
-- 18-test validation covering control plane, data plane, and cleanup:
--   - Control plane (tests 1-7): boot, caps, DCBAAP, MSI-X, command ring
--   - Protocol commands (8-10): ENABLE_SLOT, ADDRESS_DEV, CONFIGURE_EP
--   - Data plane (11-14): Bulk IN, Configure EP OUT, Bulk OUT, Chain TRB
--   - Cleanup (15-18): DISABLE_SLOT, ERDP advance, IMAN, HCRST
--
-- BRAM layout (primary, 4KB — TRB/event DMA):
--   0x000-0x0FF: Event ring (16 event TRBs)
--   0x100-0x15F: Command ring (6 TRBs: NoOp, EnSlot, AddrDev, CfgEP, DisSlot, Link)
--   0x200-0x20F: Event ring segment table entry
--   0x300-0x30F: Input context for ADDRESS_DEV (slot context)
--   0x340-0x34F: Input context for CONFIGURE_EP (EP1 IN context)
--   0x360-0x36F: Input context for CONFIGURE_EP (EP1 OUT context)
--   0x380-0x38F: Transfer ring EP1 IN: Normal TRB (Bulk IN, test 11)
--   0x390-0x39F: Transfer ring EP1 IN: Chain TRB 1 (chain=1, test 14)
--   0x3A0-0x3AF: Transfer ring EP1 IN: Chain TRB 2 (IOC=1, test 14)
--   0x3B0-0x3BF: Transfer ring EP1 OUT: Normal TRB (Bulk OUT, test 13)
--
-- BRAM layout (secondary, 4KB — DMA shovel target):
--   0x000-0x03F: Bulk IN/OUT data area (shovel writes/reads here)
--
-- Tests (18):
--   1: Boot + LTSSM -> U0
--   2: Cap register readback (HCSPARAMS1, DBOFF)
--   3: Write/Read DCBAAP
--   4: MSI-X table program + enable
--   5: CRCR + Doorbell -> DMA -> Event TRB (No-Op)
--   6: USBSTS EINT check
--   7: MSI-X AXI write verify
--   8: ENABLE_SLOT -> event
--   9: ADDRESS_DEV -> event
--  10: CONFIGURE_EP (EP1 IN) -> event
--  11: Bulk IN transfer (FIFO -> secondary BRAM via shovel)
--  12: CONFIGURE_EP (EP1 OUT) -> event (via cmd ring reuse)
--  13: Bulk OUT transfer (secondary BRAM -> FIFO via shovel)
--  14: Chain TRB (2 chained Bulk IN, exercises chain path)
--  15: DISABLE_SLOT -> event (via cmd ring wrap)
--  16: ERDP advance + IMAN IP clear
--  17: IMAN write-to-clear
--  18: HCRST + verify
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

entity usb_megatest is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0)
    );
end entity usb_megatest;

architecture rtl of usb_megatest is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- AXI-Lite to usb_top
    signal axi_m2s : axi4lite_master_out_t := AXIL_MASTER_OUT_INIT;
    signal axi_s2m : axi4lite_slave_out_t;

    -- AXI4 master (DMA arbiter -> primary BRAM)
    signal m_axi_out   : axi4_m2s_t;
    signal m_axi_in    : axi4_s2m_t := AXI4_S2M_INIT;

    -- AXI4 master (DMA shovel -> secondary BRAM)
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

    -- usb_top debug
    signal upp_dbg_pc_s      : std_logic_vector(31 downto 0);
    signal upp_halt_s        : std_logic;


    -- usb_top status (active outputs left open)

    -- USB FIFO signals (usb_top outputs)
    signal fifo_rd_en_s   : std_logic;
    signal fifo_wr_en_s   : std_logic;
    signal fifo_wr_data_s : std_logic_vector(127 downto 0);

    -- USB FIFO stubs
    constant FIFO_DEPTH : natural := 8;
    type fifo_array_t is array (0 to FIFO_DEPTH-1) of std_logic_vector(127 downto 0);

    -- Read FIFO: pre-loaded by test FSM, consumed by DMA shovel (Bulk IN)
    signal rd_fifo      : fifo_array_t := (others => (others => '0'));
    signal rd_fifo_wptr : natural range 0 to FIFO_DEPTH := 0;
    signal rd_fifo_rptr : natural range 0 to FIFO_DEPTH := 0;
    signal fifo_rd_data_out : std_logic_vector(127 downto 0);
    signal fifo_rd_empty_out : std_logic;

    -- Write-capture FIFO: DMA shovel writes here (Bulk OUT)
    signal wr_fifo      : fifo_array_t := (others => (others => '0'));
    signal wr_fifo_wptr : natural range 0 to FIFO_DEPTH := 0;

    -- MSI-X AXI-Lite (captured, not tied off)
    signal msi_axi_out  : axi4lite_master_out_t;
    signal msi_axi_in   : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- MSI-X table programming
    signal msix_en_r        : std_logic := '0';
    signal msix_fmask_r     : std_logic := '1';
    signal msix_tbl_addr_r  : std_logic_vector(7 downto 0) := (others => '0');
    signal msix_tbl_wr_en_r : std_logic := '0';
    signal msix_tbl_wr_data_r : std_logic_vector(31 downto 0) := (others => '0');
    signal msix_prog_idx    : natural range 0 to 4 := 0;

    -- MSI-X AXI capture
    signal msi_captured  : std_logic := '0';
    signal msi_cap_addr  : std_logic_vector(31 downto 0) := (others => '0');
    signal msi_cap_data  : std_logic_vector(31 downto 0) := (others => '0');

    -- MSI-X programming ROM
    type msix_prog_entry_t is record
        addr : std_logic_vector(7 downto 0);
        data : std_logic_vector(31 downto 0);
    end record;
    type msix_prog_rom_t is array (natural range <>) of msix_prog_entry_t;
    constant MSIX_PROG : msix_prog_rom_t(0 to 3) := (
        (addr => x"00", data => x"FEE00000"),  -- msg_addr_lo
        (addr => x"04", data => x"00000000"),  -- msg_addr_hi
        (addr => x"08", data => x"0000CAFE"),  -- msg_data
        (addr => x"0C", data => x"00000000")   -- vector_ctrl (unmask)
    );

    ---------------------------------------------------------------------------
    -- Primary AXI4 BRAM Slave (TRB/event DMA)
    ---------------------------------------------------------------------------
    constant BRAM_ADDR_BITS : natural := 12;  -- 4 KB

    -- DA (direct access) port signals
    signal da_addr  : std_logic_vector(BRAM_ADDR_BITS - 1 downto 0) := (others => '0');
    signal da_wdata : std_logic_vector(7 downto 0) := (others => '0');
    signal da_wen   : std_logic := '0';
    signal da_rdata : std_logic_vector(7 downto 0);

    ---------------------------------------------------------------------------
    -- Secondary AXI4 BRAM Slave (DMA shovel data)
    ---------------------------------------------------------------------------
    signal dma_da_addr  : std_logic_vector(BRAM_ADDR_BITS - 1 downto 0) := (others => '0');
    signal dma_da_wdata : std_logic_vector(7 downto 0) := (others => '0');
    signal dma_da_wen   : std_logic := '0';
    signal dma_da_rdata : std_logic_vector(7 downto 0);

    ---------------------------------------------------------------------------
    -- Pre-load ROM
    ---------------------------------------------------------------------------
    type preload_entry_t is record
        addr : std_logic_vector(11 downto 0);
        data : std_logic_vector(7 downto 0);
    end record;
    type preload_rom_t is array (natural range <>) of preload_entry_t;
    constant PRELOAD_ROM : preload_rom_t(0 to 47) := (
        -- No-Op TRB at 0x100: DW3 = type=23, C=1
        0  => (addr => x"10C", data => x"01"),  -- C=1
        1  => (addr => x"10D", data => x"5C"),  -- type=23: 23<<2=0x5C

        -- Enable Slot TRB at 0x110: DW3 = type=9, C=0 (armed by test FSM)
        2  => (addr => x"11C", data => x"00"),  -- C=0 (gated)
        3  => (addr => x"11D", data => x"24"),  -- type=9: 9<<2=0x24

        -- Address Device TRB at 0x120: DW0=0x300 (input ctx), DW3 type=11, slot_id=1
        4  => (addr => x"120", data => x"00"),  -- DW0 byte 0: ptr_lo = 0x300
        5  => (addr => x"121", data => x"03"),  -- DW0 byte 1
        6  => (addr => x"12C", data => x"00"),  -- C=0 (gated)
        7  => (addr => x"12D", data => x"2C"),  -- type=11: 11<<2=0x2C
        8  => (addr => x"12F", data => x"01"),  -- slot_id=1

        -- Configure EP TRB at 0x130: DW0=0x340 (input ctx), DW3 type=12, slot_id=1, EP=3
        9  => (addr => x"130", data => x"40"),  -- DW0 byte 0: ptr_lo = 0x340
        10 => (addr => x"131", data => x"03"),  -- DW0 byte 1
        11 => (addr => x"13C", data => x"00"),  -- C=0 (gated)
        12 => (addr => x"13D", data => x"30"),  -- type=12: 12<<2=0x30
        13 => (addr => x"13E", data => x"03"),  -- EP_ID=3 (DCI for EP1 IN)
        14 => (addr => x"13F", data => x"01"),  -- slot_id=1

        -- Disable Slot TRB at 0x140: DW3 type=10, slot_id=1, C=0
        15 => (addr => x"14C", data => x"00"),  -- C=0 (gated)
        16 => (addr => x"14D", data => x"28"),  -- type=10: 10<<2=0x28
        17 => (addr => x"14F", data => x"01"),  -- slot_id=1

        -- Link TRB at 0x150: DW0=0x100 (wrap), DW3 type=6, TC=1, C=0
        18 => (addr => x"150", data => x"00"),  -- DW0 byte 0: ptr = 0x100
        19 => (addr => x"151", data => x"01"),  -- DW0 byte 1
        20 => (addr => x"15C", data => x"02"),  -- C=0, TC=1 (bit 1)
        21 => (addr => x"15D", data => x"18"),  -- type=6: 6<<2=0x18

        -- Slot context (ADDRESS_DEV input) at 0x300
        -- DW0: speed=SS(4) in [23:20], context_entries=1 in [31:27]
        22 => (addr => x"302", data => x"40"),  -- speed=4 (bits 23:20)
        23 => (addr => x"303", data => x"08"),  -- entries=1 (bits 31:27)
        -- DW1: root_hub_port=1 in [23:16]
        24 => (addr => x"306", data => x"01"),
        -- DW3: device_address=1 in [7:0], slot_state=3 in [31:27]
        25 => (addr => x"30C", data => x"01"),  -- dev_addr=1
        26 => (addr => x"30F", data => x"18"),  -- slot_state=3 (3<<3)

        -- EP1 IN context (CONFIGURE_EP input) at 0x340
        -- DW0 = dequeue_ptr_lo, DW1 = dequeue_ptr_hi,
        -- DW2 = DCS (cycle bit), DW3 = seq_num
        27 => (addr => x"340", data => x"80"),  -- DW0: dequeue_ptr_lo = 0x380
        28 => (addr => x"341", data => x"03"),  -- DW0: 0x380 >> 8
        29 => (addr => x"348", data => x"01"),  -- DW2: DCS = 1 (cycle bit)
        30 => (addr => x"349", data => x"00"),  -- DW2: upper byte = 0

        -- Normal TRB at 0x380: Bulk IN, 64 bytes at DMA addr 0
        -- DW0 = 0 (data buffer at secondary BRAM offset 0)
        -- DW2: transfer length = 64
        31 => (addr => x"388", data => x"40"),  -- length = 64
        -- DW3: type=1, C=1, IOC=1 (bit 5)
        32 => (addr => x"38C", data => x"21"),  -- C=1, IOC=1
        33 => (addr => x"38D", data => x"04"),  -- type=1: 1<<2=0x04

        -- Event ring segment table at 0x200
        -- base = 0x00000000 (event ring at BRAM 0), size = 16
        34 => (addr => x"208", data => x"10"),  -- size = 16

        -- EP1 OUT context (CONFIGURE_EP input) at 0x360
        35 => (addr => x"360", data => x"B0"),  -- DW0: dequeue_ptr_lo = 0x3B0
        36 => (addr => x"361", data => x"03"),  -- DW0: 0x3B0 >> 8
        37 => (addr => x"368", data => x"01"),  -- DW2: DCS = 1

        -- Normal TRB at 0x3B0: Bulk OUT, 64 bytes at DMA addr 0
        38 => (addr => x"3B8", data => x"40"),  -- length = 64
        39 => (addr => x"3BC", data => x"21"),  -- C=1, IOC=1
        40 => (addr => x"3BD", data => x"04"),  -- type=1: 1<<2=0x04

        -- Chain TRB 1 at 0x390: Bulk IN, 32 bytes at DMA addr 0, chain=1
        41 => (addr => x"398", data => x"20"),  -- length = 32
        42 => (addr => x"39C", data => x"11"),  -- C=1, chain=1 (bit 4)
        43 => (addr => x"39D", data => x"04"),  -- type=1: 1<<2=0x04

        -- Chain TRB 2 at 0x3A0: Bulk IN, 32 bytes at DMA addr 0x20, IOC=1
        44 => (addr => x"3A0", data => x"20"),  -- DW0 byte 0: data ptr = 0x020
        45 => (addr => x"3A8", data => x"20"),  -- length = 32
        46 => (addr => x"3AC", data => x"21"),  -- C=1, IOC=1
        47 => (addr => x"3AD", data => x"04")   -- type=1: 1<<2=0x04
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
        -- MSI-X table programming
        ST_MSIX_PROG,
        -- Poll AXI read until bit match
        ST_POLL_AXI_BIT,
        -- FIFO preload
        ST_FIFO_PRELOAD,
        -- Read secondary BRAM DA and verify
        ST_VERIFY_DMA_BRAM,
        ST_DIAG_T11,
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

    -- FIFO preload counter
    signal fifo_preload_idx : natural range 0 to FIFO_DEPTH := 0;

    -- DMA BRAM verify counter
    signal verify_cnt : natural range 0 to 4 := 0;

    -- Diagnostic bits for multi-address BRAM readback
    signal diag_bits : std_logic_vector(6 downto 0) := (others => '0');
    signal diag_step : natural range 0 to 15 := 0;

    -- AXI write address snoop: captures last AXI write address on primary BRAM
    signal last_axi_wr_addr : std_logic_vector(11 downto 0) := (others => '0');

    -- Liveness latches: detect if subsystems were ever activated
    signal fifo_ever_read : std_logic := '0';  -- usb_fifo_rd_en ever pulsed
    signal dma_aw_ever    : std_logic := '0';  -- dma_axi_out.awvalid ever asserted
    signal arb_aw_ever    : std_logic := '0';  -- m_axi_out.awvalid ever (arbiter write)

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
    constant ADDR_HCSPARAMS1 : std_logic_vector(31 downto 0) := x"00000004";
    constant ADDR_DBOFF      : std_logic_vector(31 downto 0) := x"00000014";
    constant ADDR_USBCMD     : std_logic_vector(31 downto 0) := x"00000080";
    constant ADDR_USBSTS     : std_logic_vector(31 downto 0) := x"00000084";
    constant ADDR_CRCR_LO    : std_logic_vector(31 downto 0) := x"00000098";
    constant ADDR_CRCR_HI    : std_logic_vector(31 downto 0) := x"0000009C";
    constant ADDR_DCBAAP_LO  : std_logic_vector(31 downto 0) := x"000000B0";
    constant ADDR_DCBAAP_HI  : std_logic_vector(31 downto 0) := x"000000B4";
    constant ADDR_DB0        : std_logic_vector(31 downto 0) := x"00000800";
    constant ADDR_DB1        : std_logic_vector(31 downto 0) := x"00000804";
    constant ADDR_IMAN       : std_logic_vector(31 downto 0) := x"00001020";
    constant ADDR_ERSTSZ     : std_logic_vector(31 downto 0) := x"00001028";
    constant ADDR_ERSTBA_LO  : std_logic_vector(31 downto 0) := x"00001030";
    constant ADDR_ERSTBA_HI  : std_logic_vector(31 downto 0) := x"00001034";
    constant ADDR_ERDP_LO    : std_logic_vector(31 downto 0) := x"00001038";
    constant ADDR_ERDP_HI    : std_logic_vector(31 downto 0) := x"0000103C";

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
    -- AXI write address snoop: latch last write address on primary BRAM
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                last_axi_wr_addr <= (others => '0');
            elsif m_axi_out.awvalid = '1' and m_axi_in.awready = '1' then
                last_axi_wr_addr <= m_axi_out.awaddr(11 downto 0);
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Liveness latches: detect if FIFO/DMA subsystems were ever activated
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                fifo_ever_read <= '0';
                dma_aw_ever    <= '0';
                arb_aw_ever    <= '0';
            else
                if fifo_rd_en_s = '1' then
                    fifo_ever_read <= '1';
                end if;
                if dma_axi_out.awvalid = '1' then
                    dma_aw_ever <= '1';
                end if;
                if m_axi_out.awvalid = '1' then
                    arb_aw_ever <= '1';
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- FIFO read data output (combinational)
    ---------------------------------------------------------------------------
    fifo_rd_data_out  <= rd_fifo(rd_fifo_rptr) when rd_fifo_rptr < rd_fifo_wptr
                         else (others => '0');
    fifo_rd_empty_out <= '1' when rd_fifo_rptr >= rd_fifo_wptr else '0';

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
            upp_halt        => upp_halt_s,
            upp_dbg_pc      => upp_dbg_pc_s,
            upp_dbg_instr   => open,
            m_axi_out       => m_axi_out,
            m_axi_in        => m_axi_in,
            dma_axi_out     => dma_axi_out,
            dma_axi_in      => dma_axi_in,
            usb_fifo_rd_en    => fifo_rd_en_s,
            usb_fifo_rd_data  => fifo_rd_data_out,
            usb_fifo_rd_empty => fifo_rd_empty_out,
            usb_fifo_wr_en    => fifo_wr_en_s,
            usb_fifo_wr_data  => fifo_wr_data_s,
            usb_fifo_wr_full  => '0',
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
            cmd_bus_master  => '1',
            msix_enable     => msix_en_r,
            msix_func_mask  => msix_fmask_r,
            msix_tbl_addr   => msix_tbl_addr_r,
            msix_tbl_wr_en  => msix_tbl_wr_en_r,
            msix_tbl_wr_data => msix_tbl_wr_data_r,
            msix_tbl_rd_data => open,
            msix_pba_rd_data => open,
            msi_axi_out     => msi_axi_out,
            msi_axi_in      => msi_axi_in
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
    -- Primary AXI4 BRAM Slave (TRB/event DMA)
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
    -- Secondary AXI4 BRAM Slave (DMA shovel data target)
    ---------------------------------------------------------------------------
    u_dma_bram : entity work.eth_bram_axi_slave
        generic map (G_ADDR_BITS => BRAM_ADDR_BITS)
        port map (
            clk      => sys_clk,
            rst      => rst,
            axi_in   => dma_axi_out,
            axi_out  => dma_axi_in,
            da_addr  => dma_da_addr,
            da_wdata => dma_da_wdata,
            da_wen   => dma_da_wen,
            da_rdata => dma_da_rdata
        );

    ---------------------------------------------------------------------------
    -- MSI-X AXI-Lite Capture: accept AW+W, latch address/data, return bvalid
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                msi_axi_in   <= AXIL_MASTER_IN_INIT;
                msi_captured <= '0';
                msi_cap_addr <= (others => '0');
                msi_cap_data <= (others => '0');
            else
                -- Defaults
                msi_axi_in.awready <= '0';
                msi_axi_in.wready  <= '0';
                msi_axi_in.bvalid  <= '0';
                msi_axi_in.arready <= '0';
                msi_axi_in.rvalid  <= '0';

                -- Accept write address
                if msi_axi_out.awvalid = '1' then
                    msi_axi_in.awready <= '1';
                    msi_cap_addr <= msi_axi_out.awaddr;
                end if;

                -- Accept write data + return bresp
                if msi_axi_out.wvalid = '1' then
                    msi_axi_in.wready <= '1';
                    msi_axi_in.bvalid <= '1';
                    msi_axi_in.bresp  <= "00";
                    msi_cap_data <= msi_axi_out.wdata;
                    msi_captured <= '1';
                end if;

                -- Accept read (return zeros)
                if msi_axi_out.arvalid = '1' then
                    msi_axi_in.arready <= '1';
                    msi_axi_in.rvalid  <= '1';
                    msi_axi_in.rdata   <= (others => '0');
                    msi_axi_in.rresp   <= "00";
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
            elsif diag_step >= 11 then
                -- Show diagnostic bits after test 11 analysis
                led_o <= not (hb_cnt(24) & diag_bits);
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
                msix_en_r     <= '0';
                msix_fmask_r  <= '1';
                msix_tbl_wr_en_r <= '0';
                da_wen    <= '0';
                dma_da_wen <= '0';
                rd_fifo_rptr <= 0;
                rd_fifo_wptr <= 0;
                wr_fifo_wptr <= 0;
            else
                -- Defaults
                axi_m2s.arvalid <= '0';
                axi_m2s.rready  <= '0';
                axi_m2s.awvalid <= '0';
                axi_m2s.wvalid  <= '0';
                axi_m2s.bready  <= '0';
                msix_tbl_wr_en_r <= '0';
                da_wen   <= '0';
                dma_da_wen <= '0';

                -- FIFO read pointer: advance when shovel reads
                if fifo_rd_en_s = '1' and rd_fifo_rptr < rd_fifo_wptr then
                    rd_fifo_rptr <= rd_fifo_rptr + 1;
                end if;

                -- FIFO write capture: store when shovel writes
                if fifo_wr_en_s = '1' and wr_fifo_wptr < FIFO_DEPTH then
                    wr_fifo(wr_fifo_wptr) <= fifo_wr_data_s;
                    wr_fifo_wptr <= wr_fifo_wptr + 1;
                end if;

                case state is
                    when ST_RESET_WAIT =>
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
                        poll_cnt <= poll_cnt + 1;
                        if poll_cnt >= 2 and da_rdata /= x"00" then
                            seq      <= seq + 1;
                            state    <= ST_DISPATCH;
                            poll_cnt <= (others => '0');
                        elsif poll_cnt = x"FFFFFF" then
                            if test_num = "0001011" then
                                -- Test 11 diagnostic mode
                                diag_step <= 0;
                                diag_bits <= (others => '0');
                                state <= ST_DIAG_T11;
                            else
                                state <= ST_FAIL;
                            end if;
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
                    -- MSI-X table programming (4 entries, 1 cycle each)
                    -----------------------------------------------------------
                    when ST_MSIX_PROG =>
                        if msix_prog_idx < 4 then
                            msix_tbl_addr_r    <= MSIX_PROG(msix_prog_idx).addr;
                            msix_tbl_wr_data_r <= MSIX_PROG(msix_prog_idx).data;
                            msix_tbl_wr_en_r   <= '1';
                            msix_prog_idx      <= msix_prog_idx + 1;
                        else
                            msix_tbl_wr_en_r <= '0';
                            seq   <= seq + 1;
                            state <= ST_DISPATCH;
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
                    -- FIFO preload: load rd_fifo with known data
                    -----------------------------------------------------------
                    when ST_FIFO_PRELOAD =>
                        if fifo_preload_idx < 4 then
                            -- Load 4 entries (64 bytes) with known pattern
                            rd_fifo(fifo_preload_idx) <=
                                x"CAFE" &
                                std_logic_vector(to_unsigned(fifo_preload_idx, 16)) &
                                x"DEAD" &
                                std_logic_vector(to_unsigned(fifo_preload_idx * 4 + 3, 16)) &
                                x"BEEF" &
                                std_logic_vector(to_unsigned(fifo_preload_idx * 4 + 2, 16)) &
                                x"F00D" &
                                std_logic_vector(to_unsigned(fifo_preload_idx * 4 + 1, 16));
                            fifo_preload_idx <= fifo_preload_idx + 1;
                        else
                            rd_fifo_wptr <= 4;
                            rd_fifo_rptr <= 0;
                            seq   <= seq + 1;
                            state <= ST_DISPATCH;
                        end if;

                    -----------------------------------------------------------
                    -- Verify secondary BRAM: read a few bytes, check non-zero
                    -----------------------------------------------------------
                    when ST_VERIFY_DMA_BRAM =>
                        verify_cnt <= verify_cnt + 1;
                        if verify_cnt = 0 then
                            null;  -- Caller sets dma_da_addr before entry
                        elsif verify_cnt = 2 then
                            -- Check after 2 cycles (DA port latency)
                            if dma_da_rdata /= x"00" then
                                seq   <= seq + 1;
                                state <= ST_DISPATCH;
                            else
                                -- Also acceptable if transfer hasn't completed
                                -- Keep polling
                                poll_cnt <= poll_cnt + 1;
                                if poll_cnt = x"FFFFFF" then
                                    state <= ST_FAIL;
                                else
                                    verify_cnt <= 0;
                                end if;
                            end if;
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
                                        axi_addr  <= ADDR_USBCMD;
                                        axi_wdata <= x"00000001";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        poll_target <= x"5";
                                        poll_cnt    <= (others => '0');
                                        state       <= ST_POLL_MOCK;
                                    when 2 =>
                                        delay_cnt <= (others => '0');
                                        state     <= ST_DELAY;
                                    when others =>
                                        test_num <= "0000010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 2: Cap register readback
                            ---------------------------------------------------
                            when 2 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        axi_addr    <= ADDR_HCSPARAMS1;
                                        do_check    <= '1';
                                        expect_val  <= x"01000120";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
                                    when 1 =>
                                        axi_addr    <= ADDR_DBOFF;
                                        do_check    <= '1';
                                        expect_val  <= x"00000800";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
                                    when others =>
                                        test_num <= "0000011";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 3: Write/Read DCBAAP
                            ---------------------------------------------------
                            when 3 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        axi_addr  <= ADDR_DCBAAP_LO;
                                        axi_wdata <= x"DEAD0000";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        axi_addr  <= ADDR_DCBAAP_HI;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        axi_addr    <= ADDR_DCBAAP_LO;
                                        do_check    <= '1';
                                        expect_val  <= x"DEAD0000";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
                                    when others =>
                                        test_num <= "0000100";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 4: MSI-X table program + enable
                            ---------------------------------------------------
                            when 4 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        msix_prog_idx <= 0;
                                        state <= ST_MSIX_PROG;
                                    when 1 =>
                                        msix_en_r    <= '1';
                                        msix_fmask_r <= '0';
                                        seq <= seq + 1;
                                    when 2 =>
                                        axi_addr  <= ADDR_IMAN;
                                        axi_wdata <= x"00000002";
                                        state     <= AXI_WR_ADDR;
                                    when 3 =>
                                        -- Write ERSTSZ = 1 (one segment)
                                        axi_addr  <= ADDR_ERSTSZ;
                                        axi_wdata <= x"00000001";
                                        state     <= AXI_WR_ADDR;
                                    when 4 =>
                                        -- Write ERSTBA_LO = 0x200 (ERST at BRAM 0x200)
                                        axi_addr  <= ADDR_ERSTBA_LO;
                                        axi_wdata <= x"00000200";
                                        state     <= AXI_WR_ADDR;
                                    when 5 =>
                                        -- Write ERSTBA_HI = 0
                                        axi_addr  <= ADDR_ERSTBA_HI;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when others =>
                                        test_num <= "0000101";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 5: CRCR + Doorbell -> DMA -> Event TRB
                            ---------------------------------------------------
                            when 5 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        axi_addr  <= ADDR_CRCR_LO;
                                        axi_wdata <= x"00000101";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        axi_addr  <= ADDR_CRCR_HI;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 3 =>
                                        -- Poll BRAM byte 0x000 for event TRB
                                        da_addr  <= x"000";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when 4 =>
                                        da_addr <= x"000";
                                        seq <= seq + 1;
                                    when 5 =>
                                        seq <= seq + 1;  -- wait cycle
                                    when 6 =>
                                        if da_rdata = x"00" then
                                            state <= ST_FAIL;
                                        else
                                            seq <= seq + 1;
                                        end if;
                                    when others =>
                                        test_num <= "0000110";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 6: IMAN IP check (poll for sticky IP=1)
                            ---------------------------------------------------
                            when 6 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        poll_axi_addr <= ADDR_IMAN;
                                        poll_axi_mask <= x"00000001";
                                        poll_axi_exp  <= x"00000001";
                                        poll_cnt      <= (others => '0');
                                        state         <= ST_POLL_AXI_BIT;
                                    when others =>
                                        test_num <= "0000111";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 7: MSI-X AXI write verify
                            ---------------------------------------------------
                            when 7 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        if msi_captured = '1' then
                                            seq <= seq + 1;
                                        else
                                            delay_cnt <= (others => '0');
                                            state     <= ST_DELAY;
                                        end if;
                                    when 1 =>
                                        if msi_cap_addr /= x"FEE00000" then
                                            state <= ST_FAIL;
                                        else
                                            seq <= seq + 1;
                                        end if;
                                    when 2 =>
                                        if msi_cap_data /= x"0000CAFE" then
                                            state <= ST_FAIL;
                                        else
                                            seq <= seq + 1;
                                        end if;
                                    when others =>
                                        test_num <= "0001000";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 8: ENABLE_SLOT -> event
                            -- Arm Enable Slot TRB cycle bit, then doorbell
                            ---------------------------------------------------
                            when 8 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Arm cycle bit: write C=1 to 0x11C
                                        da_addr  <= x"11C";
                                        da_wdata <= x"01";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Ring doorbell 0 for next command
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        -- Poll BRAM for event at 0x010 (2nd event)
                                        da_addr  <= x"010";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0001001";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 9: DIAGNOSTIC — event ring slot scan
                            -- After arm+doorbell+wait, read DW3[0] (cycle bit
                            -- byte) of 7 event slots to find where events are.
                            -- LED6=slot0(0x00C) .. LED0=slot6(0x06C)
                            -- Shows which event ring slots have been written.
                            ---------------------------------------------------
                            when 9 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Arm cycle bit: write C=1 to 0x12C
                                        da_addr  <= x"12C";
                                        da_wdata <= x"01";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        -- Ring doorbell 0 for next command
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        -- Poll BRAM for event at 0x020 (3rd event)
                                        da_addr  <= x"020";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0001010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 10: CONFIGURE_EP -> event
                            -- Command ring at 0x130
                            ---------------------------------------------------
                            when 10 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Arm cycle bit: write C=1 to 0x13C
                                        da_addr  <= x"13C";
                                        da_wdata <= x"01";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        -- Poll for event at 0x030 (4th event)
                                        da_addr  <= x"030";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0001011";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 11: Bulk IN transfer
                            -- EP1 IN configured, transfer ring at 0x380
                            -- Shovel reads FIFO -> writes secondary BRAM
                            ---------------------------------------------------
                            when 11 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Pre-load FIFO with 4 entries (64 bytes)
                                        fifo_preload_idx <= 0;
                                        state <= ST_FIFO_PRELOAD;
                                    when 1 =>
                                        -- Plant sentinel 0xAA at event position 0x040
                                        da_addr  <= x"040";
                                        da_wdata <= x"AA";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 2 =>
                                        -- Ring doorbell for slot=1, target=3 (EP1 IN)
                                        -- xHCI doorbell: target in bits[7:0]
                                        axi_addr  <= ADDR_DB1;
                                        axi_wdata <= x"00000003";
                                        state     <= AXI_WR_ADDR;
                                    when 3 =>
                                        -- Poll DW3 byte at 0x04C (type/cycle) for
                                        -- non-zero. Sentinel is at 0x040 (byte 0),
                                        -- so polling 0x04C avoids sentinel false positive.
                                        da_addr  <= x"04C";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when 4 =>
                                        -- Verify secondary BRAM has data
                                        verify_cnt  <= 0;
                                        poll_cnt    <= (others => '0');
                                        dma_da_addr <= x"000";
                                        state       <= ST_VERIFY_DMA_BRAM;
                                    when others =>
                                        test_num <= "0001100";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 12: CONFIGURE_EP (EP1 OUT) -> event
                            -- Overwrite Disable Slot at 0x140 with ConfigureEP
                            -- for DCI=2, arm Link TRB for ring wrap
                            ---------------------------------------------------
                            when 12 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Overwrite 0x140: input_ctx ptr = 0x360
                                        da_addr  <= x"140";
                                        da_wdata <= x"60";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        da_addr  <= x"141";
                                        da_wdata <= x"03";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 2 =>
                                        -- C=1
                                        da_addr  <= x"14C";
                                        da_wdata <= x"01";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 3 =>
                                        -- type=12: 12<<2=0x30
                                        da_addr  <= x"14D";
                                        da_wdata <= x"30";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 4 =>
                                        -- EP_ID=2 (DCI for EP1 OUT)
                                        da_addr  <= x"14E";
                                        da_wdata <= x"02";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 5 =>
                                        -- Arm Link TRB: C=1, TC=1
                                        da_addr  <= x"15C";
                                        da_wdata <= x"03";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 6 =>
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 7 =>
                                        -- Poll for event at 0x050 (6th event)
                                        da_addr  <= x"050";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0001101";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 13: Bulk OUT transfer
                            -- EP1 OUT configured, transfer ring at 0x3B0
                            -- Shovel reads secondary BRAM -> writes FIFO
                            ---------------------------------------------------
                            when 13 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Ring doorbell for slot=1, target=2 (EP1 OUT)
                                        axi_addr  <= ADDR_DB1;
                                        axi_wdata <= x"00000002";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        -- Poll for transfer event at 0x060
                                        da_addr  <= x"060";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when 2 =>
                                        -- Verify wr_fifo captured data
                                        if wr_fifo_wptr > 0 then
                                            seq <= seq + 1;
                                        else
                                            state <= ST_FAIL;
                                        end if;
                                    when others =>
                                        test_num <= "0001110";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 14: Chain TRB (2 chained Bulk IN)
                            -- EP1 IN dequeue ptr at 0x390 (after test 11)
                            -- Chain TRB 1 at 0x390: 32 bytes, chain=1
                            -- Chain TRB 2 at 0x3A0: 32 bytes, IOC=1
                            ---------------------------------------------------
                            when 14 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- Re-load FIFO: 4 entries = 64 bytes
                                        fifo_preload_idx <= 0;
                                        state <= ST_FIFO_PRELOAD;
                                    when 1 =>
                                        -- Ring doorbell for slot=1, target=3 (EP1 IN)
                                        axi_addr  <= ADDR_DB1;
                                        axi_wdata <= x"00000003";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        -- Poll for transfer event at 0x070
                                        da_addr  <= x"070";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when 3 =>
                                        -- Verify secondary BRAM at offset 0x20
                                        verify_cnt  <= 0;
                                        poll_cnt    <= (others => '0');
                                        dma_da_addr <= x"020";
                                        state       <= ST_VERIFY_DMA_BRAM;
                                    when others =>
                                        test_num <= "0001111";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 15: DISABLE_SLOT -> event (via ring wrap)
                            -- After test 12, cmd ring wrapped: ptr=0x100, CCS=0
                            -- Overwrite NoOp at 0x100 with Disable Slot, C=0
                            ---------------------------------------------------
                            when 15 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        -- type=10: 10<<2=0x28, C=0
                                        da_addr  <= x"10C";
                                        da_wdata <= x"00";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 1 =>
                                        da_addr  <= x"10D";
                                        da_wdata <= x"28";
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 2 =>
                                        da_addr  <= x"10F";
                                        da_wdata <= x"01";  -- slot_id=1
                                        da_wen   <= '1';
                                        seq <= seq + 1;
                                    when 3 =>
                                        axi_addr  <= ADDR_DB0;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 4 =>
                                        -- Poll for event at 0x080
                                        da_addr  <= x"080";
                                        poll_cnt <= (others => '0');
                                        state    <= ST_POLL_BRAM;
                                    when others =>
                                        test_num <= "0010000";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 16: ERDP advance + IMAN IP clear
                            ---------------------------------------------------
                            when 16 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        axi_addr  <= ADDR_ERDP_LO;
                                        axi_wdata <= x"00000090";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        axi_addr  <= ADDR_ERDP_HI;
                                        axi_wdata <= x"00000000";
                                        state     <= AXI_WR_ADDR;
                                    when 2 =>
                                        axi_addr    <= ADDR_ERDP_LO;
                                        do_check    <= '1';
                                        expect_val  <= x"00000090";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
                                    when 3 =>
                                        axi_addr  <= ADDR_IMAN;
                                        axi_wdata <= x"00000003";
                                        state     <= AXI_WR_ADDR;
                                    when 4 =>
                                        axi_addr    <= ADDR_IMAN;
                                        do_check    <= '1';
                                        expect_val  <= x"00000002";
                                        expect_mask <= x"00000003";
                                        state       <= AXI_RD_ADDR;
                                    when others =>
                                        test_num <= "0010001";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 17: IMAN write-to-clear
                            ---------------------------------------------------
                            when 17 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        axi_addr  <= ADDR_IMAN;
                                        axi_wdata <= x"00000003";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        axi_addr    <= ADDR_IMAN;
                                        do_check    <= '1';
                                        expect_val  <= x"00000002";
                                        expect_mask <= x"00000003";
                                        state       <= AXI_RD_ADDR;
                                    when others =>
                                        test_num <= "0010010";
                                        seq      <= (others => '0');
                                end case;

                            ---------------------------------------------------
                            -- Test 18: HCRST + verify
                            ---------------------------------------------------
                            when 18 =>
                                case to_integer(seq) is
                                    when 0 =>
                                        axi_addr  <= ADDR_USBCMD;
                                        axi_wdata <= x"00000002";
                                        state     <= AXI_WR_ADDR;
                                    when 1 =>
                                        poll_axi_addr <= ADDR_USBSTS;
                                        poll_axi_mask <= x"00000800";
                                        poll_axi_exp  <= x"00000000";
                                        poll_cnt      <= (others => '0');
                                        state         <= ST_POLL_AXI_BIT;
                                    when 2 =>
                                        axi_addr    <= ADDR_DCBAAP_LO;
                                        do_check    <= '1';
                                        expect_val  <= x"00000000";
                                        expect_mask <= (others => '1');
                                        state       <= AXI_RD_ADDR;
                                    when 3 =>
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

                    -----------------------------------------------------------
                    -- Test 11 diagnostic: NOP'd DMA_STATUS check
                    -- Step 0: set DA addr to 0x040 (event byte 0)
                    -- Step 1: latch readback
                    -- Step 2: display results
                    -- LED6 (D11): event at 0x040 non-zero
                    -- LED5 (D10): fifo_ever_read
                    -- LED4 (D9):  upp_halt_s
                    -- LED3:0 (D8:D5): evt_ring_ptr[7:4]
                    -----------------------------------------------------------
                    when ST_DIAG_T11 =>
                        case diag_step is
                            when 0 =>
                                da_addr <= x"040";
                                diag_step <= 1;
                            when 1 =>
                                -- Wait one cycle for DA readback
                                diag_step <= 2;
                            when 2 =>
                                if da_rdata /= x"00" then
                                    diag_bits(6) <= '1';
                                end if;
                                diag_bits(5) <= fifo_ever_read;
                                diag_bits(4) <= upp_halt_s;
                                diag_bits(3 downto 0) <= upp_dbg_pc_s(5 downto 2);
                                diag_step <= 11;
                            when others =>
                                null;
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

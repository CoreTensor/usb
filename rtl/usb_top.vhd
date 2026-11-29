-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: usb_top.vhd
-- Standard: VHDL-2008
-- Top-level USB controller integrating app core, DMA arbiter, protocol engine,
-- and xHCI AXI-Lite slave.
-- Redesign: elaboration-time init (no ROM loader), DMA arbiter for TRB/event/DMEM.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.xhci_pkg.all;
use work.pci_xhci_pkg.all;
use work.axi_dma_pkg.all;
use work.axi4_pkg.all;
use work.usb_ss_pkg.all;
use work.safe_numeric_pkg.all;

entity usb_top is
    generic (
        -- Context RAM address width: 13=8192 entries (default), 10=1024 (FPGA)
        CTX_ADDR_WIDTH : natural := 13
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- AXI4-Lite slave interface for xHCI MMIO
        s_axi_in    : in  axi4lite_slave_in_t;
        s_axi_out   : out axi4lite_slave_out_t;

        -- Core status/debug
        upp_halt          : out std_logic;
        upp_dbg_pc        : out std_logic_vector(31 downto 0);
        upp_dbg_instr     : out std_logic_vector(31 downto 0);
        -- AXI4 master: DMA arbiter output (TRB/event/DMEM DMA)
        m_axi_out       : out axi4_m2s_t;
        m_axi_in        : in  axi4_s2m_t;

        -- AXI4 master: DMA engine shovel
        dma_axi_out     : out axi4_m2s_t;
        dma_axi_in      : in  axi4_s2m_t;

        -- USB FIFO interface (DMA side)
        usb_fifo_rd_en    : out std_logic;
        usb_fifo_rd_data  : in  std_logic_vector(127 downto 0);
        usb_fifo_rd_empty : in  std_logic;
        usb_fifo_wr_en    : out std_logic;
        usb_fifo_wr_data  : out std_logic_vector(127 downto 0);
        usb_fifo_wr_full  : in  std_logic;

        -- PIPE interface (USB 3.0 PHY)
        pipe_tx_data      : out std_logic_vector(31 downto 0);
        pipe_tx_datak     : out std_logic_vector(3 downto 0);
        pipe_tx_valid     : out std_logic;
        pipe_tx_ready     : in  std_logic;
        pipe_rx_data      : in  std_logic_vector(31 downto 0);
        pipe_rx_datak     : in  std_logic_vector(3 downto 0);
        pipe_rx_valid     : in  std_logic;

        -- PIPE control signals (USB 3.0 PHY)
        pipe_rx_status    : in  std_logic_vector(2 downto 0);
        pipe_phy_status   : in  std_logic;
        pipe_power_down   : out std_logic_vector(1 downto 0);
        pipe_tx_elec_idle : out std_logic;

        -- Status/interrupts
        link_state        : out std_logic_vector(4 downto 0);
        interrupt_req     : out std_logic;

        -- PCIe command register gating
        cmd_bus_master    : in  std_logic;

        -- MSI-X configuration from PCIe config space
        msix_enable       : in  std_logic;
        msix_func_mask    : in  std_logic;

        -- MSI-X table/PBA MMIO access (from BAR0 decode)
        msix_tbl_addr     : in  std_logic_vector(7 downto 0);
        msix_tbl_wr_en    : in  std_logic;
        msix_tbl_wr_data  : in  std_logic_vector(31 downto 0);
        msix_tbl_rd_data  : out std_logic_vector(31 downto 0);
        msix_pba_rd_data  : out std_logic_vector(31 downto 0);

        -- AXI4-Lite master interface for MSI-X writes
        msi_axi_out       : out axi4lite_master_out_t;
        msi_axi_in        : in  axi4lite_master_in_t
    );
end entity usb_top;

architecture rtl of usb_top is
    constant USBSTS_WIDTH   : natural := 32;
    constant USBSTS_HCH_BIT : integer := XHCI_USBSTS_HCH;
    constant USBSTS_EINT_BIT: integer := XHCI_USBSTS_EINT;

    ---------------------------------------------------------------------------
    -- xHCI register outputs
    ---------------------------------------------------------------------------
    signal usb_cmd         : std_logic_vector(31 downto 0);
    signal usb_sts         : std_logic_vector(USBSTS_WIDTH-1 downto 0);
    signal crcr            : std_logic_vector(63 downto 0);
    signal dcbaap          : std_logic_vector(63 downto 0);
    signal config_reg      : std_logic_vector(31 downto 0);
    signal rt_erdp         : std_logic_vector(63 downto 0);
    signal rt_iman         : std_logic_vector(31 downto 0);
    signal rt_imod         : std_logic_vector(31 downto 0);
    signal rt_erstsz       : std_logic_vector(31 downto 0);
    signal rt_erstba       : std_logic_vector(63 downto 0);
    signal portsc_reg      : std_logic_vector(31 downto 0);
    signal portpmsc_reg    : std_logic_vector(31 downto 0);
    signal portli_reg      : std_logic_vector(31 downto 0);
    signal mfindex_reg     : std_logic_vector(31 downto 0);
    signal hcrst_signal    : std_logic;
    signal core_rst        : std_logic;  -- Combined reset (rst OR hcrst)

    -- Doorbell
    signal doorbell_valid  : std_logic;
    signal doorbell_slot   : std_logic_vector(7 downto 0);
    signal doorbell_target : std_logic_vector(7 downto 0);
    signal db_rd_en        : std_logic;
    signal db_rd_addr      : std_logic_vector(7 downto 0);
    signal db_rd_data      : std_logic_vector(31 downto 0);
    signal db_rd_valid     : std_logic;

    ---------------------------------------------------------------------------
    -- Context RAM
    ---------------------------------------------------------------------------
    signal ctx_rd_en       : std_logic;
    signal ctx_rd_addr_full : std_logic_vector(12 downto 0);
    signal ctx_rd_addr     : std_logic_vector(CTX_ADDR_WIDTH-1 downto 0);
    signal ctx_rd_valid    : std_logic;
    signal ctx_rd_data     : std_logic_vector(127 downto 0);
    signal ctx_wr_en       : std_logic;
    signal ctx_wr_addr_full : std_logic_vector(12 downto 0);
    signal ctx_wr_addr     : std_logic_vector(CTX_ADDR_WIDTH-1 downto 0);
    signal ctx_wr_data     : std_logic_vector(127 downto 0);

    ---------------------------------------------------------------------------
    -- DMA shovel wiring (core ↔ usb_dma_engine)
    ---------------------------------------------------------------------------
    signal shovel_start    : std_logic;
    signal shovel_dir      : std_logic;
    signal shovel_len      : std_logic_vector(15 downto 0);
    signal shovel_addr     : std_logic_vector(31 downto 0);
    signal shovel_done     : std_logic;
    signal shovel_err      : std_logic;
    signal shovel_start_gated : std_logic;

    ---------------------------------------------------------------------------
    -- Core status
    ---------------------------------------------------------------------------
    signal upp_run         : std_logic;
    signal usb_eint        : std_logic;
    signal upp_halt_i      : std_logic;
    signal interrupt_req_i : std_logic;
    signal msix_irq_req    : std_logic_vector(0 downto 0);

    ---------------------------------------------------------------------------
    -- Core AXI (internal, bridged to DMA arbiter records)
    ---------------------------------------------------------------------------
    signal core_arvalid    : std_logic;
    signal core_araddr     : std_logic_vector(31 downto 0);
    signal core_arready    : std_logic;
    signal core_rvalid     : std_logic;
    signal core_rdata      : std_logic_vector(127 downto 0);
    signal core_rresp      : std_logic_vector(1 downto 0);
    signal core_rready     : std_logic;

    signal core_awvalid    : std_logic;
    signal core_awaddr     : std_logic_vector(31 downto 0);
    signal core_awready    : std_logic;
    signal core_wvalid     : std_logic;
    signal core_wdata      : std_logic_vector(127 downto 0);
    signal core_wready     : std_logic;
    signal core_bvalid     : std_logic;
    signal core_bresp      : std_logic_vector(1 downto 0);
    signal core_bready     : std_logic;

    ---------------------------------------------------------------------------
    -- DMA arbiter record interfaces
    ---------------------------------------------------------------------------
    -- TRB read (core → arbiter)
    signal trb_rd_req_s      : dma_rd_req_t;
    signal trb_rd_resp_s     : dma_rd_resp_t;
    signal trb_rd_data_rdy_s : std_logic;

    -- Event write (core → arbiter)
    signal evt_wr_req_s      : dma_wr_req_t;
    signal evt_wr_data_s     : dma_wr_data_t;
    signal evt_wr_resp_s     : dma_wr_resp_t;

    -- DMEM DMA write (usb_dmem_dma → arbiter)
    signal ddma_wr_req_s     : dma_wr_req_t;
    signal ddma_wr_data_s    : dma_wr_data_t;
    signal ddma_wr_resp_s    : dma_wr_resp_t;

    -- DMA arbiter array + AXI record signals
    signal arb_rd_req_a  : dma_rd_req_array_t(0 to 0)  := (others => DMA_RD_REQ_INIT);
    signal arb_rd_resp_a : dma_rd_resp_array_t(0 to 0);
    signal arb_wr_req_a  : dma_wr_req_array_t(0 to 1)  := (others => DMA_WR_REQ_INIT);
    signal arb_wr_data_a : dma_wr_data_array_t(0 to 1) := (others => DMA_WR_DATA_INIT);
    signal arb_wr_resp_a : dma_wr_resp_array_t(0 to 1);
    signal arb_axi_out   : axi4_m2s_t;
    signal arb_axi_in    : axi4_s2m_t;

    ---------------------------------------------------------------------------
    -- DMEM DMA wiring (core ↔ usb_dmem_dma)
    ---------------------------------------------------------------------------
    signal ddma_trigger      : std_logic;
    signal ddma_ready        : std_logic;
    signal ddma_addr         : std_logic_vector(63 downto 0);
    signal ddma_dwords       : std_logic_vector(4 downto 0);
    signal ddma_done         : std_logic;
    signal ddma_error        : std_logic;
    signal ddma_base         : std_logic_vector(11 downto 0);
    signal ddma_rd_addr      : std_logic_vector(11 downto 0);
    signal ddma_rd_data      : std_logic_vector(127 downto 0);

    ---------------------------------------------------------------------------
    -- PHY interface (core ↔ link glue)
    ---------------------------------------------------------------------------
    signal upp_phy_tx_sym      : std_logic_vector(8 downto 0);
    signal upp_phy_tx_valid    : std_logic;
    signal upp_phy_tx_ready    : std_logic;
    signal upp_phy_rx_sym      : std_logic_vector(8 downto 0);
    signal upp_phy_rx_valid    : std_logic;
    signal upp_phy_rx_ready    : std_logic;
    signal phy_status          : std_logic_vector(7 downto 0);
    signal phy_control         : std_logic_vector(7 downto 0);
    signal link_timer_val      : std_logic_vector(31 downto 0);
    signal link_timer_sel      : std_logic_vector(3 downto 0);
    signal link_timer_start    : std_logic;

    -- PHY interface (link glue ↔ usb_ss_phy)
    signal link_phy_tx_sym      : std_logic_vector(8 downto 0);
    signal link_phy_tx_valid    : std_logic;
    signal link_phy_tx_ready    : std_logic;
    signal link_phy_rx_sym      : std_logic_vector(8 downto 0);
    signal link_phy_rx_valid    : std_logic;
    signal link_phy_rx_ready    : std_logic;

    -- Link glue status
    signal link_glue_phy_status : std_logic_vector(2 downto 0);

    ---------------------------------------------------------------------------
    -- Link layer record signals
    ---------------------------------------------------------------------------
    signal hpkt_core_out    : hpkt_core_out_t;
    signal hpkt_core_in     : hpkt_core_in_t;
    signal lfps_core_out    : lfps_core_out_t;
    signal lfps_core_in     : lfps_core_in_t;
    signal ts_core_out      : ts_core_out_t;
    signal ts_core_in       : ts_core_in_t;
    signal lcmd_core_out    : lcmd_core_out_t;
    signal lcmd_core_in     : lcmd_core_in_t;
    signal credits_core_out : credits_core_out_t;
    signal credits_core_in  : credits_core_in_t;

    -- LFPS scalars (app_core ↔ ss_phy, link_layer only drives lfps_rx_type)
    signal lfps_tx_done     : std_logic;
    signal lfps_rx_detect   : std_logic;
    signal lfps_rx_type     : std_logic_vector(2 downto 0);

    -- SKP (standalone scalars)
    signal skp_tx_req       : std_logic;
    signal skp_tx_done      : std_logic;

    -- LTSSM state
    signal ltssm_state_out : std_logic_vector(4 downto 0);
    signal ltssm_state_in  : std_logic_vector(4 downto 0);
    signal ltssm_state_wr  : std_logic;

    -- Link timers
    type link_timer_array_t is array (0 to 15) of unsigned(31 downto 0);
    signal link_timers : link_timer_array_t := (others => (others => '0'));

    -- Interrupt post from core
    signal int_post_i : std_logic;

    ---------------------------------------------------------------------------
    -- DMA shovel flat AXI signals (internal, bridged to dma_axi_out/in)
    ---------------------------------------------------------------------------
    signal dma_axi_awvalid : std_logic;
    signal dma_axi_awaddr  : std_logic_vector(31 downto 0);
    signal dma_axi_awlen   : std_logic_vector(7 downto 0);
    signal dma_axi_awsize  : std_logic_vector(2 downto 0);
    signal dma_axi_awburst : std_logic_vector(1 downto 0);
    signal dma_axi_awready : std_logic;
    signal dma_axi_wvalid  : std_logic;
    signal dma_axi_wdata   : std_logic_vector(127 downto 0);
    signal dma_axi_wstrb   : std_logic_vector(15 downto 0);
    signal dma_axi_wlast   : std_logic;
    signal dma_axi_wready  : std_logic;
    signal dma_axi_bvalid  : std_logic;
    signal dma_axi_bresp   : std_logic_vector(1 downto 0);
    signal dma_axi_bready  : std_logic;
    signal dma_axi_arvalid : std_logic;
    signal dma_axi_araddr  : std_logic_vector(31 downto 0);
    signal dma_axi_arlen   : std_logic_vector(7 downto 0);
    signal dma_axi_arsize  : std_logic_vector(2 downto 0);
    signal dma_axi_arburst : std_logic_vector(1 downto 0);
    signal dma_axi_arready : std_logic;
    signal dma_axi_rvalid  : std_logic;
    signal dma_axi_rdata   : std_logic_vector(127 downto 0);
    signal dma_axi_rlast   : std_logic;
    signal dma_axi_rresp   : std_logic_vector(1 downto 0);
    signal dma_axi_rready  : std_logic;

begin

    ---------------------------------------------------------------------------
    -- Status logic
    ---------------------------------------------------------------------------
    upp_run  <= usb_cmd(XHCI_USBCMD_RUN);
    upp_halt <= upp_halt_i;
    core_rst <= rst or hcrst_signal;

    process (all)
        variable status_reg : std_logic_vector(USBSTS_WIDTH-1 downto 0);
    begin
        status_reg := (others => '0');
        if upp_run = '0' or upp_halt_i = '1' then
            status_reg(USBSTS_HCH_BIT) := '1';
        end if;
        status_reg(USBSTS_EINT_BIT) := usb_eint;
        -- CNR: Controller Not Ready — asserted during HCRST
        status_reg(XHCI_USBSTS_CNR) := hcrst_signal;
        usb_sts <= status_reg;
    end process;

    usb_eint <= int_post_i;

    -- Construct LFPS input record from PHY scalars + link_layer output
    lfps_core_in <= (tx_done => lfps_tx_done, rx_type => lfps_rx_type);

    -- LTSSM state loopback
    ltssm_state_in <= ltssm_state_out;
    link_state     <= ltssm_state_out;

    ---------------------------------------------------------------------------
    -- Link timers (16 free-running counters)
    ---------------------------------------------------------------------------
    process(clk)
        variable timer_index : integer;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                link_timers <= (others => (others => '0'));
            else
                for i in link_timers'range loop
                    link_timers(i) <= link_timers(i) + 1;
                end loop;

                if link_timer_start = '1' then
                    timer_index := safe_to_nat(link_timer_sel);
                    if timer_index >= 0 and timer_index <= link_timers'high then
                        link_timers(timer_index) <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

    link_timer_val <= std_logic_vector(
        link_timers(safe_to_nat(unsigned(link_timer_sel))));

    ---------------------------------------------------------------------------
    -- Core AXI ↔ DMA arbiter record bridging
    ---------------------------------------------------------------------------

    -- TRB read: core AXI read → arbiter read channel 0 (single-beat)
    trb_rd_req_s.valid <= core_arvalid;
    trb_rd_req_s.addr  <= x"00000000" & core_araddr;
    trb_rd_req_s.len   <= "000000001";
    core_arready       <= trb_rd_resp_s.ready;
    core_rvalid        <= trb_rd_resp_s.data_valid;
    core_rdata         <= trb_rd_resp_s.data;
    core_rresp         <= "10" when trb_rd_resp_s.rresp_error = '1' else "00";
    trb_rd_data_rdy_s  <= core_rready;

    -- Event write: core AXI write → arbiter write channel 0 (single-beat)
    evt_wr_req_s.valid  <= core_awvalid;
    evt_wr_req_s.addr   <= x"00000000" & core_awaddr;
    evt_wr_req_s.len    <= "000000001";
    core_awready        <= evt_wr_resp_s.req_ready;
    evt_wr_data_s.valid <= core_wvalid;
    evt_wr_data_s.data  <= core_wdata;
    evt_wr_data_s.strb  <= x"FFFF";
    evt_wr_data_s.last  <= '1';
    core_wready         <= evt_wr_resp_s.data_ready;
    core_bvalid         <= evt_wr_resp_s.bresp_valid;
    core_bresp          <= "10" when evt_wr_resp_s.bresp_error = '1' else "00";

    -- Gate DMA start on PCI bus master enable
    shovel_start_gated <= shovel_start and cmd_bus_master;

    -- Expose interrupt
    interrupt_req <= interrupt_req_i;

    ---------------------------------------------------------------------------
    -- PSL assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);
    -- psl DmaAxiReadAligned: assert always (dma_axi_arvalid -> dma_axi_araddr(3 downto 0) = "0000");
    -- psl DmaAxiWriteAligned: assert always (dma_axi_awvalid -> dma_axi_awaddr(3 downto 0) = "0000");
    -- psl AxiLiteReadAddrAligned: assert always (s_axi_in.arvalid -> s_axi_in.araddr(1 downto 0) = "00");
    -- psl AxiLiteWriteAddrAligned: assert always (s_axi_in.awvalid -> s_axi_in.awaddr(1 downto 0) = "00");

    ---------------------------------------------------------------------------
    -- xHCI AXI-Lite Slave
    ---------------------------------------------------------------------------
    axi_regs : entity work.xhci_axi_lite_slave
        port map (
            clk             => clk,
            rst             => rst,
            s_axi_in        => s_axi_in,
            s_axi_out       => s_axi_out,
            usb_cmd         => usb_cmd,
            usb_sts         => usb_sts,
            crcr            => crcr,
            dcbaap          => dcbaap,
            config_reg      => config_reg,
            doorbell_valid  => doorbell_valid,
            doorbell_slot   => doorbell_slot,
            doorbell_target => doorbell_target,
            doorbell_data   => open,
            db_upp_rd_en    => db_rd_en,
            db_upp_rd_addr  => db_rd_addr,
            db_upp_rd_data  => db_rd_data,
            db_upp_rd_valid => db_rd_valid,
            rt_iman         => rt_iman,
            rt_imod         => rt_imod,
            rt_erstsz       => rt_erstsz,
            rt_erstba       => rt_erstba,
            rt_erdp         => rt_erdp,
            portsc          => portsc_reg,
            portpmsc        => portpmsc_reg,
            portli          => portli_reg,
            mfindex         => mfindex_reg,
            port_ccs        => phy_status(2),  -- link_up as connect status
            port_speed      => XHCI_PORT_SPEED_SS,
            port_pls        => ltssm_state_out(3 downto 0),
            hcrst_out       => hcrst_signal,
            interrupt_req   => interrupt_req_i
        );

    ---------------------------------------------------------------------------
    -- Context RAM — truncate 13-bit core addresses to CTX_ADDR_WIDTH
    ---------------------------------------------------------------------------
    ctx_rd_addr <= ctx_rd_addr_full(CTX_ADDR_WIDTH-1 downto 0);
    ctx_wr_addr <= ctx_wr_addr_full(CTX_ADDR_WIDTH-1 downto 0);

    ctx_ram : entity work.usb_context_ram
        generic map (
            ADDR_WIDTH => CTX_ADDR_WIDTH
        )
        port map (
            clk     => clk,
            rst     => rst,
            rd_en   => ctx_rd_en,
            rd_addr => ctx_rd_addr,
            rd_valid=> ctx_rd_valid,
            rd_data => ctx_rd_data,
            wr_en   => ctx_wr_en,
            wr_addr => ctx_wr_addr,
            wr_data => ctx_wr_data
        );

    ---------------------------------------------------------------------------
    -- USB Application Core (replaces upp_core)
    ---------------------------------------------------------------------------
    app_core : entity work.usb_app_core
        port map (
            clk             => clk,
            rst             => core_rst,
            run             => upp_run,
            halted          => upp_halt_i,

            -- Debug
            dbg_pc          => upp_dbg_pc,
            dbg_instr       => upp_dbg_instr,
            -- Context RAM
            ctx_rd_en       => ctx_rd_en,
            ctx_rd_addr     => ctx_rd_addr_full,
            ctx_rd_valid    => ctx_rd_valid,
            ctx_rd_data     => ctx_rd_data,
            ctx_wr_en       => ctx_wr_en,
            ctx_wr_addr     => ctx_wr_addr_full,
            ctx_wr_data     => ctx_wr_data,

            -- AXI master (internal, bridged to DMA arbiter)
            m_axi_awvalid   => core_awvalid,
            m_axi_awaddr    => core_awaddr,
            m_axi_awready   => core_awready,
            m_axi_wvalid    => core_wvalid,
            m_axi_wdata     => core_wdata,
            m_axi_wready    => core_wready,
            m_axi_bvalid    => core_bvalid,
            m_axi_bresp     => core_bresp,
            m_axi_bready    => core_bready,
            m_axi_arvalid   => core_arvalid,
            m_axi_araddr    => core_araddr,
            m_axi_arready   => core_arready,
            m_axi_rvalid    => core_rvalid,
            m_axi_rdata     => core_rdata,
            m_axi_rresp     => core_rresp,
            m_axi_rready    => core_rready,

            -- Shovel
            shovel_start    => shovel_start,
            shovel_dir      => shovel_dir,
            shovel_len      => shovel_len,
            shovel_addr     => shovel_addr,
            shovel_done     => shovel_done,
            shovel_err      => shovel_err,

            -- Doorbell
            doorbell_valid  => doorbell_valid,
            doorbell_slot   => doorbell_slot,
            doorbell_target => doorbell_target,
            db_rd_en        => db_rd_en,
            db_rd_addr      => db_rd_addr,
            db_rd_data      => db_rd_data,
            db_rd_valid     => db_rd_valid,

            -- xHCI registers
            xhci_crcr       => crcr,
            xhci_dcbaap     => dcbaap,
            xhci_config     => config_reg,
            xhci_erdp       => rt_erdp,

            -- Runtime registers
            xhci_rt_iman    => rt_iman,
            xhci_rt_imod    => rt_imod,
            xhci_rt_erstsz  => rt_erstsz,
            xhci_rt_erstba  => rt_erstba,

            -- Port registers
            xhci_portsc     => portsc_reg,
            xhci_portpmsc   => portpmsc_reg,
            xhci_portli     => portli_reg,

            -- MFINDEX
            xhci_mfindex    => mfindex_reg,

            -- PHY
            phy_tx_sym      => upp_phy_tx_sym,
            phy_tx_valid    => upp_phy_tx_valid,
            phy_tx_ready    => upp_phy_tx_ready,
            phy_rx_sym      => upp_phy_rx_sym,
            phy_rx_valid    => upp_phy_rx_valid,
            phy_rx_ready    => upp_phy_rx_ready,
            phy_status      => "00000" & link_glue_phy_status,
            phy_control     => phy_control,

            -- Link timers
            link_timer_val  => link_timer_val,
            link_timer_sel  => link_timer_sel,
            link_timer_start=> link_timer_start,

            -- LFPS
            lfps_out        => lfps_core_out,
            lfps_in         => lfps_core_in,
            lfps_rx_detect  => lfps_rx_detect,

            -- LTSSM state
            ltssm_state_out => ltssm_state_out,
            ltssm_state_in  => ltssm_state_in,
            ltssm_state_wr  => ltssm_state_wr,

            -- Link credits
            credits_out     => credits_core_out,
            credits_in      => credits_core_in,

            -- TS
            ts_out          => ts_core_out,
            ts_in           => ts_core_in,

            -- SKP
            skp_tx_req      => skp_tx_req,
            skp_tx_done     => skp_tx_done,

            -- Link commands
            lcmd_out        => lcmd_core_out,
            lcmd_in         => lcmd_core_in,

            -- Header packets
            hpkt_out        => hpkt_core_out,
            hpkt_in         => hpkt_core_in,

            -- DMEM DMA
            dmem_dma_trigger => ddma_trigger,
            dmem_dma_ready   => ddma_ready,
            dmem_dma_addr    => ddma_addr,
            dmem_dma_dwords  => ddma_dwords,
            dmem_dma_done    => ddma_done,
            dmem_dma_error   => ddma_error,
            dmem_dma_base    => ddma_base,

            -- External DMEM read port (for DMEM DMA engine)
            dmem_ext_rd_addr => ddma_rd_addr,
            dmem_ext_rd_data => ddma_rd_data,

            -- Interrupt
            int_post        => int_post_i
        );

    ---------------------------------------------------------------------------
    -- DMA Arbiter: 1 read (TRB) + 2 writes (event, DMEM DMA)
    ---------------------------------------------------------------------------
    arb_rd_req_a(0)  <= trb_rd_req_s;
    trb_rd_resp_s    <= arb_rd_resp_a(0);

    arb_wr_req_a(0)  <= evt_wr_req_s;
    arb_wr_req_a(1)  <= ddma_wr_req_s;
    arb_wr_data_a(0) <= evt_wr_data_s;
    arb_wr_data_a(1) <= ddma_wr_data_s;
    evt_wr_resp_s    <= arb_wr_resp_a(0);
    ddma_wr_resp_s   <= arb_wr_resp_a(1);

    dma_arb : entity work.dma_arbiter
        generic map (
            G_NUM_RD_CH   => 1,
            G_NUM_WR_CH   => 2,
            G_ROUND_ROBIN => false
        )
        port map (
            clk           => clk,
            rst           => rst,
            rd_req        => arb_rd_req_a,
            rd_resp       => arb_rd_resp_a,
            rd_data_ready(0) => trb_rd_data_rdy_s,
            wr_req        => arb_wr_req_a,
            wr_data       => arb_wr_data_a,
            wr_resp       => arb_wr_resp_a,
            m_axi_out     => arb_axi_out,
            m_axi_in      => arb_axi_in,
            axi_error     => open
        );

    -- UPP DMA: direct record passthrough
    m_axi_out  <= arb_axi_out;
    arb_axi_in <= m_axi_in;

    ---------------------------------------------------------------------------
    -- DMEM DMA Engine
    ---------------------------------------------------------------------------
    dmem_dma : entity work.usb_dmem_dma
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => ddma_trigger,
            trigger_ready   => ddma_ready,
            trigger_addr    => ddma_addr,
            trigger_dwords  => ddma_dwords,
            done            => ddma_done,
            done_error      => ddma_error,
            dmem_rd_addr    => ddma_rd_addr,
            dmem_rd_data    => ddma_rd_data,
            dmem_base       => ddma_base,
            dma_wr_req      => ddma_wr_req_s,
            dma_wr_data     => ddma_wr_data_s,
            dma_wr_resp     => ddma_wr_resp_s
        );

    ---------------------------------------------------------------------------
    -- DMA Shovel Engine (existing, with its own AXI master)
    ---------------------------------------------------------------------------
    dma_engine : entity work.usb_dma_engine
        port map (
            clk              => clk,
            rst              => rst,
            dma_start        => shovel_start_gated,
            dma_addr         => shovel_addr,
            dma_len          => shovel_len,
            ep_direction     => shovel_dir,
            dma_done         => shovel_done,
            dma_err          => shovel_err,
            m_axi_awvalid    => dma_axi_awvalid,
            m_axi_awaddr     => dma_axi_awaddr,
            m_axi_awlen      => dma_axi_awlen,
            m_axi_awsize     => dma_axi_awsize,
            m_axi_awburst    => dma_axi_awburst,
            m_axi_awready    => dma_axi_awready,
            m_axi_wvalid     => dma_axi_wvalid,
            m_axi_wdata      => dma_axi_wdata,
            m_axi_wstrb      => dma_axi_wstrb,
            m_axi_wlast      => dma_axi_wlast,
            m_axi_wready     => dma_axi_wready,
            m_axi_bvalid     => dma_axi_bvalid,
            m_axi_bresp      => dma_axi_bresp,
            m_axi_bready     => dma_axi_bready,
            m_axi_arvalid    => dma_axi_arvalid,
            m_axi_araddr     => dma_axi_araddr,
            m_axi_arlen      => dma_axi_arlen,
            m_axi_arsize     => dma_axi_arsize,
            m_axi_arburst    => dma_axi_arburst,
            m_axi_arready    => dma_axi_arready,
            m_axi_rvalid     => dma_axi_rvalid,
            m_axi_rdata      => dma_axi_rdata,
            m_axi_rlast      => dma_axi_rlast,
            m_axi_rresp      => dma_axi_rresp,
            m_axi_rready     => dma_axi_rready,
            usb_fifo_rd_en   => usb_fifo_rd_en,
            usb_fifo_rd_data => usb_fifo_rd_data,
            usb_fifo_rd_empty=> usb_fifo_rd_empty,
            usb_fifo_wr_en   => usb_fifo_wr_en,
            usb_fifo_wr_data => usb_fifo_wr_data,
            usb_fifo_wr_full => usb_fifo_wr_full
        );

    -- Shovel DMA: flat → record (32→64 address zero-extend)
    dma_axi_out.awid    <= (others => '0');
    dma_axi_out.awaddr  <= x"00000000" & dma_axi_awaddr;
    dma_axi_out.awlen   <= dma_axi_awlen;
    dma_axi_out.awsize  <= dma_axi_awsize;
    dma_axi_out.awburst <= dma_axi_awburst;
    dma_axi_out.awlock  <= '0';
    dma_axi_out.awcache <= "0011";
    dma_axi_out.awprot  <= "000";
    dma_axi_out.awqos   <= "0000";
    dma_axi_out.awvalid <= dma_axi_awvalid;
    dma_axi_out.wdata   <= dma_axi_wdata;
    dma_axi_out.wstrb   <= dma_axi_wstrb;
    dma_axi_out.wlast   <= dma_axi_wlast;
    dma_axi_out.wvalid  <= dma_axi_wvalid;
    dma_axi_out.bready  <= dma_axi_bready;
    dma_axi_out.arid    <= (others => '0');
    dma_axi_out.araddr  <= x"00000000" & dma_axi_araddr;
    dma_axi_out.arlen   <= dma_axi_arlen;
    dma_axi_out.arsize  <= dma_axi_arsize;
    dma_axi_out.arburst <= dma_axi_arburst;
    dma_axi_out.arlock  <= '0';
    dma_axi_out.arcache <= "0011";
    dma_axi_out.arprot  <= "000";
    dma_axi_out.arqos   <= "0000";
    dma_axi_out.arvalid <= dma_axi_arvalid;
    dma_axi_out.rready  <= dma_axi_rready;

    -- Shovel DMA: record → flat (reverse path)
    dma_axi_awready <= dma_axi_in.awready;
    dma_axi_wready  <= dma_axi_in.wready;
    dma_axi_bvalid  <= dma_axi_in.bvalid;
    dma_axi_bresp   <= dma_axi_in.bresp;
    dma_axi_arready <= dma_axi_in.arready;
    dma_axi_rvalid  <= dma_axi_in.rvalid;
    dma_axi_rdata   <= dma_axi_in.rdata;
    dma_axi_rresp   <= dma_axi_in.rresp;
    dma_axi_rlast   <= dma_axi_in.rlast;

    ---------------------------------------------------------------------------
    -- USB 3.0 Link Layer
    ---------------------------------------------------------------------------
    link_glue : entity work.usb_ss_link_layer
        port map (
            clk              => clk,
            rst              => rst,
            upp_tx_sym       => upp_phy_tx_sym,
            upp_tx_valid     => upp_phy_tx_valid,
            upp_tx_ready     => upp_phy_tx_ready,
            upp_rx_sym       => upp_phy_rx_sym,
            upp_rx_valid     => upp_phy_rx_valid,
            upp_rx_ready     => upp_phy_rx_ready,
            lfps_rx_type     => lfps_rx_type,
            credits_from_core => credits_core_out,
            credits_to_core   => credits_core_in,
            ts_from_core     => ts_core_out,
            ts_to_core       => ts_core_in,
            skp_tx_req       => skp_tx_req,
            skp_tx_done      => skp_tx_done,
            lcmd_from_core   => lcmd_core_out,
            lcmd_to_core     => lcmd_core_in,
            hpkt_from_core   => hpkt_core_out,
            hpkt_to_core     => hpkt_core_in,
            dpkt_from_core   => DPKT_CORE_OUT_INIT,
            dpkt_to_core     => open,
            phy_rx_detect    => phy_status(0),
            phy_rx_elec_idle => phy_status(1),
            phy_link_up      => phy_status(2),
            phy_status_out   => link_glue_phy_status,
            phy_tx_sym       => link_phy_tx_sym,
            phy_tx_valid     => link_phy_tx_valid,
            phy_tx_ready     => link_phy_tx_ready,
            phy_rx_sym       => link_phy_rx_sym,
            phy_rx_valid     => link_phy_rx_valid,
            phy_rx_ready     => link_phy_rx_ready
        );

    ---------------------------------------------------------------------------
    -- USB 3.0 SuperSpeed PHY Adapter
    ---------------------------------------------------------------------------
    ss_phy : entity work.usb_ss_phy
        port map (
            clk              => clk,
            rst              => rst,
            pipe_tx_data     => pipe_tx_data,
            pipe_tx_datak    => pipe_tx_datak,
            pipe_tx_valid    => pipe_tx_valid,
            pipe_tx_ready    => pipe_tx_ready,
            pipe_rx_data     => pipe_rx_data,
            pipe_rx_datak    => pipe_rx_datak,
            pipe_rx_valid    => pipe_rx_valid,
            pipe_rx_status   => pipe_rx_status,
            pipe_phy_status  => pipe_phy_status,
            pipe_power_down  => pipe_power_down,
            pipe_tx_elec_idle=> pipe_tx_elec_idle,
            lfps_tx_req      => lfps_core_out.tx_req,
            lfps_tx_pattern  => lfps_core_out.tx_type,
            lfps_tx_done     => lfps_tx_done,
            lfps_rx_detect   => lfps_rx_detect,
            lfps_rx_pattern  => lfps_rx_type,
            mc_tx_sym        => link_phy_tx_sym,
            mc_tx_valid      => link_phy_tx_valid,
            mc_tx_ready      => link_phy_tx_ready,
            mc_rx_sym        => link_phy_rx_sym,
            mc_rx_valid      => link_phy_rx_valid,
            mc_rx_ready      => link_phy_rx_ready,
            phy_rx_detect    => phy_status(0),
            phy_rx_elec_idle => phy_status(1),
            phy_link_up      => phy_status(2),
            scramble_enable  => phy_control(0),
            scramble_reset   => phy_control(1),
            rxdet_start      => phy_control(2),
            power_down_req   => phy_control(4 downto 3),
            tx_sym_count     => open,
            rx_sym_count     => open
        );

    ---------------------------------------------------------------------------
    -- MSI-X Interrupt Engine (1 vector)
    ---------------------------------------------------------------------------
    msix_irq_req(0) <= interrupt_req_i;

    msi_engine : entity work.msix_engine
        generic map (
            NUM_VECTORS => 1
        )
        port map (
            clk            => clk,
            rst            => rst,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            tbl_addr       => msix_tbl_addr,
            tbl_wr_en      => msix_tbl_wr_en,
            tbl_wr_data    => msix_tbl_wr_data,
            tbl_rd_data    => msix_tbl_rd_data,
            pba_rd_data    => msix_pba_rd_data,
            irq_req        => msix_irq_req,
            irq_ack        => open,
            m_axi_out      => msi_axi_out,
            m_axi_in       => msi_axi_in
        );

end architecture rtl;

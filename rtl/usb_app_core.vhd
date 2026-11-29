-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_app_core.vhd
-- Standard: VHDL-2008
-- USB Application Policy Processor Core
-- RV32I + CUSTOM-0..3 extensions, elaboration-time IMEM/DMEM
-- Pattern: app_core.vhd (AHCI)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_app_isa_pkg.all;
use work.rv32i_base_pkg.all;
use work.usb_app_dmem_pkg.all;
use work.usb_app_ucode_pkg.all;
use work.usb_ss_pkg.all;
use work.safe_numeric_pkg.all;

entity usb_app_core is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;
        run             : in  std_logic;
        halted          : out std_logic;

        -- Debug
        dbg_pc          : out std_logic_vector(31 downto 0);
        dbg_instr       : out std_logic_vector(31 downto 0);
        -- Context RAM read
        ctx_rd_en       : out std_logic;
        ctx_rd_addr     : out std_logic_vector(12 downto 0);
        ctx_rd_valid    : in  std_logic;
        ctx_rd_data     : in  std_logic_vector(127 downto 0);

        -- Context RAM write
        ctx_wr_en       : out std_logic;
        ctx_wr_addr     : out std_logic_vector(12 downto 0);
        ctx_wr_data     : out std_logic_vector(127 downto 0);

        -- AXI4 master (TRB fetch / event write), 128-bit data
        m_axi_awvalid   : out std_logic;
        m_axi_awaddr    : out std_logic_vector(31 downto 0);
        m_axi_awready   : in  std_logic;
        m_axi_wvalid    : out std_logic;
        m_axi_wdata     : out std_logic_vector(127 downto 0);
        m_axi_wready    : in  std_logic;
        m_axi_bvalid    : in  std_logic;
        m_axi_bresp     : in  std_logic_vector(1 downto 0);
        m_axi_bready    : out std_logic;
        m_axi_arvalid   : out std_logic;
        m_axi_araddr    : out std_logic_vector(31 downto 0);
        m_axi_arready   : in  std_logic;
        m_axi_rvalid    : in  std_logic;
        m_axi_rdata     : in  std_logic_vector(127 downto 0);
        m_axi_rresp     : in  std_logic_vector(1 downto 0);
        m_axi_rready    : out std_logic;

        -- Hardware shovel (DMA)
        shovel_start    : out std_logic;
        shovel_dir      : out std_logic;
        shovel_len      : out std_logic_vector(15 downto 0);
        shovel_addr     : out std_logic_vector(31 downto 0);
        shovel_done     : in  std_logic;
        shovel_err      : in  std_logic;

        -- Doorbell
        doorbell_valid  : in  std_logic;
        doorbell_slot   : in  std_logic_vector(7 downto 0);
        doorbell_target : in  std_logic_vector(7 downto 0);
        db_rd_en        : out std_logic;
        db_rd_addr      : out std_logic_vector(7 downto 0);
        db_rd_data      : in  std_logic_vector(31 downto 0);
        db_rd_valid     : in  std_logic;

        -- xHCI registers (read-only)
        xhci_crcr       : in  std_logic_vector(63 downto 0);
        xhci_dcbaap     : in  std_logic_vector(63 downto 0);
        xhci_config     : in  std_logic_vector(31 downto 0);
        xhci_erdp       : in  std_logic_vector(63 downto 0);

        -- Runtime registers (read-only from core)
        xhci_rt_iman    : in  std_logic_vector(31 downto 0);
        xhci_rt_imod    : in  std_logic_vector(31 downto 0);
        xhci_rt_erstsz  : in  std_logic_vector(31 downto 0);
        xhci_rt_erstba  : in  std_logic_vector(63 downto 0);

        -- Port registers (read-only from core)
        xhci_portsc     : in  std_logic_vector(31 downto 0);
        xhci_portpmsc   : in  std_logic_vector(31 downto 0);
        xhci_portli     : in  std_logic_vector(31 downto 0);

        -- MFINDEX counter
        xhci_mfindex    : in  std_logic_vector(31 downto 0);

        -- PHY symbol interface
        phy_tx_sym      : out std_logic_vector(8 downto 0);
        phy_tx_valid    : out std_logic;
        phy_tx_ready    : in  std_logic;
        phy_rx_sym      : in  std_logic_vector(8 downto 0);
        phy_rx_valid    : in  std_logic;
        phy_rx_ready    : out std_logic;

        -- PHY status/control
        phy_status      : in  std_logic_vector(7 downto 0);
        phy_control     : out std_logic_vector(7 downto 0);

        -- Link timers
        link_timer_val  : in  std_logic_vector(31 downto 0);
        link_timer_sel  : out std_logic_vector(3 downto 0);
        link_timer_start: out std_logic;

        -- LFPS
        lfps_out        : out lfps_core_out_t;
        lfps_in         : in  lfps_core_in_t;
        lfps_rx_detect  : in  std_logic;

        -- LTSSM state
        ltssm_state_out : out std_logic_vector(4 downto 0);
        ltssm_state_in  : in  std_logic_vector(4 downto 0);
        ltssm_state_wr  : out std_logic;

        -- Link credits
        credits_out     : out credits_core_out_t;
        credits_in      : in  credits_core_in_t;

        -- TS ordered sets
        ts_out          : out ts_core_out_t;
        ts_in           : in  ts_core_in_t;

        -- SKP
        skp_tx_req      : out std_logic;
        skp_tx_done     : in  std_logic;

        -- Link commands
        lcmd_out        : out lcmd_core_out_t;
        lcmd_in         : in  lcmd_core_in_t;

        -- Header packets
        hpkt_out        : out hpkt_core_out_t;
        hpkt_in         : in  hpkt_core_in_t;

        -- DMEM DMA (to host)
        dmem_dma_trigger : out std_logic;
        dmem_dma_ready   : in  std_logic;
        dmem_dma_addr    : out std_logic_vector(63 downto 0);
        dmem_dma_dwords  : out std_logic_vector(4 downto 0);
        dmem_dma_done    : in  std_logic;
        dmem_dma_error   : in  std_logic;
        dmem_dma_base    : out std_logic_vector(11 downto 0);

        -- External DMEM read port (for DMA engine, 128-bit)
        dmem_ext_rd_addr : in  std_logic_vector(11 downto 0);
        dmem_ext_rd_data : out std_logic_vector(127 downto 0);

        -- Interrupt output
        int_post        : out std_logic
    );
end entity usb_app_core;

architecture rtl of usb_app_core is

    ---------------------------------------------------------------------------
    -- Constants
    ---------------------------------------------------------------------------
    constant IMEM_SIZE  : positive := USB_UCODE_SIZE;
    constant DMEM_SIZE  : positive := USB_DMEM_SIZE_WORDS;
    constant IMEM_ABITS : natural := 13;  -- clog2(4096) + 1 for byte-to-word addressing
    constant DMEM_ABITS : natural := 12;  -- log2(4096)

    ---------------------------------------------------------------------------
    -- FSM
    ---------------------------------------------------------------------------
    type state_t is (
        S_IDLE,
        S_FETCH,
        S_FETCH_WAIT,
        S_DECODE,
        S_EXECUTE,
        S_MEMORY,
        S_MEM_ACCESS,
        S_WRITEBACK,
        S_WAIT_EVT,
        S_WAIT_AXI_RD,
        S_WAIT_AXI_WR,
        S_WAIT_CTX,
        S_WAIT_SHOVEL,
        S_WAIT_DMEM_DMA,
        S_CSR_WAIT,
        S_CSR_READ,
        S_WAIT_PHY_RX,
        S_HALT
    );
    signal state : state_t := S_IDLE;

    ---------------------------------------------------------------------------
    -- Memories (elaboration-time initialization)
    ---------------------------------------------------------------------------
    signal imem : usb_ucode_t := init_usb_ucode;

    -- DMEM split into 4 banks for dual-port BRAM inference.
    -- Bank N holds words N, N+4, N+8, ... (stride-4 interleaving).
    -- External 128-bit read: all 4 banks at same row.
    -- Internal 32-bit access: select bank by addr[1:0], row by addr[11:2].
    constant DMEM_BANK_DEPTH : positive := USB_DMEM_SIZE_WORDS / 4;
    type dmem_bank_t is array (0 to DMEM_BANK_DEPTH-1) of std_logic_vector(31 downto 0);

    function init_dmem_bank(bank_idx : natural) return dmem_bank_t is
        constant full : usb_dmem_t := init_usb_dmem;
        variable b : dmem_bank_t;
    begin
        for i in 0 to DMEM_BANK_DEPTH-1 loop
            b(i) := full(4*i + bank_idx);
        end loop;
        return b;
    end function;

    -- Dual-copy banks for BRAM inference: each bank has two copies,
    -- one for external (DMA) reads + writes, one for internal reads + writes.
    -- This avoids 3-port (2 read + 1 write) patterns that synthesize to FFs.
    signal dmem_bank0_a : dmem_bank_t := init_dmem_bank(0);  -- ext read + write
    signal dmem_bank0_b : dmem_bank_t := init_dmem_bank(0);  -- int read + write
    signal dmem_bank1_a : dmem_bank_t := init_dmem_bank(1);
    signal dmem_bank1_b : dmem_bank_t := init_dmem_bank(1);
    signal dmem_bank2_a : dmem_bank_t := init_dmem_bank(2);
    signal dmem_bank2_b : dmem_bank_t := init_dmem_bank(2);
    signal dmem_bank3_a : dmem_bank_t := init_dmem_bank(3);
    signal dmem_bank3_b : dmem_bank_t := init_dmem_bank(3);

    -- DMEM external (DMA) read outputs per bank
    signal dmem_ext_rd_0, dmem_ext_rd_1 : std_logic_vector(31 downto 0) := (others => '0');
    signal dmem_ext_rd_2, dmem_ext_rd_3 : std_logic_vector(31 downto 0) := (others => '0');

    -- DMEM internal read outputs per bank
    signal dmem_int_rd_0, dmem_int_rd_1 : std_logic_vector(31 downto 0) := (others => '0');
    signal dmem_int_rd_2, dmem_int_rd_3 : std_logic_vector(31 downto 0) := (others => '0');

    -- DMEM write interface (driven by FSM, consumed by bank processes)
    signal dmem_wr_en   : std_logic := '0';
    signal dmem_wr_row  : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal dmem_wr_bank : unsigned(1 downto 0) := "00";
    signal dmem_wr_data : std_logic_vector(31 downto 0) := (others => '0');

    -- DMEM address computation
    signal dmem_ext_row : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal dmem_int_row : natural range 0 to DMEM_BANK_DEPTH-1 := 0;

    -- DMEM read results
    signal dmem_rd_word : std_logic_vector(31 downto 0) := (others => '0');
    signal imem_rd_data : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Program Counter
    ---------------------------------------------------------------------------
    signal pc       : unsigned(31 downto 0) := (others => '0');
    signal pc_next  : unsigned(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Instruction Register
    ---------------------------------------------------------------------------
    signal instr         : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Register File (32 x 32-bit, x0 = 0)
    ---------------------------------------------------------------------------
    type gpr_array_t is array (0 to 31) of std_logic_vector(31 downto 0);
    signal gprs : gpr_array_t := (others => (others => '0'));

    ---------------------------------------------------------------------------
    -- CSR File (64 x 32-bit)
    ---------------------------------------------------------------------------
    type csr_array_t is array (0 to 63) of std_logic_vector(31 downto 0);
    signal csrs_r : csr_array_t := (others => (others => '0'));

    -- Registered CSR read (avoids 6-level mux tree on ECP5)
    signal csr_rd_addr : natural range 0 to 63 := 0;
    signal csr_rd_data : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Instruction Decode
    ---------------------------------------------------------------------------
    signal opcode   : std_logic_vector(6 downto 0) := (others => '0');
    signal rd_addr  : unsigned(4 downto 0) := (others => '0');
    signal rs1_addr : unsigned(4 downto 0) := (others => '0');
    signal rs2_addr : unsigned(4 downto 0) := (others => '0');
    signal funct3   : std_logic_vector(2 downto 0) := (others => '0');
    signal funct7   : std_logic_vector(6 downto 0) := (others => '0');
    signal rs1_data : std_logic_vector(31 downto 0) := (others => '0');
    signal rs2_data : std_logic_vector(31 downto 0) := (others => '0');
    signal imm_i    : signed(31 downto 0) := (others => '0');
    signal imm_s    : signed(31 downto 0) := (others => '0');
    signal imm_b    : signed(31 downto 0) := (others => '0');
    signal imm_u    : signed(31 downto 0) := (others => '0');
    signal imm_j    : signed(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- ALU
    ---------------------------------------------------------------------------
    signal alu_a      : signed(32 downto 0) := (others => '0');
    signal alu_b      : signed(32 downto 0) := (others => '0');
    -- alu_result moved to process variable (signal assignment is deferred,
    -- breaks wb_data <= alu_result in the same clock edge)
    signal alu_lt     : std_logic := '0';
    signal alu_ltu    : std_logic := '0';
    signal alu_eq     : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Memory
    ---------------------------------------------------------------------------
    signal mem_addr   : unsigned(31 downto 0) := (others => '0');
    signal mem_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal mem_we     : std_logic := '0';
    signal mem_funct3 : std_logic_vector(2 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Writeback
    ---------------------------------------------------------------------------
    signal wb_data : std_logic_vector(31 downto 0) := (others => '0');
    signal wb_en   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Special registers
    ---------------------------------------------------------------------------
    signal trb_reg     : std_logic_vector(127 downto 0) := (others => '0');
    signal ctx_scratch : std_logic_vector(127 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Event ring
    ---------------------------------------------------------------------------
    signal evt_ring_base  : std_logic_vector(63 downto 0) := (others => '0');
    signal evt_ring_size  : unsigned(15 downto 0) := (others => '0');
    signal evt_ring_ptr   : std_logic_vector(63 downto 0) := (others => '0');
    signal evt_ring_cycle : std_logic := '0';
    signal event_trb_reg  : std_logic_vector(127 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Sticky event flags (for WAIT_EVT)
    ---------------------------------------------------------------------------
    signal evt_doorbell       : std_logic := '0';
    signal evt_phy_rx_valid   : std_logic := '0';
    signal evt_lfps_rx_detect : std_logic := '0';
    signal evt_hpkt_rx_pend   : std_logic := '0';
    signal evt_link_error     : std_logic := '0';
    signal evt_timer_expired  : std_logic := '0';
    signal evt_link_state_chg : std_logic := '0';
    signal evt_credit_avail   : std_logic := '0';
    signal evt_dma_done       : std_logic := '0';
    signal evt_tx_done        : std_logic := '0';
    signal evt_port_reset     : std_logic := '0';
    signal evt_wake_detect    : std_logic := '0';
    signal event_bitmap       : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- AXI state
    ---------------------------------------------------------------------------
    signal axi_arvalid_r : std_logic := '0';
    signal axi_araddr_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_awvalid_r : std_logic := '0';
    signal axi_awaddr_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal axi_wvalid_r  : std_logic := '0';
    signal axi_bready_r  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Context RAM
    ---------------------------------------------------------------------------
    signal ctx_rd_en_r   : std_logic := '0';
    signal ctx_rd_addr_r : std_logic_vector(12 downto 0) := (others => '0');
    signal ctx_wr_en_r   : std_logic := '0';
    signal ctx_wr_addr_r : std_logic_vector(12 downto 0) := (others => '0');
    signal ctx_wr_data_r : std_logic_vector(127 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Shovel
    ---------------------------------------------------------------------------
    signal shovel_start_r : std_logic := '0';
    signal shovel_dir_r   : std_logic := '0';
    signal shovel_len_r   : std_logic_vector(15 downto 0) := (others => '0');
    signal shovel_addr_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal dma_done_latched : std_logic := '0';
    signal error_reg      : std_logic := '0';

    ---------------------------------------------------------------------------
    -- PHY/link registers
    ---------------------------------------------------------------------------
    signal phy_tx_sym_r        : std_logic_vector(8 downto 0) := (others => '0');
    signal phy_tx_valid_r      : std_logic := '0';
    signal phy_rx_ready_r      : std_logic := '0';
    signal phy_control_r       : std_logic_vector(7 downto 0) := (others => '0');

    signal lfps_tx_req_r       : std_logic := '0';
    signal lfps_tx_type_r      : std_logic_vector(2 downto 0) := (others => '0');

    signal ltssm_state_r       : std_logic_vector(4 downto 0) := (others => '0');
    signal ltssm_state_wr_r    : std_logic := '0';
    signal ltssm_state_prev    : std_logic_vector(4 downto 0) := (others => '0');

    signal hp_credits_r        : std_logic_vector(3 downto 0) := "0100";
    signal dp_credits_r        : std_logic_vector(3 downto 0) := "0100";
    signal credits_wr_r        : std_logic := '0';
    signal credits_sel_r       : std_logic := '0';

    signal ts_tx_req_r         : std_logic := '0';
    signal ts_tx_type_r        : std_logic := '0';
    signal ts_tx_tctl_r        : std_logic_vector(7 downto 0) := (others => '0');
    signal ts_rx_clear_r       : std_logic := '0';

    signal skp_tx_req_r        : std_logic := '0';

    signal lcmd_tx_req_r       : std_logic := '0';
    signal lcmd_tx_type_r      : std_logic_vector(1 downto 0) := (others => '0');
    signal lcmd_tx_param_r     : std_logic_vector(7 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Header packet
    ---------------------------------------------------------------------------
    signal hpkt_tx_valid_r     : std_logic := '0';
    signal hpkt_tx_data_r      : std_logic_vector(95 downto 0) := (others => '0');
    signal hpkt_tx_word_idx    : unsigned(1 downto 0) := "00";
    signal hpkt_rx_ready_r     : std_logic := '0';
    signal hpkt_rx_latched     : std_logic_vector(95 downto 0) := (others => '0');
    signal hpkt_rx_pending     : std_logic := '0';
    signal hpkt_rx_crc_ok_lat  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Doorbell
    ---------------------------------------------------------------------------
    signal doorbell_pending    : std_logic := '0';
    signal doorbell_slot_lat   : std_logic_vector(7 downto 0) := (others => '0');
    signal doorbell_target_lat : std_logic_vector(7 downto 0) := (others => '0');
    signal db_rd_en_r          : std_logic := '0';
    signal db_rd_addr_r        : std_logic_vector(7 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- DMEM DMA
    ---------------------------------------------------------------------------
    signal dmem_dma_trigger_r  : std_logic := '0';
    signal dmem_dma_addr_r     : std_logic_vector(63 downto 0) := (others => '0');
    signal dmem_dma_dwords_r   : std_logic_vector(4 downto 0) := (others => '0');
    signal dmem_dma_base_r     : std_logic_vector(11 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Interrupt
    ---------------------------------------------------------------------------
    signal int_post_r          : std_logic := '0';
    signal int_enable          : std_logic := '0';
    signal int_status          : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Watchdog
    ---------------------------------------------------------------------------
    signal watchdog_ctr        : unsigned(23 downto 0) := (others => '0');
    signal cycle_counter       : unsigned(63 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- CSR address helper
    ---------------------------------------------------------------------------
    signal csr_addr_v : natural range 0 to 63 := 0;

    ---------------------------------------------------------------------------
    -- Link timer
    ---------------------------------------------------------------------------
    signal link_timer_sel_r    : std_logic_vector(3 downto 0) := (others => '0');
    signal link_timer_start_r  : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- CSR registered read (single pipeline stage → registered mux)
    ---------------------------------------------------------------------------
    p_csr_rd : process(clk)
    begin
        if rising_edge(clk) then
            csr_rd_data <= csrs_r(csr_rd_addr);
        end if;
    end process p_csr_rd;

    ---------------------------------------------------------------------------
    -- Port assignments
    ---------------------------------------------------------------------------
    dbg_pc           <= std_logic_vector(pc);
    dbg_instr        <= instr;

    halted           <= '1' when state = S_HALT or state = S_IDLE else '0';

    -- AXI
    m_axi_arvalid    <= axi_arvalid_r;
    m_axi_araddr     <= axi_araddr_r;
    m_axi_rready     <= '1' when state = S_WAIT_AXI_RD else '0';
    m_axi_awvalid    <= axi_awvalid_r;
    m_axi_awaddr     <= axi_awaddr_r;
    m_axi_wvalid     <= axi_wvalid_r;
    m_axi_wdata      <= event_trb_reg;
    m_axi_bready     <= axi_bready_r;

    -- Context RAM
    ctx_rd_en        <= ctx_rd_en_r;
    ctx_rd_addr      <= ctx_rd_addr_r;
    ctx_wr_en        <= ctx_wr_en_r;
    ctx_wr_addr      <= ctx_wr_addr_r;
    ctx_wr_data      <= ctx_wr_data_r;

    -- Shovel
    shovel_start     <= shovel_start_r;
    shovel_dir       <= shovel_dir_r;
    shovel_len       <= shovel_len_r;
    shovel_addr      <= shovel_addr_r;

    -- PHY
    phy_tx_sym       <= phy_tx_sym_r;
    phy_tx_valid     <= phy_tx_valid_r;
    phy_rx_ready     <= phy_rx_ready_r;
    phy_control      <= phy_control_r;

    -- Link timer
    link_timer_sel   <= link_timer_sel_r;
    link_timer_start <= link_timer_start_r;

    -- LFPS
    lfps_out.tx_req  <= lfps_tx_req_r;
    lfps_out.tx_type <= lfps_tx_type_r;

    -- LTSSM
    ltssm_state_out  <= ltssm_state_r;
    ltssm_state_wr   <= ltssm_state_wr_r;

    -- Credits
    credits_out.hp   <= hp_credits_r;
    credits_out.dp   <= dp_credits_r;
    credits_out.wr   <= credits_wr_r;
    credits_out.sel  <= credits_sel_r;

    -- TS
    ts_out.tx_req          <= ts_tx_req_r;
    ts_out.tx_type         <= ts_tx_type_r;
    ts_out.tx_training_ctl <= ts_tx_tctl_r;
    ts_out.rx_clear        <= ts_rx_clear_r;

    -- SKP
    skp_tx_req       <= skp_tx_req_r;

    -- LCMD
    lcmd_out.req     <= lcmd_tx_req_r;
    lcmd_out.typ     <= lcmd_tx_type_r;
    lcmd_out.param   <= lcmd_tx_param_r;

    -- Header packet
    hpkt_out.tx_valid <= hpkt_tx_valid_r;
    hpkt_out.tx_data  <= hpkt_tx_data_r;
    hpkt_out.rx_ready <= hpkt_rx_ready_r;

    -- Doorbell
    db_rd_en         <= db_rd_en_r;
    db_rd_addr       <= db_rd_addr_r;

    -- DMEM DMA
    dmem_dma_trigger <= dmem_dma_trigger_r;
    dmem_dma_addr    <= dmem_dma_addr_r;
    dmem_dma_dwords  <= dmem_dma_dwords_r;
    dmem_dma_base    <= dmem_dma_base_r;

    -- Interrupt
    int_post         <= int_post_r;

    ---------------------------------------------------------------------------
    -- DMEM address computation
    ---------------------------------------------------------------------------
    -- External: dmem_ext_rd_addr is a 4-aligned word address -> row = addr[11:2]
    dmem_ext_row <= safe_to_int(dmem_ext_rd_addr(11 downto 2));
    -- Internal: use write address during writes, else read address
    dmem_int_row <= dmem_wr_row when dmem_wr_en = '1'
                    else safe_to_int(std_logic_vector(mem_addr(13 downto 4)));

    ---------------------------------------------------------------------------
    -- DMEM dual-copy banks for DP16KD BRAM inference.
    -- Each bank has two copies: _a (ext read + write), _b (int read + write).
    -- Both copies receive the same writes, so they stay coherent.
    -- Each process has exactly 1 read + 1 write → maps to single DP16KD.
    ---------------------------------------------------------------------------
    p_dmem_bank0_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_0 <= dmem_bank0_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "00" then
                dmem_bank0_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank0_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_0 <= dmem_bank0_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "00" then
                dmem_bank0_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank1_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_1 <= dmem_bank1_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "01" then
                dmem_bank1_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank1_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_1 <= dmem_bank1_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "01" then
                dmem_bank1_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank2_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_2 <= dmem_bank2_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "10" then
                dmem_bank2_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank2_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_2 <= dmem_bank2_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "10" then
                dmem_bank2_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank3_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_3 <= dmem_bank3_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "11" then
                dmem_bank3_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank3_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_3 <= dmem_bank3_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "11" then
                dmem_bank3_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    -- 128-bit external read output (all 4 banks concatenated)
    dmem_ext_rd_data <= dmem_ext_rd_3 & dmem_ext_rd_2 &
                        dmem_ext_rd_1 & dmem_ext_rd_0;

    -- 32-bit internal read mux (select bank by latched address)
    dmem_rd_word <= dmem_int_rd_0 when mem_addr(3 downto 2) = "00" else
                    dmem_int_rd_1 when mem_addr(3 downto 2) = "01" else
                    dmem_int_rd_2 when mem_addr(3 downto 2) = "10" else
                    dmem_int_rd_3;

    ---------------------------------------------------------------------------
    -- Instruction memory sync read (unconditional for BRAM inference)
    ---------------------------------------------------------------------------
    p_imem_rd : process(clk)
    begin
        if rising_edge(clk) then
            imem_rd_data <= imem(safe_to_nat(pc(IMEM_ABITS downto 2)));
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Instruction decode (combinational from latched instr)
    ---------------------------------------------------------------------------
    opcode   <= instr(RV_OPCODE_HI downto RV_OPCODE_LO);
    rd_addr  <= unsigned(instr(RV_RD_HI downto RV_RD_LO));
    funct3   <= instr(RV_FUNCT3_HI downto RV_FUNCT3_LO);
    rs1_addr <= unsigned(instr(RV_RS1_HI downto RV_RS1_LO));
    rs2_addr <= unsigned(instr(RV_RS2_HI downto RV_RS2_LO));
    funct7   <= instr(RV_FUNCT7_HI downto RV_FUNCT7_LO);

    rs1_data <= (others => '0') when rs1_addr = 0 else gprs(safe_to_nat(rs1_addr));
    rs2_data <= (others => '0') when rs2_addr = 0 else gprs(safe_to_nat(rs2_addr));

    imm_i <= rv_imm_i(instr);
    imm_s <= rv_imm_s(instr);
    imm_b <= rv_imm_b(instr);
    imm_u <= rv_imm_u(instr);
    imm_j <= rv_imm_j(instr);

    -- CSR address: funct7[0] & rs1[4:0] = 6-bit
    csr_addr_v <= safe_to_nat(unsigned(funct7(0) & instr(RV_RS1_HI downto RV_RS1_LO)));

    ---------------------------------------------------------------------------
    -- Event bitmap assembly (updated continuously in process)
    ---------------------------------------------------------------------------
    event_bitmap <= (31 downto 12 => '0') &
                     evt_wake_detect &    -- bit 11
                     evt_port_reset &     -- bit 10
                     evt_tx_done &        -- bit 9
                     evt_dma_done &       -- bit 8
                     evt_credit_avail &   -- bit 7
                     evt_link_state_chg & -- bit 6
                     evt_timer_expired &  -- bit 5
                     evt_link_error &     -- bit 4
                     evt_hpkt_rx_pend &   -- bit 3
                     evt_lfps_rx_detect & -- bit 2
                     evt_phy_rx_valid &   -- bit 1
                     evt_doorbell;        -- bit 0

    ---------------------------------------------------------------------------
    -- Main process
    ---------------------------------------------------------------------------
    process(clk)
        variable mem_word_addr : unsigned(11 downto 0);
        variable mem_byte_off  : unsigned(1 downto 0);
        variable mem_word      : std_logic_vector(31 downto 0);
        variable shift_amt     : natural;
        variable fext_start    : natural;
        variable fext_len      : natural;
        variable fext_shifted  : unsigned(127 downto 0);
        variable fext_result   : std_logic_vector(31 downto 0);
        variable evt_match     : std_logic_vector(31 downto 0);
        variable alu_result    : std_logic_vector(31 downto 0);

        procedure clear_matched_events(m : std_logic_vector(31 downto 0)) is
        begin
            if m(USB_EVT_DOORBELL) = '1' then evt_doorbell <= '0'; end if;
            if m(USB_EVT_PHY_RX_VALID) = '1' then evt_phy_rx_valid <= '0'; end if;
            if m(USB_EVT_LFPS_RX_DETECT) = '1' then evt_lfps_rx_detect <= '0'; end if;
            if m(USB_EVT_HPKT_RX_PEND) = '1' then evt_hpkt_rx_pend <= '0'; end if;
            if m(USB_EVT_LINK_ERROR) = '1' then evt_link_error <= '0'; end if;
            if m(USB_EVT_TIMER_EXPIRED) = '1' then evt_timer_expired <= '0'; end if;
            if m(USB_EVT_LINK_STATE_CHG) = '1' then evt_link_state_chg <= '0'; end if;
            if m(USB_EVT_CREDIT_AVAIL) = '1' then evt_credit_avail <= '0'; end if;
            if m(USB_EVT_DMA_DONE) = '1' then evt_dma_done <= '0'; end if;
            if m(USB_EVT_TX_DONE) = '1' then evt_tx_done <= '0'; end if;
            if m(USB_EVT_PORT_RESET) = '1' then evt_port_reset <= '0'; end if;
            if m(USB_EVT_WAKE_DETECT) = '1' then evt_wake_detect <= '0'; end if;
        end procedure;
    begin
        if rising_edge(clk) then
            -- Default: clear single-cycle pulses
            phy_tx_valid_r    <= '0';
            phy_rx_ready_r    <= '0';
            lfps_tx_req_r     <= '0';
            ltssm_state_wr_r  <= '0';
            credits_wr_r      <= '0';
            ts_tx_req_r       <= '0';
            ts_rx_clear_r     <= '0';
            skp_tx_req_r      <= '0';
            lcmd_tx_req_r     <= '0';
            dmem_wr_en        <= '0';
            hpkt_tx_valid_r   <= '0';
            hpkt_rx_ready_r   <= '0';
            ctx_rd_en_r       <= '0';
            ctx_wr_en_r       <= '0';
            shovel_start_r    <= '0';
            link_timer_start_r <= '0';
            db_rd_en_r        <= '0';
            int_post_r        <= '0';
            wb_en             <= '0';

            -- Cycle counter (always runs)
            cycle_counter <= cycle_counter + 1;

            -- Watchdog: increment every cycle (reset in S_WRITEBACK/S_IDLE)
            watchdog_ctr <= watchdog_ctr + 1;

            -------------------------------------------------------------------
            -- Sticky event capture (always active)
            -------------------------------------------------------------------
            if doorbell_valid = '1' then
                evt_doorbell       <= '1';
                doorbell_pending   <= '1';
                doorbell_slot_lat  <= doorbell_slot;
                doorbell_target_lat <= doorbell_target;
            end if;

            if phy_rx_valid = '1' then
                evt_phy_rx_valid <= '1';
            end if;

            if lfps_rx_detect = '1' then
                evt_lfps_rx_detect <= '1';
            end if;

            if hpkt_in.rx_valid = '1' and hpkt_rx_pending = '0' then
                hpkt_rx_latched    <= hpkt_in.rx_data;
                hpkt_rx_crc_ok_lat <= hpkt_in.rx_crc_ok;
                hpkt_rx_pending    <= '1';
                evt_hpkt_rx_pend   <= '1';
            end if;

            if shovel_done = '1' and dma_done_latched = '0' then
                evt_dma_done <= '1';
            end if;

            if hpkt_in.tx_done = '1' or lfps_in.tx_done = '1' or
               ts_in.tx_done = '1' or lcmd_in.done = '1' or
               skp_tx_done = '1' then
                evt_tx_done <= '1';
            end if;

            -- Link state change detection
            ltssm_state_prev <= ltssm_state_in;
            if ltssm_state_in /= ltssm_state_prev then
                evt_link_state_chg <= '1';
            end if;

            -- Credit availability (HP > 0)
            if unsigned(credits_in.hp) > 0 then
                evt_credit_avail <= '1';
            end if;

            -------------------------------------------------------------------
            -- CSR auto-update (always active)
            -------------------------------------------------------------------
            csrs_r(USB_CSR_CRCR_LO)        <= xhci_crcr(31 downto 0);
            csrs_r(USB_CSR_CRCR_HI)        <= xhci_crcr(63 downto 32);
            csrs_r(USB_CSR_DCBAAP_LO)      <= xhci_dcbaap(31 downto 0);
            csrs_r(USB_CSR_DCBAAP_HI)      <= xhci_dcbaap(63 downto 32);
            csrs_r(USB_CSR_CONFIG)          <= xhci_config;
            csrs_r(USB_CSR_ERDP_LO)        <= xhci_erdp(31 downto 0);
            csrs_r(USB_CSR_ERDP_HI)        <= xhci_erdp(63 downto 32);
            csrs_r(USB_CSR_DOORBELL_PEND)   <= (0 => doorbell_pending, others => '0');
            csrs_r(USB_CSR_DOORBELL_SLOT)   <= x"000000" & doorbell_slot_lat;
            csrs_r(USB_CSR_DOORBELL_TARGET) <= x"000000" & doorbell_target_lat;
            csrs_r(USB_CSR_EVT_BASE_LO)    <= evt_ring_base(31 downto 0);
            csrs_r(USB_CSR_EVT_BASE_HI)    <= evt_ring_base(63 downto 32);
            csrs_r(USB_CSR_EVT_SIZE)        <= x"0000" & std_logic_vector(evt_ring_size);
            csrs_r(USB_CSR_EVT_PTR_LO)     <= evt_ring_ptr(31 downto 0);
            csrs_r(USB_CSR_EVT_PTR_HI)     <= evt_ring_ptr(63 downto 32);
            csrs_r(USB_CSR_EVT_CYCLE)       <= (0 => evt_ring_cycle, others => '0');
            csrs_r(USB_CSR_INT_EN)          <= (0 => int_enable, others => '0');
            csrs_r(USB_CSR_INT_STATUS)      <= (0 => int_status, others => '0');
            csrs_r(USB_CSR_CTX_SCRATCH0)    <= ctx_scratch(31 downto 0);
            csrs_r(USB_CSR_CTX_SCRATCH1)    <= ctx_scratch(63 downto 32);
            csrs_r(USB_CSR_CTX_SCRATCH2)    <= ctx_scratch(95 downto 64);
            csrs_r(USB_CSR_CTX_SCRATCH3)    <= ctx_scratch(127 downto 96);
            csrs_r(USB_CSR_CYCLE_LO)        <= std_logic_vector(cycle_counter(31 downto 0));
            csrs_r(USB_CSR_CYCLE_HI)        <= std_logic_vector(cycle_counter(63 downto 32));
            csrs_r(USB_CSR_DMA_STATUS)      <= (0 => not shovel_done, 2 => error_reg, others => '0');
            csrs_r(USB_CSR_EVENT_BITMAP)    <= event_bitmap;
            csrs_r(USB_CSR_LINK_STATE)      <= x"000000" & "000" & ltssm_state_in;
            csrs_r(USB_CSR_TRB0)            <= trb_reg(31 downto 0);
            csrs_r(USB_CSR_TRB1)            <= trb_reg(63 downto 32);
            csrs_r(USB_CSR_TRB2)            <= trb_reg(95 downto 64);
            csrs_r(USB_CSR_TRB3)            <= trb_reg(127 downto 96);
            csrs_r(USB_CSR_DMA_ADDR_LO)    <= dmem_dma_addr_r(31 downto 0);
            csrs_r(USB_CSR_DMA_ADDR_HI)    <= dmem_dma_addr_r(63 downto 32);
            csrs_r(USB_CSR_DMEM_DMA_BASE)  <= x"00000" & dmem_dma_base_r;
            csrs_r(USB_CSR_WATCHDOG)        <= x"00" & std_logic_vector(watchdog_ctr);

            -- Runtime register CSRs (wired from xhci_axi_lite_slave)
            csrs_r(USB_CSR_RT_IMAN)        <= xhci_rt_iman;
            csrs_r(USB_CSR_RT_IMOD)        <= xhci_rt_imod;
            csrs_r(USB_CSR_RT_ERSTSZ)      <= xhci_rt_erstsz;
            csrs_r(USB_CSR_RT_ERSTBA_LO)   <= xhci_rt_erstba(31 downto 0);
            csrs_r(USB_CSR_RT_ERSTBA_HI)   <= xhci_rt_erstba(63 downto 32);
            csrs_r(USB_CSR_PORTSC_REG)     <= xhci_portsc;
            csrs_r(USB_CSR_PORTPMSC_REG)   <= xhci_portpmsc;
            csrs_r(USB_CSR_PORTLI_REG)     <= xhci_portli;
            csrs_r(USB_CSR_MFINDEX)        <= xhci_mfindex;

            -------------------------------------------------------------------
            -- DMEM DMA handshake
            -------------------------------------------------------------------
            if dmem_dma_trigger_r = '1' and dmem_dma_ready = '1' then
                dmem_dma_trigger_r <= '0';
            end if;

            -------------------------------------------------------------------
            -- AXI handshakes
            -------------------------------------------------------------------
            if axi_arvalid_r = '1' and m_axi_arready = '1' then
                axi_arvalid_r <= '0';
            end if;
            if axi_awvalid_r = '1' and m_axi_awready = '1' then
                axi_awvalid_r <= '0';
            end if;
            if axi_wvalid_r = '1' and m_axi_wready = '1' then
                axi_wvalid_r <= '0';
            end if;

            -------------------------------------------------------------------
            -- FSM
            -------------------------------------------------------------------
            case state is
                ---------------------------------------------------------------
                when S_IDLE =>
                    pc <= (others => '0');
                    watchdog_ctr <= (others => '0');
                    if run = '1' then
                        state <= S_FETCH;
                    end if;

                ---------------------------------------------------------------
                when S_FETCH =>
                    -- Sync IMEM read fires this cycle (p_imem_rd)
                    state <= S_FETCH_WAIT;

                ---------------------------------------------------------------
                when S_FETCH_WAIT =>
                    -- Sync IMEM data now valid
                    instr <= imem_rd_data;
                    state <= S_DECODE;

                ---------------------------------------------------------------
                when S_DECODE =>
                    -- Immediates are computed combinationally; advance
                    state <= S_EXECUTE;

                ---------------------------------------------------------------
                when S_EXECUTE =>
                    -- Default next PC
                    pc_next <= pc + 4;

                    case opcode is
                        ---------------------------------------------------
                        -- LUI
                        ---------------------------------------------------
                        when RV_OP_LUI =>
                            wb_data <= std_logic_vector(imm_u);
                            wb_en <= '1';
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- AUIPC
                        ---------------------------------------------------
                        when RV_OP_AUIPC =>
                            wb_data <= std_logic_vector(signed(pc) + imm_u);
                            wb_en <= '1';
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- JAL
                        ---------------------------------------------------
                        when RV_OP_JAL =>
                            wb_data <= std_logic_vector(pc + 4);
                            wb_en <= '1';
                            pc_next <= unsigned(signed(pc) + imm_j);
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- JALR
                        ---------------------------------------------------
                        when RV_OP_JALR =>
                            wb_data <= std_logic_vector(pc + 4);
                            wb_en <= '1';
                            pc_next <= unsigned(signed(unsigned(rs1_data)) + imm_i) and not to_unsigned(1, 32);
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- BRANCH
                        ---------------------------------------------------
                        when RV_OP_BRANCH =>
                            -- ALU comparison
                            alu_a <= resize(signed(rs1_data), 33);
                            alu_b <= resize(signed(rs2_data), 33);
                            alu_eq  <= '1' when rs1_data = rs2_data else '0';
                            alu_lt  <= '1' when signed(rs1_data) < signed(rs2_data) else '0';
                            alu_ltu <= '1' when unsigned(rs1_data) < unsigned(rs2_data) else '0';

                            case funct3 is
                                when RV_FUNCT3_BEQ  =>
                                    if rs1_data = rs2_data then
                                        pc_next <= unsigned(signed(pc) + imm_b);
                                    end if;
                                when RV_FUNCT3_BNE  =>
                                    if rs1_data /= rs2_data then
                                        pc_next <= unsigned(signed(pc) + imm_b);
                                    end if;
                                when RV_FUNCT3_BLT  =>
                                    if signed(rs1_data) < signed(rs2_data) then
                                        pc_next <= unsigned(signed(pc) + imm_b);
                                    end if;
                                when RV_FUNCT3_BGE  =>
                                    if signed(rs1_data) >= signed(rs2_data) then
                                        pc_next <= unsigned(signed(pc) + imm_b);
                                    end if;
                                when RV_FUNCT3_BLTU =>
                                    if unsigned(rs1_data) < unsigned(rs2_data) then
                                        pc_next <= unsigned(signed(pc) + imm_b);
                                    end if;
                                when RV_FUNCT3_BGEU =>
                                    if unsigned(rs1_data) >= unsigned(rs2_data) then
                                        pc_next <= unsigned(signed(pc) + imm_b);
                                    end if;
                                when others => null;
                            end case;
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- LOAD
                        ---------------------------------------------------
                        when RV_OP_LOAD =>
                            mem_addr   <= unsigned(signed(unsigned(rs1_data)) + imm_i);
                            mem_we     <= '0';
                            mem_funct3 <= funct3;
                            state <= S_MEMORY;

                        ---------------------------------------------------
                        -- STORE
                        ---------------------------------------------------
                        when RV_OP_STORE =>
                            mem_addr   <= unsigned(signed(unsigned(rs1_data)) + imm_s);
                            mem_wdata  <= rs2_data;
                            mem_we     <= '1';
                            mem_funct3 <= funct3;
                            state <= S_MEMORY;

                        ---------------------------------------------------
                        -- OP-IMM
                        ---------------------------------------------------
                        when RV_OP_OP_IMM =>
                            case funct3 is
                                when RV_FUNCT3_ADD_SUB =>
                                    alu_result := std_logic_vector(signed(rs1_data) + imm_i);
                                when RV_FUNCT3_SLT =>
                                    alu_result := (others => '0');
                                    if signed(rs1_data) < imm_i then
                                        alu_result(0) := '1';
                                    end if;
                                when RV_FUNCT3_SLTU =>
                                    alu_result := (others => '0');
                                    if unsigned(rs1_data) < unsigned(imm_i) then
                                        alu_result(0) := '1';
                                    end if;
                                when RV_FUNCT3_XOR =>
                                    alu_result := rs1_data xor std_logic_vector(imm_i);
                                when RV_FUNCT3_OR =>
                                    alu_result := rs1_data or std_logic_vector(imm_i);
                                when RV_FUNCT3_AND =>
                                    alu_result := rs1_data and std_logic_vector(imm_i);
                                when RV_FUNCT3_SLL =>
                                    shift_amt := safe_to_nat(instr(24 downto 20));
                                    alu_result := std_logic_vector(shift_left(unsigned(rs1_data), shift_amt));
                                when RV_FUNCT3_SRL_SRA =>
                                    shift_amt := safe_to_nat(instr(24 downto 20));
                                    if funct7(5) = '1' then
                                        alu_result := std_logic_vector(shift_right(signed(rs1_data), shift_amt));
                                    else
                                        alu_result := std_logic_vector(shift_right(unsigned(rs1_data), shift_amt));
                                    end if;
                                when others =>
                                    alu_result := (others => '0');
                            end case;
                            wb_data <= alu_result;
                            wb_en <= '1';
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- OP (register-register)
                        ---------------------------------------------------
                        when RV_OP_OP =>
                            case funct3 is
                                when RV_FUNCT3_ADD_SUB =>
                                    if funct7(5) = '1' then
                                        alu_result := std_logic_vector(signed(rs1_data) - signed(rs2_data));
                                    else
                                        alu_result := std_logic_vector(signed(rs1_data) + signed(rs2_data));
                                    end if;
                                when RV_FUNCT3_SLL =>
                                    shift_amt := safe_to_nat(rs2_data(4 downto 0));
                                    alu_result := std_logic_vector(shift_left(unsigned(rs1_data), shift_amt));
                                when RV_FUNCT3_SLT =>
                                    alu_result := (others => '0');
                                    if signed(rs1_data) < signed(rs2_data) then
                                        alu_result(0) := '1';
                                    end if;
                                when RV_FUNCT3_SLTU =>
                                    alu_result := (others => '0');
                                    if unsigned(rs1_data) < unsigned(rs2_data) then
                                        alu_result(0) := '1';
                                    end if;
                                when RV_FUNCT3_XOR =>
                                    alu_result := rs1_data xor rs2_data;
                                when RV_FUNCT3_SRL_SRA =>
                                    shift_amt := safe_to_nat(rs2_data(4 downto 0));
                                    if funct7(5) = '1' then
                                        alu_result := std_logic_vector(shift_right(signed(rs1_data), shift_amt));
                                    else
                                        alu_result := std_logic_vector(shift_right(unsigned(rs1_data), shift_amt));
                                    end if;
                                when RV_FUNCT3_OR =>
                                    alu_result := rs1_data or rs2_data;
                                when RV_FUNCT3_AND =>
                                    alu_result := rs1_data and rs2_data;
                                when others =>
                                    alu_result := (others => '0');
                            end case;
                            wb_data <= alu_result;
                            wb_en <= '1';
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- SYSTEM (EBREAK = halt)
                        ---------------------------------------------------
                        when RV_OP_SYSTEM =>
                            state <= S_HALT;

                        ---------------------------------------------------
                        -- MISC_MEM (FENCE = NOP)
                        ---------------------------------------------------
                        when RV_OP_MISC_MEM =>
                            state <= S_WRITEBACK;

                        ---------------------------------------------------
                        -- CUSTOM-0: xHCI ops
                        ---------------------------------------------------
                        when RV_OP_CUSTOM_0 =>
                            if funct7(1) = '1' then
                                -- Extended ops (funct7 = EXT2)
                                case funct3 is
                                    -- FTRB64: fetch TRB via AXI with 64-bit address
                                    when USB_FUNCT3_FTRB =>
                                        axi_arvalid_r <= '1';
                                        axi_araddr_r  <= rs1_data;  -- addr_lo
                                        -- Store addr_hi in CSR for 64-bit support
                                        csrs_r(USB_CSR_DMA_ADDR_HI) <= rs2_data;
                                        state <= S_WAIT_AXI_RD;

                                    -- WAIT_EVT
                                    when USB_FUNCT3_WAIT_EVT =>
                                        evt_match := event_bitmap and rs1_data;
                                        if evt_match /= x"00000000" then
                                            csrs_r(USB_CSR_LAST_EVT_MATCH) <= evt_match;
                                            clear_matched_events(evt_match);
                                            state <= S_WRITEBACK;
                                        else
                                            state <= S_WAIT_EVT;
                                        end if;

                                    -- POST_INT
                                    when USB_FUNCT3_POST_INT =>
                                        int_post_r <= '1';
                                        state <= S_WRITEBACK;

                                    -- DMEM_DMA
                                    when USB_FUNCT3_DMEM_DMA =>
                                        dmem_dma_trigger_r <= '1';
                                        dmem_dma_addr_r    <= csrs_r(USB_CSR_DMA_ADDR_HI) & csrs_r(USB_CSR_DMA_ADDR_LO);
                                        dmem_dma_dwords_r  <= rs1_data(4 downto 0);
                                        state <= S_WAIT_DMEM_DMA;

                                    -- HALT
                                    when USB_FUNCT3_HALT =>
                                        state <= S_HALT;

                                    when others =>
                                        state <= S_WRITEBACK;
                                end case;
                            else
                                -- Base ops
                                case funct3 is
                                    -- FTRB / RTRB (differentiated by funct7)
                                    when USB_FUNCT3_FTRB =>
                                        if funct7 = USB_FUNCT7_EXT1 then
                                            -- RTRB: read TRB word by index
                                            case rs1_addr(1 downto 0) is
                                                when "00" => wb_data <= trb_reg(31 downto 0);
                                                when "01" => wb_data <= trb_reg(63 downto 32);
                                                when "10" => wb_data <= trb_reg(95 downto 64);
                                                when "11" => wb_data <= trb_reg(127 downto 96);
                                                when others => wb_data <= (others => '0');
                                            end case;
                                            wb_en <= '1';
                                            state <= S_WRITEBACK;
                                        else
                                            -- FTRB: fetch TRB via AXI
                                            axi_arvalid_r <= '1';
                                            axi_araddr_r  <= rs1_data;
                                            state <= S_WAIT_AXI_RD;
                                        end if;

                                    -- EEVT: emit event TRB
                                    when USB_FUNCT3_EEVT =>
                                        event_trb_reg <= (others => '0');
                                        event_trb_reg(31 downto 0) <= rs1_data; -- event data low
                                        if rd_addr /= 0 then
                                            event_trb_reg(95 downto 64) <= gprs(safe_to_nat(rd_addr));
                                        end if;
                                        event_trb_reg(96)            <= evt_ring_cycle;
                                        event_trb_reg(111 downto 106) <= rs2_data(5 downto 0); -- completion code
                                        axi_awvalid_r <= '1';
                                        axi_awaddr_r  <= evt_ring_ptr(31 downto 0);
                                        axi_wvalid_r  <= '1';
                                        axi_bready_r  <= '1';
                                        state <= S_WAIT_AXI_WR;

                                    -- FEXT: field extract from TRB
                                    -- start_bit = {funct7[6:5], rs1[4:0]} (7 bits, 0..127)
                                    when USB_FUNCT3_FEXT =>
                                        fext_start := safe_to_nat(funct7(6 downto 5)) * 32
                                                    + safe_to_nat(rs1_addr);
                                        fext_len   := safe_to_nat(rs2_addr) + 1;
                                        -- Shift right, take lower 32 bits, mask to fext_len
                                        fext_shifted := shift_right(unsigned(trb_reg), fext_start);
                                        fext_result  := std_logic_vector(fext_shifted(31 downto 0));
                                        for i in 0 to 31 loop
                                            if i >= fext_len then
                                                fext_result(i) := '0';
                                            end if;
                                        end loop;
                                        wb_data <= fext_result;
                                        wb_en <= '1';
                                        state <= S_WRITEBACK;

                                    -- LCTX / SCTX
                                    when USB_FUNCT3_LCTX =>
                                        if funct7 = USB_FUNCT7_EXT1 then
                                            -- SCTX: store context
                                            ctx_wr_en_r   <= '1';
                                            ctx_wr_addr_r <= std_logic_vector(
                                                resize(unsigned(rs1_data(7 downto 0)) & "00000", 13) +
                                                resize(unsigned(rs2_data(4 downto 0)), 13));
                                            ctx_wr_data_r <= ctx_scratch;
                                            state <= S_WRITEBACK;
                                        else
                                            -- LCTX: load context
                                            ctx_rd_en_r   <= '1';
                                            ctx_rd_addr_r <= std_logic_vector(
                                                resize(unsigned(rs1_data(7 downto 0)) & "00000", 13) +
                                                resize(unsigned(rs2_data(4 downto 0)), 13));
                                            state <= S_WAIT_CTX;
                                        end if;

                                    -- CSRS: read CSR (pipelined via registered mux)
                                    when USB_FUNCT3_CSRS =>
                                        csr_rd_addr <= csr_addr_v;
                                        state <= S_CSR_WAIT;

                                    -- CSRW: write CSR (with side effects)
                                    when USB_FUNCT3_CSRW =>
                                        case csr_addr_v is
                                            when USB_CSR_EVT_BASE_LO =>
                                                evt_ring_base(31 downto 0) <= rs2_data;
                                            when USB_CSR_EVT_BASE_HI =>
                                                evt_ring_base(63 downto 32) <= rs2_data;
                                            when USB_CSR_EVT_SIZE =>
                                                evt_ring_size <= unsigned(rs2_data(15 downto 0));
                                            when USB_CSR_EVT_PTR_LO =>
                                                evt_ring_ptr(31 downto 0) <= rs2_data;
                                            when USB_CSR_EVT_PTR_HI =>
                                                evt_ring_ptr(63 downto 32) <= rs2_data;
                                            when USB_CSR_EVT_CYCLE =>
                                                evt_ring_cycle <= rs2_data(0);
                                            when USB_CSR_INT_EN =>
                                                int_enable <= rs2_data(0);
                                            when USB_CSR_INT_STATUS =>
                                                int_status <= rs2_data(0);
                                            when USB_CSR_DOORBELL_CTRL =>
                                                -- Acknowledge doorbell
                                                if rs2_data(0) = '1' then
                                                    doorbell_pending <= '0';
                                                end if;
                                            when USB_CSR_DMA_CTRL =>
                                                -- Clear DMA status
                                                if rs2_data(0) = '1' then
                                                    dma_done_latched <= '0';
                                                    error_reg <= '0';
                                                end if;
                                            when USB_CSR_DMA_ADDR_LO =>
                                                dmem_dma_addr_r(31 downto 0) <= rs2_data;
                                            when USB_CSR_DMA_ADDR_HI =>
                                                dmem_dma_addr_r(63 downto 32) <= rs2_data;
                                            when USB_CSR_DMEM_DMA_BASE =>
                                                dmem_dma_base_r <= rs2_data(11 downto 0);
                                            when USB_CSR_CTX_SCRATCH0 =>
                                                ctx_scratch(31 downto 0) <= rs2_data;
                                            when USB_CSR_CTX_SCRATCH1 =>
                                                ctx_scratch(63 downto 32) <= rs2_data;
                                            when USB_CSR_CTX_SCRATCH2 =>
                                                ctx_scratch(95 downto 64) <= rs2_data;
                                            when USB_CSR_CTX_SCRATCH3 =>
                                                ctx_scratch(127 downto 96) <= rs2_data;
                                            when others =>
                                                csrs_r(csr_addr_v) <= rs2_data;
                                        end case;
                                        state <= S_WRITEBACK;

                                    -- SHVL_S: shovel start
                                    when USB_FUNCT3_SHVL_S =>
                                        shovel_start_r <= '1';
                                        shovel_addr_r  <= rs1_data;
                                        shovel_len_r   <= rs2_data(15 downto 0);
                                        shovel_dir_r   <= funct7(0);
                                        dma_done_latched <= '0';
                                        error_reg <= '0';
                                        state <= S_WRITEBACK;

                                    -- SHVL_W: shovel wait
                                    when USB_FUNCT3_SHVL_W =>
                                        if shovel_done = '1' then
                                            dma_done_latched <= '1';
                                            if shovel_err = '1' then
                                                error_reg <= '1';
                                            end if;
                                            state <= S_WRITEBACK;
                                        else
                                            state <= S_WAIT_SHOVEL;
                                        end if;

                                    when others =>
                                        state <= S_WRITEBACK;
                                end case;
                            end if;

                        ---------------------------------------------------
                        -- CUSTOM-1: PHY/link
                        ---------------------------------------------------
                        when RV_OP_CUSTOM_1 =>
                            case funct3 is
                                -- TXSYM
                                when LINK_FUNCT3_TXSYM =>
                                    if phy_tx_ready = '1' then
                                        phy_tx_sym_r   <= rs1_data(8 downto 0);
                                        phy_tx_valid_r <= '1';
                                        state <= S_WRITEBACK;
                                    end if;
                                    -- else stay in S_EXECUTE (stall)

                                -- RXSYM (blocking)
                                when LINK_FUNCT3_RXSYM =>
                                    if phy_rx_valid = '1' then
                                        wb_data <= x"00000" & "000" & phy_rx_sym;
                                        wb_en <= '1';
                                        phy_rx_ready_r <= '1';
                                        state <= S_WRITEBACK;
                                    else
                                        state <= S_WAIT_PHY_RX;
                                    end if;

                                -- RXPOLL (non-blocking)
                                when LINK_FUNCT3_RXPOLL =>
                                    wb_data <= (0 => phy_rx_valid, others => '0');
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- PHYSTS
                                when LINK_FUNCT3_PHYSTS =>
                                    wb_data <= x"000000" & phy_status;
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- PHYCTL
                                when LINK_FUNCT3_PHYCTL =>
                                    phy_control_r <= rs1_data(7 downto 0);
                                    state <= S_WRITEBACK;

                                -- TIMER
                                when LINK_FUNCT3_TIMER =>
                                    link_timer_sel_r <= rs1_data(3 downto 0);
                                    if rs2_data /= x"00000000" then
                                        link_timer_start_r <= '1';
                                    end if;
                                    wb_data <= link_timer_val;
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- TXRDY
                                when LINK_FUNCT3_TXRDY =>
                                    wb_data <= (0 => phy_tx_ready, others => '0');
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- SCRAM
                                when LINK_FUNCT3_SCRAM =>
                                    phy_control_r(0) <= rs1_data(0); -- enable
                                    phy_control_r(1) <= rs1_data(1); -- reset
                                    state <= S_WRITEBACK;

                                when others =>
                                    state <= S_WRITEBACK;
                            end case;

                        ---------------------------------------------------
                        -- CUSTOM-2: LFPS/TS/credits/LCMD
                        ---------------------------------------------------
                        when RV_OP_CUSTOM_2 =>
                            case funct3 is
                                -- LFPS_TX
                                when LINK2_FUNCT3_LFPS_TX =>
                                    lfps_tx_req_r  <= '1';
                                    lfps_tx_type_r <= rs1_data(2 downto 0);
                                    state <= S_WRITEBACK;

                                -- LFPS_RX
                                when LINK2_FUNCT3_LFPS_RX =>
                                    wb_data <= x"0000000" &
                                               lfps_rx_detect &
                                               lfps_in.rx_type;
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- STATE (read/write)
                                when LINK2_FUNCT3_STATE =>
                                    if funct7(0) = '1' then
                                        -- Write
                                        ltssm_state_r    <= rs1_data(4 downto 0);
                                        ltssm_state_wr_r <= '1';
                                    else
                                        -- Read
                                        wb_data <= (others => '0');
                                        wb_data(4 downto 0) <= ltssm_state_in;
                                        wb_en <= '1';
                                    end if;
                                    state <= S_WRITEBACK;

                                -- CREDIT (read/write)
                                when LINK2_FUNCT3_CREDIT =>
                                    if funct7(0) = '1' then
                                        -- Write
                                        if rs2_data(0) = '0' then
                                            hp_credits_r <= rs1_data(3 downto 0);
                                        else
                                            dp_credits_r <= rs1_data(3 downto 0);
                                        end if;
                                        credits_sel_r <= rs2_data(0);
                                        credits_wr_r  <= '1';
                                    else
                                        -- Read
                                        wb_data <= (others => '0');
                                        if rs1_data(0) = '0' then
                                            wb_data(3 downto 0) <= credits_in.hp;
                                        else
                                            wb_data(3 downto 0) <= credits_in.dp;
                                        end if;
                                        wb_en <= '1';
                                    end if;
                                    state <= S_WRITEBACK;

                                -- TS_TX
                                when LINK2_FUNCT3_TS_TX =>
                                    ts_tx_req_r   <= '1';
                                    ts_tx_type_r  <= funct7(0);
                                    ts_tx_tctl_r  <= rs1_data(7 downto 0);
                                    state <= S_WRITEBACK;

                                -- TS_RX
                                when LINK2_FUNCT3_TS_RX =>
                                    wb_data <= (others => '0');
                                    wb_data(7 downto 0)   <= ts_in.ts2_rx_count;
                                    wb_data(15 downto 8)  <= ts_in.ts1_rx_count;
                                    wb_data(16) <= '1' when unsigned(ts_in.ts1_rx_count) > 0 else '0';
                                    wb_data(17) <= '1' when unsigned(ts_in.ts2_rx_count) > 0 else '0';
                                    wb_en <= '1';
                                    if funct7(0) = '1' then
                                        ts_rx_clear_r <= '1';
                                    end if;
                                    state <= S_WRITEBACK;

                                -- LCMD
                                when LINK2_FUNCT3_LCMD =>
                                    lcmd_tx_req_r   <= '1';
                                    lcmd_tx_type_r  <= funct7(1 downto 0);
                                    lcmd_tx_param_r <= rs1_data(7 downto 0);
                                    state <= S_WRITEBACK;

                                -- SKP
                                when LINK2_FUNCT3_SKP =>
                                    skp_tx_req_r <= '1';
                                    state <= S_WRITEBACK;

                                when others =>
                                    state <= S_WRITEBACK;
                            end case;

                        ---------------------------------------------------
                        -- CUSTOM-3: Header packets
                        ---------------------------------------------------
                        when RV_OP_CUSTOM_3 =>
                            case funct3 is
                                -- TX_START: load word 0
                                when HPKT_FUNCT3_TX_START =>
                                    hpkt_tx_data_r(31 downto 0) <= rs1_data;
                                    hpkt_tx_word_idx <= "01";
                                    state <= S_WRITEBACK;

                                -- TX_DATA: load word 1 or 2
                                when HPKT_FUNCT3_TX_DATA =>
                                    case rs2_addr(1 downto 0) is
                                        when "01" =>
                                            hpkt_tx_data_r(63 downto 32) <= rs1_data;
                                            hpkt_tx_word_idx <= "10";
                                        when "10" =>
                                            hpkt_tx_data_r(95 downto 64) <= rs1_data;
                                            -- Fire TX if credits available
                                            if unsigned(credits_in.hp) > 0 then
                                                hpkt_tx_valid_r <= '1';
                                                hp_credits_r <= std_logic_vector(unsigned(credits_in.hp) - 1);
                                            end if;
                                        when others => null;
                                    end case;
                                    state <= S_WRITEBACK;

                                -- TX_POLL
                                when HPKT_FUNCT3_TX_POLL =>
                                    wb_data <= (0 => hpkt_in.tx_done, others => '0');
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- RX_POLL
                                when HPKT_FUNCT3_RX_POLL =>
                                    wb_data <= (0 => hpkt_rx_pending, others => '0');
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- RX_DATA
                                when HPKT_FUNCT3_RX_DATA =>
                                    case rs1_addr(1 downto 0) is
                                        when "00" => wb_data <= hpkt_rx_latched(31 downto 0);
                                        when "01" => wb_data <= hpkt_rx_latched(63 downto 32);
                                        when "10" => wb_data <= hpkt_rx_latched(95 downto 64);
                                        when others => wb_data <= (others => '0');
                                    end case;
                                    wb_en <= '1';
                                    state <= S_WRITEBACK;

                                -- RX_ACK
                                when HPKT_FUNCT3_RX_ACK =>
                                    hpkt_rx_pending  <= '0';
                                    hpkt_rx_ready_r  <= '1';
                                    state <= S_WRITEBACK;

                                -- STATUS
                                when HPKT_FUNCT3_STATUS =>
                                    wb_data <= (others => '0');
                                    wb_data(3 downto 0) <= credits_in.hp;
                                    wb_data(4)           <= hpkt_rx_pending;
                                    wb_data(5)           <= hpkt_rx_crc_ok_lat;
                                    state <= S_WRITEBACK;
                                    wb_en <= '1';

                                when others =>
                                    state <= S_WRITEBACK;
                            end case;

                        ---------------------------------------------------
                        -- Unknown opcode: halt
                        ---------------------------------------------------
                        when others =>
                            state <= S_HALT;
                    end case;

                ---------------------------------------------------------------
                -- S_MEMORY: latch address for sync read, wait 1 cycle
                ---------------------------------------------------------------
                when S_MEMORY =>
                    -- Address is on mem_addr; bank processes capture
                    -- dmem(mem_addr) this edge. Data valid next cycle.
                    state <= S_MEM_ACCESS;

                ---------------------------------------------------------------
                -- S_MEM_ACCESS: sync read data valid, perform load/store
                ---------------------------------------------------------------
                when S_MEM_ACCESS =>
                    mem_word_addr := mem_addr(DMEM_ABITS+1 downto 2);
                    mem_byte_off  := mem_addr(1 downto 0);

                    if mem_we = '1' then
                        -- STORE: read-modify-write using dmem_rd_word
                        if safe_to_nat(mem_word_addr) < USB_DMEM_SIZE_WORDS then
                            mem_word := dmem_rd_word;
                            case mem_funct3 is
                                when RV_FUNCT3_LB_SB =>
                                    case mem_byte_off is
                                        when "00" => mem_word(7 downto 0)   := mem_wdata(7 downto 0);
                                        when "01" => mem_word(15 downto 8)  := mem_wdata(7 downto 0);
                                        when "10" => mem_word(23 downto 16) := mem_wdata(7 downto 0);
                                        when "11" => mem_word(31 downto 24) := mem_wdata(7 downto 0);
                                        when others => null;
                                    end case;
                                when RV_FUNCT3_LH_SH =>
                                    if mem_byte_off(1) = '0' then
                                        mem_word(15 downto 0) := mem_wdata(15 downto 0);
                                    else
                                        mem_word(31 downto 16) := mem_wdata(15 downto 0);
                                    end if;
                                when RV_FUNCT3_LW_SW =>
                                    mem_word := mem_wdata;
                                when others => null;
                            end case;
                            dmem_wr_en   <= '1';
                            dmem_wr_row  <= safe_to_nat(mem_word_addr(11 downto 2));
                            dmem_wr_bank <= mem_word_addr(1 downto 0);
                            dmem_wr_data <= mem_word;
                        end if;
                    else
                        -- LOAD: extract from dmem_rd_word
                        if safe_to_nat(mem_word_addr) < USB_DMEM_SIZE_WORDS then
                            mem_word := dmem_rd_word;
                        else
                            mem_word := (others => '0');
                        end if;
                        case mem_funct3 is
                            when RV_FUNCT3_LB_SB =>
                                case mem_byte_off is
                                    when "00" => wb_data <= (others => mem_word(7));
                                                 wb_data(7 downto 0) <= mem_word(7 downto 0);
                                    when "01" => wb_data <= (others => mem_word(15));
                                                 wb_data(7 downto 0) <= mem_word(15 downto 8);
                                    when "10" => wb_data <= (others => mem_word(23));
                                                 wb_data(7 downto 0) <= mem_word(23 downto 16);
                                    when "11" => wb_data <= (others => mem_word(31));
                                                 wb_data(7 downto 0) <= mem_word(31 downto 24);
                                    when others => wb_data <= (others => '0');
                                end case;
                            when RV_FUNCT3_LH_SH =>
                                if mem_byte_off(1) = '0' then
                                    wb_data <= (others => mem_word(15));
                                    wb_data(15 downto 0) <= mem_word(15 downto 0);
                                else
                                    wb_data <= (others => mem_word(31));
                                    wb_data(15 downto 0) <= mem_word(31 downto 16);
                                end if;
                            when RV_FUNCT3_LW_SW =>
                                wb_data <= mem_word;
                            when RV_FUNCT3_LBU =>
                                wb_data <= (others => '0');
                                case mem_byte_off is
                                    when "00" => wb_data(7 downto 0) <= mem_word(7 downto 0);
                                    when "01" => wb_data(7 downto 0) <= mem_word(15 downto 8);
                                    when "10" => wb_data(7 downto 0) <= mem_word(23 downto 16);
                                    when "11" => wb_data(7 downto 0) <= mem_word(31 downto 24);
                                    when others => null;
                                end case;
                            when RV_FUNCT3_LHU =>
                                wb_data <= (others => '0');
                                if mem_byte_off(1) = '0' then
                                    wb_data(15 downto 0) <= mem_word(15 downto 0);
                                else
                                    wb_data(15 downto 0) <= mem_word(31 downto 16);
                                end if;
                            when others =>
                                wb_data <= mem_word;
                        end case;
                        wb_en <= '1';
                    end if;
                    state <= S_WRITEBACK;

                ---------------------------------------------------------------
                -- S_WRITEBACK: commit result to GPR, advance PC
                ---------------------------------------------------------------
                when S_WRITEBACK =>
                    if wb_en = '1' and rd_addr /= 0 then
                        gprs(safe_to_nat(rd_addr)) <= wb_data;
                    end if;
                    pc <= pc_next;
                    watchdog_ctr <= (others => '0');
                    state <= S_FETCH;

                ---------------------------------------------------------------
                -- S_WAIT_EVT: stall until event match
                ---------------------------------------------------------------
                when S_WAIT_EVT =>
                    evt_match := event_bitmap and rs1_data;
                    if evt_match /= x"00000000" then
                        csrs_r(USB_CSR_LAST_EVT_MATCH) <= evt_match;
                        clear_matched_events(evt_match);
                        state <= S_WRITEBACK;
                    end if;
                    -- else remain in S_WAIT_EVT

                ---------------------------------------------------------------
                -- S_WAIT_AXI_RD: wait for TRB fetch response
                ---------------------------------------------------------------
                when S_WAIT_AXI_RD =>
                    if m_axi_rvalid = '1' then
                        trb_reg <= m_axi_rdata;
                        if rd_addr /= 0 then
                            wb_data <= m_axi_rdata(31 downto 0);
                            wb_en <= '1';
                        end if;
                        if m_axi_rresp /= "00" then
                            error_reg <= '1';
                            state <= S_HALT;
                        else
                            state <= S_WRITEBACK;
                        end if;
                    end if;

                ---------------------------------------------------------------
                -- S_WAIT_AXI_WR: wait for event write response
                ---------------------------------------------------------------
                when S_WAIT_AXI_WR =>
                    if m_axi_bvalid = '1' then
                        axi_bready_r <= '0';
                        if m_axi_bresp /= "00" then
                            error_reg <= '1';
                            state <= S_HALT;
                        else
                            -- Advance event ring pointer
                            if unsigned(evt_ring_ptr(15 downto 0)) + 16 >=
                               resize(evt_ring_size & x"0", 16) then
                                evt_ring_ptr(15 downto 0) <= (others => '0');
                                evt_ring_cycle <= not evt_ring_cycle;
                            else
                                evt_ring_ptr <= std_logic_vector(
                                    unsigned(evt_ring_ptr) + 16);
                            end if;
                            -- Interrupt posting now exclusively microcode-controlled
                            -- via POST_INT (interrupt moderation subroutine)
                            state <= S_WRITEBACK;
                        end if;
                    end if;

                ---------------------------------------------------------------
                -- S_WAIT_CTX: wait for context RAM response
                ---------------------------------------------------------------
                when S_WAIT_CTX =>
                    if ctx_rd_valid = '1' then
                        ctx_scratch <= ctx_rd_data;
                        state <= S_WRITEBACK;
                    end if;

                ---------------------------------------------------------------
                -- S_WAIT_SHOVEL: wait for DMA completion
                ---------------------------------------------------------------
                when S_WAIT_SHOVEL =>
                    if shovel_done = '1' then
                        dma_done_latched <= '1';
                        if shovel_err = '1' then
                            error_reg <= '1';
                        end if;
                        state <= S_WRITEBACK;
                    end if;

                ---------------------------------------------------------------
                -- S_WAIT_DMEM_DMA: wait for DMEM DMA completion
                ---------------------------------------------------------------
                when S_WAIT_DMEM_DMA =>
                    if dmem_dma_done = '1' then
                        state <= S_WRITEBACK;
                    elsif dmem_dma_error = '1' then
                        error_reg <= '1';
                        state <= S_HALT;
                    end if;

                ---------------------------------------------------------------
                -- S_WAIT_PHY_RX: wait for PHY symbol
                ---------------------------------------------------------------
                when S_WAIT_PHY_RX =>
                    if phy_rx_valid = '1' then
                        wb_data <= (others => '0');
                        wb_data(8 downto 0) <= phy_rx_sym;
                        wb_en <= '1';
                        phy_rx_ready_r <= '1';
                        state <= S_WRITEBACK;
                    end if;

                ---------------------------------------------------------------
                -- S_HALT
                ---------------------------------------------------------------
                -----------------------------------------------------------
                -- CSR_WAIT/CSR_READ: 2-cycle pipeline for registered CSR read
                -- Edge N (S_EXECUTE): csr_rd_addr set
                -- Edge N+1 (S_CSR_WAIT): sync process latches data
                -- Edge N+2 (S_CSR_READ): csr_rd_data valid, consume
                -----------------------------------------------------------
                when S_CSR_WAIT =>
                    state <= S_CSR_READ;

                when S_CSR_READ =>
                    wb_data <= csr_rd_data;
                    wb_en <= '1';
                    state <= S_WRITEBACK;

                when S_HALT =>
                    if run = '0' then
                        state <= S_IDLE;
                    end if;

            end case;

            -------------------------------------------------------------------
            -- Watchdog timeout
            -------------------------------------------------------------------
            if watchdog_ctr = x"FFFFFF" then
                error_reg <= '1';
                state <= S_HALT;
            end if;

            -------------------------------------------------------------------
            -- Reset
            -------------------------------------------------------------------
            if rst = '1' then
                state          <= S_IDLE;
                pc             <= (others => '0');
                watchdog_ctr   <= (others => '0');
                cycle_counter  <= (others => '0');
                axi_arvalid_r  <= '0';
                axi_awvalid_r  <= '0';
                axi_wvalid_r   <= '0';
                axi_bready_r   <= '0';
                evt_doorbell       <= '0';
                evt_phy_rx_valid   <= '0';
                evt_lfps_rx_detect <= '0';
                evt_hpkt_rx_pend   <= '0';
                evt_link_error     <= '0';
                evt_timer_expired  <= '0';
                evt_link_state_chg <= '0';
                evt_credit_avail   <= '0';
                evt_dma_done       <= '0';
                evt_tx_done        <= '0';
                evt_port_reset     <= '0';
                evt_wake_detect    <= '0';
                doorbell_pending   <= '0';
                hpkt_rx_pending    <= '0';
                int_enable         <= '0';
                int_status         <= '0';
                error_reg          <= '0';
                dma_done_latched   <= '0';
                dmem_dma_trigger_r <= '0';
                evt_ring_cycle     <= '0';
                evt_ring_size      <= (others => '0');
            end if;
        end if;
    end process;

end architecture rtl;

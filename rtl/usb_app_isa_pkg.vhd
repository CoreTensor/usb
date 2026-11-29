-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_app_isa_pkg.vhd
-- Standard: VHDL-2008
-- USB APP (USB Application Policy Processor) ISA:
--   RV32I subset + USB-specific extensions (custom-0..3)
-- Pattern: app_isa_pkg.vhd (AHCI), upp_isa_pkg.vhd (legacy USB)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.rv32i_base_pkg.all;

package usb_app_isa_pkg is
    -- Instruction type
    subtype usb_instr_t is std_logic_vector(31 downto 0);

    ---------------------------------------------------------------------------
    -- USB Extension opcodes: CUSTOM-0 (xHCI ops)
    -- funct3 distinguishes base ops; funct7[1]=1 distinguishes extended ops
    -- CSRS/CSRW: funct7[0] extends CSR address to 6 bits (64 registers)
    ---------------------------------------------------------------------------
    -- Base ops (funct7[1]=0)
    constant USB_FUNCT3_FTRB    : std_logic_vector(2 downto 0) := "000"; -- Fetch TRB
    constant USB_FUNCT3_EEVT    : std_logic_vector(2 downto 0) := "001"; -- Emit Event
    constant USB_FUNCT3_FEXT    : std_logic_vector(2 downto 0) := "010"; -- Field Extract
    constant USB_FUNCT3_LCTX    : std_logic_vector(2 downto 0) := "011"; -- Load Context
    constant USB_FUNCT3_CSRS    : std_logic_vector(2 downto 0) := "100"; -- CSR Read
    constant USB_FUNCT3_CSRW    : std_logic_vector(2 downto 0) := "101"; -- CSR Write
    constant USB_FUNCT3_SHVL_S  : std_logic_vector(2 downto 0) := "110"; -- Shovel Start
    constant USB_FUNCT3_SHVL_W  : std_logic_vector(2 downto 0) := "111"; -- Shovel Wait
    -- Extended ops via funct7 differentiation
    constant USB_FUNCT3_RTRB    : std_logic_vector(2 downto 0) := "000"; -- Read TRB word (f7=0000001)
    constant USB_FUNCT3_SCTX    : std_logic_vector(2 downto 0) := "011"; -- Store Context (f7=0000001)
    -- New AHCI-pattern ops (funct7[1]=1, funct7="0000010")
    constant USB_FUNCT3_WAIT_EVT : std_logic_vector(2 downto 0) := "001"; -- Wait Event (f7=0000010)
    constant USB_FUNCT3_POST_INT : std_logic_vector(2 downto 0) := "010"; -- Post Interrupt (f7=0000010)
    constant USB_FUNCT3_DMEM_DMA : std_logic_vector(2 downto 0) := "110"; -- DMEM DMA (f7=0000010)
    constant USB_FUNCT3_HALT     : std_logic_vector(2 downto 0) := "111"; -- Halt core (f7=0000010)

    -- funct7 discriminators
    constant USB_FUNCT7_BASE    : std_logic_vector(6 downto 0) := "0000000";
    constant USB_FUNCT7_EXT1    : std_logic_vector(6 downto 0) := "0000001"; -- RTRB, SCTX
    constant USB_FUNCT7_EXT2    : std_logic_vector(6 downto 0) := "0000010"; -- WAIT_EVT, POST_INT, DMEM_DMA, HALT

    ---------------------------------------------------------------------------
    -- USB Link Layer Extensions: CUSTOM-1 (PHY/link control)
    ---------------------------------------------------------------------------
    constant LINK_FUNCT3_TXSYM  : std_logic_vector(2 downto 0) := "000";
    constant LINK_FUNCT3_RXSYM  : std_logic_vector(2 downto 0) := "001";
    constant LINK_FUNCT3_RXPOLL : std_logic_vector(2 downto 0) := "010";
    constant LINK_FUNCT3_PHYSTS : std_logic_vector(2 downto 0) := "011";
    constant LINK_FUNCT3_PHYCTL : std_logic_vector(2 downto 0) := "100";
    constant LINK_FUNCT3_TIMER  : std_logic_vector(2 downto 0) := "101";
    constant LINK_FUNCT3_TXRDY  : std_logic_vector(2 downto 0) := "110";
    constant LINK_FUNCT3_SCRAM  : std_logic_vector(2 downto 0) := "111";

    ---------------------------------------------------------------------------
    -- USB Link Layer Extensions 2: CUSTOM-2 (LFPS/TS/credits/LCMD)
    ---------------------------------------------------------------------------
    constant LINK2_FUNCT3_LFPS_TX : std_logic_vector(2 downto 0) := "000";
    constant LINK2_FUNCT3_LFPS_RX : std_logic_vector(2 downto 0) := "001";
    constant LINK2_FUNCT3_STATE   : std_logic_vector(2 downto 0) := "010";
    constant LINK2_FUNCT3_CREDIT  : std_logic_vector(2 downto 0) := "011";
    constant LINK2_FUNCT3_TS_TX   : std_logic_vector(2 downto 0) := "100";
    constant LINK2_FUNCT3_TS_RX   : std_logic_vector(2 downto 0) := "101";
    constant LINK2_FUNCT3_LCMD    : std_logic_vector(2 downto 0) := "110";
    constant LINK2_FUNCT3_SKP     : std_logic_vector(2 downto 0) := "111";

    -- LFPS types
    constant LFPS_TYPE_POLLING : std_logic_vector(2 downto 0) := "000";
    constant LFPS_TYPE_PING    : std_logic_vector(2 downto 0) := "001";
    constant LFPS_TYPE_RESET   : std_logic_vector(2 downto 0) := "010";
    constant LFPS_TYPE_U1_EXIT : std_logic_vector(2 downto 0) := "011";
    constant LFPS_TYPE_U2_EXIT : std_logic_vector(2 downto 0) := "100";
    constant LFPS_TYPE_U3_EXIT : std_logic_vector(2 downto 0) := "101";

    -- Link command types
    constant LCMD_TYPE_LGOOD   : std_logic_vector(6 downto 0) := "0000000";
    constant LCMD_TYPE_LCRD    : std_logic_vector(6 downto 0) := "0000001";
    constant LCMD_TYPE_LBAD    : std_logic_vector(6 downto 0) := "0000010";

    -- TS TX types
    constant TS_TX_TYPE_TS1    : std_logic_vector(6 downto 0) := "0000000";
    constant TS_TX_TYPE_TS2    : std_logic_vector(6 downto 0) := "0000001";

    ---------------------------------------------------------------------------
    -- USB Header Packet Operations: CUSTOM-3
    ---------------------------------------------------------------------------
    constant HPKT_FUNCT3_TX_START : std_logic_vector(2 downto 0) := "000";
    constant HPKT_FUNCT3_TX_DATA  : std_logic_vector(2 downto 0) := "001";
    constant HPKT_FUNCT3_TX_POLL  : std_logic_vector(2 downto 0) := "010";
    constant HPKT_FUNCT3_RX_POLL  : std_logic_vector(2 downto 0) := "011";
    constant HPKT_FUNCT3_RX_DATA  : std_logic_vector(2 downto 0) := "100";
    constant HPKT_FUNCT3_RX_ACK   : std_logic_vector(2 downto 0) := "101";
    constant HPKT_FUNCT3_STATUS   : std_logic_vector(2 downto 0) := "110";

    ---------------------------------------------------------------------------
    -- FEXT field encoding
    ---------------------------------------------------------------------------
    constant USB_FEXT_START_LO  : natural := 15; -- Same as rs1
    constant USB_FEXT_START_HI  : natural := 19;
    constant USB_FEXT_LEN_LO    : natural := 20; -- Same as rs2 (len-1)
    constant USB_FEXT_LEN_HI    : natural := 24;

    -- SHVL_S direction bit
    constant USB_SHVL_DIR_BIT   : natural := 25; -- funct7[0]

    ---------------------------------------------------------------------------
    -- USB CSR addresses (6-bit, 64 registers)
    -- Address encoding: rs1[4:0] | funct7[0] → 6-bit CSR address
    -- CSRs 0x00-0x1F have funct7[0]=0 (backward compatible)
    -- CSRs 0x20-0x3F have funct7[0]=1
    ---------------------------------------------------------------------------
    -- 0x00-0x0F: Event ring and internal CSRs
    constant USB_CSR_EVT_BASE_LO    : natural := 16#00#;
    constant USB_CSR_EVT_BASE_HI    : natural := 16#01#;
    constant USB_CSR_EVT_SIZE       : natural := 16#02#;
    constant USB_CSR_EVT_PTR_LO     : natural := 16#03#;
    constant USB_CSR_EVT_PTR_HI     : natural := 16#04#;
    constant USB_CSR_EVT_CYCLE      : natural := 16#05#;
    constant USB_CSR_INT_EN         : natural := 16#06#;
    constant USB_CSR_INT_STATUS     : natural := 16#07#;
    constant USB_CSR_CTX_SCRATCH0   : natural := 16#08#;
    constant USB_CSR_CTX_SCRATCH1   : natural := 16#09#;
    constant USB_CSR_CTX_SCRATCH2   : natural := 16#0A#;
    constant USB_CSR_CTX_SCRATCH3   : natural := 16#0B#;
    constant USB_CSR_CYCLE_LO       : natural := 16#0C#;
    constant USB_CSR_CYCLE_HI       : natural := 16#0D#;
    constant USB_CSR_DMA_STATUS     : natural := 16#0E#;
    constant USB_CSR_DMA_CTRL       : natural := 16#0F#;

    -- 0x10-0x1F: xHCI registers (read-only from core)
    constant USB_CSR_CRCR_LO        : natural := 16#10#;
    constant USB_CSR_CRCR_HI        : natural := 16#11#;
    constant USB_CSR_DCBAAP_LO      : natural := 16#12#;
    constant USB_CSR_DCBAAP_HI      : natural := 16#13#;
    constant USB_CSR_CONFIG         : natural := 16#14#;
    constant USB_CSR_ERDP_LO        : natural := 16#15#;
    constant USB_CSR_ERDP_HI        : natural := 16#16#;
    constant USB_CSR_PORTSC         : natural := 16#17#;
    constant USB_CSR_DOORBELL_PEND  : natural := 16#18#;
    constant USB_CSR_DOORBELL_SLOT  : natural := 16#19#;
    constant USB_CSR_DOORBELL_TARGET: natural := 16#1A#;
    constant USB_CSR_DOORBELL_CTRL  : natural := 16#1B#;
    constant USB_CSR_EP_STATE       : natural := 16#1C#;
    constant USB_CSR_TRB_TYPE       : natural := 16#1D#;
    constant USB_CSR_SLOT_STATE     : natural := 16#1E#;
    constant USB_CSR_LINK_SPEED     : natural := 16#1F#;

    -- 0x20-0x3F: Extended CSRs (funct7[0]=1)
    constant USB_CSR_TRB0           : natural := 16#20#;
    constant USB_CSR_TRB1           : natural := 16#21#;
    constant USB_CSR_TRB2           : natural := 16#22#;
    constant USB_CSR_TRB3           : natural := 16#23#;
    constant USB_CSR_EVENT_BITMAP   : natural := 16#24#;
    constant USB_CSR_LAST_EVT_MATCH : natural := 16#25#;
    constant USB_CSR_DMEM_DMA_BASE  : natural := 16#26#;
    constant USB_CSR_DMA_ADDR_LO    : natural := 16#27#;
    constant USB_CSR_DMA_ADDR_HI    : natural := 16#28#;
    constant USB_CSR_LINK_STATE     : natural := 16#29#;
    constant USB_CSR_WATCHDOG       : natural := 16#2A#;
    constant USB_CSR_ERR_CODE       : natural := 16#2B#;
    constant USB_CSR_STALL_EP       : natural := 16#2C#;
    constant USB_CSR_DEQUEUE_PTR_LO : natural := 16#2D#;
    constant USB_CSR_DEQUEUE_PTR_HI : natural := 16#2E#;
    constant USB_CSR_STREAM_ID      : natural := 16#2F#;

    -- 0x30-0x38: Runtime register CSRs (wired from xhci_axi_lite_slave)
    constant USB_CSR_RT_IMAN        : natural := 16#30#;
    constant USB_CSR_RT_IMOD        : natural := 16#31#;
    constant USB_CSR_RT_ERSTSZ      : natural := 16#32#;
    constant USB_CSR_RT_ERSTBA_LO   : natural := 16#33#;
    constant USB_CSR_RT_ERSTBA_HI   : natural := 16#34#;
    constant USB_CSR_PORTSC_REG     : natural := 16#35#;
    constant USB_CSR_PORTPMSC_REG   : natural := 16#36#;
    constant USB_CSR_PORTLI_REG     : natural := 16#37#;
    constant USB_CSR_MFINDEX        : natural := 16#38#;

    ---------------------------------------------------------------------------
    -- Event bitmap bit positions (for USB_CSR_EVENT_BITMAP / WAIT_EVT)
    ---------------------------------------------------------------------------
    constant USB_EVT_DOORBELL       : natural := 0;
    constant USB_EVT_PHY_RX_VALID   : natural := 1;
    constant USB_EVT_LFPS_RX_DETECT : natural := 2;
    constant USB_EVT_HPKT_RX_PEND   : natural := 3;
    constant USB_EVT_LINK_ERROR     : natural := 4;
    constant USB_EVT_TIMER_EXPIRED  : natural := 5;
    constant USB_EVT_LINK_STATE_CHG : natural := 6;
    constant USB_EVT_CREDIT_AVAIL   : natural := 7;
    constant USB_EVT_DMA_DONE       : natural := 8;
    constant USB_EVT_TX_DONE        : natural := 9;
    constant USB_EVT_PORT_RESET     : natural := 10;
    constant USB_EVT_WAKE_DETECT    : natural := 11;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-0 instruction builders
    ---------------------------------------------------------------------------
    function usb_ftrb(rd : natural; rs1 : natural) return std_logic_vector;
    function usb_ftrb64(rd : natural; addr_lo_reg : natural; addr_hi_reg : natural) return std_logic_vector;
    function usb_rtrb(rd : natural; word_idx : natural) return std_logic_vector;
    function usb_eevt(rd : natural; rs1 : natural) return std_logic_vector;
    function usb_fext(rd : natural; start_bit : natural; len : natural) return std_logic_vector;
    function usb_lctx(slot_reg : natural; ep_reg : natural) return std_logic_vector;
    function usb_sctx(slot_reg : natural; ep_reg : natural) return std_logic_vector;
    function usb_csrs(rd : natural; csr_addr : natural) return std_logic_vector;
    function usb_csrw(csr_addr : natural; rs : natural) return std_logic_vector;
    function usb_shvl_s(addr_reg : natural; len_reg : natural; dir : std_logic) return std_logic_vector;
    function usb_shvl_w return std_logic_vector;
    function usb_wait_evt(mask_reg : natural) return std_logic_vector;
    function usb_post_int(flags_reg : natural) return std_logic_vector;
    function usb_dmem_dma(len_reg : natural) return std_logic_vector;
    function usb_halt return std_logic_vector;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-1 instruction builders (PHY/link)
    ---------------------------------------------------------------------------
    function link_txsym(sym_reg : natural) return std_logic_vector;
    function link_rxsym(rd : natural) return std_logic_vector;
    function link_rxpoll(rd : natural) return std_logic_vector;
    function link_physts(rd : natural) return std_logic_vector;
    function link_phyctl(ctl_reg : natural) return std_logic_vector;
    function link_timer(rd : natural; timer_id : natural; start : boolean) return std_logic_vector;
    function link_txrdy(rd : natural) return std_logic_vector;
    function link_scram(ctl_reg : natural) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-2 instruction builders (LFPS/TS/credits/LCMD)
    ---------------------------------------------------------------------------
    function link_lfps_tx(lfps_type_reg : natural) return std_logic_vector;
    function link_lfps_rx(rd : natural) return std_logic_vector;
    function link_state_rd(rd : natural) return std_logic_vector;
    function link_state_wr(state_reg : natural) return std_logic_vector;
    function link_credit_rd(rd : natural; credit_type : natural) return std_logic_vector;
    function link_credit_wr(credit_reg : natural; credit_type : natural) return std_logic_vector;
    function link_ts_tx(ts_type : boolean; training_ctl_reg : natural) return std_logic_vector;
    function link_ts_rx(rd : natural) return std_logic_vector;
    function link_lcmd(lcmd_type : std_logic_vector(6 downto 0); param_reg : natural) return std_logic_vector;
    function link_skp return std_logic_vector;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-3 instruction builders (header packets)
    ---------------------------------------------------------------------------
    function hpkt_tx_start(word0_reg : natural) return std_logic_vector;
    function hpkt_tx_data(word_reg : natural; word_idx : natural) return std_logic_vector;
    function hpkt_tx_poll(rd : natural) return std_logic_vector;
    function hpkt_rx_poll(rd : natural) return std_logic_vector;
    function hpkt_rx_data(rd : natural; word_idx : natural) return std_logic_vector;
    function hpkt_rx_ack return std_logic_vector;
    function hpkt_status(rd : natural) return std_logic_vector;

end package usb_app_isa_pkg;

package body usb_app_isa_pkg is

    ---------------------------------------------------------------------------
    -- USB CUSTOM-0 instruction builders
    ---------------------------------------------------------------------------
    function usb_ftrb(rd : natural; rs1 : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, rd, USB_FUNCT3_FTRB, rs1, 0, USB_FUNCT7_BASE);
    end function;

    function usb_ftrb64(rd : natural; addr_lo_reg : natural; addr_hi_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, rd, USB_FUNCT3_FTRB, addr_lo_reg, addr_hi_reg, USB_FUNCT7_EXT2);
    end function;

    function usb_rtrb(rd : natural; word_idx : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, rd, USB_FUNCT3_RTRB, word_idx, 0, USB_FUNCT7_EXT1);
    end function;

    function usb_eevt(rd : natural; rs1 : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, rd, USB_FUNCT3_EEVT, rs1, 0, USB_FUNCT7_BASE);
    end function;

    function usb_fext(rd : natural; start_bit : natural; len : natural) return std_logic_vector is
        -- start_bit can be 0..127 (7 bits needed).
        -- rs1 field is only 5 bits, so encode upper 2 bits in funct7[6:5].
        variable funct7_v : std_logic_vector(6 downto 0) := "0000000";
    begin
        funct7_v(6 downto 5) := std_logic_vector(to_unsigned(start_bit / 32, 2));
        return rv_r_type(RV_OP_CUSTOM_0, rd, USB_FUNCT3_FEXT,
                         start_bit mod 32, len - 1, funct7_v);
    end function;

    function usb_lctx(slot_reg : natural; ep_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_LCTX, slot_reg, ep_reg, USB_FUNCT7_BASE);
    end function;

    function usb_sctx(slot_reg : natural; ep_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_SCTX, slot_reg, ep_reg, USB_FUNCT7_EXT1);
    end function;

    -- CSRS: rd <- CSR[csr_addr]
    -- 6-bit CSR address: rs1[4:0] = csr_addr[4:0], funct7[0] = csr_addr[5]
    function usb_csrs(rd : natural; csr_addr : natural) return std_logic_vector is
        variable funct7_v : std_logic_vector(6 downto 0) := "0000000";
    begin
        if csr_addr >= 32 then
            funct7_v(0) := '1';
        end if;
        return rv_r_type(RV_OP_CUSTOM_0, rd, USB_FUNCT3_CSRS, csr_addr mod 32, 0, funct7_v);
    end function;

    -- CSRW: CSR[csr_addr] <- rs
    -- 6-bit CSR address: rs1[4:0] = csr_addr[4:0], funct7[0] = csr_addr[5]
    function usb_csrw(csr_addr : natural; rs : natural) return std_logic_vector is
        variable funct7_v : std_logic_vector(6 downto 0) := "0000000";
    begin
        if csr_addr >= 32 then
            funct7_v(0) := '1';
        end if;
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_CSRW, csr_addr mod 32, rs, funct7_v);
    end function;

    function usb_shvl_s(addr_reg : natural; len_reg : natural; dir : std_logic) return std_logic_vector is
        variable funct7 : std_logic_vector(6 downto 0);
    begin
        funct7 := "000000" & dir;
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_SHVL_S, addr_reg, len_reg, funct7);
    end function;

    function usb_shvl_w return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_SHVL_W, 0, 0, USB_FUNCT7_BASE);
    end function;

    -- WAIT_EVT: stall until (event_bitmap & rs1_data) /= 0
    function usb_wait_evt(mask_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_WAIT_EVT, mask_reg, 0, USB_FUNCT7_EXT2);
    end function;

    -- POST_INT: is_flags <= rs1_data[31:0]
    function usb_post_int(flags_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_POST_INT, flags_reg, 0, USB_FUNCT7_EXT2);
    end function;

    -- DMEM_DMA: trigger DMEM DMA write, dword count from rs1
    function usb_dmem_dma(len_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_DMEM_DMA, len_reg, 0, USB_FUNCT7_EXT2);
    end function;

    -- HALT: set halted, return to S_IDLE
    function usb_halt return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, USB_FUNCT3_HALT, 0, 0, USB_FUNCT7_EXT2);
    end function;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-1 instruction builders (PHY/link)
    ---------------------------------------------------------------------------
    function link_txsym(sym_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, 0, LINK_FUNCT3_TXSYM, sym_reg, 0, "0000000");
    end function;

    function link_rxsym(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, rd, LINK_FUNCT3_RXSYM, 0, 0, "0000000");
    end function;

    function link_rxpoll(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, rd, LINK_FUNCT3_RXPOLL, 0, 0, "0000000");
    end function;

    function link_physts(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, rd, LINK_FUNCT3_PHYSTS, 0, 0, "0000000");
    end function;

    function link_phyctl(ctl_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, 0, LINK_FUNCT3_PHYCTL, ctl_reg, 0, "0000000");
    end function;

    function link_timer(rd : natural; timer_id : natural; start : boolean) return std_logic_vector is
        variable rs2_val : natural;
    begin
        if start then
            rs2_val := 1;
        else
            rs2_val := 0;
        end if;
        return rv_r_type(RV_OP_CUSTOM_1, rd, LINK_FUNCT3_TIMER, timer_id, rs2_val, "0000000");
    end function;

    function link_txrdy(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, rd, LINK_FUNCT3_TXRDY, 0, 0, "0000000");
    end function;

    function link_scram(ctl_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_1, 0, LINK_FUNCT3_SCRAM, ctl_reg, 0, "0000000");
    end function;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-2 instruction builders (LFPS/TS/credits/LCMD)
    ---------------------------------------------------------------------------
    function link_lfps_tx(lfps_type_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, 0, LINK2_FUNCT3_LFPS_TX, lfps_type_reg, 0, "0000000");
    end function;

    function link_lfps_rx(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, rd, LINK2_FUNCT3_LFPS_RX, 0, 0, "0000000");
    end function;

    function link_state_rd(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, rd, LINK2_FUNCT3_STATE, 0, 0, "0000000");
    end function;

    function link_state_wr(state_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, 0, LINK2_FUNCT3_STATE, state_reg, 0, "0000001");
    end function;

    function link_credit_rd(rd : natural; credit_type : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, rd, LINK2_FUNCT3_CREDIT, credit_type, 0, "0000000");
    end function;

    function link_credit_wr(credit_reg : natural; credit_type : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, 0, LINK2_FUNCT3_CREDIT, credit_reg, credit_type, "0000001");
    end function;

    function link_ts_tx(ts_type : boolean; training_ctl_reg : natural) return std_logic_vector is
        variable funct7 : std_logic_vector(6 downto 0);
    begin
        if ts_type then
            funct7 := TS_TX_TYPE_TS2;
        else
            funct7 := TS_TX_TYPE_TS1;
        end if;
        return rv_r_type(RV_OP_CUSTOM_2, 0, LINK2_FUNCT3_TS_TX, training_ctl_reg, 0, funct7);
    end function;

    function link_ts_rx(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, rd, LINK2_FUNCT3_TS_RX, 0, 0, "0000000");
    end function;

    function link_lcmd(lcmd_type : std_logic_vector(6 downto 0); param_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, 0, LINK2_FUNCT3_LCMD, param_reg, 0, lcmd_type);
    end function;

    function link_skp return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_2, 0, LINK2_FUNCT3_SKP, 0, 0, "0000000");
    end function;

    ---------------------------------------------------------------------------
    -- USB CUSTOM-3 instruction builders (header packets)
    ---------------------------------------------------------------------------
    function hpkt_tx_start(word0_reg : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, 0, HPKT_FUNCT3_TX_START, word0_reg, 0, "0000000");
    end function;

    function hpkt_tx_data(word_reg : natural; word_idx : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, 0, HPKT_FUNCT3_TX_DATA, word_reg, word_idx, "0000000");
    end function;

    function hpkt_tx_poll(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, rd, HPKT_FUNCT3_TX_POLL, 0, 0, "0000000");
    end function;

    function hpkt_rx_poll(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, rd, HPKT_FUNCT3_RX_POLL, 0, 0, "0000000");
    end function;

    function hpkt_rx_data(rd : natural; word_idx : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, rd, HPKT_FUNCT3_RX_DATA, word_idx, 0, "0000000");
    end function;

    function hpkt_rx_ack return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, 0, HPKT_FUNCT3_RX_ACK, 0, 0, "0000000");
    end function;

    function hpkt_status(rd : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_3, rd, HPKT_FUNCT3_STATUS, 0, 0, "0000000");
    end function;

end package body usb_app_isa_pkg;

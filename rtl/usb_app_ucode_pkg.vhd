-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_app_ucode_pkg.vhd
-- Standard: VHDL-2008
-- USB APP Microcode: RV32I encoded unified instruction ROM
-- Merges LTSSM, EP0, INT_IN handlers with WAIT_EVT main dispatch
-- Provides init_usb_ucode() for IMEM initialization at elaboration time
-- Pattern: app_ucode_pkg.vhd (AHCI)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.usb_app_isa_pkg.all;
use work.rv32i_base_pkg.all;
use work.usb_app_dmem_pkg.all;
use work.xhci_pkg.all;
use work.usb_ss_pkg.all;

package usb_app_ucode_pkg is

    constant USB_UCODE_SIZE : positive := 4096;
    type usb_ucode_t is array (0 to USB_UCODE_SIZE-1) of std_logic_vector(31 downto 0);

    function init_usb_ucode return usb_ucode_t;

end package usb_app_ucode_pkg;

package body usb_app_ucode_pkg is

    function init_usb_ucode return usb_ucode_t is
        -- Register aliases
        constant T0 : natural := RV_REG_T0;
        constant T1 : natural := RV_REG_T1;
        constant T2 : natural := RV_REG_T2;
        constant S0 : natural := RV_REG_S0;
        constant S1 : natural := RV_REG_S1;
        constant S2 : natural := RV_REG_S2;
        constant S3 : natural := RV_REG_S3;
        constant A0 : natural := RV_REG_A0;
        constant A1 : natural := RV_REG_A1;
        constant A2 : natural := RV_REG_A2;
        constant A3 : natural := RV_REG_A3;
        constant RA : natural := RV_REG_RA;

        -- LTSSM state integer values (from usb_ss_pkg constants)
        constant LTSSM_ST_POLLING_LFPS    : integer := 4;   -- "00100"
        constant LTSSM_ST_POLLING_RXEQ    : integer := 5;   -- "00101"
        constant LTSSM_ST_POLLING_ACTIVE  : integer := 6;   -- "00110"
        constant LTSSM_ST_POLLING_CONFIG  : integer := 7;   -- "00111"
        constant LTSSM_ST_POLLING_IDLE    : integer := 8;   -- "01000"
        constant LTSSM_ST_U0             : integer := 9;   -- "01001"
        constant LTSSM_ST_U1             : integer := 10;  -- "01010"
        constant LTSSM_ST_U2             : integer := 11;  -- "01011"
        constant LTSSM_ST_U3             : integer := 12;  -- "01100"
        constant LTSSM_ST_RECOVERY_ACTIVE : integer := 13;  -- "01101"

        -- Byte offset from word index
        function woff(word_idx : integer) return integer is
        begin
            return word_idx * 4;
        end function;

        -----------------------------------------------------------------------
        -- Unified address space: section base offsets
        -----------------------------------------------------------------------
        constant SEC_MAIN      : natural := 0;     -- Main dispatch (0-63)
        constant SEC_LTSSM     : natural := 64;    -- LTSSM handlers (64-575)
        constant SEC_EP0       : natural := 576;   -- EP0 handlers (576-1087)
        constant SEC_INT_IN    : natural := 1088;  -- INT_IN handlers (1088-1599)
        constant SEC_BULK      : natural := 1600;  -- Bulk transfer handlers (1600-1855)
        constant SEC_CMD       : natural := 1856;  -- Command ring handlers (1856-2111)

        -----------------------------------------------------------------------
        -- Main dispatch labels
        -----------------------------------------------------------------------
        constant L_INIT            : natural := 0;
        constant L_MAIN_WAIT       : natural := 8;
        constant L_EVT_DISPATCH    : natural := 12;
        constant L_DOORBELL_HANDLER: natural := 24;
        constant L_LINK_HANDLER    : natural := 38;
        constant INTR_MOD_CHECK    : natural := 48;  -- Interrupt moderation subroutine (48-63)

        -----------------------------------------------------------------------
        -- LTSSM entry points (relative to SEC_LTSSM)
        -----------------------------------------------------------------------
        constant LTSSM_RESET       : natural := SEC_LTSSM + 0;
        constant LTSSM_RX_DETECT   : natural := SEC_LTSSM + 16;
        constant LTSSM_POLLING_LFPS: natural := SEC_LTSSM + 32;
        constant LTSSM_POLLING_RXEQ: natural := SEC_LTSSM + 48;
        constant LTSSM_POLLING_ACT : natural := SEC_LTSSM + 64;
        constant LTSSM_POLLING_CFG : natural := SEC_LTSSM + 96;
        constant LTSSM_POLLING_IDLE: natural := SEC_LTSSM + 128;
        constant LTSSM_U0          : natural := SEC_LTSSM + 160;
        constant LTSSM_RECOVERY    : natural := SEC_LTSSM + 192;
        constant LTSSM_DISABLED    : natural := SEC_LTSSM + 224;
        constant LTSSM_U1          : natural := SEC_LTSSM + 256;
        constant LTSSM_U2          : natural := SEC_LTSSM + 288;
        constant LTSSM_U3          : natural := SEC_LTSSM + 320;
        constant LTSSM_HOT_RESET   : natural := SEC_LTSSM + 352;
        constant LTSSM_LOOPBACK    : natural := SEC_LTSSM + 384;
        constant LTSSM_COMPLIANCE  : natural := SEC_LTSSM + 416;

        -----------------------------------------------------------------------
        -- EP0 entry points (relative to SEC_EP0)
        -----------------------------------------------------------------------
        constant EP0_INIT        : natural := SEC_EP0 + 0;
        constant EP0_PROCESS_TRB : natural := SEC_EP0 + 16;
        constant EP0_SETUP_STAGE : natural := SEC_EP0 + 64;
        constant EP0_DATA_STAGE  : natural := SEC_EP0 + 128;
        constant EP0_STATUS_STAGE: natural := SEC_EP0 + 192;
        constant EP0_WAIT_ACK    : natural := SEC_EP0 + 256;
        constant EP0_EMIT_EVENT  : natural := SEC_EP0 + 320;
        constant EP0_ERROR       : natural := SEC_EP0 + 384;
        constant EP0_DONE        : natural := SEC_EP0 + 448;

        -----------------------------------------------------------------------
        -- INT_IN entry points (relative to SEC_INT_IN)
        -----------------------------------------------------------------------
        constant INT_INIT          : natural := SEC_INT_IN + 0;
        constant INT_PROCESS_TRB   : natural := SEC_INT_IN + 16;
        constant INT_SEND_IN_TP    : natural := SEC_INT_IN + 64;
        constant INT_WAIT_RESPONSE : natural := SEC_INT_IN + 128;
        constant INT_HANDLE_DATA   : natural := SEC_INT_IN + 192;
        constant INT_HANDLE_NRDY   : natural := SEC_INT_IN + 256;
        constant INT_HANDLE_ERDY   : natural := SEC_INT_IN + 288;
        constant INT_EMIT_EVENT    : natural := SEC_INT_IN + 320;
        constant INT_ERROR         : natural := SEC_INT_IN + 384;
        constant INT_DONE          : natural := SEC_INT_IN + 448;

        -----------------------------------------------------------------------
        -- BULK entry points (relative to SEC_BULK)
        -----------------------------------------------------------------------
        constant BULK_INIT         : natural := SEC_BULK + 0;
        constant BULK_FETCH_TRB    : natural := SEC_BULK + 16;
        constant BULK_CHECK_LINK   : natural := SEC_BULK + 48;
        constant BULK_CALC_BURST   : natural := SEC_BULK + 80;
        constant BULK_START_SHOVEL : natural := SEC_BULK + 112;
        constant BULK_ADVANCE      : natural := SEC_BULK + 144;
        constant BULK_POST_EVENT   : natural := SEC_BULK + 176;
        constant BULK_DONE         : natural := SEC_BULK + 208;
        constant BULK_ERROR        : natural := SEC_BULK + 224;

        -----------------------------------------------------------------------
        -- CMD entry points (relative to SEC_CMD)
        -----------------------------------------------------------------------
        constant CMD_FETCH_TRB     : natural := SEC_CMD + 0;
        constant CMD_DISPATCH      : natural := SEC_CMD + 24;
        constant CMD_ENABLE_SLOT   : natural := SEC_CMD + 48;
        constant CMD_DISABLE_SLOT  : natural := SEC_CMD + 72;
        constant CMD_ADDRESS_DEV   : natural := SEC_CMD + 88;
        constant CMD_CONFIGURE_EP  : natural := SEC_CMD + 112;
        constant CMD_RESET_EP      : natural := SEC_CMD + 128;
        constant CMD_STOP_RING     : natural := SEC_CMD + 144;
        constant CMD_SET_DEQ       : natural := SEC_CMD + 160;
        constant CMD_NOOP          : natural := SEC_CMD + 176;
        constant CMD_POST_EVENT    : natural := SEC_CMD + 184;
        constant CMD_ADVANCE       : natural := SEC_CMD + 200;
        constant CMD_CHECK_LINK    : natural := SEC_CMD + 216;
        constant CMD_DONE          : natural := SEC_CMD + 232;
        constant CMD_FETCH_FTRB    : natural := SEC_CMD + 14;   -- past DMEM load
        constant CMD_EVT_INIT      : natural := SEC_CMD + 238;

        -----------------------------------------------------------------------
        -- Completion codes (xHCI Table 130)
        -----------------------------------------------------------------------
        constant CC_SUCCESS        : natural := 1;
        constant CC_USB_TRANS_ERR  : natural := 4;
        constant CC_TRB_ERR        : natural := 5;
        constant CC_STALL_ERR      : natural := 6;
        constant CC_NO_SLOTS_ERR   : natural := 9;

        -----------------------------------------------------------------------
        -- TRB field positions (within 128-bit TRB)
        -----------------------------------------------------------------------
        constant TRB_DATA_PTR_LO   : natural := 0;
        constant TRB_LEN_LO        : natural := 64;
        constant TRB_CYCLE_BIT     : natural := 96;
        constant TRB_CHAIN_BIT     : natural := 100;
        constant TRB_IDT_BIT       : natural := 102;
        constant TRB_TYPE_LO       : natural := 106;
        constant TRB_IOC_BIT       : natural := 101;  -- Interrupt on Completion
        constant TRB_LINK_TOGGLE   : natural := 97;   -- Link TRB toggle cycle bit
        constant TRB_TRT_LO        : natural := 112;
        constant TRB_DIR_BIT       : natural := 112;
        constant TRB_EP_ID_LO     : natural := 112;  -- DW3 bits [20:16] (5 bits)
        constant TRB_SLOT_ID_LO   : natural := 120;  -- DW3 bits [31:24] (8 bits)

        -----------------------------------------------------------------------
        -- USB 3.0 packet types
        -----------------------------------------------------------------------
        constant USB3_PKT_ACK      : natural := 1;
        constant USB3_PKT_DATA     : natural := 9;
        constant USB3_PKT_STATUS   : natural := 4;
        constant USB3_PKT_NRDY     : natural := 2;
        constant USB3_PKT_STALL    : natural := 5;
        constant USB3_PKT_ERDY     : natural := 3;

        -----------------------------------------------------------------------
        -- Timeouts
        -----------------------------------------------------------------------
        constant ACK_TIMEOUT       : natural := 32;
        constant RESPONSE_TIMEOUT  : natural := 64;
        constant ERDY_TIMEOUT      : natural := 256;
        constant LFPS_TIMEOUT      : integer := TIMEOUT_POLLING_LFPS;
        constant TRAINING_TIMEOUT  : integer := TIMEOUT_POLLING_ACTIVE;
        constant RECOVERY_TIMEOUT_C: integer := TIMEOUT_RECOVERY;
        constant SKP_INTERVAL      : integer := SKP_INSERT_INTERVAL;

        -----------------------------------------------------------------------
        -- TS thresholds
        -----------------------------------------------------------------------
        constant TS1_THRESH_POLL   : integer := TS1_COUNT_POLLING;
        constant TS2_THRESH_POLL   : integer := TS2_COUNT_POLLING;
        constant TS1_THRESH_REC    : integer := TS1_COUNT_RECOVERY;
        constant TS2_THRESH_REC    : integer := TS2_COUNT_RECOVERY;

        -- Additional saved register aliases for LTSSM/EP0/INT_IN
        constant REG_SLOT       : natural := 8;   -- s0
        constant REG_EP         : natural := 9;   -- s1
        constant REG_TR_PTR_LO  : natural := 18;  -- s2
        constant REG_TR_PTR_HI  : natural := 19;  -- s3
        constant REG_TRB_TYPE   : natural := 20;  -- s4
        constant REG_TRB_LEN    : natural := 21;  -- s5
        constant REG_DATA_DIR   : natural := 22;  -- s6
        constant REG_SEQ_NUM    : natural := 23;  -- s7
        constant REG_DEV_ADDR   : natural := 24;  -- s8
        constant REG_STATUS     : natural := 25;  -- s9
        constant REG_CYCLE_BIT  : natural := 26;  -- s10
        constant REG_DATA_PTR_LO: natural := 27;  -- s11

        variable rom : usb_ucode_t := (others => rv_nop);
        variable idx : natural;
        -- Label variables for branch patching
        variable lbl_loop : natural;
        variable lbl_target : natural;

    begin
        -----------------------------------------------------------------------
        -- MAIN DISPATCH (words 0-63): Event-driven main loop
        -- On reset: initialize, start LTSSM, then WAIT_EVT
        -----------------------------------------------------------------------

        -- L_INIT (word 0): One-time initialization
        rom(0) := rv_li(REG_SEQ_NUM, 0);         -- Sequence number = 0
        rom(1) := rv_li(REG_DEV_ADDR, 0);         -- Device address = 0
        rom(2) := rv_li(REG_STATUS, CC_SUCCESS);   -- Default status
        rom(3) := rv_li(REG_CYCLE_BIT, 1);         -- Expected cycle bit
        rom(4) := rv_li(REG_EP, 0);                -- Default EP0
        rom(5) := rv_li(S2, 0);                    -- Clear scratch
        rom(6) := rv_li(S3, 0);                    -- Clear scratch
        -- Jump to LTSSM reset (link training first)
        rom(7) := rv_j(woff(LTSSM_RESET - 7));

        -- L_MAIN_WAIT (word 8): Wait for events
        -- Event mask: doorbell | LFPS | hpkt_rx | link_error | timer | link_state
        rom(8)  := rv_li(T0, (2**USB_EVT_DOORBELL) +
                              (2**USB_EVT_LFPS_RX_DETECT) +
                              (2**USB_EVT_HPKT_RX_PEND) +
                              (2**USB_EVT_LINK_ERROR) +
                              (2**USB_EVT_TIMER_EXPIRED) +
                              (2**USB_EVT_LINK_STATE_CHG) +
                              (2**USB_EVT_PORT_RESET) +
                              (2**USB_EVT_WAKE_DETECT));
        rom(9)  := usb_wait_evt(T0);
        -- Read matched events
        rom(10) := usb_csrs(T0, USB_CSR_LAST_EVT_MATCH);
        rom(11) := rv_j(woff(L_EVT_DISPATCH - 11));

        -- L_EVT_DISPATCH (word 12): Dispatch based on matched events in T0
        -- Check doorbell first (highest priority for command processing)
        rom(12) := rv_li(T1, 2**USB_EVT_DOORBELL);
        rom(13) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(14) := rv_bnez(T2, woff(L_DOORBELL_HANDLER - 14));
        -- Check link state change / LFPS
        rom(15) := rv_li(T1, (2**USB_EVT_LFPS_RX_DETECT) + (2**USB_EVT_LINK_STATE_CHG));
        rom(16) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(17) := rv_bnez(T2, woff(L_LINK_HANDLER - 17));
        -- Check port reset
        rom(18) := rv_li(T1, 2**USB_EVT_PORT_RESET);
        rom(19) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(20) := rv_bnez(T2, woff(LTSSM_RESET - 20));
        -- Check wake
        rom(21) := rv_li(T1, 2**USB_EVT_WAKE_DETECT);
        rom(22) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_AND, T0, T1, RV_FUNCT7_NORMAL);
        rom(23) := rv_bnez(T2, woff(LTSSM_RECOVERY - 23));

        -- L_DOORBELL_HANDLER (word 24): Process doorbell event
        -- Read doorbell target to determine endpoint
        rom(24) := usb_csrs(T0, USB_CSR_DOORBELL_TARGET);
        rom(25) := usb_csrs(REG_SLOT, USB_CSR_DOORBELL_SLOT);
        -- Clear doorbell pending
        rom(26) := rv_li(T1, 1);
        rom(27) := usb_csrw(USB_CSR_DOORBELL_CTRL, T1);
        -- Check slot: 0 = HC command ring, >0 = device EP
        -- (beqz would overflow B-type range to CMD_FETCH_TRB; use bnez+j)
        rom(28) := rv_bnez(REG_SLOT, woff(30 - 28));
        rom(29) := rv_j(woff(CMD_FETCH_TRB - 29));
        -- Check EP: 0 = EP0 control, 1 = INT IN, 2+ = bulk
        rom(30) := rv_beqz(T0, woff(EP0_PROCESS_TRB - 30));
        rom(31) := rv_mv(REG_EP, T0);
        rom(32) := rv_li(T1, 1);
        -- (beq would overflow B-type range to INT_PROCESS_TRB; use bne+j)
        rom(33) := rv_bne(T0, T1, woff(35 - 33));
        rom(34) := rv_j(woff(INT_PROCESS_TRB - 34));
        -- EP >= 2 → bulk handler
        rom(35) := rv_j(woff(BULK_INIT - 35));

        -- Words 36-37: reserved

        -- L_LINK_HANDLER (word 38): Link layer event dispatch
        -- Read link state to determine what happened
        rom(38) := usb_csrs(T0, USB_CSR_LINK_STATE);
        -- If link is in U0, go to main wait (normal operation)
        rom(39) := rv_li(T1, LTSSM_ST_U0);
        rom(40) := rv_b_type(RV_FUNCT3_BEQ, T0, T1, woff(L_MAIN_WAIT - 40));
        -- Otherwise trigger recovery
        rom(41) := rv_j(woff(LTSSM_RECOVERY - 41));

        -- Words 42-47: reserved for main dispatch expansion

        -- Default: return to wait (catch-all for unhandled events)
        rom(42) := rv_j(woff(L_MAIN_WAIT - 42));

        -----------------------------------------------------------------------
        -- INTR_MOD_CHECK (words 48-63): Interrupt moderation subroutine
        -- Called via JAL RA after each EEVT. Checks moderation interval
        -- before posting interrupt. Returns via JALR x0, RA, 0 (RET).
        -- Clobbers: T0, T1, T2, A0, A1
        -----------------------------------------------------------------------
        idx := INTR_MOD_CHECK;
        -- Load moderation interval and last MSI time from DMEM
        rom(idx) := rv_li(T0, DMEM_INTR_STATE * 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, T1, RV_FUNCT3_LW_SW, T0, 0);  -- interval
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, T2, RV_FUNCT3_LW_SW, T0, 4);  -- last_msi_time
        idx := idx + 1;
        rom(idx) := rv_nop;  -- load-use latency
        idx := idx + 1;
        -- Read current cycle count
        rom(idx) := usb_csrs(A0, USB_CSR_CYCLE_LO);
        idx := idx + 1;
        -- elapsed = cycle_count - last_msi_time
        rom(idx) := rv_r_type(RV_OP_OP, A1, RV_FUNCT3_ADD_SUB, A0, T2, RV_FUNCT7_ALT);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- If interval == 0, always post immediately
        lbl_target := idx + 3;  -- post_int label
        rom(idx) := rv_beqz(T1, woff(lbl_target - idx));
        idx := idx + 1;
        -- If elapsed < interval, skip (batch events)
        lbl_target := idx + 5;  -- skip_int (return without posting)
        rom(idx) := rv_b_type(RV_FUNCT3_BLTU, A1, T1,
                              woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- post_int (lbl_target): Post interrupt
        rom(idx) := usb_post_int(0);
        idx := idx + 1;
        -- Store current cycle as last_msi_time
        rom(idx) := rv_sw(A0, T0, 4);
        idx := idx + 1;
        -- Return to caller
        rom(idx) := rv_i_type(RV_OP_JALR, 0, RV_FUNCT3_ADD_SUB, RA, 0);
        idx := idx + 1;
        -- skip_int: Return without posting
        rom(idx) := rv_i_type(RV_OP_JALR, 0, RV_FUNCT3_ADD_SUB, RA, 0);

        -----------------------------------------------------------------------
        -- LTSSM SECTION (words 64-575)
        -- USB 3.0 Link Training and Status State Machine
        -----------------------------------------------------------------------

        -- LTSSM_RESET (word 64): Initial reset entry
        idx := LTSSM_RESET;
        rom(idx) := rv_li(A0, to_integer(unsigned(LTSSM_SS_DISABLED)));
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        -- Initialize credits
        rom(idx) := rv_li(A0, 4);
        idx := idx + 1;
        rom(idx) := link_credit_wr(A0, 0);  -- HP credits
        idx := idx + 1;
        rom(idx) := link_credit_wr(A0, 1);  -- DP credits
        idx := idx + 1;
        -- Clear counters
        rom(idx) := rv_li(S0, 0);  -- TS1 count
        idx := idx + 1;
        rom(idx) := rv_li(S1, 0);  -- TS2 count
        idx := idx + 1;
        rom(idx) := rv_li(S2, 0);  -- Timeout
        idx := idx + 1;
        -- Jump to Rx.Detect
        rom(idx) := rv_j(woff(LTSSM_RX_DETECT - idx));

        -- LTSSM_RX_DETECT (word 80): Receiver detection
        idx := LTSSM_RX_DETECT;
        rom(idx) := rv_li(A0, to_integer(unsigned(LTSSM_RX_DETECT_ACTIVE)));
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := link_physts(T0);
        idx := idx + 1;
        -- Assume receiver detected, go to Polling
        rom(idx) := rv_j(woff(LTSSM_POLLING_LFPS - idx));

        -- LTSSM_POLLING_LFPS (word 96): Send/receive LFPS
        idx := LTSSM_POLLING_LFPS;
        rom(idx) := rv_li(A0, LTSSM_ST_POLLING_LFPS);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := rv_li(S2, LFPS_TIMEOUT);
        idx := idx + 1;
        rom(idx) := rv_li(A0, to_integer(unsigned(LFPS_TYPE_POLLING)));
        idx := idx + 1;
        rom(idx) := link_lfps_tx(A0);
        idx := idx + 1;
        -- Poll loop
        lbl_loop := idx;
        rom(idx) := link_lfps_rx(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 8);  -- detected bit
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(T1, woff(LTSSM_POLLING_RXEQ - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S2, RV_FUNCT3_ADD_SUB, S2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(S2, woff(lbl_loop - idx));
        idx := idx + 1;
        -- Timeout → disabled
        rom(idx) := rv_j(woff(LTSSM_DISABLED - idx));

        -- LTSSM_POLLING_RXEQ (word 112): Skip to Active
        idx := LTSSM_POLLING_RXEQ;
        rom(idx) := rv_li(A0, LTSSM_ST_POLLING_RXEQ);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := rv_li(S0, 0);
        idx := idx + 1;
        rom(idx) := rv_li(S1, 0);
        idx := idx + 1;
        rom(idx) := rv_li(S2, TRAINING_TIMEOUT);
        idx := idx + 1;
        rom(idx) := rv_j(woff(LTSSM_POLLING_ACT - idx));

        -- LTSSM_POLLING_ACT (word 128): Send TS1, count received TS1s
        idx := LTSSM_POLLING_ACT;
        rom(idx) := rv_li(A0, LTSSM_ST_POLLING_ACTIVE);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := rv_li(S3, 0);  -- training control
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := link_ts_tx(false, S3);
        idx := idx + 1;
        rom(idx) := link_ts_rx(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, 8);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S0, RV_FUNCT3_AND, T1, 255);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_li(A1, TS1_THRESH_POLL);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bgt(S0, A1, woff(LTSSM_POLLING_CFG - idx));
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, S0, A1, woff(LTSSM_POLLING_CFG - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S2, RV_FUNCT3_ADD_SUB, S2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(S2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(LTSSM_DISABLED - idx));

        -- LTSSM_POLLING_CFG (word 160): Send TS2, count TS2s
        idx := LTSSM_POLLING_CFG;
        rom(idx) := rv_li(A0, LTSSM_ST_POLLING_CONFIG);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := rv_li(S1, 0);
        idx := idx + 1;
        rom(idx) := rv_li(S2, TRAINING_TIMEOUT);
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := link_ts_tx(true, S3);
        idx := idx + 1;
        rom(idx) := link_ts_rx(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S1, RV_FUNCT3_AND, T0, 255);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_li(A1, TS2_THRESH_POLL);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bgt(S1, A1, woff(LTSSM_POLLING_IDLE - idx));
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, S1, A1, woff(LTSSM_POLLING_IDLE - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S2, RV_FUNCT3_ADD_SUB, S2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(S2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(LTSSM_DISABLED - idx));

        -- LTSSM_POLLING_IDLE (word 192): Brief idle before U0
        idx := LTSSM_POLLING_IDLE;
        rom(idx) := rv_li(A0, LTSSM_ST_POLLING_IDLE);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := rv_li(A0, 4);
        idx := idx + 1;
        rom(idx) := link_credit_wr(A0, 0);
        idx := idx + 1;
        rom(idx) := link_credit_wr(A0, 1);
        idx := idx + 1;
        rom(idx) := rv_j(woff(LTSSM_U0 - idx));

        -- LTSSM_U0 (word 224): Link up — jump to main event loop
        idx := LTSSM_U0;
        rom(idx) := rv_li(A0, LTSSM_ST_U0);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        -- Link is up, transition to main WAIT_EVT loop
        rom(idx) := rv_j(woff(L_MAIN_WAIT - idx));

        -- LTSSM_RECOVERY (word 256): Recovery state
        idx := LTSSM_RECOVERY;
        rom(idx) := rv_li(A0, LTSSM_ST_RECOVERY_ACTIVE);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := rv_li(S0, 0);
        idx := idx + 1;
        rom(idx) := rv_li(S2, RECOVERY_TIMEOUT_C);
        idx := idx + 1;
        rom(idx) := rv_li(S3, 0);
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := link_ts_tx(false, S3);
        idx := idx + 1;
        rom(idx) := link_ts_rx(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SRL_SRA, T0, 8);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S0, RV_FUNCT3_AND, T1, 255);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_li(A1, TS1_THRESH_REC);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Threshold met → send TS2 briefly then back to U0
        lbl_target := idx + 7;  -- after timeout check
        rom(idx) := rv_bgt(S0, A1, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, S0, A1, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, S2, RV_FUNCT3_ADD_SUB, S2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(S2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(LTSSM_DISABLED - idx));
        idx := idx + 1;
        rom(idx) := rv_nop;  -- padding to lbl_target
        idx := idx + 1;
        -- Recovery.Config: send a few TS2s then go to U0
        rom(idx) := rv_li(T2, TS2_THRESH_REC);
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := link_ts_tx(true, S3);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(T2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(LTSSM_U0 - idx));

        -- LTSSM_DISABLED (word 288): Error halt
        idx := LTSSM_DISABLED;
        rom(idx) := rv_li(A0, to_integer(unsigned(LTSSM_SS_DISABLED)));
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := usb_halt;

        -- U1/U2/U3 states: skeleton (halt for now, will port in Phase 2)
        idx := LTSSM_U1;
        rom(idx) := rv_li(A0, LTSSM_ST_U1);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := usb_halt;

        idx := LTSSM_U2;
        rom(idx) := rv_li(A0, LTSSM_ST_U2);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := usb_halt;

        idx := LTSSM_U3;
        rom(idx) := rv_li(A0, LTSSM_ST_U3);
        idx := idx + 1;
        rom(idx) := link_state_wr(A0);
        idx := idx + 1;
        rom(idx) := usb_halt;

        -- Hot Reset / Loopback / Compliance: skeleton
        idx := LTSSM_HOT_RESET;
        rom(idx) := usb_halt;

        idx := LTSSM_LOOPBACK;
        rom(idx) := usb_halt;

        idx := LTSSM_COMPLIANCE;
        rom(idx) := usb_halt;

        -----------------------------------------------------------------------
        -- EP0 SECTION (words 576-1087)
        -- USB 3.0 Control Transfer protocol on EP0
        -----------------------------------------------------------------------

        -- EP0_INIT (word 576): Initialize EP0 state
        idx := EP0_INIT;
        rom(idx) := rv_li(REG_SEQ_NUM, 0);
        idx := idx + 1;
        rom(idx) := rv_li(REG_DEV_ADDR, 0);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_li(REG_CYCLE_BIT, 1);
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_DONE - idx));

        -- EP0_PROCESS_TRB (word 592): Fetch and dispatch TRB
        idx := EP0_PROCESS_TRB;
        rom(idx) := rv_li(REG_EP, 0);
        idx := idx + 1;
        rom(idx) := usb_lctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        -- Wait for context load
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Read per-EP state from context scratches
        rom(idx) := usb_csrs(REG_TR_PTR_LO, USB_CSR_CTX_SCRATCH0);
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_TR_PTR_HI, USB_CSR_CTX_SCRATCH1);
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_CYCLE_BIT, USB_CSR_CTX_SCRATCH2);
        idx := idx + 1;
        -- Fetch TRB
        rom(idx) := usb_ftrb(T0, REG_TR_PTR_LO);
        idx := idx + 1;
        -- Wait for AXI
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        -- Extract TRB type
        rom(idx) := usb_fext(REG_TRB_TYPE, TRB_TYPE_LO, 6);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Check cycle bit
        rom(idx) := usb_fext(T0, TRB_CYCLE_BIT, 1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BNE, T0, REG_CYCLE_BIT,
                              woff(EP0_DONE - idx));
        idx := idx + 1;
        -- Extract transfer length
        rom(idx) := usb_fext(REG_TRB_LEN, TRB_LEN_LO, 17);
        idx := idx + 1;
        -- Extract data pointer
        rom(idx) := usb_fext(REG_DATA_PTR_LO, TRB_DATA_PTR_LO, 32);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Dispatch: SETUP=2, DATA=3, STATUS=4
        rom(idx) := rv_li(T1, XHCI_TRB_SETUP);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(EP0_SETUP_STAGE - idx));
        idx := idx + 1;
        rom(idx) := rv_li(T1, XHCI_TRB_DATA);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(EP0_DATA_STAGE - idx));
        idx := idx + 1;
        rom(idx) := rv_li(T1, XHCI_TRB_STATUS);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(EP0_STATUS_STAGE - idx));
        idx := idx + 1;
        -- Unknown TRB type
        rom(idx) := rv_li(REG_STATUS, CC_TRB_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_ERROR - idx));

        -- EP0_SETUP_STAGE (word 640): Build and send SETUP packet
        idx := EP0_SETUP_STAGE;
        -- Build DP header word 0: type=DATA(9) | dev_addr<<25
        rom(idx) := rv_li(T0, USB3_PKT_DATA);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, REG_DEV_ADDR, 25);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_start(A0);
        idx := idx + 1;
        -- Word 1: SeqNum<<13 | Setup(bit19) | EOB(bit18)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, REG_SEQ_NUM, 13);
        idx := idx + 1;
        rom(idx) := rv_u_type(RV_OP_LUI, T1, 16#000C0#);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A1, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A1, 1);
        idx := idx + 1;
        -- Word 2: DataLen=8, LPF
        rom(idx) := rv_li(T0, 8);
        idx := idx + 1;
        rom(idx) := rv_u_type(RV_OP_LUI, T1, 16#00200#);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A2, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A2, 2);
        idx := idx + 1;
        -- Extract SETUP data from TRB
        rom(idx) := usb_fext(A0, 0, 32);
        idx := idx + 1;
        rom(idx) := usb_fext(A1, 32, 32);
        idx := idx + 1;
        -- Store to DMEM scratch
        rom(idx) := rv_li(T0, DMEM_EP0_SCRATCH * 4);
        idx := idx + 1;
        rom(idx) := rv_sw(A0, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_sw(A1, T0, 4);
        idx := idx + 1;
        -- Send via DMA
        rom(idx) := rv_li(T0, DMEM_EP0_SCRATCH * 4);
        idx := idx + 1;
        rom(idx) := rv_li(T1, 8);
        idx := idx + 1;
        rom(idx) := usb_shvl_s(T0, T1, '1');
        idx := idx + 1;
        rom(idx) := usb_shvl_w;
        idx := idx + 1;
        -- Increment sequence number
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SEQ_NUM, RV_FUNCT3_ADD_SUB, REG_SEQ_NUM, 1);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SEQ_NUM, RV_FUNCT3_AND, REG_SEQ_NUM, 31);
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_WAIT_ACK - idx));

        -- EP0_DATA_STAGE (word 704): Full Chapter 9 dispatch
        -- On entry: REG_DATA_PTR_LO = host buffer, REG_TRB_LEN = transfer length
        -- SETUP data was stored in DMEM_EP0_SCRATCH by SETUP_STAGE
        idx := EP0_DATA_STAGE;
        -- Load SETUP dword 0: bmRequestType[7:0] | bRequest[15:8] | wValue[31:16]
        rom(idx) := rv_li(T0, DMEM_EP0_SCRATCH * 4);
        idx := idx + 1;
        rom(idx) := rv_lw(A0, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Extract bRequest (bits 15:8)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SRL_SRA, A0, 8);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_AND, T0, 16#FF#);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Dispatch on bRequest
        rom(idx) := rv_li(T1, 6);  -- GET_DESCRIPTOR
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 20;  -- GET_DESC handler
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_li(T1, 0);  -- GET_STATUS
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 50;  -- GET_STATUS handler
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1, woff(lbl_target - idx));
        idx := idx + 1;
        -- All other requests with DATA stage: simple DMA transfer
        rom(idx) := usb_fext(REG_DATA_DIR, TRB_DIR_BIT, 1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := usb_shvl_s(REG_DATA_PTR_LO, REG_TRB_LEN, '0');
        idx := idx + 1;
        rom(idx) := usb_shvl_w;
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_WAIT_ACK - idx));
        idx := idx + 1;

        -- GET_DESC handler (EP0_DATA_STAGE + 20, word 724)
        idx := EP0_DATA_STAGE + 20;
        -- Extract descriptor type = wValue high byte (bits 31:24 of SETUP dword 0)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SRL_SRA, A0, 24);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Dispatch on descriptor type
        rom(idx) := rv_li(T1, 1);  -- DEVICE descriptor
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 30;  -- DESC_DEVICE
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_li(T1, 2);  -- CONFIGURATION descriptor
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 33;  -- DESC_CONFIG
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_li(T1, 3);  -- STRING descriptor
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 36;  -- DESC_STRING
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1, woff(lbl_target - idx));
        idx := idx + 1;
        -- Unknown descriptor type: STALL
        rom(idx) := rv_li(REG_STATUS, CC_STALL_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_ERROR - idx));
        idx := idx + 1;

        -- DESC_DEVICE (EP0_DATA_STAGE + 30, word 734)
        idx := EP0_DATA_STAGE + 30;
        rom(idx) := rv_li(T0, DMEM_DEV_DESC_BASE);  -- DMEM base (word addr)
        idx := idx + 1;
        rom(idx) := rv_li(T1, 5);  -- 5 dwords (20 bytes, covers 18-byte descriptor)
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 39;  -- SEND_DESC
        rom(idx) := rv_j(woff(lbl_target - idx));
        idx := idx + 1;

        -- DESC_CONFIG (EP0_DATA_STAGE + 33, word 737)
        idx := EP0_DATA_STAGE + 33;
        rom(idx) := rv_li(T0, DMEM_CFG_DESC_BASE);  -- DMEM base
        idx := idx + 1;
        rom(idx) := rv_li(T1, 9);  -- 9 dwords (36 bytes, covers 34-byte descriptor)
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 39;  -- SEND_DESC
        rom(idx) := rv_j(woff(lbl_target - idx));
        idx := idx + 1;

        -- DESC_STRING (EP0_DATA_STAGE + 36, word 740)
        idx := EP0_DATA_STAGE + 36;
        rom(idx) := rv_li(T0, DMEM_STR0_BASE);  -- String 0 (language ID)
        idx := idx + 1;
        rom(idx) := rv_li(T1, 1);  -- 1 dword (4 bytes)
        idx := idx + 1;
        lbl_target := EP0_DATA_STAGE + 39;  -- SEND_DESC
        rom(idx) := rv_j(woff(lbl_target - idx));
        idx := idx + 1;

        -- SEND_DESC (EP0_DATA_STAGE + 39, word 743)
        -- T0 = DMEM base (word addr), T1 = dword count
        idx := EP0_DATA_STAGE + 39;
        rom(idx) := usb_csrw(USB_CSR_DMEM_DMA_BASE, T0);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_DMA_ADDR_LO, REG_DATA_PTR_LO);
        idx := idx + 1;
        rom(idx) := usb_dmem_dma(T1);
        idx := idx + 1;
        -- Wait for DMA completion
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_j(woff(EP0_WAIT_ACK - idx));
        idx := idx + 1;

        -- GET_STATUS handler (EP0_DATA_STAGE + 50, word 754)
        idx := EP0_DATA_STAGE + 50;
        -- Write 0x0001 (self-powered) to DMEM scratch
        rom(idx) := rv_li(T0, DMEM_EP0_SCRATCH * 4);
        idx := idx + 1;
        rom(idx) := rv_li(T1, 1);  -- 0x0001
        idx := idx + 1;
        rom(idx) := rv_sw(T1, T0, 0);
        idx := idx + 1;
        -- DMA scratch to host buffer
        rom(idx) := rv_li(T2, DMEM_EP0_SCRATCH);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_DMEM_DMA_BASE, T2);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_DMA_ADDR_LO, REG_DATA_PTR_LO);
        idx := idx + 1;
        rom(idx) := rv_li(T1, 1);  -- 1 dword
        idx := idx + 1;
        rom(idx) := usb_dmem_dma(T1);
        idx := idx + 1;
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_j(woff(EP0_WAIT_ACK - idx));

        -- EP0_STATUS_STAGE (word 768): skeleton
        idx := EP0_STATUS_STAGE;
        rom(idx) := rv_li(T1, USB3_PKT_STATUS);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_SLL, REG_DEV_ADDR, 25);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_OR, T1, T2, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_start(A0);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A1, RV_FUNCT3_SLL, REG_SEQ_NUM, 13);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A1, 1);
        idx := idx + 1;
        rom(idx) := rv_u_type(RV_OP_LUI, A2, 16#00200#);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A2, 2);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SEQ_NUM, RV_FUNCT3_ADD_SUB, REG_SEQ_NUM, 1);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SEQ_NUM, RV_FUNCT3_AND, REG_SEQ_NUM, 31);
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_WAIT_ACK - idx));

        -- EP0_WAIT_ACK (word 832): Wait for ACK/NRDY/STALL
        idx := EP0_WAIT_ACK;
        rom(idx) := rv_li(T2, ACK_TIMEOUT);
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := hpkt_rx_poll(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        lbl_target := idx + 5;  -- response_received label
        rom(idx) := rv_bnez(T0, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(T2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_USB_TRANS_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_ERROR - idx));
        idx := idx + 1;
        -- response_received (lbl_target):
        rom(idx) := hpkt_rx_data(T0, 0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_AND, T0, 31);
        idx := idx + 1;
        -- ACK check
        rom(idx) := rv_li(T1, USB3_PKT_ACK);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1,
                              woff(EP0_EMIT_EVENT - idx));
        idx := idx + 1;
        -- STALL check
        rom(idx) := rv_li(T1, USB3_PKT_STALL);
        idx := idx + 1;
        lbl_target := idx + 2;  -- STALL handler
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1,
                              woff(lbl_target - idx));
        idx := idx + 1;
        -- Other → success
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_EMIT_EVENT - idx));
        idx := idx + 1;
        -- STALL handler (lbl_target)
        rom(idx) := rv_li(REG_STATUS, CC_STALL_ERR);
        idx := idx + 1;
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_EMIT_EVENT - idx));

        -- EP0_EMIT_EVENT (word 896): Emit completion event
        idx := EP0_EMIT_EVENT;
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_TRANSFER_EVENT);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        -- Wait for write
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        -- Check interrupt moderation, post if due
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        -- Advance dequeue pointer
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_TR_PTR_LO, RV_FUNCT3_ADD_SUB, REG_TR_PTR_LO, 16);
        idx := idx + 1;
        -- Check chain (RTRB+ANDI: avoids FEXT barrel shifter for mid-word bits)
        rom(idx) := usb_rtrb(T0, 3);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 16);
        idx := idx + 1;
        rom(idx) := rv_bnez(T1, woff(EP0_PROCESS_TRB - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_DONE - idx));

        -- EP0_ERROR (word 960):
        idx := EP0_ERROR;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_TRANSFER_EVENT);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        for i in 0 to 1 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(EP0_DONE - idx));

        -- EP0_DONE (word 1024): Save state and return to main loop
        idx := EP0_DONE;
        -- Save updated dequeue pointer and cycle bit to context RAM
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH0, REG_TR_PTR_LO);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH1, REG_TR_PTR_HI);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH2, REG_CYCLE_BIT);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH3, REG_SEQ_NUM);
        idx := idx + 1;
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(L_MAIN_WAIT - idx));

        -----------------------------------------------------------------------
        -- INT_IN SECTION (words 1088-1599)
        -- USB 3.0 Interrupt IN transfers
        -----------------------------------------------------------------------

        -- INT_INIT (word 1088): Initialize INT state
        idx := INT_INIT;
        rom(idx) := rv_li(REG_SEQ_NUM, 0);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_li(REG_CYCLE_BIT, 1);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_DONE - idx));

        -- INT_PROCESS_TRB (word 1104): Load context, fetch and validate TRB
        idx := INT_PROCESS_TRB;
        rom(idx) := usb_lctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        -- Wait for context load, then read per-EP state
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_TR_PTR_LO, USB_CSR_CTX_SCRATCH0);
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_TR_PTR_HI, USB_CSR_CTX_SCRATCH1);
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_CYCLE_BIT, USB_CSR_CTX_SCRATCH2);
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_SEQ_NUM, USB_CSR_CTX_SCRATCH3);
        idx := idx + 1;
        rom(idx) := usb_ftrb(T0, REG_TR_PTR_LO);
        idx := idx + 1;
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := usb_fext(REG_TRB_TYPE, TRB_TYPE_LO, 6);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := usb_fext(T0, TRB_CYCLE_BIT, 1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BNE, T0, REG_CYCLE_BIT,
                              woff(INT_DONE - idx));
        idx := idx + 1;
        rom(idx) := usb_fext(REG_TRB_LEN, TRB_LEN_LO, 17);
        idx := idx + 1;
        rom(idx) := usb_fext(REG_DATA_PTR_LO, TRB_DATA_PTR_LO, 32);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Check Normal TRB type
        rom(idx) := rv_li(T1, XHCI_TRB_NORMAL);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(INT_SEND_IN_TP - idx));
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_TRB_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_ERROR - idx));

        -- INT_SEND_IN_TP (word 1152): Send IN transaction packet
        idx := INT_SEND_IN_TP;
        rom(idx) := rv_li(T0, USB3_PKT_ACK);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, REG_DEV_ADDR, 25);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_start(A0);
        idx := idx + 1;
        -- Word 1: EP<<4 | NumP=1<<8 | SeqNum<<13
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, REG_EP, 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_OR, T0, 16#100#);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, REG_SEQ_NUM, 13);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A1, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A1, 1);
        idx := idx + 1;
        rom(idx) := rv_li(A2, 16#40#);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A2, 2);
        idx := idx + 1;
        -- Wait TX complete
        lbl_loop := idx;
        rom(idx) := hpkt_tx_poll(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_beqz(T0, woff(lbl_loop - idx));
        idx := idx + 1;
        -- Increment seq
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SEQ_NUM, RV_FUNCT3_ADD_SUB, REG_SEQ_NUM, 1);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SEQ_NUM, RV_FUNCT3_AND, REG_SEQ_NUM, 31);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_WAIT_RESPONSE - idx));

        -- INT_WAIT_RESPONSE (word 1216): Wait for device response
        idx := INT_WAIT_RESPONSE;
        rom(idx) := rv_li(T2, RESPONSE_TIMEOUT);
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := hpkt_rx_poll(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        lbl_target := idx + 5;
        rom(idx) := rv_bnez(T0, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(T2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_USB_TRANS_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_ERROR - idx));
        idx := idx + 1;
        -- response received (lbl_target):
        rom(idx) := hpkt_rx_data(T0, 0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_AND, T0, 31);
        idx := idx + 1;
        -- DP check
        rom(idx) := rv_li(T1, USB3_PKT_DATA);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1,
                              woff(INT_HANDLE_DATA - idx));
        idx := idx + 1;
        -- NRDY check
        rom(idx) := rv_li(T1, USB3_PKT_NRDY);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1,
                              woff(INT_HANDLE_NRDY - idx));
        idx := idx + 1;
        -- STALL
        rom(idx) := rv_li(T1, USB3_PKT_STALL);
        idx := idx + 1;
        lbl_target := idx + 3;  -- STALL handler
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, T0, T1,
                              woff(lbl_target - idx));
        idx := idx + 1;
        -- Unknown
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_USB_TRANS_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_ERROR - idx));
        idx := idx + 1;
        -- STALL handler (lbl_target)
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_STALL_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_EMIT_EVENT - idx));

        -- INT_HANDLE_DATA (word 1280): Receive data, DMA to host
        idx := INT_HANDLE_DATA;
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        -- DMA received data to host buffer
        rom(idx) := usb_shvl_s(REG_DATA_PTR_LO, REG_TRB_LEN, '0');
        idx := idx + 1;
        rom(idx) := usb_shvl_w;
        idx := idx + 1;
        -- Send ACK to device
        rom(idx) := rv_li(T0, USB3_PKT_ACK);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, REG_DEV_ADDR, 25);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_start(A0);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T0, RV_FUNCT3_SLL, REG_EP, 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_SLL, REG_SEQ_NUM, 13);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A1, RV_FUNCT3_OR, T0, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A1, 1);
        idx := idx + 1;
        rom(idx) := rv_li(A2, 0);
        idx := idx + 1;
        rom(idx) := hpkt_tx_data(A2, 2);
        idx := idx + 1;
        -- Wait TX
        lbl_loop := idx;
        rom(idx) := hpkt_tx_poll(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_beqz(T0, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_EMIT_EVENT - idx));

        -- INT_HANDLE_NRDY (word 1344): NRDY → wait for ERDY
        idx := INT_HANDLE_NRDY;
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        -- Fall through to ERDY handler
        rom(idx) := rv_j(woff(INT_HANDLE_ERDY - idx));

        -- INT_HANDLE_ERDY (word 1376): Wait for ERDY then retry
        idx := INT_HANDLE_ERDY;
        rom(idx) := rv_li(T2, ERDY_TIMEOUT);
        idx := idx + 1;
        lbl_loop := idx;
        rom(idx) := hpkt_rx_poll(T0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        lbl_target := idx + 5;
        rom(idx) := rv_bnez(T0, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2, -1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_bnez(T2, woff(lbl_loop - idx));
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_USB_TRANS_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_ERROR - idx));
        idx := idx + 1;
        -- ERDY received (lbl_target)
        rom(idx) := hpkt_rx_ack;
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_SEND_IN_TP - idx));

        -- INT_EMIT_EVENT (word 1408): Emit completion event
        idx := INT_EMIT_EVENT;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_TRANSFER_EVENT);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_TR_PTR_LO, RV_FUNCT3_ADD_SUB, REG_TR_PTR_LO, 16);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 3);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 16);
        idx := idx + 1;
        rom(idx) := rv_bnez(T1, woff(INT_PROCESS_TRB - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_DONE - idx));

        -- INT_ERROR (word 1472):
        idx := INT_ERROR;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_TRANSFER_EVENT);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        for i in 0 to 1 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(INT_DONE - idx));

        -- INT_DONE (word 1536): Save state and return to main loop
        idx := INT_DONE;
        -- Save updated dequeue pointer and cycle bit to context RAM
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH0, REG_TR_PTR_LO);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH1, REG_TR_PTR_HI);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH2, REG_CYCLE_BIT);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH3, REG_SEQ_NUM);
        idx := idx + 1;
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(L_MAIN_WAIT - idx));

        -----------------------------------------------------------------------
        -- BULK SECTION (words 1600-1855)
        -- Bulk/interrupt transfer via TRB ring walking
        -- Uses FTRB to fetch TRBs, SHVL_S/SHVL_W for data movement
        -----------------------------------------------------------------------

        -- BULK_INIT (word 1600): Load EP state, set up for TRB fetch
        -- On entry: REG_SLOT = slot, REG_EP = endpoint number
        idx := BULK_INIT;
        -- Load context to get dequeue pointer and cycle bit
        rom(idx) := usb_lctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        -- Read ctx_scratch0 → dequeue_ptr_lo
        rom(idx) := usb_csrs(REG_TR_PTR_LO, USB_CSR_CTX_SCRATCH0);
        idx := idx + 1;
        -- Read ctx_scratch1 → dequeue_ptr_hi
        rom(idx) := usb_csrs(REG_TR_PTR_HI, USB_CSR_CTX_SCRATCH1);
        idx := idx + 1;
        -- Read ctx_scratch2 → cycle_bit (bit 0)
        rom(idx) := usb_csrs(REG_CYCLE_BIT, USB_CSR_CTX_SCRATCH2);
        idx := idx + 1;
        -- Read ctx_scratch3 → seq_num
        rom(idx) := usb_csrs(REG_SEQ_NUM, USB_CSR_CTX_SCRATCH3);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        -- Fall through to BULK_FETCH_TRB
        rom(idx) := rv_j(woff(BULK_FETCH_TRB - idx));

        -- BULK_FETCH_TRB (word 1616): Fetch TRB from transfer ring
        idx := BULK_FETCH_TRB;
        -- FTRB: fetch 128-bit TRB at dequeue pointer
        rom(idx) := usb_ftrb(0, REG_TR_PTR_LO);
        idx := idx + 1;
        -- Extract cycle bit from TRB
        rom(idx) := usb_fext(T0, TRB_CYCLE_BIT, 1);
        idx := idx + 1;
        -- Compare with expected cycle bit
        rom(idx) := rv_b_type(RV_FUNCT3_BNE, T0, REG_CYCLE_BIT, woff(BULK_DONE - idx));
        idx := idx + 1;
        -- Extract TRB type
        rom(idx) := usb_fext(REG_TRB_TYPE, TRB_TYPE_LO, 6);
        idx := idx + 1;
        -- Check for Link TRB
        rom(idx) := rv_li(T1, XHCI_TRB_LINK);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1, woff(BULK_CHECK_LINK - idx));
        idx := idx + 1;
        -- Check for Normal TRB (bulk data)
        rom(idx) := rv_li(T1, XHCI_TRB_NORMAL);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BNE, REG_TRB_TYPE, T1, woff(BULK_ERROR - idx));
        idx := idx + 1;
        -- Extract data pointer (low 32 bits)
        rom(idx) := usb_rtrb(REG_DATA_PTR_LO, 0); -- TRB dword 0
        idx := idx + 1;
        -- Extract transfer length (17 bits at TRB_LEN_LO)
        rom(idx) := usb_fext(REG_TRB_LEN, TRB_LEN_LO, 17);
        idx := idx + 1;
        -- Extract direction from ep_direction (EP number bit 0: even=OUT, odd=IN)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_DATA_DIR, RV_FUNCT3_AND, REG_EP, 1);
        idx := idx + 1;
        -- Fall through to BULK_CALC_BURST
        rom(idx) := rv_j(woff(BULK_CALC_BURST - idx));

        -- BULK_CHECK_LINK (word 1648): Handle Link TRB
        idx := BULK_CHECK_LINK;
        -- Extract new ring pointer from TRB data field (dword 0)
        rom(idx) := usb_rtrb(REG_TR_PTR_LO, 0);
        idx := idx + 1;
        -- Extract high pointer (dword 1)
        rom(idx) := usb_rtrb(REG_TR_PTR_HI, 1);
        idx := idx + 1;
        -- Check toggle cycle bit in Link TRB
        rom(idx) := usb_fext(T0, TRB_LINK_TOGGLE, 1);
        idx := idx + 1;
        rom(idx) := rv_beqz(T0, woff(BULK_FETCH_TRB - idx));
        idx := idx + 1;
        -- Toggle expected cycle bit: XOR with 1
        rom(idx) := rv_li(T1, 1);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, REG_CYCLE_BIT, RV_FUNCT3_XOR, REG_CYCLE_BIT, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Re-fetch TRB at new pointer
        rom(idx) := rv_j(woff(BULK_FETCH_TRB - idx));

        -- BULK_CALC_BURST (word 1680): Calculate boundary-compliant burst params
        -- REG_DATA_PTR_LO = host address, REG_TRB_LEN = remaining bytes
        -- Compute page_remain = 0x1000 - (addr & 0xFFF)
        idx := BULK_CALC_BURST;
        rom(idx) := rv_li(T0, 16#FFF#);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_AND, REG_DATA_PTR_LO, T0, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- T1 = addr & 0xFFF (page offset)
        -- page_remain = 0x1000 - T1
        rom(idx) := rv_lui(T0, 1); -- T0 = 0x1000
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_ADD_SUB, T0, T1, RV_FUNCT7_ALT); -- T2 = 0x1000 - T1
        idx := idx + 1;
        -- T2 = page_remain; compute burst_len = min(trb_len, page_remain)
        -- if trb_len < page_remain, use trb_len (branch forward to lbl_target)
        lbl_target := idx + 2;  -- land on mv T2, REG_TRB_LEN
        rom(idx) := rv_b_type(RV_FUNCT3_BLTU, REG_TRB_LEN, T2, woff(lbl_target - idx));
        idx := idx + 1;
        -- trb_len >= page_remain: T2 already holds page_remain, jump past trb_len copy
        rom(idx) := rv_j(woff(lbl_target + 1 - idx));
        idx := idx + 1;
        -- lbl_target: trb_len < page_remain, use trb_len
        rom(idx) := rv_mv(T2, REG_TRB_LEN);
        idx := idx + 1;
        -- T2 = burst_len (min of trb_len and page_remain)
        -- Save burst_len for later advance
        rom(idx) := rv_mv(A0, T2);
        idx := idx + 1;
        rom(idx) := rv_j(woff(BULK_START_SHOVEL - idx));

        -- BULK_START_SHOVEL (word 1712): Trigger DMA shovel
        -- A0 = burst_len, REG_DATA_PTR_LO = host address, REG_DATA_DIR = direction
        -- SHVL_S encodes dir statically in funct7[0], so we branch by direction
        idx := BULK_START_SHOVEL;
        lbl_target := idx + 3;  -- IN path label
        rom(idx) := rv_bnez(REG_DATA_DIR, woff(lbl_target - idx));
        idx := idx + 1;
        -- OUT path (host → device): dir=0
        rom(idx) := usb_shvl_s(REG_DATA_PTR_LO, A0, '0');
        idx := idx + 1;
        rom(idx) := rv_j(woff(lbl_target + 1 - idx));  -- skip IN path
        idx := idx + 1;
        -- IN path (device → host): dir=1
        rom(idx) := usb_shvl_s(REG_DATA_PTR_LO, A0, '1');
        idx := idx + 1;
        -- Wait for shovel completion
        rom(idx) := usb_shvl_w;
        idx := idx + 1;
        -- Check shovel error via DMA_STATUS CSR (bit 2 = error_reg)
        rom(idx) := usb_csrs(T0, USB_CSR_DMA_STATUS);
        idx := idx + 1;
        rom(idx) := rv_bnez(T0, woff(BULK_ERROR - idx));
        idx := idx + 1;
        -- Update: advance pointer, subtract transferred bytes
        rom(idx) := rv_r_type(RV_OP_OP, REG_DATA_PTR_LO, RV_FUNCT3_ADD_SUB, REG_DATA_PTR_LO, A0, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, REG_TRB_LEN, RV_FUNCT3_ADD_SUB, REG_TRB_LEN, A0, RV_FUNCT7_ALT);
        idx := idx + 1;
        -- If trb_len > 0, more data in this TRB → recalculate burst
        rom(idx) := rv_bnez(REG_TRB_LEN, woff(BULK_CALC_BURST - idx));
        idx := idx + 1;
        -- TRB fully transferred, advance to next TRB
        rom(idx) := rv_j(woff(BULK_ADVANCE - idx));

        -- BULK_ADVANCE (word 1744): Advance dequeue pointer, check IOC/chain
        idx := BULK_ADVANCE;
        -- Advance dequeue ptr by 16 bytes (1 TRB)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_TR_PTR_LO, RV_FUNCT3_ADD_SUB, REG_TR_PTR_LO, 16);
        idx := idx + 1;
        -- Check IOC bit (TRB DW3 bit 5)
        rom(idx) := usb_rtrb(T0, 3);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 32);  -- bit 5 = IOC
        idx := idx + 1;
        rom(idx) := rv_bnez(T1, woff(BULK_POST_EVENT - idx));
        idx := idx + 1;
        -- No IOC: check chain bit (TRB DW3 bit 4)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 16);  -- bit 4 = chain
        idx := idx + 1;
        rom(idx) := rv_bnez(T1, woff(BULK_FETCH_TRB - idx));
        idx := idx + 1;
        -- No IOC, no chain → done
        rom(idx) := rv_j(woff(BULK_DONE - idx));

        -- BULK_POST_EVENT (word 1776): Post completion event for IOC TRBs
        idx := BULK_POST_EVENT;
        -- Build event: status in A0, event type in A1
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_TRANSFER_EVENT);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        -- Padding for AXI write latency
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        -- Check chain bit → continue with next TRB (RTRB+ANDI, same fix)
        rom(idx) := usb_rtrb(T0, 3);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_AND, T0, 16);
        idx := idx + 1;
        rom(idx) := rv_bnez(T1, woff(BULK_FETCH_TRB - idx));
        idx := idx + 1;
        -- No chain → done
        rom(idx) := rv_j(woff(BULK_DONE - idx));

        -- BULK_DONE (word 1808): Save state and return to main loop
        idx := BULK_DONE;
        -- Save updated dequeue pointer and cycle bit to context RAM
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH0, REG_TR_PTR_LO);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH1, REG_TR_PTR_HI);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH2, REG_CYCLE_BIT);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH3, REG_SEQ_NUM);
        idx := idx + 1;
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(L_MAIN_WAIT - idx));

        -- BULK_ERROR (word 1824): Error handling
        idx := BULK_ERROR;
        rom(idx) := rv_li(REG_STATUS, CC_USB_TRANS_ERR);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_TRANSFER_EVENT);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        -- Padding for AXI write latency
        for i in 0 to 1 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        rom(idx) := rv_j(woff(BULK_DONE - idx));

        -----------------------------------------------------------------------
        -- CMD SECTION (words 1856-2111)
        -- xHCI Command Ring Processing
        -- Processes command TRBs from CRCR: Enable/Disable Slot,
        -- Address Device, Configure EP, Reset EP, Stop Ring,
        -- Set TR Dequeue, No-Op. Posts Command Completion Events.
        -----------------------------------------------------------------------

        -- CMD_FETCH_TRB (word 1856): Load command ring state, fetch TRB
        idx := CMD_FETCH_TRB;
        -- Load cmd ring dequeue ptr from DMEM
        rom(idx) := rv_li(T0, DMEM_CMD_RING_STATE * 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, REG_TR_PTR_LO, RV_FUNCT3_LW_SW, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, REG_TR_PTR_HI, RV_FUNCT3_LW_SW, T0, 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, REG_CYCLE_BIT, RV_FUNCT3_LW_SW, T0, 8);
        idx := idx + 1;
        rom(idx) := rv_nop;  -- load-use latency
        idx := idx + 1;
        -- If ptr == 0 (uninitialized), read from CRCR
        lbl_target := idx + 9;  -- past init path → FTRB
        rom(idx) := rv_bnez(REG_TR_PTR_LO, woff(lbl_target - idx));
        idx := idx + 1;
        -- Init from CRCR
        rom(idx) := usb_csrs(T1, USB_CSR_CRCR_LO);
        idx := idx + 1;
        rom(idx) := usb_csrs(REG_TR_PTR_HI, USB_CSR_CRCR_HI);
        idx := idx + 1;
        -- RCS = CRCR bit 0
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_CYCLE_BIT, RV_FUNCT3_AND, T1, 1);
        idx := idx + 1;
        -- Mask pointer: clear lower 6 bits (CRCR ptr mask)
        rom(idx) := rv_li(T2, -64);  -- 0xFFFFFFC0
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, REG_TR_PTR_LO, RV_FUNCT3_AND, T1, T2, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Also init event ring on first doorbell
        rom(idx) := rv_j(woff(CMD_EVT_INIT - idx));
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- lbl_target: Fetch TRB at dequeue pointer
        rom(idx) := usb_ftrb(0, REG_TR_PTR_LO);
        idx := idx + 1;
        -- Wait for AXI read
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        -- Check cycle bit
        rom(idx) := usb_fext(T0, TRB_CYCLE_BIT, 1);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BNE, T0, REG_CYCLE_BIT,
                              woff(CMD_DONE - idx));
        idx := idx + 1;
        -- Extract TRB type
        rom(idx) := usb_fext(REG_TRB_TYPE, TRB_TYPE_LO, 6);
        idx := idx + 1;

        -- CMD_DISPATCH (word 1880): Branch table by command TRB type
        idx := CMD_DISPATCH;
        -- Link TRB (ring wraparound)
        rom(idx) := rv_li(T1, XHCI_TRB_LINK);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_CHECK_LINK - idx));
        idx := idx + 1;
        -- Enable Slot
        rom(idx) := rv_li(T1, XHCI_TRB_ENABLE_SLOT);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_ENABLE_SLOT - idx));
        idx := idx + 1;
        -- Disable Slot
        rom(idx) := rv_li(T1, XHCI_TRB_DISABLE_SLOT);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_DISABLE_SLOT - idx));
        idx := idx + 1;
        -- Address Device
        rom(idx) := rv_li(T1, XHCI_TRB_ADDR_DEV);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_ADDRESS_DEV - idx));
        idx := idx + 1;
        -- Configure Endpoint
        rom(idx) := rv_li(T1, XHCI_TRB_CONFIG_EP);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_CONFIGURE_EP - idx));
        idx := idx + 1;
        -- Reset Endpoint
        rom(idx) := rv_li(T1, XHCI_TRB_RESET_EP);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_RESET_EP - idx));
        idx := idx + 1;
        -- Stop Endpoint Ring
        rom(idx) := rv_li(T1, XHCI_TRB_STOP_RING);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_STOP_RING - idx));
        idx := idx + 1;
        -- Set TR Dequeue Pointer
        rom(idx) := rv_li(T1, XHCI_TRB_SET_DEQ);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_SET_DEQ - idx));
        idx := idx + 1;
        -- No-Op Command
        rom(idx) := rv_li(T1, XHCI_TRB_CMD_NOOP);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BEQ, REG_TRB_TYPE, T1,
                              woff(CMD_NOOP - idx));
        idx := idx + 1;
        -- Remaining valid command types (13=Eval Ctx, 17=Reset Dev, 18-22):
        -- types < 24 that weren't matched above → stub success
        rom(idx) := rv_li(T1, 24);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BLTU, REG_TRB_TYPE, T1,
                              woff(CMD_NOOP - idx));
        idx := idx + 1;
        -- Unknown command type (>= 24) → TRB error
        rom(idx) := rv_li(REG_STATUS, CC_TRB_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_ENABLE_SLOT (word 1904): Find free slot, allocate
        idx := CMD_ENABLE_SLOT;
        -- Load slot bitmap from DMEM
        rom(idx) := rv_li(T0, DMEM_SLOT_BITMAP * 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, A0, RV_FUNCT3_LW_SW, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_nop;  -- load-use latency
        idx := idx + 1;
        -- Scan for first zero bit: T1=slot_id, T2=bit_mask
        rom(idx) := rv_li(T1, 0);
        idx := idx + 1;
        rom(idx) := rv_li(T2, 1);
        idx := idx + 1;
        lbl_loop := idx;
        -- Test bit: T0 = bitmap AND mask
        rom(idx) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_AND, A0, T2, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        lbl_target := idx + 7;  -- found_slot label
        rom(idx) := rv_beqz(T0, woff(lbl_target - idx));
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_SLL, T2, 1);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_ADD_SUB, T1, 1);
        idx := idx + 1;
        rom(idx) := rv_li(T0, 32);
        idx := idx + 1;
        rom(idx) := rv_b_type(RV_FUNCT3_BNE, T1, T0,
                              woff(lbl_loop - idx));
        idx := idx + 1;
        -- All slots full
        rom(idx) := rv_li(REG_STATUS, CC_NO_SLOTS_ERR);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));
        idx := idx + 1;
        -- found_slot: T1=slot_id (0-based), T2=bit_mask
        -- Set bit in bitmap
        rom(idx) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_OR, A0, T2, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Store updated bitmap
        rom(idx) := rv_li(T0, DMEM_SLOT_BITMAP * 4);
        idx := idx + 1;
        rom(idx) := rv_sw(A0, T0, 0);
        idx := idx + 1;
        -- Save slot_id+1 for event (xHCI slot IDs are 1-based)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_SLOT, RV_FUNCT3_ADD_SUB, T1, 1);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_DISABLE_SLOT (word 1928): Clear slot allocation
        idx := CMD_DISABLE_SLOT;
        -- Extract slot_id from TRB DW3 [31:24]
        rom(idx) := usb_fext(T1, TRB_SLOT_ID_LO, 8);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Convert to 0-based
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T1, RV_FUNCT3_ADD_SUB, T1, -1);
        idx := idx + 1;
        -- Create bit mask (1 << slot_id)
        rom(idx) := rv_li(T2, 1);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, T2, RV_FUNCT3_SLL, T2, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Load bitmap
        rom(idx) := rv_li(T0, DMEM_SLOT_BITMAP * 4);
        idx := idx + 1;
        rom(idx) := rv_i_type(RV_OP_LOAD, A0, RV_FUNCT3_LW_SW, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Invert mask and AND to clear bit
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_XOR, T2, -1);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, A0, RV_FUNCT3_AND, A0, T2, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Store updated bitmap
        rom(idx) := rv_sw(A0, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_ADDRESS_DEV (word 1944): Load input context from host
        idx := CMD_ADDRESS_DEV;
        -- Extract slot_id from TRB
        rom(idx) := usb_fext(REG_SLOT, TRB_SLOT_ID_LO, 8);
        idx := idx + 1;
        -- Extract input context pointer from TRB DW0/DW1
        rom(idx) := usb_rtrb(REG_DATA_PTR_LO, 0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 1);
        idx := idx + 1;
        -- Fetch input context from host (first 16 bytes = slot context)
        rom(idx) := usb_ftrb(0, REG_DATA_PTR_LO);
        idx := idx + 1;
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        -- Copy fetched data to context_ram via CSR scratch registers
        rom(idx) := usb_rtrb(T0, 0);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH0, T0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 1);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH1, T0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 2);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH2, T0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 3);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH3, T0);
        idx := idx + 1;
        -- Save to context_ram as slot/EP0
        rom(idx) := rv_li(REG_EP, 0);
        idx := idx + 1;
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_CONFIGURE_EP (word 1968): Configure endpoint from host input context
        idx := CMD_CONFIGURE_EP;
        -- Extract slot_id and EP from TRB
        rom(idx) := usb_fext(REG_SLOT, TRB_SLOT_ID_LO, 8);
        idx := idx + 1;
        rom(idx) := usb_fext(REG_EP, TRB_EP_ID_LO, 5);
        idx := idx + 1;
        -- Read input context pointer
        rom(idx) := usb_rtrb(REG_DATA_PTR_LO, 0);
        idx := idx + 1;
        -- Fetch EP context from host (S_WAIT_AXI_RD stalls until done)
        rom(idx) := usb_ftrb(0, REG_DATA_PTR_LO);
        idx := idx + 1;
        rom(idx) := rv_nop;  -- AXI pipeline latency
        idx := idx + 1;
        -- Copy all 4 dwords to context_ram scratch CSRs
        rom(idx) := usb_rtrb(T0, 0);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH0, T0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 1);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH1, T0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 2);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH2, T0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(T0, 3);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH3, T0);
        idx := idx + 1;
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_RESET_EP (word 1984): Reset endpoint sequence number
        idx := CMD_RESET_EP;
        -- Extract slot and EP
        rom(idx) := usb_fext(REG_SLOT, TRB_SLOT_ID_LO, 8);
        idx := idx + 1;
        rom(idx) := usb_fext(REG_EP, TRB_EP_ID_LO, 5);
        idx := idx + 1;
        -- Load current EP context
        rom(idx) := usb_lctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Clear seq_num (SCRATCH3)
        rom(idx) := rv_li(T0, 0);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH3, T0);
        idx := idx + 1;
        -- Save back
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_STOP_RING (word 2000): Stop endpoint ring
        idx := CMD_STOP_RING;
        -- Extract slot and EP (for event reporting)
        rom(idx) := usb_fext(REG_SLOT, TRB_SLOT_ID_LO, 8);
        idx := idx + 1;
        rom(idx) := usb_fext(REG_EP, TRB_EP_ID_LO, 5);
        idx := idx + 1;
        -- Post success (actual stop handled by doorbell gating)
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_SET_DEQ (word 2016): Set TR dequeue pointer
        idx := CMD_SET_DEQ;
        -- Extract slot and EP
        rom(idx) := usb_fext(REG_SLOT, TRB_SLOT_ID_LO, 8);
        idx := idx + 1;
        rom(idx) := usb_fext(REG_EP, TRB_EP_ID_LO, 5);
        idx := idx + 1;
        -- Load current EP context
        rom(idx) := usb_lctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_nop;
        idx := idx + 1;
        -- Extract new dequeue pointer from TRB DW0/DW1
        rom(idx) := usb_rtrb(T0, 0);  -- DW0: ptr_lo | DCS(bit0) | SCT(bits 3:1)
        idx := idx + 1;
        rom(idx) := usb_rtrb(T1, 1);  -- DW1: ptr_hi
        idx := idx + 1;
        -- Extract DCS (Dequeue Cycle State) = bit 0
        rom(idx) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_AND, T0, 1);
        idx := idx + 1;
        -- Mask pointer: clear lower 4 bits (16-byte aligned)
        rom(idx) := rv_li(A0, -16);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_AND, T0, A0, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Write to context scratch
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH0, T0);  -- deq_ptr_lo
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH1, T1);  -- deq_ptr_hi
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_CTX_SCRATCH2, T2);  -- cycle_bit
        idx := idx + 1;
        -- Save
        rom(idx) := usb_sctx(REG_SLOT, REG_EP);
        idx := idx + 1;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_NOOP (word 2032): No-Op command, just post completion
        idx := CMD_NOOP;
        rom(idx) := rv_li(REG_STATUS, CC_SUCCESS);
        idx := idx + 1;
        rom(idx) := rv_j(woff(CMD_POST_EVENT - idx));

        -- CMD_POST_EVENT (word 2040): Post Command Completion Event
        idx := CMD_POST_EVENT;
        -- Build event: status<<24 in A0, event type in A1
        rom(idx) := rv_i_type(RV_OP_OP_IMM, A0, RV_FUNCT3_SLL, REG_STATUS, 24);
        idx := idx + 1;
        rom(idx) := rv_li(A1, XHCI_TRB_COMMAND_COMP);
        idx := idx + 1;
        rom(idx) := usb_eevt(A0, A1);
        idx := idx + 1;
        -- Wait for AXI write
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        rom(idx) := rv_jal(RA, woff(INTR_MOD_CHECK - idx));
        idx := idx + 1;
        -- Fall through to CMD_ADVANCE
        rom(idx) := rv_j(woff(CMD_ADVANCE - idx));

        -- CMD_ADVANCE (word 2056): Advance dequeue pointer, loop for next command
        idx := CMD_ADVANCE;
        -- Advance dequeue ptr by 16 bytes (1 TRB)
        rom(idx) := rv_i_type(RV_OP_OP_IMM, REG_TR_PTR_LO, RV_FUNCT3_ADD_SUB,
                              REG_TR_PTR_LO, 16);
        idx := idx + 1;
        -- Save updated state to DMEM
        rom(idx) := rv_li(T0, DMEM_CMD_RING_STATE * 4);
        idx := idx + 1;
        rom(idx) := rv_sw(REG_TR_PTR_LO, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_sw(REG_TR_PTR_HI, T0, 4);
        idx := idx + 1;
        rom(idx) := rv_sw(REG_CYCLE_BIT, T0, 8);
        idx := idx + 1;
        -- Try next command (process all pending before returning)
        rom(idx) := rv_j(woff(CMD_FETCH_TRB - idx));

        -- CMD_CHECK_LINK (word 2072): Handle Link TRB in command ring
        idx := CMD_CHECK_LINK;
        -- Extract new ring pointer from Link TRB
        rom(idx) := usb_rtrb(REG_TR_PTR_LO, 0);
        idx := idx + 1;
        rom(idx) := usb_rtrb(REG_TR_PTR_HI, 1);
        idx := idx + 1;
        -- Check toggle cycle bit
        rom(idx) := usb_fext(T0, TRB_LINK_TOGGLE, 1);
        idx := idx + 1;
        rom(idx) := rv_beqz(T0, woff(CMD_FETCH_FTRB - idx));
        idx := idx + 1;
        -- Toggle expected cycle bit: XOR with 1
        rom(idx) := rv_li(T1, 1);
        idx := idx + 1;
        rom(idx) := rv_r_type(RV_OP_OP, REG_CYCLE_BIT, RV_FUNCT3_XOR,
                              REG_CYCLE_BIT, T1, RV_FUNCT7_NORMAL);
        idx := idx + 1;
        -- Re-fetch at new pointer (skip DMEM load, use updated registers)
        rom(idx) := rv_j(woff(CMD_FETCH_FTRB - idx));

        -- CMD_DONE (word 2088): Ring empty, save state and return
        idx := CMD_DONE;
        -- Save current state to DMEM
        rom(idx) := rv_li(T0, DMEM_CMD_RING_STATE * 4);
        idx := idx + 1;
        rom(idx) := rv_sw(REG_TR_PTR_LO, T0, 0);
        idx := idx + 1;
        rom(idx) := rv_sw(REG_TR_PTR_HI, T0, 4);
        idx := idx + 1;
        rom(idx) := rv_sw(REG_CYCLE_BIT, T0, 8);
        idx := idx + 1;
        rom(idx) := rv_j(woff(L_MAIN_WAIT - idx));

        -- CMD_EVT_INIT (word 2096): Initialize event ring from ERST
        -- Reads ERST entry at ERSTBA, sets evt ring base/size/ptr CSRs.
        -- Called once during first doorbell (CRCR init path).
        -- Falls through to CMD_FETCH_TRB's FTRB (lbl_target).
        idx := CMD_EVT_INIT;
        -- Read ERSTBA from host registers
        rom(idx) := usb_csrs(T0, USB_CSR_RT_ERSTBA_LO);
        idx := idx + 1;
        rom(idx) := usb_csrs(T1, USB_CSR_RT_ERSTBA_HI);
        idx := idx + 1;
        -- Fetch ERST entry (16 bytes) via AXI read into trb_reg
        rom(idx) := usb_ftrb(0, T0);
        idx := idx + 1;
        -- Wait for AXI read (4 nops)
        for i in 0 to 3 loop
            rom(idx) := rv_nop;
            idx := idx + 1;
        end loop;
        -- ERST entry: DW0=base_lo, DW1=base_hi, DW2=size
        rom(idx) := usb_rtrb(T0, 0);  -- base_lo
        idx := idx + 1;
        rom(idx) := usb_rtrb(T1, 1);  -- base_hi
        idx := idx + 1;
        rom(idx) := usb_rtrb(T2, 2);  -- size (number of TRBs)
        idx := idx + 1;
        -- Write evt ring CSRs
        rom(idx) := usb_csrw(USB_CSR_EVT_BASE_LO, T0);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_EVT_BASE_HI, T1);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_EVT_SIZE, T2);
        idx := idx + 1;
        -- evt_ptr = base (start writing at beginning of ring)
        rom(idx) := usb_csrw(USB_CSR_EVT_PTR_LO, T0);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_EVT_PTR_HI, T1);
        idx := idx + 1;
        -- evt_cycle = 1 (initial producer cycle state)
        rom(idx) := rv_li(T0, 1);
        idx := idx + 1;
        rom(idx) := usb_csrw(USB_CSR_EVT_CYCLE, T0);
        idx := idx + 1;
        -- Jump to fetch TRB (CMD_FETCH_TRB's FTRB point = lbl_target)
        rom(idx) := rv_j(woff(CMD_FETCH_TRB + 14 - idx));
        idx := idx + 1;

        return rom;
    end function;

end package body usb_app_ucode_pkg;

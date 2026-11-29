<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Phase 6 (usb_megatest enhanced) Debugging Log

## Test Description
15 tests validating full USB xHCI integration via usb_top + mock PHY + 2x AXI4 BRAM.

## Attempt 1-3: test_num=8 (ENABLE_SLOT stuck)
Root cause: Event ring never initialized. evt_ring_size=0, all events overwrote 0x000.
Fix: CMD_EVT_INIT microcode + ERSTBA/ERSTSZ register writes in test FSM.

## Attempt 4: test_num=8 still
Root cause: ERSTBA never written. CMD_EVT_INIT read ERSTBA=0, got garbage.
Fix: Added ERSTBA=0x200, ERSTSZ=1 writes to test 4 setup.

## Attempt 5: test_num=11 (Bulk IN stuck) — Tests 1-10 PASS!
Event ring fix confirmed working. New problem:

### Root Cause: Command ring batch processing
CMD_ADVANCE loops back to CMD_FETCH_TRB after each command. ALL preloaded TRBs
(No-Op, Enable Slot, Address Dev, Configure EP, Disable Slot, Link TRB) are processed
in a SINGLE doorbell 0 ring during test 5. The microcode processes until cycle bit
mismatch (ring empty).

Timeline during test 5 doorbell:
1. No-Op@0x100 → event@0x000 → advance to 0x110
2. Enable Slot@0x110 → event@0x010 → advance to 0x120
3. Address Dev@0x120 → event@0x020 → advance to 0x130
4. Configure EP@0x130 → event@0x030 → advance to 0x140
5. Disable Slot@0x140 → event@0x040 → advance to 0x150
6. Link TRB@0x150 → wrap to 0x100, toggle cycle bit → expected=0
7. No-Op@0x100 has C=1 ≠ expected 0 → CMD_DONE

Tests 8-10 PASS "by accident": events at 0x010/0x020/0x030 already exist from step 2-4.
Test 11 FAILS: EP1 was configured in step 4 but immediately disabled in step 5.

### Fix: Cycle bit gating
Preload TRBs at 0x110-0x140 with C=0 (non-matching). Only No-Op has C=1.
Before each test's doorbell, dynamically write C=1 via DA port to "arm" ONE command.
CMD loop stops at next C=0 TRB.

## Attempt 6: test_num=9 (ADDRESS_DEV stuck) — Tests 1-8 PASS!
Cycle bit gating confirmed working. Tests 1-8 all pass. Test 9 (ADDRESS_DEV) hangs.

LEDs: D12 blinking (heartbeat OK), D8+D5 ON = test_num = 0b0001001 = 9.

### Analysis
ADDRESS_DEV microcode (CMD_ADDRESS_DEV = word 1944):
1. usb_fext: extract slot_id from TRB → REG_SLOT=1
2. usb_rtrb: read DW0 from trb_reg → REG_DATA_PTR_LO=0x300
3. usb_rtrb: read DW1 → T0=0 (high address)
4. usb_ftrb: AXI read 128 bits from address 0x300 ← LIKELY HANG POINT
5. 4 NOPs (AXI wait)
6-12. usb_rtrb + usb_csrw: copy fetched context to scratch CSRs
13. usb_sctx: store context to context_ram
14-15. Set CC_SUCCESS, jump to CMD_POST_EVENT

The AXI read from 0x300 goes through:
  usb_app_core → trb_rd_req_s → dma_arbiter → m_axi_out → eth_bram_axi_slave

0x300 is within 4KB BRAM range, preloaded with slot context data.

Key difference from Enable Slot (test 8, works): Enable Slot does NO AXI operations,
just DMEM reads/writes. ADDRESS_DEV does an EXTRA AXI read (usb_ftrb from 0x300)
within the command handler. This is the second AXI read since CMD_FETCH_TRB.

### Hypothesis
Microcode stuck in S_WAIT_AXI_RD waiting for m_axi_rvalid that never arrives.
Possible causes:
- DMA arbiter not forwarding the second read request
- BRAM slave not responding
- AXI handshake timing issue between consecutive reads

### Diagnostic Attempt 7: Live PC on LEDs
Result: D11-D7 blinking VERY rapidly (nearly solid-on), others OFF.
Conclusion: Microcode NOT stuck — actively executing through many PC values.
S_WAIT_AXI_RD hang hypothesis RULED OUT.

### Diagnostic Attempt 8: Fixed-delay readback of 0x020
Read BRAM byte 0x020 after 1M cycle delay.
Result: All LEDs OFF = byte is 0x00 = event never written at 0x020.

### Diagnostic Attempt 9: Multi-address BRAM readback
Read 4 event addresses after 1M cycle delay. Show presence bitmap on LEDs:
- LED6 (D11) = has data at 0x000 (test 5 No-Op event)
- LED5 (D10) = has data at 0x010 (test 8 Enable Slot event)
- LED4 (D9) = has data at 0x020 (test 9 ADDRESS_DEV event)
- LED3 (D8) = has data at 0x030 (unexpected 4th event)
- LED2:0 (D7:D5) = value bits 2:0 at 0x020

Result: D12 blinking, D11+D10 ON, D9-D5 OFF = 0b1100000
Interpretation:
- Events at 0x000 (No-Op) and 0x010 (Enable Slot) EXIST → tests 5+8 wrote correctly
- Event at 0x020 (ADDRESS_DEV) = 0x00 → NOT written
- Event at 0x030 = 0x00 → no extra event
- BRAM and event ring pointer are intact through test 8
- Problem is SPECIFIC to ADDRESS_DEV command execution path

### Analysis: Why ADDRESS_DEV never posts event

Confirmed facts:
1. Microcode is actively executing (attempt 7 — rapid PC changes)
2. BRAM is fine — tests 5+8 events persist at 0x000/0x010
3. Event ring pointer should be 0x020 (advanced from 0x010 after Enable Slot)
4. ADDRESS_DEV event is never written

ADDRESS_DEV microcode (CMD_ADDRESS_DEV, word 1944):
1. usb_fext: extract slot_id → REG_SLOT
2. usb_rtrb: DW0 → REG_DATA_PTR_LO = 0x300
3. usb_rtrb: DW1 → T0 = 0
4. usb_ftrb: AXI read 128-bit from 0x300 (input context)
5. 4x NOP (AXI wait — actually hardware stalls in S_WAIT_AXI_RD)
6-9. usb_rtrb + usb_csrw: copy fetched context to scratch CSRs
10. usb_sctx: store context_ram ← ctx_scratch
11. rv_li REG_STATUS = CC_SUCCESS
12. rv_j CMD_POST_EVENT

Known bug: usb_csrw writes to csrs_r[] (general CSR array), NOT ctx_scratch.
ctx_scratch is only set in S_WAIT_CTX (after LCTX instruction).
So usb_sctx writes STALE/ZERO ctx_scratch to context_ram.
This is a DATA correctness bug, but should NOT prevent reaching CMD_POST_EVENT.

Hypothesis: usb_sctx may be FAILING (error/halt) because ctx_scratch is zero/invalid.
Or: usb_ftrb AXI read from 0x300 may have bresp error causing S_HALT.
Or: microcode loops infinitely due to branch/jump error.

### Diagnostic Attempt 10: Capture microcode PC at fixed delay
Snapshot PC[6:0] on LEDs after 1M cycles post-doorbell.
Reference table (word mod 128 → LED bit pattern):

| PC[6:0] | Word | Location | LEDs ON |
|---------|------|----------|---------|
| 9  (0001001) | 9 | L_MAIN_WAIT (usb_wait_evt) — IDLE | D8+D5 |
| 24 (0011000) | 1944 | CMD_ADDRESS_DEV start | D8+D7 |
| 27 (0011011) | 1947 | FTRB (AXI read trigger) | D8+D7+D6+D5 |
| 40 (0101000) | 2088 | CMD_DONE | D10+D8 |
| 72 (1001000) | 1480 | CMD_FETCH_TRB | D11+D8 |
| 120 (1111000) | 2040 | CMD_POST_EVENT | D11+D10+D9+D8 |

Expected outcome:
- PC=9 → microcode completed, event write attempted but data not in BRAM
- PC=27 → stuck at FTRB (AXI read from 0x300)
- PC=120 → stuck at CMD_POST_EVENT (event write)
- Other → unexpected loop/branch

Result: D10 ON only = LED5 = PC[6:0] = 32 = 0b0100000

Word 32 = `rv_li(T1, 1)` in L_DOORBELL_HANDLER EP dispatch path:
  Word 28: bnez REG_SLOT → if slot!=0, skip to EP path
  Word 29: j CMD_FETCH_TRB (slot==0 → command ring)
  Word 30: beqz T0 → EP0
  Word 31: mv REG_EP, T0
  Word 32: li T1, 1          ← PC IS HERE
  Word 33: bne T0, T1 → bulk
  Word 34: j INT_PROCESS_TRB

Interpretation: PC=32 means microcode is NOT at idle (word 9), NOT at
CMD_ADDRESS_DEV, NOT halted. It's actively running through event dispatch
1M cycles after doorbell. This means either:
1. Microcode is in a loop (keeps getting events, processing, returning)
2. An EP handler (EP0/INT/BULK) loops back to L_MAIN_WAIT which re-fires
3. We caught a transient — but L_MAIN_WAIT stalls at word 9, so if idle
   we'd see 9. Seeing 32 means it's NOT idle.

Key question: is microcode looping (multiple events) or stuck?
Need to check: error_reg, doorbell_pending state, and whether the
event that keeps firing is doorbell vs link_state_chg vs other.

### Diagnostic Attempt 11: Multi-sample PC + hardware state
Take 4 PC snapshots (at 0.5M, 1M, 1.5M, 2M cycles) and encode
whether ALL are the same (stuck) or different (looping).
Also check hardware error_reg via `halted` output signal.
LED encoding:
- LED6 = halted (error_reg set → S_HALT)
- LED5 = PC sample 1 == PC sample 2 (stuck if true)
- LED4 = event at 0x020 exists
- LED3:0 = PC sample1 [3:0]

Result: D12 blinking, D10 ON, others OFF
- LED6=0: NOT halted
- LED5=1: PC is STUCK (same at 0.5M and 1M cycles)
- LED4=0: no event at 0x020
- LED3:0=0000: PC[3:0] = 0

The microcode is STUCK in a hardware wait state (not S_HALT, not looping).
Wait states that freeze PC: S_WAIT_AXI_RD, S_WAIT_AXI_WR, S_WAIT_CTX, S_WAIT_EVT.
S_WAIT_EVT would show PC=9 ([3:0]=9), so this is NOT idle.

Candidate words with [3:0]=0:
- 1952 = ADDRESS_DEV+8 (usb_rtrb after FTRB NOPs) — 1952>>4 = 122
- 1947 (FTRB) has [3:0]=11, ruled out
- 32 (doorbell dispatch) — 32>>4 = 2
- 2048 — 2048>>4 = 128

### Diagnostic Attempt 12: PC[10:4] (upper bits)
Since PC is stuck, show PC[10:4] on 7 LEDs. Combined with [3:0]=0:
- 122 (0b1111010) → word 1952 (usb_rtrb in ADDRESS_DEV)
- 2 (0b0000010) → word 32 (doorbell EP dispatch)
- 128 (0b10000000) → word 2048

Result: D6 ON only = LED1 = PC[10:4] = 2
Combined: PC = 2*16+0 = 32 (byte addr). Word = 32/4 = **word 8 = L_MAIN_WAIT**.

KEY INSIGHT: PC is byte-addressed (increments by 4). Word N = byte N*4.
So PC=32 means byte 32 = word 8. PC in S_WAIT_EVT (word 9) would show byte 36.
PC=32 means microcode is at/near L_MAIN_WAIT but NOT in usb_wait_evt stall.

Possible interpretations:
1. Rapid event dispatch loop — catching word 8 on each pass
2. The PC observation needs word-aligned display: PC[8:2] = word address

### Diagnostic Attempt 13: PC[8:2] = word address
Result: D8 ON only = word 8 = L_MAIN_WAIT.
Microcode is looping through event dispatch (an event keeps firing).
The doorbell command may or may not have been processed.

### Diagnostic Attempt 14: Verify arming + longer wait + event check
- LED6 (D11) = arming verified (BRAM 0x12C readback == 0x01)
- LED5 (D10) = event at 0x020 exists after 4M cycle wait
- LED4 (D9) = event at 0x010 still exists (test 8 sanity)
- LED3:0 (D8:D5) = BRAM byte 0x12C value [3:0]

Expected if arming works but event not written:
  D11 ON, D10 OFF, D9 ON, D8+D5 OFF (D8=D5=0 if value=0x01 → [3:0]=0001 → D5 ON)
  = D11+D9+D5 ON = 0b1010001

Result: D12 blinking, ALL OTHERS OFF = diag_bits = 0b0000000
Something massively broke. All diagnostic bits zero means either:
- diag_bits register optimized away by synthesis
- Test never reached seq=3 (arming readback)
- Test never reached seq=7/9 (BRAM readback)
- Or test never reached test 9 at all

### Diagnostic Attempt 15: Isolation test — replace ADDRESS_DEV with NO-OP
Replace ADDRESS_DEV TRB at 0x120 with a second No-Op TRB (type=23).
Rewrite test 9 to match test 8's clean pattern (arm → doorbell → poll).
Remove all diag_bits complexity to avoid synthesis optimization issues.

If No-Op at 0x120 produces event at 0x020 → problem was ADDRESS_DEV-specific.
If still fails → problem is event ring pointer or arming mechanism after test 8.

Changes:
- Preload ROM entries 4-8: type changed from 11 (ADDRESS_DEV) to 23 (No-Op),
  DW0 data ptr cleared, slot_id cleared
- Test 9 FSM: simplified to arm(0x12C) → doorbell → ST_POLL_BRAM(0x020)
  Same 3-step pattern as test 8

Result: D8+D5 ON = test_num=9. Still fails with No-Op at 0x120!
**Problem is NOT ADDRESS_DEV-specific.** Issue is event ring pointer or
command dispatch after test 8.

### Diagnostic Attempt 16: Event ring slot scan
After arm+doorbell+4M wait, scan 7 event ring slots reading DW3 byte 0
(cycle bit byte) at offsets 0x00C,0x01C,0x02C,...,0x06C.
Display presence bitmap on LEDs:
- LED6=slot0(0x00C), LED5=slot1(0x01C), ..., LED0=slot6(0x06C)

Expected if evt_ring_ptr advanced past 0x020 (spurious events):
  More than 2 LEDs ON (slots 0+1 from tests 5+8, plus extra events)
Expected if evt_ring_ptr stalled at 0x020 but test 9 event not written:
  LED6+LED5 ON only (slots 0+1, nothing at 2+)

Result: D11+D10 ON only = slots 0+1 have events, slots 2-6 empty.
No spurious events. Event ring pointer is at 0x020 as expected.
Third command (at 0x120) never completes — not event ring issue.

### Diagnostic Attempt 17: TRB type byte readback
Read byte at 0x12D (TRB type field). Expected 0x5C for No-Op (23<<2).
Result: D11+D9+D8+D7 ON = 0b1011100 = 0x5C. CORRECT — preload works.

### Diagnostic Attempt 18: Cycle bit arm readback
Write C=1 to 0x12C via DA port, then read it back.
Result: ALL LEDs OFF = readback = 0x00. **DA WRITE NOT PERSISTING!**

## ROOT CAUSE FOUND: eth_bram_axi_slave DA/AXI write contention

The DA write path and AXI write path shared `wr_en/wr_addr/wr_data` signals
in the same process. The DA write check was at the TOP of the process
(before `case state is`), and AXI writes in ST_WR_BYTES came LATER.
In VHDL, **last assignment wins**. If both DA and AXI writes happened
on the same cycle, AXI overwrote DA.

The preload worked because it happened before any AXI traffic.
The test 8 cycle bit arming (0x11C) worked because the BRAM slave
was idle at that point (no concurrent AXI write).
Test 9 arming (0x12C) failed because CMD_ADVANCE after test 8's
Enable Slot triggered a CMD_FETCH_TRB AXI read from 0x120, and
the BRAM slave was in ST_RD_BURST — but wait, reads don't touch
wr_en... The actual failure mechanism may be:
- After CMD_DONE, microcode returns to L_MAIN_WAIT
- A link_state_chg event fires, causing microcode to briefly
  write something via AXI (unlikely — L_LINK_HANDLER writes nothing)
- OR: DA write timing hits exactly during the 16-cycle ST_WR_BYTES
  of the test 8 event write to 0x010

Regardless of exact timing, the fix is architectural: separate DA and
AXI write paths so they can never contend.

### Fix: Independent DA/AXI write paths in eth_bram_axi_slave
- Removed shared wr_en/wr_addr/wr_data mux
- Each BRAM process now has `if da_wen` / `elsif axi_wr_en` priority
- DA writes have PRIORITY over AXI writes (DA is always 1 byte, fast)
- Both copies still receive both write types for coherence
- AXI writes use dedicated axi_wr_en/axi_wr_addr/axi_wr_data signals
- Also restored ADDRESS_DEV TRB at 0x120 (No-Op diagnostic complete)

Result: Tests 1-10 ALL PASS! Test 11 (Bulk IN transfer) stuck.
DA write fix confirmed as root cause for test 9/10 failures.

## Test 11 (Bulk IN transfer) Debugging

### Test Description
Bulk IN transfer: FIFO pre-loaded with 4 entries (64 bytes), ring doorbell
for slot=1 target=3 (EP1 IN, endpoint index 3). Shovel reads FIFO, writes
secondary BRAM. Poll event at 0x040 (5th event slot).

### Fixes applied (from context analysis):

1. **CONFIGURE_EP incomplete context copy** — microcode only copied 2 of 4 dwords
   from input context to ctx_scratch. BULK_INIT expects all 4 (dequeue ptr lo/hi,
   cycle bit, seq num). Fixed: added usb_rtrb + usb_csrw for DW2 and DW3.

2. **ctx_scratch CSR write bug** — usb_csrw to CTX_SCRATCH0-3 fell through to
   `when others => csrs_r(addr) <= data`, but lines 839-842 in usb_app_core.vhd
   continuously override csrs_r(CTX_SCRATCH*) from the ctx_scratch register.
   Writes were immediately lost. Fixed: added explicit case handlers that write
   directly to ctx_scratch signal.

3. **CONFIGURE_EP TRB missing EP_ID** — preload DW3[20:16] was 0. Microcode
   extracted EP=0, stored context at wrong slot. Fixed: added preload entry
   `13 => (addr => x"13E", data => x"03")` for EP_ID=3 (DCI for EP1 IN).

4. **EP1 IN input context layout** — preload had xHCI-spec layout but BULK_INIT
   expects simplified layout (dequeue ptr in DW0, DCS in DW2). Fixed: reorganized.

5. **Doorbell data byte position bug** — `axi_wdata <= x"00000300"` puts target=3
   in bits[15:8], but xHCI spec defines DB Target as bits[7:0]. Doorbell handler
   read target=0 → branched to EP0_PROCESS_TRB instead of BULK_INIT.
   Fixed: changed to `x"00000003"`.

   Microcode path trace:
   - L_DOORBELL_HANDLER (word 24): reads target from CSR → T0
   - Word 30: `beqz T0 → EP0_PROCESS_TRB` (target=0 wrongly matched)
   - Should have fallen through to word 35: `j BULK_INIT` (target >= 2)

### Attempt 1: test_num=11 (Bulk IN stuck)
LEDs: D12 blinking, D8+D6+D5 = test 11.
First time testing data plane on FPGA. Microcode bulk transfer path,
DMA shovel, and FIFO interface all untested in hardware.

### Attempts 2-4: Same result after fixes 1-4
Applied CONFIGURE_EP, ctx_scratch, EP_ID, and layout fixes individually.
Each time: D8+D6+D5 = test 11 stuck. Root cause was fix 5 (doorbell byte).

### Attempt 5: Doorbell byte fix applied
Result: Same failure. D8+D6+D5 = test 11 stuck.
Doorbell byte position was a real bug but not the only issue.

### Root Cause Analysis: DMA_STATUS CSR Bug (CONFIRMED)
`csrs_r(USB_CSR_DMA_STATUS) <= (0 => not shovel_done, 1 => dma_done_latched, 2 => error_reg, ...)`

After successful DMA completion:
- bit 0 = not shovel_done = '0' (done)
- bit 1 = dma_done_latched = '1' (ALWAYS set on completion!)
- bit 2 = error_reg = '0' (no error)
- T0 = 0b010 = 2

Microcode: `bnez T0, BULK_ERROR` → **ALWAYS branches to error path!**
Every successful DMA transfer is treated as an error.

Fixed: removed dma_done_latched from DMA_STATUS CSR:
`csrs_r(USB_CSR_DMA_STATUS) <= (0 => not shovel_done, 2 => error_reg, others => '0')`

### Theory analysis:
Even with DMA_STATUS bug, BULK_ERROR still posts a TRANSFER_EVENT to evt_ring_ptr.
event_trb_reg[31:0] = XHCI_TRB_TRANSFER_EVENT = 0x20. Byte 0 = 0x20 (non-zero).
Test polls byte at 0x040 for non-zero → should detect 0x20. So the poll timeout
suggests either:
A) Microcode never reaches SHVL_S (context/TRB issue)
B) DMA hangs (FIFO/AXI issue) → microcode stuck in S_WAIT_SHOVEL → watchdog → S_HALT
C) Event write fails or goes to wrong address
D) Something completely different prevents event posting

### Attempt 6: DMA_STATUS fix + diagnostic LEDs
After poll timeout at 0x040, test 11 enters diagnostic mode:
- LED6 (D11): upp_halt (microcode halted/error)
- LED5 (D10): event at 0x040 byte 0 non-zero
- LED4 (D9): event at 0x04C (DW3) non-zero
- LED3 (D8): secondary BRAM byte 0 non-zero (DMA data arrived)
- LED2 (D7): secondary BRAM byte 1 non-zero
- LED1-0 (D6-D5): upp_dbg_pc[3:2]

Expected outcomes:
- ALL OFF: microcode halted, no event, no DMA data → DMA hang + watchdog
- D11 ON only: halted, no data anywhere → early halt/error
- D10 ON: event posted but DMA failed → DMA_STATUS was sole issue (now fixed)
- D10+D8+D7: event + DMA data → should have passed (timing issue?)
- D11+D10: halted after posting event → secondary error

Result: D12 blinking, D8+D7 ON, all others OFF.
Interpretation:
- LED6 (D11) OFF: microcode NOT halted ✓
- LED5 (D10) OFF: NO event at 0x040 byte 0 ← CORE ISSUE
- LED4 (D9) OFF: NO event DW3 at 0x04C
- LED3 (D8) ON: DMA data byte 0 at secondary BRAM IS present ← DMA SUCCEEDED
- LED2 (D7) ON: DMA data byte 1 at secondary BRAM IS present
- LED1:0 (D6:D5) OFF: PC[3:2]=00 → microcode at idle (L_MAIN_WAIT area)

### Conclusions from Attempt 6
1. **DMA_STATUS fix worked** — DMA transfer completes successfully, data arrives
   at secondary BRAM. The dma_done_latched removal was the correct fix.
2. **No event posted** — BULK_POST_EVENT (and BULK_ERROR event) never executed.
3. **Microcode returned to idle** — completed BULK_DONE → L_MAIN_WAIT.
4. **Root cause**: The IOC bit extraction at BULK_ADVANCE fails, causing the
   microcode to skip BULK_POST_EVENT and fall through to BULK_DONE.

### Root Cause Analysis: FEXT barrel shifter for high bits

The IOC check uses `usb_fext(T0, TRB_IOC_BIT, 1)` where TRB_IOC_BIT=101.
Hardware implementation: `shift_right(unsigned(trb_reg), 101)` — a 128-bit
barrel shifter with 7-bit variable shift amount.

Key observation: FEXT for TRB_CYCLE_BIT (bit 96) WORKS correctly at
BULK_FETCH_TRB (the cycle bit check passes, bulk transfer proceeds).
But FEXT for bit 101 (IOC) returns 0 despite the TRB having IOC=1.

Difference:
- Bit 96: funct7[6:5]="11", rs1_addr=0 → fext_start=96 (word boundary)
- Bit 101: funct7[6:5]="11", rs1_addr=5 → fext_start=101 (mid-word)

Shift by 96 = exactly 3 word boundaries → simple 2-bit MUX on 32-bit words.
Shift by 101 = 3 words + 5 bits → requires word MUX AND sub-word shifter.
This more complex path may have a timing violation or synthesis bug on ECP5.

### Fix: Replace FEXT with RTRB+ANDI for IOC/chain checks

Instead of using the barrel shifter to extract individual bits from trb_reg,
use RTRB to read DW3 (the full 32-bit word) and then ANDI to test specific bits:
- RTRB T0, 3 → T0 = trb_reg[127:96] (simple 2-bit word select MUX)
- ANDI T1, T0, 32 → test IOC (bit 5 of DW3)
- ANDI T1, T0, 16 → test chain (bit 4 of DW3)

This bypasses the 128-bit barrel shifter entirely.

### Attempt 7: RTRB+ANDI fix
Result: D12 blinking, D8+D7 ON, others OFF. **Same as Attempt 6.**
The RTRB+ANDI approach also fails to post an event. This RULES OUT
the FEXT barrel shifter as the root cause.

Since both FEXT and RTRB produce the same result:
- FEXT works for other bit positions (type@106, slot_id@120) in commands
- RTRB word-select + ANDI should be trivially correct

The problem is NOT bit extraction. The microcode either:
A) Never reaches BULK_ADVANCE (despite DMA completing)
B) Reaches BULK_ADVANCE but trb_reg is corrupted (all DW3 bits zero)
C) Takes BULK_ERROR path but the error event also doesn't appear
D) evt_ring_ptr is at wrong address

### Diagnostic Attempt 8: Expanded event scan + TRB integrity
New LED encoding after poll timeout:
- LED6 (D11): upp_halt_s
- LED5 (D10): event at 0x040 (expected position)
- LED4 (D9):  event at 0x050 (off-by-one?)
- LED3 (D8):  secondary BRAM byte 0 non-zero (DMA data)
- LED2 (D7):  BRAM byte 0x38C bit 5 (IOC bit of Normal TRB — should be 1)
- LED1 (D6):  BRAM byte 0x38C bit 0 (cycle bit of Normal TRB — should be 1)
- LED0 (D5):  event at 0x030 (test 10's event — sanity check)

Result: D12 blinking, D8+D7+D6+D5 ON, others OFF = 0b0001111
- LED6 OFF: not halted
- LED5 OFF: NO event at 0x040
- LED4 OFF: NO event at 0x050 (not off-by-one)
- LED3 ON: DMA data present ✓
- LED2 ON: TRB 0x38C bit 5 (IOC) = 1 — **INTACT**
- LED1 ON: TRB 0x38C bit 0 (cycle) = 1 — **INTACT**
- LED0 ON: event at 0x030 (test 10) exists ✓

### Key Conclusions
1. TRB data is intact in BRAM. Both IOC=1 and C=1 bits present.
2. Both FEXT and RTRB+ANDI should correctly extract IOC=1.
3. Event ring works for commands (test 10 event at 0x030 exists).
4. NO event anywhere near 0x040 (not off-by-one).
5. DMA transfer succeeded (data at secondary BRAM).

**The problem is NOT bit extraction.** Either:
A) The microcode never reaches BULK_ADVANCE (loops back from DMA status)
B) EEVT/AXI write fails specifically AFTER a DMA shovel operation
C) The arbiter has a state issue after the shovel completes

### Diagnostic Attempt 9: Unconditional BULK_POST_EVENT
Force BULK_ADVANCE to unconditionally jump to BULK_POST_EVENT.
Removes ALL conditional logic (IOC/chain checks).
If event appears → conditional logic was somehow wrong despite intact TRB data
If no event → EEVT fails after DMA, or microcode never reaches BULK_ADVANCE

Result: D8+D7+D6+D5 ON, others OFF = 0b0001111. **Same as attempt 8.**
Interpretation (same ST_DIAG_T11 encoding):
- LED6 OFF: not halted
- LED5 OFF: NO event at 0x040
- LED4 OFF: NO event at 0x050
- LED3 ON: DMA data present ✓
- LED2 ON: TRB IOC bit intact ✓
- LED1 ON: TRB cycle bit intact ✓
- LED0 ON: Test 10 event at 0x030 exists ✓

**Unconditional BULK_POST_EVENT also fails.** This conclusively rules out
IOC/chain bit extraction as root cause. The microcode jumps straight from
BULK_ADVANCE to BULK_POST_EVENT → EEVT instruction, yet no event appears.

### Analysis: EEVT fails specifically after DMA shovel

Confirmed facts:
1. EEVT works for command events (tests 5, 8, 9, 10 all write events)
2. EEVT fails after bulk transfer (DMA shovel completed successfully)
3. DMA data arrives at secondary BRAM (shovel → dma_axi_out path works)
4. Microcode is NOT halted and returns to idle
5. TRB data intact in BRAM, unconditional path still fails

Architecture trace:
- EEVT sets axi_awvalid_r='1', axi_awaddr_r=evt_ring_ptr, axi_wvalid_r='1'
- m_axi_awvalid/m_axi_wdata go through dma_arbiter write ch0
- Arbiter: ARB_IDLE → ARB_WRITE_AW → ARB_WRITE_DATA → ARB_WRITE_RESP
- AXI write goes to primary BRAM (eth_bram_axi_slave)
- BRAM processes the write → event should appear

The shovel uses dma_axi_out (separate port, secondary BRAM). The arbiter
only handles TRB reads (ch0) and event writes (wr ch0) + DMEM DMA (wr ch1).
The shovel should NOT affect the arbiter's state.

Hypotheses:
A) evt_ring_ptr corrupted during bulk path (CSR write overwrote it?)
B) Arbiter stuck in non-IDLE state when EEVT fires (DMEM DMA or prior read?)
C) EEVT AXI write issued but data is all-zero (event_trb_reg cleared?)
D) AXI write reaches BRAM but DA readback misses it (wrong address?)
E) Microcode never reaches BULK_POST_EVENT despite unconditional jump
   (shovel error → BULK_ERROR path → different event address?)

### Diagnostic Attempt 10: Sentinel + AXI write address snoop

Plant sentinel byte 0xAA at 0x040 BEFORE doorbell. After timeout, check:
1. Whether sentinel was overwritten (AXI write reached 0x040 or not)
2. Snoop last AXI write address on primary BRAM to see where the
   arbiter's last write actually went

Changes:
- Test 11 seq 0.5: write sentinel 0xAA to 0x040 via DA port
- Add last_axi_wr_addr capture signal: latches m_axi_out.awaddr on awvalid+awready
- ST_DIAG_T11 revised encoding:
  - LED6 (D11): upp_halt_s
  - LED5 (D10): sentinel at 0x040 == 0xAA (unchanged → no AXI write to 0x040)
  - LED4 (D9):  sentinel at 0x040 != 0x00 and != 0xAA (partial overwrite)
  - LED3 (D8):  DMA data at secondary BRAM (sanity)
  - LED2:0 (D7:D5): last_axi_wr_addr[6:4] (which 16-byte BRAM region)

Expected outcomes:
- LED5=1, LED2:0=011: sentinel intact, last AXI write was 0x030 (test 10 event)
  → EEVT never issued or arbiter never forwarded write
- LED5=0, LED4=0, LED2:0=100: sentinel overwritten with zeros, last write 0x040
  → EEVT fired but event_trb_reg was all zeros
- LED5=0, LED4=1: sentinel overwritten with non-zero/non-0xAA data
  → EEVT fired with some data, investigate event_trb_reg contents

Result: D12 blinking, D10+D6+D5 ON, others OFF = diag_bits = 0b0100011
- LED6 (D11) OFF: NOT halted ✓
- LED5 (D10) ON: sentinel at 0x040 is STILL 0xAA → **NO AXI write to 0x040**
- LED4 (D9) OFF: n/a (sentinel unchanged)
- LED3 (D8) OFF: **DMA data NOT present at secondary BRAM!** ← NEW
- LED2:0 = 011: last_axi_wr_addr[6:4] = 0x03x = test 10's event

**CRITICAL CHANGE:** DMA data was present in attempts 6-9 (D8 ON) but is
now absent (D8 OFF). The DMA shovel never wrote to secondary BRAM.

Combined with sentinel intact and last AXI write at 0x03x:
- The microcode never entered the bulk transfer path at all
- No EEVT fired (no event at 0x040)
- No shovel ran (no DMA data at secondary BRAM)
- The doorbell for slot=1 target=3 was not processed as a bulk transfer

### Analysis: Doorbell dispatch failure

The only code change between attempts 9 and 10 was adding a sentinel DA
write (0xAA at 0x040) and changing the poll address from 0x040 to 0x04C.
These should NOT affect doorbell processing.

But the DMA data disappearing means either:
A) The doorbell never reached the microcode (AXI-Lite write failed?)
B) The doorbell was received but slot_id=1 lookup failed (context missing?)
C) The microcode dispatched to wrong handler (EP0 instead of BULK)
D) The FIFO was never consumed (shovel never started)
E) The shovel started but secondary BRAM never received data

Most likely: the microcode processes the doorbell but takes a wrong path,
never reaching BULK_INIT. This could happen if:
- Doorbell target extraction reads 0 → branches to EP0_PROCESS_TRB
- Context RAM lookup for slot=1, EP=3 returns stale/zero data
- BULK_FETCH_TRB reads TRB with wrong cycle bit → goes to BULK_DONE

### Diagnostic Attempt 11: Doorbell + FIFO + shovel liveness check

Add latch signals to detect whether key subsystems were ever activated:
1. fifo_ever_read: latches '1' if usb_fifo_rd_en ever pulses
2. dma_aw_ever: latches '1' if dma_axi_out.awvalid ever asserts
3. FIFO read pointer (rd_fifo_rptr) after timeout

LED encoding:
- LED6 (D11): upp_halt_s
- LED5 (D10): fifo_ever_read (shovel ever read from FIFO)
- LED4 (D9):  dma_aw_ever (shovel ever tried AXI write to secondary BRAM)
- LED3 (D8):  DMA data at secondary BRAM byte 0
- LED2 (D7):  rd_fifo_rptr > 0 (FIFO pointer advanced)
- LED1 (D6):  sentinel at 0x040 unchanged (0xAA)
- LED0 (D5):  event at 0x030 (test 10 sanity)

Expected outcomes:
- ALL OFF (except D5): doorbell dispatch failed, nothing happened
- D10+D9 ON: shovel fired but data lost → AXI/BRAM issue
- D7 ON only: FIFO read pointer advanced but shovel didn't fire → FSM bug

Result: D12 blinking, D6+D5 ON, others OFF = diag_bits = 0b0000011
- LED6 (D11) OFF: NOT halted
- LED5 (D10) OFF: fifo_ever_read = '0' — FIFO never read
- LED4 (D9) OFF: dma_aw_ever = '0' — shovel never wrote
- LED3 (D8) OFF: DMA data absent
- LED2 (D7) OFF: rd_fifo_rptr = 0 — FIFO never consumed
- LED1 (D6) ON: sentinel at 0x040 still 0xAA — no AXI write to 0x040
- LED0 (D5) ON: event at 0x030 (test 10) exists — sanity OK

**Microcode NEVER entered the bulk transfer path.** Combined with attempt 10
(same result), the doorbell for slot=1 target=3 was written but:
- No FIFO read (shovel never started)
- No event written (EEVT never executed)
- Microcode not halted (returned to idle)

## ROOT CAUSE FOUND: ctx_scratch CSR write-through bug

### Tracing the doorbell signal path

Doorbell AXI-Lite write (0x804, data=0x00000003) is correctly decoded:
- xhci_axi_lite_slave: db_index=(0x804-0x800)>>2=1, slot=1, target=data[7:0]=3
- doorbell_valid pulses for 1 cycle, doorbell_slot=1, doorbell_target=3
- usb_app_core captures: evt_doorbell='1', doorbell_slot_lat=1, doorbell_target_lat=3

Microcode L_DOORBELL_HANDLER (word 24):
- Read target=3 → T0=3, slot=1 → REG_SLOT=1
- slot≠0 → skip CMD_FETCH_TRB
- target≠0 → skip EP0
- target≠1 → skip INT
- target≥2 → jump to BULK_INIT ← CORRECT DISPATCH

BULK_INIT (word 1600):
1. `usb_lctx(REG_SLOT=1, REG_EP=3)` → load context_ram for slot 1, EP 3
2. Read ctx_scratch0 → REG_TR_PTR_LO (dequeue pointer)
3. Read ctx_scratch2 → REG_CYCLE_BIT (expected cycle bit)
4. Jump to BULK_FETCH_TRB

BULK_FETCH_TRB (word 1616):
1. `usb_ftrb(0, REG_TR_PTR_LO)` → fetch TRB from dequeue pointer
2. Extract cycle bit, compare with REG_CYCLE_BIT
3. **If mismatch → jump to BULK_DONE** (no TRB to process)

### The bug: ctx_scratch writes lost

CONFIGURE_EP (word 1968) copies EP context from host BRAM (0x340) to
ctx_scratch CSRs via `usb_csrw(USB_CSR_CTX_SCRATCH0..3, T0)`.

But the CSR write handler in usb_app_core.vhd falls through to:
```vhdl
when others => csrs_r(csr_addr_v) <= rs2_data;
```

This writes to `csrs_r(USB_CSR_CTX_SCRATCH0)`. But on the NEXT cycle,
lines 839-842 continuously override these CSRs from the `ctx_scratch` signal:
```vhdl
csrs_r(USB_CSR_CTX_SCRATCH0) <= ctx_scratch(31 downto 0);  -- overwrites!
```

Since `ctx_scratch` was never updated by the CSRW, the write is immediately
lost. When `usb_sctx` writes ctx_scratch to context_ram, it stores zeros.

Result: BULK_INIT reads all-zero context → dequeue_ptr=0x000, cycle_bit=0.
FTRB fetches from 0x000 (event ring area). The event TRB at 0x000 has
cycle bit=1, but REG_CYCLE_BIT=0 → mismatch → BULK_DONE immediately.
No shovel, no event, no error. Silent failure.

### Fix: ctx_scratch CSR write-through

Add explicit case handlers for CTX_SCRATCH0-3 in the CSRW handler that
write directly to the `ctx_scratch` signal (not `csrs_r`):
```vhdl
when USB_CSR_CTX_SCRATCH0 => ctx_scratch(31 downto 0) <= rs2_data;
when USB_CSR_CTX_SCRATCH1 => ctx_scratch(63 downto 32) <= rs2_data;
when USB_CSR_CTX_SCRATCH2 => ctx_scratch(95 downto 64) <= rs2_data;
when USB_CSR_CTX_SCRATCH3 => ctx_scratch(127 downto 96) <= rs2_data;
```

### Also fixed: DMA_STATUS CSR dma_done_latched bug

`csrs_r(USB_CSR_DMA_STATUS)` had `1 => dma_done_latched` which caused
every completed DMA to be treated as error (bit 1 always set after shovel).
Removed dma_done_latched from bit 1.

### Attempt 12: ctx_scratch + DMA_STATUS fixes

Result: D12 blinking, D10-D5 ON = diag_bits = 0b0111111
- LED6 (D11) OFF: NOT halted
- LED5 (D10) ON: **fifo_ever_read = '1' — FIFO WAS READ!**
- LED4 (D9) ON: **dma_aw_ever = '1' — shovel DID write!**
- LED3 (D8) ON: **DMA data present at secondary BRAM!**
- LED2 (D7) ON: **rd_fifo_rptr > 0 — FIFO consumed!**
- LED1 (D6) ON: sentinel at 0x040 still 0xAA — NO event written
- LED0 (D5) ON: test 10 event at 0x030 exists

**ctx_scratch fix CONFIRMED WORKING.** Bulk path now entered:
- Doorbell for slot=1 target=3 correctly dispatched to BULK_INIT
- Context loaded with correct dequeue pointer (0x380)
- TRB fetched, cycle bit matched, Normal TRB processed
- DMA shovel read FIFO, wrote to secondary BRAM — DMA SUCCEEDED

**BUT: EEVT still fails.** Sentinel at 0x040 intact = no AXI write to event
position. Same EEVT failure as attempts 6-9 but now with proof that the
bulk data path works end-to-end.

Note: BULK_ADVANCE diagnostic hack still active (unconditional jump to
BULK_POST_EVENT). So EEVT definitely executes. The AXI write either:
A) Goes to wrong address (evt_ring_ptr ≠ 0x040)
B) Arbiter doesn't forward the write after DMA activity
C) Event data is all-zero (0xAA sentinel would be partially overwritten)
D) Write completes but at an address outside the scanned range

### Attempt 13: AXI write path + event scan

Check where the last AXI write went and scan nearby event slots:
- LED6 (D11): event at 0x050 non-zero (overshot?)
- LED5 (D10): event at 0x060 non-zero
- LED4 (D9): BRAM 0x04C non-zero (DW3 of expected event at 0x040)
- LED3:0 (D8:D5): last_axi_wr_addr[7:4] (which 16-byte BRAM region)

Expected:
- last_axi_wr_addr = 0x04x → D8 ON only (EEVT wrote to 0x040 range)
- last_axi_wr_addr = 0x03x → D7+D6 ON (no new write since test 10)
- D11 ON → event at 0x050 (evt_ring_ptr was one slot ahead)
- D9 ON → DW3 at 0x04C has data (event present but DW0 is zero)

Result: D12 blinking, D6+D5 ON = diag_bits = 0b0000011
- LED6 (D11) OFF: NO event at 0x050
- LED5 (D10) OFF: NO event at 0x060
- LED4 (D9) OFF: BRAM 0x04C = 0x00 (no DW3 at event 0x040)
- LED3:0 = 0011 = last_axi_wr_addr[7:4] = 0x3

**Last AXI write was at 0x03x (test 10's event). NO new AXI write after
that.** EEVT either never fires or the arbiter never forwards the write.

### Attempt 14: AXI handshake + PC trace

Check the AXI write handshake state and microcode PC at diagnostic time:
- LED6 (D11): arb_aw_ever (arbiter m_axi_out.awvalid ever pulsed)
- LED5 (D10): m_axi_out.awvalid NOW (arbiter asserting write?)
- LED4 (D9): m_axi_in.awready NOW (BRAM accepting?)
- LED3 (D8): upp_halt_s
- LED2 (D7): fifo_ever_read (shovel ran?)
- LED1:0 (D6:D5): upp_dbg_pc_s[3:2] (PC region bits)

Expected outcomes:
- D11 ON + D10 ON: arbiter DID assert write, STILL asserting = stuck
  waiting for awready (BRAM issue)
- D11 ON + D10 OFF: arbiter wrote and completed, but data at wrong
  address or zero data written
- D11 OFF: arbiter NEVER forwarded the write — arbiter stuck or
  core_awvalid never propagated
- D7 ON: FIFO was read = shovel ran (confirms attempt 12)
- D8 ON: microcode halted (S_HALT)

Note: arb_aw_ever captures ALL arbiter writes including tests 5-10
events. It should ALWAYS be ON. If OFF, something is badly broken.

Result: D12 blinking, D11/D9/D7 ON, others OFF = diag_bits = 0b1010100
- LED6 (D11) ON: arb_aw_ever = '1' — arbiter DID write (tests 5-10 events) ✓
- LED5 (D10) OFF: awvalid = '0' — arbiter NOT asserting write now
- LED4 (D9) ON: awready = '1' — BRAM accepts writes ✓
- LED3 (D8) OFF: NOT halted ✓
- LED2 (D7) ON: fifo_ever_read = '1' — shovel ran ✓
- LED1 (D6) OFF: PC[3] = 0
- LED0 (D5) OFF: PC[2] = 0 → PC[3:2] = 00 → L_MAIN_WAIT (idle)

**Microcode returned to idle. Shovel ran. But NO new AXI write after test 10.**
Combined with attempt 13 (last_axi_wr_addr = 0x03x = test 10 event):
EEVT never issued an AXI write for test 11. Either:
A) evt_ring_ptr is corrupted (wrong address) → EEVT wrote elsewhere
B) Microcode never reaches BULK_POST_EVENT despite unconditional jump
C) EEVT fires but arbiter drops the request

### Attempt 15: evt_ring_ptr value diagnostic

Add debug output port for evt_ring_ptr[7:0] from usb_app_core through usb_top.
Display on LEDs to determine where test 11's event would be written.

LED encoding:
- LED6:0 (D11:D5): evt_ring_ptr[6:0]

Result: D12 blinking, D11 ON only = evt_ring_ptr[6:0] = 0b1000000 = 0x040

**evt_ring_ptr is CORRECT (0x040) but EEVT was NEVER executed.**

Proof: S_WAIT_AXI_WR has NO timeout. If EEVT fired:
- bvalid OK → ptr advances to 0x050 (contradiction: ptr=0x040)
- bvalid error → S_HALT (contradiction: not halted)
- No bvalid → stuck forever (contradiction: at idle)
All three outcomes contradict observations. EEVT never ran.

BULK_DONE is the only path that exits without EEVT.
From BULK_FETCH_TRB: cycle bit mismatch → BULK_DONE.
BULK_ERROR also has EEVT, so it would have advanced ptr too.

But the shovel DID run (attempt 12: fifo_ever_read=1, DMA data present).
So microcode DID enter bulk path, process TRB, run shovel, then...
something after shovel prevents reaching BULK_ADVANCE.

The DMA_STATUS check (BNEZ T0, BULK_ERROR at word 1718) is suspect.
Even if it branches to BULK_ERROR, BULK_ERROR's EEVT also didn't fire.
This means either: DMA_STATUS sent it to BULK_ERROR AND BULK_ERROR's
EEVT somehow failed (impossible per above), OR the microcode takes a
completely unexpected path after SHVL_W.

### Attempt 16: Force straight-line path (NOP DMA_STATUS check)

NOP out both the CSRS and BNEZ for DMA_STATUS check (words 1717-1718).
Forces completely straight-line: SHVL_W → pointer update → BULK_ADVANCE
→ BULK_POST_EVENT → EEVT.

Combined with existing unconditional BULK_ADVANCE jump, this creates
the most direct possible path from shovel to EEVT. No branches at all.

LED encoding:
- LED6 (D11): event at 0x040 non-zero (EEVT succeeded!)
- LED5 (D10): fifo_ever_read (shovel ran)
- LED4 (D9):  upp_halt_s
- LED3:0 (D8:D5): evt_ring_ptr[7:4]

Expected if straight-line works: D11+D10 ON, D8 ON (ptr[7:4]=0x5)
Expected if still fails: D10 ON, D8 OFF or D8=0x4 (ptr unchanged)

Expected: 0x040 = 0b1000000 = D11 ON only → evt_ring_ptr correct, EEVT never fired
         0x050 = 0b1010000 = D11+D9 ON → EEVT fired, ptr advanced, but write lost
         Other = corrupted ptr

## ROOT CAUSE FOUND: BULK_CALC_BURST branch target off-by-one

### Attempt 17: Architectural fix (5 phases)

Root cause: `lbl_target := idx + 3` at BULK_CALC_BURST (line 1345) should be `idx + 2`.
When `trb_len(64) < page_remain(0x1000)`, BLTU branched to `rv_mv(A0, T2)` (word 1687)
instead of `rv_mv(T2, REG_TRB_LEN)` (word 1686). A0 got page_remain=0x1000 instead
of trb_len=64. DMA shovel requested 4096 bytes from a 64-byte FIFO → WRITE_BURST
stalled permanently on empty FIFO. Microcode stuck in S_WAIT_SHOVEL. Watchdog never
fired (only incremented in S_EXECUTE). No event written.

### Fixes applied:
1. **Root cause**: `lbl_target := idx + 2` in usb_app_ucode_pkg.vhd
2. **Diagnostic removal**: Restored DMA_STATUS CSRS+BNEZ check, restored IOC/chain
   conditional logic in BULK_ADVANCE (removed unconditional jump hack)
3. **Watchdog defense-in-depth**: Watchdog counter now increments in ALL non-idle
   states (was only S_EXECUTE). Catches hung DMA, AXI, and FIFO stalls.
4. **DMA FIFO-empty timeout**: WRITE_BURST aborts after 0xFFFF cycles of empty FIFO
   (force wlast + dma_error). Prevents permanent hangs.
5. **Debug port cleanup**: Removed temporary dbg_evt_ptr port from usb_app_core,
   usb_top, usb_megatest.

### Result: ALL 15 TESTS PASS — knight rider LED sweep confirmed on FPGA.

Synthesis metrics: 28K LUT4 (33%), 10K FF (12%), 37 BRAM (17%), Fmax 63 MHz.
Bitstream: fpga/ecp5/usb_test.bit SHA256 ea6976052c651e91...db97edc7

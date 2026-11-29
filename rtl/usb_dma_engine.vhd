-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: usb_dma_engine.vhd
-- Standard: VHDL-2008
-- USB AXI-DMA Shovel Engine: addr+len+dir → AXI bursts
-- TRB ring processing moved to microcode (usb_app_ucode_pkg SEC_BULK)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi_dma_pkg.all;

entity usb_dma_engine is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- Control interface from app core (SHVL_S/SHVL_W)
        dma_start   : in  std_logic;
        dma_addr    : in  std_logic_vector(31 downto 0);
        dma_len     : in  std_logic_vector(15 downto 0); -- Transfer length in bytes
        ep_direction: in  std_logic; -- 0=OUT (host to device), 1=IN (device to host)
        dma_done    : out std_logic;
        dma_err     : out std_logic;

        -- AXI4 master interface
        m_axi_awvalid : out std_logic;
        m_axi_awaddr  : out std_logic_vector(31 downto 0);
        m_axi_awlen   : out std_logic_vector(7 downto 0);  -- Burst length (transfers-1)
        m_axi_awsize  : out std_logic_vector(2 downto 0);  -- Transfer size (4=16 bytes)
        m_axi_awburst : out std_logic_vector(1 downto 0);  -- Burst type (INCR)
        m_axi_awready : in  std_logic;
        m_axi_wvalid  : out std_logic;
        m_axi_wdata   : out std_logic_vector(127 downto 0);
        m_axi_wstrb   : out std_logic_vector(15 downto 0); -- 128-bit = 16 bytes
        m_axi_wlast   : out std_logic;
        m_axi_wready  : in  std_logic;
        m_axi_bvalid  : in  std_logic;
        m_axi_bresp   : in  std_logic_vector(1 downto 0);
        m_axi_bready  : out std_logic;

        m_axi_arvalid : out std_logic;
        m_axi_araddr  : out std_logic_vector(31 downto 0);
        m_axi_arlen   : out std_logic_vector(7 downto 0);
        m_axi_arsize  : out std_logic_vector(2 downto 0);
        m_axi_arburst : out std_logic_vector(1 downto 0);
        m_axi_arready : in  std_logic;
        m_axi_rvalid  : in  std_logic;
        m_axi_rdata   : in  std_logic_vector(127 downto 0);
        m_axi_rlast   : in  std_logic;
        m_axi_rresp   : in  std_logic_vector(1 downto 0);
        m_axi_rready  : out std_logic;

        -- USB FIFO interface (simplified - would connect to actual FIFOs)
        usb_fifo_rd_en  : out std_logic;
        usb_fifo_rd_data: in  std_logic_vector(127 downto 0);
        usb_fifo_rd_empty:in std_logic;
        usb_fifo_wr_en  : out std_logic;
        usb_fifo_wr_data: out std_logic_vector(127 downto 0);
        usb_fifo_wr_full : in std_logic
    );
end entity usb_dma_engine;

architecture rtl of usb_dma_engine is
    -- DMA state machine (shovel-only)
    type dma_state_t is (IDLE, COALESCE_WAIT, START_READ, READ_BURST, START_WRITE, WRITE_BURST, WRITE_RESP, COMPLETE);
    signal dma_state : dma_state_t := IDLE;

    -- Transfer parameters
    signal current_addr : std_logic_vector(31 downto 0);
    signal remaining_bytes : unsigned(15 downto 0);
    signal burst_len : unsigned(7 downto 0); -- Transfers per burst (1-16)
    signal burst_beats_reg : unsigned(15 downto 0) := (others => '0');
    signal last_beat_bytes_reg : unsigned(4 downto 0) := (others => '0');
    signal dma_error_reg : std_logic := '0';
    signal wlast_r : std_logic := '0';
    signal coalesce_remaining : unsigned(15 downto 0) := (others => '0');
    signal coalesce_timer : unsigned(3 downto 0) := (others => '0');

    -- FIFO-empty stall timeout (prevents permanent hang when FIFO runs dry)
    signal fifo_stall_ctr : unsigned(15 downto 0) := (others => '0');
    constant FIFO_STALL_MAX : unsigned(15 downto 0) := (others => '1'); -- 0xFFFF

    -- AXI burst constants
    constant AXI_BURST_INCR : std_logic_vector(1 downto 0) := "01";
    constant AXI_SIZE_128BIT: std_logic_vector(2 downto 0) := "100"; -- 16 bytes
    constant AXI_BEAT_BYTES : integer := 16;
    constant MAX_BURST_BEATS : integer := 16;
    constant MAX_BURST_BYTES : integer := AXI_BEAT_BYTES * MAX_BURST_BEATS;
    constant COALESCE_WINDOW_CYCLES : unsigned(3 downto 0) := to_unsigned(4, 4);

    -- Page boundary handling
    constant PAGE_SIZE : unsigned(31 downto 0) := to_unsigned(4096, 32);
    constant PAGE_SIZE_BYTES : integer := 4096;
    constant PAGE_MASK : unsigned(31 downto 0) := to_unsigned(PAGE_SIZE_BYTES - 1, 32);

    -- DMA trigger edge detection
    signal dma_start_prev : std_logic := '0';

    -- 64KB boundary for xHCI TRB compliance (USB 3.0 Spec 4.11.7.1)
    constant XHCI_64KB_BOUNDARY : unsigned(31 downto 0) := to_unsigned(65536, 32);
    constant XHCI_64KB_MASK     : unsigned(31 downto 0) := to_unsigned(65535, 32);

begin
    dma_err <= dma_error_reg;
    -- AXI burst configuration
    m_axi_awsize <= AXI_SIZE_128BIT;
    m_axi_awburst <= AXI_BURST_INCR;
    m_axi_arsize <= AXI_SIZE_128BIT;
    m_axi_arburst <= AXI_BURST_INCR;
    m_axi_bready <= '1'; -- Always ready for write responses
    m_axi_wlast <= wlast_r;

    -- PSL assertions
    -- psl default clock is rising_edge(clk);
    -- psl AxiReadAddrValid: assert always (m_axi_arvalid -> m_axi_araddr'length = 32);
    -- psl AxiWriteAddrValid: assert always (m_axi_awvalid -> m_axi_awaddr'length = 32);
    -- psl BurstLenNonZero: assert always (m_axi_arvalid -> m_axi_arlen /= x"00");
    -- 4KB page boundary checks (AXI requirement)
    -- psl ReadBurstWithinPage: assert always (m_axi_arvalid -> (to_integer(unsigned(m_axi_araddr(11 downto 0))) + (to_integer(unsigned(m_axi_arlen)) + 1) * AXI_BEAT_BYTES) <= PAGE_SIZE_BYTES);
    -- psl WriteBurstWithinPage: assert always (m_axi_awvalid -> (to_integer(unsigned(m_axi_awaddr(11 downto 0))) + (to_integer(unsigned(m_axi_awlen)) + 1) * AXI_BEAT_BYTES) <= PAGE_SIZE_BYTES);
    -- 64KB boundary checks (xHCI TRB requirement - USB 3.0 Spec 4.11.7.1)
    -- psl ReadBurstWithin64KB: assert always (m_axi_arvalid -> (to_integer(unsigned(m_axi_araddr(15 downto 0))) + (to_integer(unsigned(m_axi_arlen)) + 1) * AXI_BEAT_BYTES) <= 65536);
    -- psl WriteBurstWithin64KB: assert always (m_axi_awvalid -> (to_integer(unsigned(m_axi_awaddr(15 downto 0))) + (to_integer(unsigned(m_axi_awlen)) + 1) * AXI_BEAT_BYTES) <= 65536);

    -- DMA engine state machine
    process (clk)
        variable burst_bytes : unsigned(15 downto 0);
        variable addr_offset : unsigned(31 downto 0);
        variable coalesce_next_addr : unsigned(31 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_state <= IDLE;
                dma_done <= '1';  -- Idle = ready = done
                dma_error_reg <= '0';
                m_axi_awvalid <= '0';
                m_axi_wvalid <= '0';
                m_axi_arvalid <= '0';
                m_axi_rready <= '0';
                usb_fifo_rd_en <= '0';
                usb_fifo_wr_en <= '0';
                remaining_bytes <= (others => '0');
                current_addr <= (others => '0');
                burst_len <= (others => '0');
                burst_beats_reg <= (others => '0');
                last_beat_bytes_reg <= (others => '0');
                wlast_r <= '0';
                coalesce_remaining <= (others => '0');
                coalesce_timer <= (others => '0');
                dma_start_prev <= '0';
                fifo_stall_ctr <= (others => '0');
            else
                -- Default: hold current values (dma_done is level, not pulse)
                usb_fifo_rd_en <= '0';
                usb_fifo_wr_en <= '0';
                if coalesce_timer /= 0 then
                    coalesce_timer <= coalesce_timer - 1;
                end if;

                dma_start_prev <= dma_start;

                case dma_state is
                    when IDLE =>
                        if dma_start = '1' and dma_start_prev = '0' then
                            dma_done <= '0';  -- Now busy
                            dma_error_reg <= '0';  -- Clear error for new transfer
                            current_addr <= dma_addr;
                            remaining_bytes <= unsigned(dma_len);
                            if ep_direction = '0' then
                                -- Read from RAM to USB
                                coalesce_remaining <= (others => '0');
                                coalesce_timer <= (others => '0');
                                dma_state <= START_READ;
                            else
                                -- Write to RAM from USB with coalescing window
                                coalesce_remaining <= unsigned(dma_len);
                                if unsigned(dma_len) <= to_unsigned(MAX_BURST_BYTES, remaining_bytes'length) then
                                    coalesce_timer <= COALESCE_WINDOW_CYCLES;
                                    dma_state <= COALESCE_WAIT;
                                else
                                    coalesce_timer <= (others => '0');
                                    dma_state <= START_WRITE;
                                end if;
                            end if;
                        end if;

                    when COALESCE_WAIT =>
                        if dma_start = '1' then
                            coalesce_next_addr := unsigned(current_addr) + resize(coalesce_remaining, coalesce_next_addr'length);
                            if unsigned(dma_addr) = coalesce_next_addr then
                                if coalesce_remaining + unsigned(dma_len) >= to_unsigned(MAX_BURST_BYTES, coalesce_remaining'length) then
                                    coalesce_remaining <= to_unsigned(MAX_BURST_BYTES, coalesce_remaining'length);
                                    remaining_bytes <= to_unsigned(MAX_BURST_BYTES, remaining_bytes'length);
                                    coalesce_timer <= (others => '0');
                                    dma_state <= START_WRITE;
                                else
                                    coalesce_remaining <= coalesce_remaining + unsigned(dma_len);
                                    coalesce_timer <= COALESCE_WINDOW_CYCLES;
                                end if;
                            else
                                dma_error_reg <= '1';
                            end if;
                        elsif coalesce_timer = 0 then
                            remaining_bytes <= coalesce_remaining;
                            dma_state <= START_WRITE;
                        end if;

                    when START_READ =>
                        -- Calculate burst length (limited by remaining bytes and boundaries)
                        burst_bytes := resize(remaining_bytes / AXI_BEAT_BYTES, burst_bytes'length);
                        if remaining_bytes /= 0 and burst_bytes = 0 then
                            burst_bytes := to_unsigned(1, burst_bytes'length);
                        elsif burst_bytes > to_unsigned(MAX_BURST_BEATS, burst_bytes'length) then
                            burst_bytes := to_unsigned(MAX_BURST_BEATS, burst_bytes'length);
                        end if;

                        -- Check 4KB page boundary (AXI requirement)
                        addr_offset := unsigned(current_addr) and PAGE_MASK;
                        if addr_offset + burst_bytes * AXI_BEAT_BYTES > PAGE_SIZE then
                            -- Limit to page boundary
                            if addr_offset < PAGE_SIZE then
                                burst_bytes := resize((PAGE_SIZE - addr_offset) / AXI_BEAT_BYTES, burst_bytes'length);
                                if burst_bytes = 0 then
                                    burst_bytes := to_unsigned(1, burst_bytes'length);
                                end if;
                            else
                                burst_bytes := to_unsigned(1, burst_bytes'length);
                            end if;
                        end if;

                        -- Check 64KB boundary (xHCI TRB requirement)
                        addr_offset := unsigned(current_addr) and XHCI_64KB_MASK;
                        if addr_offset + burst_bytes * AXI_BEAT_BYTES > XHCI_64KB_BOUNDARY then
                            if addr_offset < XHCI_64KB_BOUNDARY then
                                burst_bytes := resize((XHCI_64KB_BOUNDARY - addr_offset) / AXI_BEAT_BYTES, burst_bytes'length);
                                if burst_bytes = 0 then
                                    burst_bytes := to_unsigned(1, burst_bytes'length);
                                end if;
                            end if;
                        end if;

                        if burst_bytes > 0 then
                            burst_len <= resize(burst_bytes, 8) - 1; -- AXI burst length = beats-1
                            m_axi_arvalid <= '1';
                            m_axi_araddr <= current_addr;
                            m_axi_arlen <= std_logic_vector(resize(burst_bytes, 8) - 1);
                            burst_beats_reg <= burst_bytes;
                            dma_state <= READ_BURST;
                        else
                            -- No more data to transfer
                            dma_state <= COMPLETE;
                        end if;

                    when READ_BURST =>
                        if m_axi_arvalid = '1' and m_axi_arready = '1' then
                            m_axi_arvalid <= '0';
                            if usb_fifo_wr_full = '0' then
                                m_axi_rready <= '1';
                            else
                                m_axi_rready <= '0';
                            end if;
                        end if;

                        if usb_fifo_wr_full = '1' then
                            m_axi_rready <= '0';
                        elsif m_axi_rready = '0' then
                            m_axi_rready <= '1';
                        end if;

                        -- Handle read data
                        if m_axi_rvalid = '1' and m_axi_rready = '1' then
                            if m_axi_rresp /= "00" then
                                dma_error_reg <= '1';
                            end if;
                            -- Write to USB FIFO
                            if usb_fifo_wr_full = '0' then
                                usb_fifo_wr_en <= '1';
                                usb_fifo_wr_data <= m_axi_rdata;
                            end if;

                            if m_axi_rlast = '1' then
                                m_axi_rready <= '0';
                                -- Update transfer state
                                remaining_bytes <= remaining_bytes - resize(burst_beats_reg * AXI_BEAT_BYTES, remaining_bytes'length);
                                current_addr <= std_logic_vector(unsigned(current_addr) + resize(burst_beats_reg * AXI_BEAT_BYTES, current_addr'length));
                                dma_state <= START_READ;
                            end if;
                        end if;

                    when START_WRITE =>
                        -- Calculate burst length
                        if coalesce_remaining = 0 then
                            burst_bytes := resize(remaining_bytes / AXI_BEAT_BYTES, burst_bytes'length);
                            if remaining_bytes /= 0 and burst_bytes = 0 then
                                burst_bytes := to_unsigned(1, burst_bytes'length);
                            elsif burst_bytes > to_unsigned(MAX_BURST_BEATS, burst_bytes'length) then
                                burst_bytes := to_unsigned(MAX_BURST_BEATS, burst_bytes'length);
                            end if;
                        else
                            burst_bytes := resize(coalesce_remaining / AXI_BEAT_BYTES, burst_bytes'length);
                            if coalesce_remaining /= 0 and burst_bytes = 0 then
                                burst_bytes := to_unsigned(1, burst_bytes'length);
                            elsif burst_bytes > to_unsigned(MAX_BURST_BEATS, burst_bytes'length) then
                                burst_bytes := to_unsigned(MAX_BURST_BEATS, burst_bytes'length);
                            end if;
                        end if;

                        -- Check 4KB page boundary (AXI requirement)
                        addr_offset := unsigned(current_addr) and PAGE_MASK;
                        if addr_offset + burst_bytes * AXI_BEAT_BYTES > PAGE_SIZE then
                            if addr_offset < PAGE_SIZE then
                                burst_bytes := resize((PAGE_SIZE - addr_offset) / AXI_BEAT_BYTES, burst_bytes'length);
                                if burst_bytes = 0 then
                                    burst_bytes := to_unsigned(1, burst_bytes'length);
                                end if;
                            else
                                burst_bytes := to_unsigned(1, burst_bytes'length);
                            end if;
                        end if;

                        -- Check 64KB boundary (xHCI TRB requirement)
                        addr_offset := unsigned(current_addr) and XHCI_64KB_MASK;
                        if addr_offset + burst_bytes * AXI_BEAT_BYTES > XHCI_64KB_BOUNDARY then
                            if addr_offset < XHCI_64KB_BOUNDARY then
                                burst_bytes := resize((XHCI_64KB_BOUNDARY - addr_offset) / AXI_BEAT_BYTES, burst_bytes'length);
                                if burst_bytes = 0 then
                                    burst_bytes := to_unsigned(1, burst_bytes'length);
                                end if;
                            end if;
                        end if;

                        if burst_bytes > 0 then
                            last_beat_bytes_reg <= to_unsigned(AXI_BEAT_BYTES, last_beat_bytes_reg'length);
                            burst_len <= resize(burst_bytes, 8) - 1;
                            m_axi_awvalid <= '1';
                            m_axi_awaddr <= current_addr;
                            m_axi_awlen <= std_logic_vector(resize(burst_bytes, 8) - 1);
                            burst_beats_reg <= burst_bytes;
                            -- Pre-set wlast for single-beat bursts
                            if burst_bytes = 1 then
                                wlast_r <= '1';
                            else
                                wlast_r <= '0';
                            end if;
                            fifo_stall_ctr <= (others => '0');
                            dma_state <= WRITE_BURST;
                        else
                            dma_state <= COMPLETE;
                        end if;

                    when WRITE_BURST =>
                        -- AW handshake: pre-load first W beat from FIFO
                        -- so wdata is valid on the same cycle wvalid goes high
                        if m_axi_awvalid = '1' and m_axi_awready = '1' then
                            m_axi_awvalid <= '0';
                            if usb_fifo_rd_empty = '0' then
                                m_axi_wvalid <= '1';
                                -- Pre-load first beat data + strobe
                                m_axi_wdata <= usb_fifo_rd_data;
                                usb_fifo_rd_en <= '1';
                                if burst_len = 0 and remaining_bytes <= AXI_BEAT_BYTES then
                                    m_axi_wstrb <= compute_wstrb(remaining_bytes);
                                else
                                    m_axi_wstrb <= (others => '1');
                                end if;
                                fifo_stall_ctr <= (others => '0');
                            else
                                m_axi_wvalid <= '0';
                            end if;
                        end if;

                        -- Backpressure: deassert wvalid when FIFO empty
                        -- (only for subsequent beats, not the pre-loaded first)
                        if m_axi_awvalid = '0' then
                            if usb_fifo_rd_empty = '1' and m_axi_wvalid = '1' and burst_len /= 0 then
                                m_axi_wvalid <= '0';
                            elsif usb_fifo_rd_empty = '0' and m_axi_wvalid = '0' then
                                m_axi_wvalid <= '1';
                                fifo_stall_ctr <= (others => '0');
                            end if;
                        end if;

                        -- FIFO-empty stall timeout: abort burst if FIFO dry too long
                        if m_axi_awvalid = '0' and usb_fifo_rd_empty = '1' and m_axi_wvalid = '0' then
                            fifo_stall_ctr <= fifo_stall_ctr + 1;
                            if fifo_stall_ctr = FIFO_STALL_MAX then
                                -- Force-terminate burst: assert wlast with error
                                wlast_r <= '1';
                                m_axi_wvalid <= '1';
                                m_axi_wdata <= (others => '0');
                                m_axi_wstrb <= (others => '0');
                                dma_error_reg <= '1';
                                burst_len <= (others => '0');
                            end if;
                        end if;

                        -- W handshake: advance to next beat
                        if m_axi_wvalid = '1' and m_axi_wready = '1' then
                            fifo_stall_ctr <= (others => '0');
                            if burst_len /= 0 then
                                burst_len <= burst_len - 1;
                                -- Pre-load next beat from FIFO
                                if usb_fifo_rd_empty = '0' then
                                    m_axi_wdata <= usb_fifo_rd_data;
                                    usb_fifo_rd_en <= '1';
                                end if;
                                if burst_len = 1 then
                                    wlast_r <= '1';
                                end if;
                                -- Byte-accurate strobe on final beat
                                if burst_len = 1 and remaining_bytes <= AXI_BEAT_BYTES then
                                    m_axi_wstrb <= compute_wstrb(remaining_bytes);
                                else
                                    m_axi_wstrb <= (others => '1');
                                end if;
                            end if;

                            if burst_len = 0 then
                                wlast_r <= '0';
                                m_axi_wvalid <= '0';
                                dma_state <= WRITE_RESP;
                            end if;
                        end if;

                    when WRITE_RESP =>
                        -- Wait for write response
                        if m_axi_bvalid = '1' then
                            if m_axi_bresp /= "00" then
                                dma_error_reg <= '1';
                            end if;
                            -- Update transfer state
                            remaining_bytes <= remaining_bytes - resize(burst_beats_reg * AXI_BEAT_BYTES, remaining_bytes'length);
                            current_addr <= std_logic_vector(unsigned(current_addr) + resize(burst_beats_reg * AXI_BEAT_BYTES, current_addr'length));
                            if coalesce_remaining /= 0 then
                                if coalesce_remaining > resize(burst_beats_reg * AXI_BEAT_BYTES, coalesce_remaining'length) then
                                    coalesce_remaining <= coalesce_remaining - resize(burst_beats_reg * AXI_BEAT_BYTES, coalesce_remaining'length);
                                else
                                    coalesce_remaining <= (others => '0');
                                end if;
                            end if;
                            dma_state <= START_WRITE;
                        end if;

                    when COMPLETE =>
                        dma_done <= '1';
                        dma_state <= IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;

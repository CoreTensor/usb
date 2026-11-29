-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- USB DMA Engine Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_usb_dma_engine is
end entity tb_usb_dma_engine;

architecture sim of tb_usb_dma_engine is
    signal clk         : std_logic := '0';
    signal rst         : std_logic := '1';

    signal dma_start   : std_logic := '0';
    signal dma_addr    : std_logic_vector(31 downto 0) := (others => '0');
    signal dma_len     : std_logic_vector(15 downto 0) := (others => '0');
    signal ep_direction : std_logic := '0';
    signal dma_done    : std_logic;
    signal dma_err     : std_logic;

    -- AXI4 signals (simplified)
    signal m_axi_awvalid : std_logic;
    signal m_axi_awaddr  : std_logic_vector(31 downto 0);
    signal m_axi_awlen   : std_logic_vector(7 downto 0);
    signal m_axi_awsize  : std_logic_vector(2 downto 0);
    signal m_axi_awburst : std_logic_vector(1 downto 0);
    signal m_axi_awready : std_logic := '0';
    signal m_axi_wvalid  : std_logic;
    signal m_axi_wdata   : std_logic_vector(127 downto 0);
    signal m_axi_wstrb   : std_logic_vector(15 downto 0);
    signal m_axi_wlast   : std_logic;
    signal m_axi_wready  : std_logic := '0';
    signal m_axi_bvalid  : std_logic := '0';
    signal m_axi_bresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_bready  : std_logic;

    signal m_axi_arvalid : std_logic;
    signal m_axi_araddr  : std_logic_vector(31 downto 0);
    signal m_axi_arlen   : std_logic_vector(7 downto 0);
    signal m_axi_arsize  : std_logic_vector(2 downto 0);
    signal m_axi_arburst : std_logic_vector(1 downto 0);
    signal m_axi_arready : std_logic := '0';
    signal m_axi_rvalid  : std_logic := '0';
    signal m_axi_rdata   : std_logic_vector(127 downto 0) := (others => '0');
    signal m_axi_rlast   : std_logic := '0';
    signal m_axi_rresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_rready  : std_logic;

    -- USB FIFO signals
    signal usb_fifo_rd_en  : std_logic;
    signal usb_fifo_rd_data: std_logic_vector(127 downto 0) := x"DEADBEEFDEADBEEFDEADBEEFDEADBEEF";
    signal usb_fifo_rd_empty: std_logic := '0';
    signal usb_fifo_wr_en  : std_logic;
    signal usb_fifo_wr_data: std_logic_vector(127 downto 0);
    signal usb_fifo_wr_full : std_logic := '0';

    signal force_bresp_err : std_logic := '0';
    signal force_rresp_err : std_logic := '0';

    signal capture_clear : std_logic := '0';
    signal ar_count : integer range 0 to 2 := 0;
    signal aw_count : integer range 0 to 2 := 0;
    signal ar_addr0 : std_logic_vector(31 downto 0) := (others => '0');
    signal ar_addr1 : std_logic_vector(31 downto 0) := (others => '0');
    signal aw_addr0 : std_logic_vector(31 downto 0) := (others => '0');
    signal aw_addr1 : std_logic_vector(31 downto 0) := (others => '0');
    signal ar_len0  : std_logic_vector(7 downto 0) := (others => '0');
    signal ar_len1  : std_logic_vector(7 downto 0) := (others => '0');
    signal aw_len0  : std_logic_vector(7 downto 0) := (others => '0');
    signal aw_len1  : std_logic_vector(7 downto 0) := (others => '0');

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure wait_cycles(n : integer) is
    begin
        for i in 1 to n loop
            wait until rising_edge(clk);
        end loop;
    end procedure;

begin
    clk <= not clk after 5 ns;

    dut : entity work.usb_dma_engine
    port map (
        clk => clk,
        rst => rst,
        dma_start => dma_start,
        dma_addr => dma_addr,
        dma_len => dma_len,
        ep_direction => ep_direction,
        dma_done => dma_done,
        dma_err => dma_err,
        m_axi_awvalid => m_axi_awvalid,
        m_axi_awaddr => m_axi_awaddr,
        m_axi_awlen => m_axi_awlen,
        m_axi_awsize => m_axi_awsize,
        m_axi_awburst => m_axi_awburst,
        m_axi_awready => m_axi_awready,
        m_axi_wvalid => m_axi_wvalid,
        m_axi_wdata => m_axi_wdata,
        m_axi_wstrb => m_axi_wstrb,
        m_axi_wlast => m_axi_wlast,
        m_axi_wready => m_axi_wready,
        m_axi_bvalid => m_axi_bvalid,
        m_axi_bresp => m_axi_bresp,
        m_axi_bready => m_axi_bready,
        m_axi_arvalid => m_axi_arvalid,
        m_axi_araddr => m_axi_araddr,
        m_axi_arlen => m_axi_arlen,
        m_axi_arsize => m_axi_arsize,
        m_axi_arburst => m_axi_arburst,
        m_axi_arready => m_axi_arready,
        m_axi_rvalid => m_axi_rvalid,
        m_axi_rdata => m_axi_rdata,
        m_axi_rlast => m_axi_rlast,
        m_axi_rresp => m_axi_rresp,
        m_axi_rready => m_axi_rready,
        usb_fifo_rd_en => usb_fifo_rd_en,
        usb_fifo_rd_data => usb_fifo_rd_data,
        usb_fifo_rd_empty => usb_fifo_rd_empty,
        usb_fifo_wr_en => usb_fifo_wr_en,
        usb_fifo_wr_data => usb_fifo_wr_data,
        usb_fifo_wr_full => usb_fifo_wr_full
    );

    axi_model : process
        variable wactive : std_logic := '0';
        variable rvalid_reg : std_logic := '0';
        variable bvalid_reg : std_logic := '0';
    begin
        m_axi_arready <= '0';
        m_axi_awready <= '0';
        m_axi_rvalid <= '0';
        m_axi_rlast <= '0';
        m_axi_wready <= '0';
        m_axi_bvalid <= '0';
        loop
            wait until rising_edge(clk);
            m_axi_arready <= '0';
            m_axi_awready <= '0';
            m_axi_rvalid <= rvalid_reg;
            m_axi_rlast <= rvalid_reg;
            m_axi_wready <= '0';
            m_axi_bvalid <= bvalid_reg;
            if rvalid_reg = '1' then
                m_axi_rresp <= "10" when force_rresp_err = '1' else "00";
            else
                m_axi_rresp <= "00";
            end if;
            if bvalid_reg = '1' then
                m_axi_bresp <= "10" when force_bresp_err = '1' else "00";
            else
                m_axi_bresp <= "00";
            end if;

            if rvalid_reg = '1' and m_axi_rready = '1' then
                rvalid_reg := '0';
            end if;

            if bvalid_reg = '1' and m_axi_bready = '1' then
                bvalid_reg := '0';
            end if;

            if m_axi_arvalid = '1' then
                m_axi_arready <= '1';
                m_axi_rdata <= x"123456789ABCDEF0FEDCBA9876543210";
                if rvalid_reg = '0' then
                    rvalid_reg := '1';
                end if;
            end if;

            if m_axi_awvalid = '1' then
                m_axi_awready <= '1';
                wactive := '1';
            end if;

            if wactive = '1' then
                m_axi_wready <= '1';
                if m_axi_wvalid = '1' and m_axi_wlast = '1' then
                    wactive := '0';
                    bvalid_reg := '1';
                end if;
            end if;
        end loop;
    end process;

    capture_mon : process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or capture_clear = '1' then
                ar_count <= 0;
                aw_count <= 0;
                ar_addr0 <= (others => '0');
                ar_addr1 <= (others => '0');
                aw_addr0 <= (others => '0');
                aw_addr1 <= (others => '0');
                ar_len0 <= (others => '0');
                ar_len1 <= (others => '0');
                aw_len0 <= (others => '0');
                aw_len1 <= (others => '0');
            else
                if m_axi_arvalid = '1' and m_axi_arready = '1' then
                    if ar_count = 0 then
                        ar_addr0 <= m_axi_araddr;
                        ar_len0 <= m_axi_arlen;
                        ar_count <= 1;
                    elsif ar_count = 1 then
                        ar_addr1 <= m_axi_araddr;
                        ar_len1 <= m_axi_arlen;
                        ar_count <= 2;
                    end if;
                end if;
                if m_axi_awvalid = '1' and m_axi_awready = '1' then
                    if aw_count = 0 then
                        aw_addr0 <= m_axi_awaddr;
                        aw_len0 <= m_axi_awlen;
                        aw_count <= 1;
                    elsif aw_count = 1 then
                        aw_addr1 <= m_axi_awaddr;
                        aw_len1 <= m_axi_awlen;
                        aw_count <= 2;
                    end if;
                end if;
            end if;
        end if;
    end process;

    stim : process
    begin
        -- Reset
        rst <= '1';
        wait_cycles(2);
        rst <= '0';
        wait_cycles(2);

        -- Test 1: DMA read from RAM to USB
        report "Testing DMA read transfer" severity note;
        dma_addr <= x"00001000"; -- Address
        dma_len <= x"0010";      -- 16 bytes = 1 transfer
        ep_direction <= '0';          -- Read from RAM
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';

        -- Wait for completion
        wait until dma_done = '1';
        wait_cycles(1);
        check(dma_done = '1', "DMA read should complete");

        -- Test 2: DMA write from USB to RAM (two bursts)
        report "Testing DMA write transfer" severity note;
        dma_addr <= x"00002000";
        dma_len <= x"0040";      -- 64 bytes = 4 transfers
        ep_direction <= '1';          -- Write to RAM
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait until dma_done = '1';
        wait_cycles(1);
        check(dma_done = '1', "DMA write should complete");
        check(dma_err = '0', "DMA error should be clear after normal write");

        -- Test 3: DMA read with RRESP error
        report "Testing DMA read error response" severity note;
        force_rresp_err <= '1';
        dma_addr <= x"00003000";
        dma_len <= x"0010";      -- 16 bytes
        ep_direction <= '0';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait until dma_done = '1';
        wait_cycles(1);
        check(dma_err = '1', "DMA error should latch on read error");
        force_rresp_err <= '0';

        -- Test 4: DMA write with BRESP error
        report "Testing DMA write error response" severity note;
        force_bresp_err <= '1';
        dma_addr <= x"00004000";
        dma_len <= x"0010";
        ep_direction <= '1';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait until dma_done = '1';
        wait_cycles(1);
        check(dma_err = '1', "DMA error should latch on write error");
        force_bresp_err <= '0';

        -- Test 5: Coalescing small contiguous writes
        report "Testing DMA coalescing for contiguous writes" severity note;
        dma_addr <= x"00005000";
        dma_len <= x"0010"; -- 16 bytes
        ep_direction <= '1';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait_cycles(1);
        dma_addr <= x"00005010";
        dma_len <= x"0010";
        ep_direction <= '1';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait_cycles(1);
        dma_addr <= x"00005020";
        dma_len <= x"0010";
        ep_direction <= '1';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait until dma_done = '1';
        wait_cycles(1);
        check(dma_err = '0', "DMA error should be clear after coalesced write");

        -- Test 6: Read across 4KB boundary
        report "Testing DMA read 4KB boundary split" severity note;
        capture_clear <= '1';
        wait until rising_edge(clk);
        capture_clear <= '0';
        dma_addr <= x"00001FF0";
        dma_len <= x"0030"; -- 48 bytes crosses boundary
        ep_direction <= '0';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait until dma_done = '1';
        wait_cycles(1);
        check(ar_count = 2, "Read should split into two bursts at page boundary");
        check(ar_addr0 = x"00001FF0", "Read burst 0 address should hit page end");
        check(ar_len0 = x"00", "Read burst 0 length should be 1 beat");
        check(ar_addr1 = x"00002000", "Read burst 1 address should start next page");
        check(ar_len1 = x"01", "Read burst 1 length should be 2 beats");

        -- Test 7: Write across 4KB boundary
        report "Testing DMA write 4KB boundary split" severity note;
        capture_clear <= '1';
        wait until rising_edge(clk);
        capture_clear <= '0';
        dma_addr <= x"00002FF0";
        dma_len <= x"0030"; -- 48 bytes crosses boundary
        ep_direction <= '1';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait until dma_done = '1';
        wait_cycles(1);
        check(aw_count = 2, "Write should split into two bursts at page boundary");
        check(aw_addr0 = x"00002FF0", "Write burst 0 address should hit page end");
        check(aw_len0 = x"00", "Write burst 0 length should be 1 beat");
        check(aw_addr1 = x"00003000", "Write burst 1 address should start next page");
        check(aw_len1 = x"01", "Write burst 1 length should be 2 beats");

        -- Test 8: Read backpressure (USB FIFO full stalls R channel)
        report "Testing DMA read backpressure" severity note;
        usb_fifo_wr_full <= '1';
        dma_addr <= x"00006000";
        dma_len <= x"0010";
        ep_direction <= '0';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait_cycles(4);
        check(m_axi_rready = '0', "RREADY should deassert when USB FIFO is full");
        usb_fifo_wr_full <= '0';
        wait until dma_done = '1';
        wait_cycles(1);

        -- Test 9: Write backpressure (USB FIFO empty stalls W channel)
        report "Testing DMA write backpressure" severity note;
        usb_fifo_rd_empty <= '1';
        dma_addr <= x"00007000";
        dma_len <= x"0010";
        ep_direction <= '1';
        dma_start <= '1';
        wait until rising_edge(clk);
        dma_start <= '0';
        wait_cycles(4);
        check(m_axi_wvalid = '0', "WVALID should deassert when USB FIFO is empty");
        usb_fifo_rd_empty <= '0';
        wait until dma_done = '1';
        wait_cycles(1);

        report "=== ALL USB DMA ENGINE TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

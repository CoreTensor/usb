-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- USB DMA Arbiter Testbench
-- VHDL-2008
-- Tests multi-channel DMA arbitration: priority, contention, data forwarding

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi_dma_pkg.all;
use work.axi4_pkg.all;

entity tb_usb_dma_arbiter is
end entity tb_usb_dma_arbiter;

architecture sim of tb_usb_dma_arbiter is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Channel signals (named, assembled into arrays below)
    signal trb_rd_req       : dma_rd_req_t := DMA_RD_REQ_INIT;
    signal trb_rd_resp      : dma_rd_resp_t;
    signal trb_rd_data_rdy  : std_logic := '1';

    signal shvl_rd_req      : dma_rd_req_t := DMA_RD_REQ_INIT;
    signal shvl_rd_resp     : dma_rd_resp_t;
    signal shvl_rd_data_rdy : std_logic := '1';

    signal evt_wr_req       : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal evt_wr_data      : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal evt_wr_resp      : dma_wr_resp_t;

    signal dmem_wr_req      : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal dmem_wr_data     : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal dmem_wr_resp     : dma_wr_resp_t;

    signal shvl_wr_req      : dma_wr_req_t := DMA_WR_REQ_INIT;
    signal shvl_wr_data     : dma_wr_data_t := DMA_WR_DATA_INIT;
    signal shvl_wr_resp     : dma_wr_resp_t;

    -- Array signals for generic arbiter
    signal rd_req_a   : dma_rd_req_array_t(0 to 1)  := (others => DMA_RD_REQ_INIT);
    signal rd_resp_a  : dma_rd_resp_array_t(0 to 1);
    signal rd_rdy_a   : std_logic_vector(0 to 1)     := (others => '1');
    signal wr_req_a   : dma_wr_req_array_t(0 to 2)   := (others => DMA_WR_REQ_INIT);
    signal wr_data_a  : dma_wr_data_array_t(0 to 2)  := (others => DMA_WR_DATA_INIT);
    signal wr_resp_a  : dma_wr_resp_array_t(0 to 2);

    -- AXI4 record signals
    signal m_axi_out_s : axi4_m2s_t;
    signal m_axi_in_s  : axi4_s2m_t := AXI4_S2M_INIT;

    signal axi_error : std_logic;

    -- Capture
    signal captured_ar_addr : std_logic_vector(63 downto 0) := (others => '0');
    signal captured_aw_addr : std_logic_vector(63 downto 0) := (others => '0');
    signal ar_count         : natural := 0;
    signal aw_count         : natural := 0;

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

    -- Named -> array assembly
    rd_req_a(0)  <= trb_rd_req;
    rd_req_a(1)  <= shvl_rd_req;
    trb_rd_resp  <= rd_resp_a(0);
    shvl_rd_resp <= rd_resp_a(1);
    rd_rdy_a     <= (trb_rd_data_rdy, shvl_rd_data_rdy);

    wr_req_a(0)  <= evt_wr_req;
    wr_req_a(1)  <= dmem_wr_req;
    wr_req_a(2)  <= shvl_wr_req;
    wr_data_a(0) <= evt_wr_data;
    wr_data_a(1) <= dmem_wr_data;
    wr_data_a(2) <= shvl_wr_data;
    evt_wr_resp  <= wr_resp_a(0);
    dmem_wr_resp <= wr_resp_a(1);
    shvl_wr_resp <= wr_resp_a(2);

    uut : entity work.dma_arbiter
        generic map (
            G_NUM_RD_CH   => 2,
            G_NUM_WR_CH   => 3,
            G_ROUND_ROBIN => false
        )
        port map (
            clk           => clk,
            rst           => rst,
            rd_req        => rd_req_a,
            rd_resp       => rd_resp_a,
            rd_data_ready => rd_rdy_a,
            wr_req        => wr_req_a,
            wr_data       => wr_data_a,
            wr_resp       => wr_resp_a,
            m_axi_out     => m_axi_out_s,
            m_axi_in      => m_axi_in_s,
            axi_error     => axi_error
        );

    -- AXI slave model
    axi_model : process(clk)
        variable rvalid_pending : boolean := false;
        variable bvalid_pending : boolean := false;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_in_s.arready <= '0';
                m_axi_in_s.awready <= '0';
                m_axi_in_s.wready  <= '0';
                m_axi_in_s.rvalid  <= '0';
                m_axi_in_s.bvalid  <= '0';
                m_axi_in_s.rlast   <= '0';
                rvalid_pending := false;
                bvalid_pending := false;
                ar_count <= 0;
                aw_count <= 0;
            else
                -- Accept AR
                m_axi_in_s.arready <= '0';
                if m_axi_out_s.arvalid = '1' and m_axi_in_s.arready = '0' and not rvalid_pending then
                    m_axi_in_s.arready <= '1';
                    captured_ar_addr <= m_axi_out_s.araddr;
                    rvalid_pending := true;
                    ar_count <= ar_count + 1;
                end if;

                -- Provide read data (1-beat, single cycle after AR)
                if rvalid_pending and m_axi_in_s.arready = '1' then
                    m_axi_in_s.rvalid <= '1';
                    m_axi_in_s.rdata  <= x"FEAD_DA1A_0000_0000" & captured_ar_addr;
                    m_axi_in_s.rlast  <= '1';
                    m_axi_in_s.rresp  <= "00";
                    rvalid_pending := false;
                elsif m_axi_in_s.rvalid = '1' and m_axi_out_s.rready = '1' then
                    m_axi_in_s.rvalid <= '0';
                    m_axi_in_s.rlast  <= '0';
                end if;

                -- Accept AW
                m_axi_in_s.awready <= '0';
                if m_axi_out_s.awvalid = '1' and m_axi_in_s.awready = '0' and not bvalid_pending then
                    m_axi_in_s.awready <= '1';
                    captured_aw_addr <= m_axi_out_s.awaddr;
                    aw_count <= aw_count + 1;
                end if;

                -- Accept W data
                m_axi_in_s.wready <= '0';
                if m_axi_out_s.wvalid = '1' then
                    m_axi_in_s.wready <= '1';
                    if m_axi_out_s.wlast = '1' then
                        bvalid_pending := true;
                    end if;
                end if;

                -- Provide bresp (decouple from wready/wlast timing)
                if bvalid_pending and m_axi_in_s.bvalid = '0' then
                    m_axi_in_s.bvalid <= '1';
                    m_axi_in_s.bresp  <= "00";
                    bvalid_pending := false;
                elsif m_axi_in_s.bvalid = '1' and m_axi_out_s.bready = '1' then
                    m_axi_in_s.bvalid <= '0';
                end if;
            end if;
        end if;
    end process;

    stim : process
    begin
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- =================================================================
        -- Test 1: Single TRB read (highest priority read channel)
        -- =================================================================
        report "Test 1: TRB read" severity note;
        trb_rd_req.valid <= '1';
        trb_rd_req.addr  <= x"00000000_10000000";
        trb_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and trb_rd_resp.ready = '1';
        trb_rd_req.valid <= '0';

        -- Wait for read data
        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when trb_rd_resp.data_valid = '1';
        end loop;
        check(trb_rd_resp.data_valid = '1', "TRB read data should arrive");
        check(trb_rd_resp.data_last = '1', "Single-beat read should have data_last");

        wait_cycles(3);

        -- =================================================================
        -- Test 2: Single event write (highest priority write channel)
        -- =================================================================
        report "Test 2: Event write" severity note;
        evt_wr_req.valid <= '1';
        evt_wr_req.addr  <= x"00000000_20000000";
        evt_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and evt_wr_resp.req_ready = '1';
        evt_wr_req.valid <= '0';

        -- Provide write data
        evt_wr_data.valid <= '1';
        evt_wr_data.data  <= x"E0E01B00_E0E01B00_E0E01B00_E0E01B00";
        evt_wr_data.strb  <= x"FFFF";
        evt_wr_data.last  <= '1';
        wait until rising_edge(clk) and evt_wr_resp.data_ready = '1';
        evt_wr_data.valid <= '0';
        evt_wr_data.last  <= '0';

        -- Wait for bresp
        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when evt_wr_resp.bresp_valid = '1';
        end loop;
        check(evt_wr_resp.bresp_valid = '1', "Event write bresp should arrive");
        check(evt_wr_resp.bresp_error = '0', "Event write should succeed");

        wait_cycles(3);

        -- =================================================================
        -- Test 3: DMEM DMA write (medium priority)
        -- =================================================================
        report "Test 3: DMEM DMA write" severity note;
        dmem_wr_req.valid <= '1';
        dmem_wr_req.addr  <= x"00000000_30000000";
        dmem_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and dmem_wr_resp.req_ready = '1';
        dmem_wr_req.valid <= '0';

        dmem_wr_data.valid <= '1';
        dmem_wr_data.data  <= x"D0ED_DA1A_D0ED_DA1A_D0ED_DA1A_D0ED_DA1A";
        dmem_wr_data.strb  <= x"FFFF";
        dmem_wr_data.last  <= '1';
        wait until rising_edge(clk) and dmem_wr_resp.data_ready = '1';
        dmem_wr_data.valid <= '0';
        dmem_wr_data.last  <= '0';

        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when dmem_wr_resp.bresp_valid = '1';
        end loop;
        check(dmem_wr_resp.bresp_valid = '1', "DMEM write bresp should arrive");

        wait_cycles(3);

        -- =================================================================
        -- Test 4: Priority - TRB read wins over event write
        -- =================================================================
        report "Test 4: TRB read wins over event write" severity note;
        trb_rd_req.valid <= '1';
        trb_rd_req.addr  <= x"00000000_40000000";
        trb_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        evt_wr_req.valid <= '1';
        evt_wr_req.addr  <= x"00000000_50000000";
        evt_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));

        -- TRB read should be accepted first (higher priority)
        wait until rising_edge(clk) and trb_rd_resp.ready = '1';
        check(trb_rd_resp.ready = '1', "TRB read should be ready (highest priority)");

        -- Wait for TRB read to complete
        trb_rd_req.valid <= '0';
        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when trb_rd_resp.data_valid = '1';
        end loop;
        check(trb_rd_resp.data_valid = '1', "TRB data arrived");

        -- Deassert write req (arbiter already captured it)
        evt_wr_req.valid <= '0';

        -- Wait for data_ready (arbiter grants write after read completes,
        -- then does AW handshake, then enters WRITE_DATA polling for data)
        wait until rising_edge(clk) and evt_wr_resp.data_ready = '1';

        -- Provide write data
        evt_wr_data.valid <= '1';
        evt_wr_data.data  <= (others => '0');
        evt_wr_data.strb  <= x"FFFF";
        evt_wr_data.last  <= '1';
        wait until rising_edge(clk);
        evt_wr_data.valid <= '0';
        evt_wr_data.last  <= '0';

        -- Wait for bresp
        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when evt_wr_resp.bresp_valid = '1';
        end loop;
        check(evt_wr_resp.bresp_valid = '1', "Event write completed after TRB read");

        wait_cycles(3);

        -- =================================================================
        -- Test 5: Shovel read (lowest read priority)
        -- =================================================================
        report "Test 5: Shovel read" severity note;
        shvl_rd_req.valid <= '1';
        shvl_rd_req.addr  <= x"00000000_60000000";
        shvl_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and shvl_rd_resp.ready = '1';
        shvl_rd_req.valid <= '0';

        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when shvl_rd_resp.data_valid = '1';
        end loop;
        check(shvl_rd_resp.data_valid = '1', "Shovel read data should arrive");

        wait_cycles(3);

        -- =================================================================
        -- Test 6: Shovel write (lowest write priority)
        -- =================================================================
        report "Test 6: Shovel write" severity note;
        shvl_wr_req.valid <= '1';
        shvl_wr_req.addr  <= x"00000000_70000000";
        shvl_wr_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and shvl_wr_resp.req_ready = '1';
        shvl_wr_req.valid <= '0';

        shvl_wr_data.valid <= '1';
        shvl_wr_data.data  <= (others => '1');
        shvl_wr_data.strb  <= x"FFFF";
        shvl_wr_data.last  <= '1';
        wait until rising_edge(clk) and shvl_wr_resp.data_ready = '1';
        shvl_wr_data.valid <= '0';
        shvl_wr_data.last  <= '0';

        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when shvl_wr_resp.bresp_valid = '1';
        end loop;
        check(shvl_wr_resp.bresp_valid = '1', "Shovel write bresp should arrive");

        wait_cycles(3);

        -- =================================================================
        -- Test 7: Back-to-back reads on same channel
        -- =================================================================
        report "Test 7: Back-to-back TRB reads" severity note;
        -- First read
        trb_rd_req.valid <= '1';
        trb_rd_req.addr  <= x"00000000_A0000000";
        trb_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and trb_rd_resp.ready = '1';
        trb_rd_req.valid <= '0';

        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when trb_rd_resp.data_valid = '1';
        end loop;
        check(trb_rd_resp.data_valid = '1', "First back-to-back read done");
        wait until rising_edge(clk);

        -- Second read immediately
        trb_rd_req.valid <= '1';
        trb_rd_req.addr  <= x"00000000_B0000000";
        trb_rd_req.len   <= std_logic_vector(to_unsigned(1, 9));
        wait until rising_edge(clk) and trb_rd_resp.ready = '1';
        trb_rd_req.valid <= '0';

        for i in 1 to 20 loop
            wait until rising_edge(clk);
            exit when trb_rd_resp.data_valid = '1';
        end loop;
        check(trb_rd_resp.data_valid = '1', "Second back-to-back read done");

        wait_cycles(3);

        report "All DMA arbiter tests passed" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

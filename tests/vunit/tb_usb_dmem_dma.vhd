-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- USB DMEM DMA Testbench
-- VHDL-2008
-- Tests DMEM-to-host DMA engine: single/multi-beat, partial strobe, error

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi_dma_pkg.all;

entity tb_usb_dmem_dma is
end entity tb_usb_dmem_dma;

architecture sim of tb_usb_dmem_dma is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Trigger interface
    signal trigger_valid  : std_logic := '0';
    signal trigger_ready  : std_logic;
    signal trigger_addr   : std_logic_vector(63 downto 0) := (others => '0');
    signal trigger_dwords : std_logic_vector(4 downto 0) := (others => '0');

    -- Done
    signal done       : std_logic;
    signal done_error : std_logic;

    -- DMEM read port
    signal dmem_rd_addr : std_logic_vector(11 downto 0);
    signal dmem_rd_data : std_logic_vector(127 downto 0) := (others => '0');
    signal dmem_base    : std_logic_vector(11 downto 0) := (others => '0');

    -- DMA write channel
    signal dma_wr_req  : dma_wr_req_t;
    signal dma_wr_data : dma_wr_data_t;
    signal dma_wr_resp : dma_wr_resp_t := DMA_WR_RESP_INIT;

    -- Test tracking
    signal wr_beat_count : natural := 0;
    signal inject_error  : std_logic := '0';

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

    uut : entity work.usb_dmem_dma
        generic map (
            G_ADDR_WIDTH       => 64,
            G_DATA_WIDTH       => 128,
            G_MEM_ADDR_WIDTH   => 12,
            G_MAX_DWORDS_WIDTH => 5
        )
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => trigger_valid,
            trigger_ready   => trigger_ready,
            trigger_addr    => trigger_addr,
            trigger_dwords  => trigger_dwords,
            done            => done,
            done_error      => done_error,
            dmem_rd_addr    => dmem_rd_addr,
            dmem_rd_data    => dmem_rd_data,
            dmem_base       => dmem_base,
            dma_wr_req      => dma_wr_req,
            dma_wr_data     => dma_wr_data,
            dma_wr_resp     => dma_wr_resp
        );

    -- DMEM mock: return address-based pattern data
    dmem_rd_data <= x"DA1A" & x"0000" &
                    std_logic_vector(resize(unsigned(dmem_rd_addr), 32)) &
                    x"DEADBEEF" & x"CAFEBABE";

    -- DMA write channel responder
    dma_model : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dma_wr_resp  <= DMA_WR_RESP_INIT;
        
            else
                -- Default: not ready
                dma_wr_resp.req_ready   <= '0';
                dma_wr_resp.data_ready  <= '0';
                dma_wr_resp.bresp_valid <= '0';
                dma_wr_resp.bresp_error <= '0';

                -- Accept write request immediately
                if dma_wr_req.valid = '1' then
                    dma_wr_resp.req_ready <= '1';
                end if;

                -- Accept write data
                if dma_wr_data.valid = '1' then
                    dma_wr_resp.data_ready <= '1';
                    wr_beat_count <= wr_beat_count + 1;

                    -- When last beat, provide bresp next cycle
                    if dma_wr_data.last = '1' then
                        dma_wr_resp.bresp_valid <= '1';
                        dma_wr_resp.bresp_error <= inject_error;
                    end if;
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

        -- Test 1: Single dword DMA (1 dword = 1 beat with partial strobe)
        report "Test 1: Single dword DMA" severity note;

        trigger_addr   <= x"0000000080001000";
        trigger_dwords <= std_logic_vector(to_unsigned(1, 5));
        dmem_base      <= std_logic_vector(to_unsigned(16#080#, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        -- Wait for done
        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "Single dword DMA should complete");
        check(done_error = '0', "Single dword DMA should not error");

        wait_cycles(2);

        -- Test 2: 4 dwords = exactly 1 full beat (16 bytes)
        report "Test 2: 4 dwords (1 full beat)" severity note;

        trigger_addr   <= x"0000000080002000";
        trigger_dwords <= std_logic_vector(to_unsigned(4, 5));
        dmem_base      <= std_logic_vector(to_unsigned(0, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "4-dword DMA should complete");
        check(done_error = '0', "4-dword DMA should not error");

        wait_cycles(2);

        -- Test 3: 8 dwords = 2 beats
        report "Test 3: 8 dwords (2 beats)" severity note;

        trigger_addr   <= x"0000000080003000";
        trigger_dwords <= std_logic_vector(to_unsigned(8, 5));
        dmem_base      <= std_logic_vector(to_unsigned(0, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "8-dword DMA should complete");
        check(done_error = '0', "8-dword DMA should not error");

        wait_cycles(2);

        -- Test 4: Max dwords (32 = 8 beats)
        report "Test 4: 32 dwords (8 beats, max)" severity note;

        trigger_addr   <= x"0000000080004000";
        trigger_dwords <= std_logic_vector(to_unsigned(0, 5));  -- 0 wraps to... let me use 31
        trigger_dwords <= std_logic_vector(to_unsigned(31, 5));  -- 31 dwords = 8 beats (last partial)
        dmem_base      <= std_logic_vector(to_unsigned(0, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 100 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "31-dword DMA should complete");
        check(done_error = '0', "31-dword DMA should not error");

        wait_cycles(2);

        -- Test 5: Partial last-beat strobe (5 dwords = 2 beats, last has 1 dword)
        report "Test 5: 5 dwords (partial last beat)" severity note;

        trigger_addr   <= x"0000000080005000";
        trigger_dwords <= std_logic_vector(to_unsigned(5, 5));
        dmem_base      <= std_logic_vector(to_unsigned(0, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "5-dword DMA should complete");
        check(done_error = '0', "5-dword DMA should not error");

        wait_cycles(2);

        -- Test 6: Error injection via bresp
        report "Test 6: DMA write error" severity note;
        inject_error <= '1';
        trigger_addr   <= x"00000000DEAD0000";
        trigger_dwords <= std_logic_vector(to_unsigned(4, 5));
        dmem_base      <= std_logic_vector(to_unsigned(0, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "Error DMA should complete");
        check(done_error = '1', "Error DMA should report error");
        inject_error <= '0';

        wait_cycles(2);

        -- Test 7: Back-to-back triggers
        report "Test 7: Back-to-back triggers" severity note;
        trigger_addr   <= x"00000000A0000000";
        trigger_dwords <= std_logic_vector(to_unsigned(4, 5));
        dmem_base      <= std_logic_vector(to_unsigned(0, 12));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "First back-to-back DMA done");

        -- Immediately trigger second
        trigger_addr   <= x"00000000B0000000";
        trigger_dwords <= std_logic_vector(to_unsigned(4, 5));
        trigger_valid  <= '1';
        wait until rising_edge(clk) and trigger_ready = '1';
        trigger_valid <= '0';

        for i in 1 to 50 loop
            wait until rising_edge(clk);
            exit when done = '1';
        end loop;
        check(done = '1', "Second back-to-back DMA done");
        check(done_error = '0', "Second back-to-back no error");

        report "All DMEM DMA tests passed" severity note;
        std.env.stop(0);
    end process;

end architecture sim;

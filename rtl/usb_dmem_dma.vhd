-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- usb_dmem_dma.vhd
-- Standard: VHDL-2008
-- Thin wrapper around dmem_dma_engine for USB DMEM DMA.
-- Bridges dmem_dma_engine scalar req/grant interface to DMA record interface
-- (dma_wr_req_t / dma_wr_data_t / dma_wr_resp_t) used by usb_dma_arbiter.
-- G_IDX_IS_DWORDS=true: trigger_dwords is a dword count.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi_dma_pkg.all;

entity usb_dmem_dma is
    generic (
        G_ADDR_WIDTH       : positive := 64;
        G_DATA_WIDTH       : positive := 128;
        G_MEM_ADDR_WIDTH   : positive := 12;
        G_MAX_DWORDS_WIDTH : positive := 5
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Trigger interface (from usb_app_core)
        trigger_valid   : in  std_logic;
        trigger_ready   : out std_logic;
        trigger_addr    : in  std_logic_vector(G_ADDR_WIDTH-1 downto 0);
        trigger_dwords  : in  std_logic_vector(G_MAX_DWORDS_WIDTH-1 downto 0);

        -- Done pulse (to usb_app_core)
        done            : out std_logic;
        done_error      : out std_logic;

        -- DMEM read port (from usb_app_core external port)
        dmem_rd_addr    : out std_logic_vector(G_MEM_ADDR_WIDTH-1 downto 0);
        dmem_rd_data    : in  std_logic_vector(G_DATA_WIDTH-1 downto 0);
        dmem_base       : in  std_logic_vector(G_MEM_ADDR_WIDTH-1 downto 0);

        -- DMA write channel (to usb_dma_arbiter)
        dma_wr_req      : out dma_wr_req_t;
        dma_wr_data     : out dma_wr_data_t;
        dma_wr_resp     : in  dma_wr_resp_t
    );
end entity usb_dmem_dma;

architecture rtl of usb_dmem_dma is

    -- Scalar signals from dmem_dma_engine
    signal eng_req       : std_logic;
    signal eng_addr      : std_logic_vector(G_ADDR_WIDTH-1 downto 0);
    signal eng_len       : std_logic_vector(7 downto 0);
    signal eng_grant     : std_logic;
    signal eng_wr_data   : std_logic_vector(G_DATA_WIDTH-1 downto 0);
    signal eng_wr_strb   : std_logic_vector(G_DATA_WIDTH/8-1 downto 0);
    signal eng_wr_valid  : std_logic;
    signal eng_wr_last   : std_logic;
    signal eng_wr_ready  : std_logic;
    signal eng_wr_resp_err : std_logic;

begin

    -- Bridge: scalar req/grant → record interface
    dma_wr_req.valid <= eng_req;
    dma_wr_req.addr  <= eng_addr;
    -- eng_len is dword count (G_IDX_IS_DWORDS=true). Convert to beat count:
    -- beats = ceil(dwords / 4) = (dwords + 3) >> 2
    dma_wr_req.len   <= std_logic_vector(resize(
        shift_right(resize(unsigned(eng_len), 10) + 3, 2), 9));
    eng_grant        <= dma_wr_resp.req_ready;

    dma_wr_data.valid <= eng_wr_valid;
    dma_wr_data.data  <= eng_wr_data;
    dma_wr_data.strb  <= eng_wr_strb;
    dma_wr_data.last  <= eng_wr_last;
    eng_wr_ready      <= dma_wr_resp.data_ready;

    eng_wr_resp_err   <= dma_wr_resp.bresp_error;

    u_engine : entity work.dmem_dma_engine
        generic map (
            G_ADDR_WIDTH         => G_ADDR_WIDTH,
            G_DATA_WIDTH         => G_DATA_WIDTH,
            G_MEM_ADDR_WIDTH     => G_MEM_ADDR_WIDTH,
            G_MAX_IDX_WIDTH      => G_MAX_DWORDS_WIDTH,
            G_USE_BURST_SPLITTER => false,
            G_IDX_IS_DWORDS      => true
        )
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => trigger_valid,
            trigger_ready   => trigger_ready,
            trigger_addr    => trigger_addr,
            trigger_max_idx => trigger_dwords,
            done            => done,
            done_error      => done_error,
            dmem_rd_addr    => dmem_rd_addr,
            dmem_rd_data    => dmem_rd_data,
            dmem_base       => dmem_base,
            -- req/grant interface (active, G_USE_BURST_SPLITTER=false)
            dma_req         => eng_req,
            dma_addr        => eng_addr,
            dma_len         => eng_len,
            dma_grant       => eng_grant,
            dma_wr_data     => eng_wr_data,
            dma_wr_strb     => eng_wr_strb,
            dma_wr_valid    => eng_wr_valid,
            dma_wr_last     => eng_wr_last,
            dma_wr_ready    => eng_wr_ready,
            dma_wr_resp_err => eng_wr_resp_err,
            -- burst splitter interface (tied off)
            dma_req_valid   => open,
            dma_req_addr    => open,
            dma_req_len     => open,
            dma_req_ready   => '0',
            dma_data_valid  => open,
            dma_data        => open,
            dma_data_last   => open,
            dma_data_ready  => '0',
            dma_bresp_valid => '0',
            dma_bresp_error => '0',
            dma_bresp_ready => open
        );

end architecture rtl;

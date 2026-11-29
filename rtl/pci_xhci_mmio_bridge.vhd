-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: pci_xhci_mmio_bridge.vhd
-- Standard: VHDL-2008
-- PCIe BAR0 MMIO to AXI4-Lite bridge for xHCI

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4lite_pkg.all;
use work.pci_xhci_pkg.all;

entity pci_xhci_mmio_bridge is
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;

        -- BAR0 MMIO access from PCIe (single DWORD at a time)
        mmio_valid : in  std_logic;
        mmio_write : in  std_logic;
        mmio_addr  : in  std_logic_vector(31 downto 0);
        mmio_wdata : in  std_logic_vector(31 downto 0);
        mmio_wstrb : in  std_logic_vector(3 downto 0);
        mmio_rdata : out std_logic_vector(31 downto 0);
        mmio_ready : out std_logic;

        -- BAR0 base from config space
        bar0_base  : in  std_logic_vector(31 downto 0);

        -- Memory enable from PCI command register
        cmd_mem_en : in  std_logic;

        -- MSI-X table/PBA access
        msix_table_addr  : out std_logic_vector(31 downto 0);
        msix_table_we    : out std_logic;
        msix_table_wdata : out std_logic_vector(31 downto 0);
        msix_table_rdata : in  std_logic_vector(31 downto 0);
        msix_pba_addr    : out std_logic_vector(31 downto 0);
        msix_pba_rdata   : in  std_logic_vector(31 downto 0);

        -- AXI4-Lite master interface to xHCI MMIO
        m_axi_out  : out axi4lite_master_out_t;
        m_axi_in   : in  axi4lite_master_in_t
    );
end entity pci_xhci_mmio_bridge;

architecture rtl of pci_xhci_mmio_bridge is
    type state_t is (IDLE, WRITE_REQ, WRITE_RESP, READ_ADDR, READ_DATA);
    signal state : state_t := IDLE;

    signal axi_out_r : axi4lite_master_out_t := AXI4LITE_MASTER_OUT_INIT;
    signal rdata_r   : std_logic_vector(31 downto 0) := (others => '0');
    signal ready_r   : std_logic := '0';

    signal aw_pending : std_logic := '0';
    signal w_pending  : std_logic := '0';

    constant AXI_PROT_DEFAULT : std_logic_vector(2 downto 0) := "000";

    function addr_in_bar0(addr : std_logic_vector(31 downto 0);
                          base : std_logic_vector(31 downto 0)) return boolean is
        variable addr_u : unsigned(31 downto 0);
        variable base_u : unsigned(31 downto 0);
    begin
        addr_u := unsigned(addr);
        base_u := unsigned(base);
        return addr_u >= base_u and addr_u < base_u + to_unsigned(XHCI_BAR0_SIZE_BYTES, 32);
    end function;
begin
    m_axi_out <= axi_out_r;
    mmio_rdata <= rdata_r;
    mmio_ready <= ready_r;

    process (clk)
        variable addr_ok    : boolean;
        variable local_addr : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                axi_out_r <= AXI4LITE_MASTER_OUT_INIT;
                rdata_r <= (others => '0');
                ready_r <= '0';
                aw_pending <= '0';
                w_pending <= '0';
            else
                ready_r <= '0';

                case state is
                    when IDLE =>
                        axi_out_r <= AXI4LITE_MASTER_OUT_INIT;
                        aw_pending <= '0';
                        w_pending <= '0';

                        if mmio_valid = '1' then
                            if cmd_mem_en = '0' then
                                -- Memory space disabled: return zero immediately
                                rdata_r <= (others => '0');
                                ready_r <= '1';
                            else
                                addr_ok := addr_in_bar0(mmio_addr, bar0_base);
                                if addr_ok then
                                local_addr := std_logic_vector(unsigned(mmio_addr) - unsigned(bar0_base));
                                if mmio_write = '1' then
                                    axi_out_r.awaddr <= local_addr;
                                    axi_out_r.awprot <= AXI_PROT_DEFAULT;
                                    axi_out_r.awvalid <= '1';
                                    axi_out_r.wdata <= mmio_wdata;
                                    axi_out_r.wstrb <= mmio_wstrb;
                                    axi_out_r.wvalid <= '1';
                                    aw_pending <= '1';
                                    w_pending <= '1';
                                    state <= WRITE_REQ;
                                else
                                    axi_out_r.araddr <= local_addr;
                                    axi_out_r.arprot <= AXI_PROT_DEFAULT;
                                    axi_out_r.arvalid <= '1';
                                    axi_out_r.rready <= '0';
                                    state <= READ_ADDR;
                                end if;
                                else
                                    rdata_r <= (others => '0');
                                    ready_r <= '1';
                                end if;
                            end if;
                        end if;

                    when WRITE_REQ =>
                        if aw_pending = '1' and m_axi_in.awready = '1' then
                            axi_out_r.awvalid <= '0';
                            aw_pending <= '0';
                        end if;

                        if w_pending = '1' and m_axi_in.wready = '1' then
                            axi_out_r.wvalid <= '0';
                            w_pending <= '0';
                        end if;

                        if aw_pending = '0' and w_pending = '0' then
                            axi_out_r.bready <= '1';
                            state <= WRITE_RESP;
                        end if;

                    when WRITE_RESP =>
                        if m_axi_in.bvalid = '1' then
                            axi_out_r.bready <= '0';
                            ready_r <= '1';
                            state <= IDLE;
                        end if;

                    when READ_ADDR =>
                        if m_axi_in.arready = '1' then
                            axi_out_r.arvalid <= '0';
                            axi_out_r.rready <= '1';
                            state <= READ_DATA;
                        end if;

                    when READ_DATA =>
                        if m_axi_in.rvalid = '1' then
                            rdata_r <= m_axi_in.rdata;
                            axi_out_r.rready <= '0';
                            ready_r <= '1';
                            state <= IDLE;
                        end if;

                    when others =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;
end architecture rtl;

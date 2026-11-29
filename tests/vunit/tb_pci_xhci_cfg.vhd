-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- File: tb_pci_xhci_cfg.vhd
-- Standard: VHDL-2008
-- Testbench for xHCI PCIe configuration space (MSI-X)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pci_xhci_pkg.all;

entity tb_pci_xhci_cfg is
end entity tb_pci_xhci_cfg;

architecture sim of tb_pci_xhci_cfg is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal cfg_addr  : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wen   : std_logic := '0';
    signal cfg_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_be    : std_logic_vector(3 downto 0) := "0000";
    signal cfg_rdata : std_logic_vector(31 downto 0);

    signal bar0_base_64  : std_logic_vector(63 downto 0);
    signal bar0_base     : std_logic_vector(31 downto 0);
    signal cmd_mem_en    : std_logic;
    signal cmd_bus_master: std_logic;
    signal intx_disable  : std_logic;
    signal msix_enable   : std_logic;
    signal msix_func_mask: std_logic;

    -- Named constants
    constant VENDOR_DEVICE_EXPECTED : std_logic_vector(31 downto 0) := XHCI_DEVICE_ID & XHCI_VENDOR_ID;
    constant CLASS_REV_EXPECTED     : std_logic_vector(31 downto 0) := XHCI_CLASS_CODE & XHCI_REV_ID;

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

    procedure cfg_write(
        signal addr  : out std_logic_vector(7 downto 0);
        signal wdata : out std_logic_vector(31 downto 0);
        signal be    : out std_logic_vector(3 downto 0);
        signal wen   : out std_logic;
        offset : natural;
        data   : std_logic_vector(31 downto 0);
        strobe : std_logic_vector(3 downto 0)
    ) is
    begin
        addr <= std_logic_vector(to_unsigned(offset, 8));
        wdata <= data;
        be <= strobe;
        wen <= '1';
        wait until rising_edge(clk);
        wen <= '0';
        wait until rising_edge(clk);
    end procedure;

    procedure cfg_read(
        signal addr  : out std_logic_vector(7 downto 0);
        signal rdata : in  std_logic_vector(31 downto 0);
        offset : natural;
        signal result : out std_logic_vector(31 downto 0)
    ) is
    begin
        addr <= std_logic_vector(to_unsigned(offset, 8));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        result <= rdata;
    end procedure;

    signal read_result : std_logic_vector(31 downto 0);

begin
    clk <= not clk after 5 ns;

    bar0_base <= bar0_base_64(31 downto 0);

    dut : entity work.pci_cfg_msix
        generic map (
            G_VENDOR_ID         => x"1234",
            G_DEVICE_ID         => x"0C03",
            G_REVISION          => x"01",
            G_CLASS_CODE        => x"0C0330",
            G_SUBSYS_VENDOR     => x"1234",
            G_SUBSYS_ID         => x"0001",
            G_BAR0_MASK         => x"FFF00000",
            G_NUM_MSIX_VECTORS  => 1,
            G_MSIX_CAP_OFFSET   => 16#70#,
            G_MSIX_TABLE_OFFSET => 16#1000#,
            G_MSIX_PBA_OFFSET   => 16#1800#,
            G_CAP_PTR           => 16#70#
        )
        port map (
            clk            => clk,
            rst            => rst,
            cfg_addr       => cfg_addr,
            cfg_wdata      => cfg_wdata,
            cfg_wen        => cfg_wen,
            cfg_ren        => '1',
            cfg_be         => cfg_be,
            cfg_rdata      => cfg_rdata,
            bar0_base      => bar0_base_64,
            bar0_enabled   => open,
            bar2_base      => open,
            bar2_enabled   => open,
            cmd_mem_en     => cmd_mem_en,
            bus_master_en  => cmd_bus_master,
            intx_disable   => intx_disable,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            irq_pending    => '0'
        );

    stim : process
    begin
        rst <= '1';
        wait_cycles(2);
        rst <= '0';
        wait_cycles(2);

        report "Testing Vendor/Device ID read" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_VENDOR_DEVICE, read_result);
        wait_cycles(1);
        check(read_result = VENDOR_DEVICE_EXPECTED,
              "Vendor/Device ID should be 0x" & to_hstring(VENDOR_DEVICE_EXPECTED) &
              " got 0x" & to_hstring(read_result));

        report "Testing Class/Rev read" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_REV_CLASS, read_result);
        wait_cycles(1);
        check(read_result = CLASS_REV_EXPECTED,
              "Class/Rev should be 0x" & to_hstring(CLASS_REV_EXPECTED) &
              " got 0x" & to_hstring(read_result));

        report "Testing Header Type read" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_CACHE_LAT_HDR, read_result);
        wait_cycles(1);
        check(read_result(23 downto 16) = XHCI_HEADER_TYPE,
              "Header type should be 0x00");

        report "Testing Command register write" severity note;
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_CFG_COMMAND_STATUS, x"00000006", "0011");
        wait_cycles(1);
        check(cmd_mem_en = '1', "Memory enable should be set");
        check(cmd_bus_master = '1', "Bus master should be set");

        report "Testing Command register read" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_COMMAND_STATUS, read_result);
        wait_cycles(1);
        check(read_result(15 downto 0) = x"0006", "Command should be 0x0006");
        check(read_result(XHCI_STATUS_CAP_LIST + 16) = '1', "Cap list bit should be set");

        report "Testing BAR0 sizing" severity note;
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_CFG_BAR0, x"FFFFFFFF", "1111");
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_BAR0, read_result);
        wait_cycles(1);
        check(read_result(3 downto 0) = "0000", "BAR0 type bits should be 0");
        check(read_result = x"FFF00000",
              "BAR0 size should indicate 1MB (0xFFF00000), got 0x" & to_hstring(read_result));

        report "Testing BAR0 base address write" severity note;
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_CFG_BAR0, x"81000000", "1111");
        wait_cycles(1);
        check(bar0_base = x"81000000", "BAR0 base should be 0x81000000");

        report "Testing Capabilities Pointer" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_CAP_PTR, read_result);
        wait_cycles(1);
        check(read_result(7 downto 0) = std_logic_vector(to_unsigned(XHCI_MSIX_CAP_OFFSET, 8)),
              "Cap pointer should point to MSI-X capability");

        report "Testing MSI-X Capability Header" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_MSIX_CAP_OFFSET, read_result);
        wait_cycles(1);
        check(read_result(7 downto 0) = XHCI_MSIX_CAP_ID, "MSI-X Cap ID should be 0x11");
        check(read_result(15 downto 8) = x"00", "Next Cap should be 0x00 (end)");
        -- Table size = XHCI_MSIX_TABLE_SIZE - 1 = 0 (1 vector)
        check(read_result(26 downto 16) = std_logic_vector(to_unsigned(XHCI_MSIX_TABLE_SIZE - 1, 11)),
              "Table size should encode " & integer'image(XHCI_MSIX_TABLE_SIZE) & " vectors");

        report "Testing MSI-X Enable" severity note;
        check(msix_enable = '0', "MSI-X should be disabled initially");
        -- Enable MSI-X (bit 15 of control = byte 3, bit 7)
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_MSIX_CAP_OFFSET, x"80000000", "1000");
        wait_cycles(1);
        check(msix_enable = '1', "MSI-X should be enabled after write");
        check(msix_func_mask = '0', "Function mask should be clear");

        report "Testing MSI-X Function Mask" severity note;
        -- Set function mask (bit 14 of control = byte 3, bit 6)
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_MSIX_CAP_OFFSET, x"C0000000", "1000");
        wait_cycles(1);
        check(msix_func_mask = '1', "Function mask should be set");

        report "Testing MSI-X Table Offset/BIR" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_MSIX_CAP_OFFSET + 4, read_result);
        wait_cycles(1);
        check(read_result(2 downto 0) = "000", "BIR should be BAR0");

        report "Testing MSI-X PBA Offset/BIR" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_MSIX_CAP_OFFSET + 8, read_result);
        wait_cycles(1);
        check(read_result(2 downto 0) = "000", "PBA BIR should be BAR0");

        report "Testing Subsystem IDs read" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_SUBSYS_IDS, read_result);
        wait_cycles(1);
        check(read_result(15 downto 0) = XHCI_SUBSYS_VENDOR,
              "Subsystem vendor should match");
        check(read_result(31 downto 16) = XHCI_SUBSYS_ID,
              "Subsystem ID should match");

        report "Testing Interrupt Line/Pin" severity note;
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_INT_LINE_PIN, read_result);
        wait_cycles(1);
        check(read_result(7 downto 0) = x"00", "Int line should be 0x00 initially");
        check(read_result(15 downto 8) = x"01", "Int pin should be INTA# (0x01)");
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_CFG_INT_LINE_PIN, x"0000000A", "0001");
        cfg_read(cfg_addr, cfg_rdata, XHCI_CFG_INT_LINE_PIN, read_result);
        wait_cycles(1);
        check(read_result(7 downto 0) = x"0A", "Int line should be 0x0A after write");

        report "Testing INTx Disable" severity note;
        cfg_write(cfg_addr, cfg_wdata, cfg_be, cfg_wen,
                  XHCI_CFG_COMMAND_STATUS, x"00000406", "0011");
        wait_cycles(1);
        check(intx_disable = '1', "INTx disable should be set");

        report "=== ALL PCI XHCI CFG TESTS PASSED ===" severity note;
        wait for 1 ns;
        std.env.stop(0);
    end process;

end architecture sim;

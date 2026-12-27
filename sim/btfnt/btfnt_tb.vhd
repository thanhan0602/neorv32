library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library neorv32;
use neorv32.neorv32_package.all;

entity btfnt_tb is
  generic (predict : boolean := false; compressed : boolean := true;
           constant_time : boolean := false; bus_wait : natural := 0);
end entity;

architecture test of btfnt_tb is
  subtype word_t is std_ulogic_vector(31 downto 0);
  type rom_t is array (0 to 255) of word_t;
  impure function load_rom return rom_t is
    file rom_file : text open read_mode is "branches.hex";
    variable rom : rom_t := (others => x"00000013");
    variable entry_line : line;
    variable index : natural := 0;
  begin
    while not endfile(rom_file) loop
      readline(rom_file, entry_line);
      hread(entry_line, rom(index));
      index := index + 1;
    end loop;
    return rom;
  end function;
  constant rom : rom_t := load_rom;
  signal clk : std_ulogic := '0';
  signal rstn : std_ulogic := '0';
  signal fetch, data : bus_req_t;
  signal fetch_rsp, data_rsp : bus_rsp_t := rsp_terminate_c;
  signal trace : trace_port_t;
  signal fence : std_ulogic_vector(2 downto 0);
begin
  clk <= not clk after 5 ns;
  rstn <= '1' after 23 ns;
  cpu: entity neorv32.neorv32_cpu
    generic map (RISCV_ISA_C => compressed, TRACE_PORT_EN => true,
                 CPU_BTFNT_EN => predict, CPU_CONSTT_BR_EN => constant_time)
    port map (clk_i => clk, rstn_i => rstn, mtime_i => (others => '0'), trace_o => trace, sleep_o => open,
              msi_i => '0', mei_i => '0', mti_i => '0', firq_i => (others => '0'), dbi_i => '0',
              fence_o => fence, fenced_i => '1', ic_miss_i => '0', dc_miss_i => '0',
              ibus_req_o => fetch, ibus_rsp_i => fetch_rsp, dbus_req_o => data, dbus_rsp_i => data_rsp);

  process(clk)
    variable pending : boolean := false;
    variable remaining : natural := 0;
    variable address : word_t;
  begin
    if rising_edge(clk) then
      fetch_rsp <= rsp_terminate_c;
      if fetch.stb = '1' then
        assert not pending report "overlapping fetch requests" severity failure;
        pending := true;
        address := fetch.addr;
        remaining := bus_wait;
      end if;
      if pending then
        if remaining = 0 then
          pending := false;
          fetch_rsp.ack <= '1';
          if unsigned(address) < rom'length * 4 then
            fetch_rsp.data <= rom(to_integer(unsigned(address(9 downto 2))));
          else
            fetch_rsp.err <= '1';
          end if;
        else
          remaining := remaining - 1;
        end if;
      end if;
    end if;
  end process;

  process(clk)
    variable cycles, retired : natural := 0;
    variable expected_pc : word_t := (others => '0');
  begin
    if rising_edge(clk) and rstn = '1' then
      cycles := cycles + 1;
      assert cycles < 15000 report "CPU timeout" severity failure;
      if trace.valid = '1' then
        assert trace.trap = '0' report "unexpected trap at " & to_hstring(trace.pc_rdata) severity failure;
        assert trace.pc_rdata = expected_pc report "wrong retired PC " & to_hstring(trace.pc_rdata) severity failure;
        expected_pc := trace.pc_wdata;
        retired := retired + 1;
        report "RET " & to_hstring(trace.pc_rdata) & " " & to_hstring(trace.pc_wdata) & " " &
               to_hstring(trace.rd_addr) & " " & to_hstring(trace.rd_wdata);
      end if;
      data_rsp <= rsp_terminate_c;
      if data.stb = '1' then
        assert data.rw = '1' and data.addr = x"00000000" and data.data = x"0000007b"
          report "wrong-path store or bad checksum" severity failure;
        report "BTFNT PASS cycles=" & natural'image(cycles) & " retired=" & natural'image(retired);
        std.env.finish;
      end if;
    end if;
  end process;
end architecture;

-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library neorv32;
use neorv32.neorv32_package.all;
use neorv32.neorv32_ooo_types_pkg.all;

entity mvp_tb is
  generic (load_delay : natural := 16; fault : boolean := false;
           tomasulo : boolean := false; misaligned : boolean := false);
end entity;

architecture test of mvp_tb is
  subtype word_t is std_ulogic_vector(31 downto 0);
  type rom_t is array (0 to 255) of word_t;
  impure function load_rom return rom_t is
    file image : text open read_mode is "mvp.hex";
    variable rom : rom_t := (others => x"00000013");
    variable row : line;
    variable index : natural := 0;
  begin
    while not endfile(image) loop
      assert index < rom'length report "ROM image too large" severity failure;
      readline(image, row);
      hread(row, rom(index));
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
begin
  clk <= not clk after 5 ns;
  rstn <= '1' after 23 ns;

  cpu: entity neorv32.neorv32_cpu
    generic map (TRACE_PORT_EN => true, CPU_TOMASULO_EN => tomasulo)
    port map (clk_i => clk, rstn_i => rstn, mtime_i => (others => '0'), trace_o => trace,
              sleep_o => open, msi_i => '0', mei_i => '0', mti_i => '0', firq_i => (others => '0'),
              dbi_i => '0', fence_o => open, fenced_i => '1', ic_miss_i => '0', dc_miss_i => '0',
              ibus_req_o => fetch, ibus_rsp_i => fetch_rsp, dbus_req_o => data, dbus_rsp_i => data_rsp);

  fetch_model: process(clk)
  begin
    if rising_edge(clk) then
      fetch_rsp <= rsp_terminate_c;
      if fetch.stb = '1' then
        assert unsigned(fetch.addr) < rom'length * 4 report "invalid fetch" severity failure;
        fetch_rsp.ack <= '1';
        fetch_rsp.data <= rom(to_integer(unsigned(fetch.addr(9 downto 2))));
      end if;
    end if;
  end process;

  -- Check execution separately from retirement: matching RET traces alone do not prove OoO issue.
  early_probe: if tomasulo and load_delay = 16 and not misaligned generate
    alias cdb is << signal .mvp_tb.cpu.tomasulo_enabled.backend_inst.cdb : rob_completion_t >>;
    alias execute_pc is << signal .mvp_tb.cpu.tomasulo_enabled.backend_inst.read_pc : ooo_word_t >>;
  begin
    observe: process(clk)
      variable waiting, saw_add, saw_addi, checked : boolean := false;
    begin
      if rising_edge(clk) and rstn = '1' then
        if not checked and data.stb = '1' and data.rw = '0' then
          waiting := true;
        end if;
        if waiting and data_rsp.ack = '1' then
          assert saw_add and saw_addi report "both younger results must complete before load ACK" severity failure;
          report "EARLY PASS: 19 and 20 before LW ACK";
          waiting := false;
          checked := true;
        end if;
        if waiting and cdb.valid = '1' and cdb.fault = '0' then
          case execute_pc is
            when x"00000104" =>
              assert false report "load-dependent ADD completed before LW ACK" severity failure;
            when x"00000108" =>
              assert not saw_add and cdb.value = x"00000013" report "incorrect early ADD" severity failure;
              saw_add := true;
            when x"0000010c" =>
              assert saw_add and not saw_addi and cdb.value = x"00000014"
                report "dependent ADDI did not wake from the early ADD" severity failure;
              saw_addi := true;
            when others => null;
          end case;
        end if;
      end if;
    end process;
  end generate;

  scoreboard: process(clk)
    type values_t is array (natural range <>) of natural;
    constant expect_trap : boolean := fault or misaligned;
    constant fault_loads : natural := sel_natural_f(misaligned, 0, 1);
    constant normal_values : values_t := (37, 42, 19, 20);
    constant fault_values : values_t := (16#100#, sel_natural_f(misaligned, 4, 5),
      10, 11, 12, 13, sel_natural_f(misaligned, 1025, 1024));
    constant fault_addresses : values_t := (1044, 1048, 1052, 1056, 1060, 1064, 1072);
    constant chain_rd : values_t := (5, 6, 7, 28);
    variable cycles, stores, loads, traps, chain_retired, remaining : natural := 0;
    variable pending, finished : boolean := false;
    variable expected, address, pc : natural;
  begin
    if rising_edge(clk) and rstn = '1' then
      cycles := cycles + 1;
      assert cycles < 2000 report "MVP timeout" severity failure;

      data_rsp <= rsp_terminate_c;
      if data.stb = '1' then
        assert not pending and not finished report "unexpected data transaction" severity failure;
        assert data.ben = "1111" report "incorrect word byte enable" severity failure;
        address := to_integer(unsigned(data.addr));
        if data.rw = '0' then
          assert not misaligned report "misaligned LW issued a data bus read" severity failure;
          assert address = 1024 and (loads = 0 or
            (not fault and loads = 1 and stores = normal_values'length))
            report "unexpected load" severity failure;
          loads := loads + 1;
          remaining := load_delay;
          pending := true;
        else
          assert (misaligned and traps = 1) or (not misaligned and loads > 0)
            report "store preceded load or misalignment trap" severity failure;
          if address = 1068 then
            assert (expect_trap and loads = fault_loads and stores = fault_values'length) or
                   (not expect_trap and loads = 2 and stores = normal_values'length)
              report "missing stores or LW x0 transaction" severity failure;
            expected := 0;
            finished := true;
          elsif expect_trap then
            assert stores < fault_values'length report "extra store on fault path" severity failure;
            assert address = fault_addresses(stores) report "unexpected store on fault path" severity failure;
            expected := fault_values(stores);
          else
            assert stores < normal_values'length and address = 1028 + 4 * stores
              report "unexpected store on success path" severity failure;
            expected := normal_values(stores);
          end if;
          assert unsigned(data.data) = expected report "wrong store value at " & to_hstring(data.addr)
            & ": " & to_hstring(data.data) severity failure;
          report "STORE " & to_hstring(data.addr) & " " & to_hstring(data.ben) & " " & to_hstring(data.data);
          stores := stores + 1;
          data_rsp.ack <= '1';
        end if;
      end if;

      if pending then
        if remaining = 0 then
          pending := false;
          data_rsp.ack <= '1';
          data_rsp.err <= bool_to_ulogic_f(fault);
          data_rsp.data <= x"00000025";
        else
          remaining := remaining - 1;
        end if;
      end if;

      if trace.valid = '1' then
        pc := to_integer(unsigned(trace.pc_rdata));
        if trace.trap = '1' or trace.rd_addr = "00000" then
          report "RET " & to_hstring(trace.pc_rdata) & " " & to_hstring(trace.pc_wdata) & " " &
            to_hstring(trace.insn) & " - trap=" & std_ulogic'image(trace.trap);
        else
          report "RET " & to_hstring(trace.pc_rdata) & " " & to_hstring(trace.pc_wdata) & " " &
            to_hstring(trace.insn) & " " & to_hstring(trace.rd_addr) & " " &
            to_hstring(trace.rd_wdata) & " trap=" & std_ulogic'image(trace.trap);
        end if;
        if trace.trap = '1' then
          assert expect_trap and pc = 16#100# and traps = 0 report "unexpected trap" severity failure;
          traps := traps + 1;
        elsif expect_trap and pc >= 16#100# and pc <= 16#124# then
          assert false report "faulting or younger instruction retired" severity failure;
        elsif pc >= 16#100# and pc <= 16#10c# then
          assert not fault and chain_retired < chain_rd'length and pc = 16#100# + 4 * chain_retired
            report "out-of-order or unexpected retirement" severity failure;
          assert unsigned(trace.pc_wdata) = pc + 4 and unsigned(trace.rd_addr) = chain_rd(chain_retired)
            and unsigned(trace.rd_wdata) = normal_values(chain_retired) report "wrong chain retirement" severity failure;
          chain_retired := chain_retired + 1;
        elsif pc = 16#120# then
          assert not fault and loads = 2 and trace.rd_addr = "00000"
            report "LW x0 did not retire without a register write" severity failure;
        elsif pc = 16#240# then
          assert finished and ((expect_trap and traps = 1 and chain_retired = 0) or
            (not expect_trap and traps = 0 and chain_retired = chain_rd'length))
            report "wrong final architectural state" severity failure;
          report "MVP PASS cycles=" & natural'image(cycles);
          std.env.finish;
        end if;
      end if;
    end if;
  end process;
end architecture;
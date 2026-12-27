-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library neorv32;
use neorv32.neorv32_package.all;

entity debug_tb is
  generic (tomasulo : boolean := false);
end entity;

architecture test of debug_tb is
  subtype word_t is std_ulogic_vector(31 downto 0);
  type words_t is array (natural range <>) of word_t;
  impure function load_rom return words_t is
    file image : text open read_mode is "debug.hex";
    variable rom : words_t(0 to 255) := (others => x"00000013");
    variable row : line;
    variable i : natural := 0;
  begin
    while not endfile(image) loop
      assert i < rom'length report "debug image too large" severity failure;
      readline(image, row);
      hread(row, rom(i));
      i := i + 1;
    end loop;
    return rom;
  end function;
  function word_f(n : natural) return word_t is
  begin
    return std_ulogic_vector(to_unsigned(n, 32));
  end function;
  constant rom : words_t := load_rom;
  constant app_values : words_t := (x"00000025", x"00000001", x"00000002", x"00000003", x"00000001", x"00000000");
  signal clk, rstn, halt : std_ulogic := '0';
  signal fetch, data : bus_req_t;
  signal fetch_rsp, data_rsp : bus_rsp_t := rsp_terminate_c;
  signal trace : trace_port_t;
begin
  clk <= not clk after 5 ns;
  rstn <= '1' after 23 ns;
  cpu: entity neorv32.neorv32_cpu
    generic map (TRACE_PORT_EN => true, CPU_TOMASULO_EN => tomasulo, RISCV_ISA_Sdext => true,
                 DEBUG_PARK_ADDR => x"00000200", DEBUG_EXC_ADDR => x"00000280")
    port map (clk_i => clk, rstn_i => rstn, mtime_i => (others => '0'), trace_o => trace,
              sleep_o => open, msi_i => '0', mei_i => '0', mti_i => '0', firq_i => (others => '0'),
              dbi_i => halt, fence_o => open, fenced_i => '1', ic_miss_i => '0', dc_miss_i => '0',
              ibus_req_o => fetch, ibus_rsp_i => fetch_rsp, dbus_req_o => data, dbus_rsp_i => data_rsp);

  fetch_model: process(clk)
  begin
    if rising_edge(clk) then
      fetch_rsp <= rsp_terminate_c;
      if fetch.stb = '1' then
        assert unsigned(fetch.addr) < rom'length * 4 report "unexpected debug fetch address" severity failure;
        fetch_rsp.ack <= '1';
        fetch_rsp.data <= rom(to_integer(unsigned(fetch.addr(9 downto 2))));
      end if;
    end if;
  end process;

  scoreboard: process(clk)
    variable cycles, remaining, loads, app_stores, debug_stores : natural := 0;
    variable entries, returns, first_dpc, pc, address : natural := 0;
    variable next_pc : natural := 16#100#;
    variable order : unsigned(63 downto 0) := (others => '0');
    variable pending, ack_seen : boolean := false;
    variable expected : word_t;
  begin
    if rising_edge(clk) and rstn = '1' then
      cycles := cycles + 1;
      assert cycles < 1000 report "debug test timeout" severity failure;
      data_rsp <= rsp_terminate_c;
      if loads = 1 and not pending and data_rsp.ack = '1' then
        ack_seen := true;
      end if;

      if trace.valid = '1' then
        pc := to_integer(unsigned(trace.pc_rdata));
        assert unsigned(trace.order) = order report "missing or duplicate trace event" severity failure;
        order := order + 1;
        assert pc /= 16#280# report "unexpected debug exception" severity failure;
        if pc = 16#200# then
          assert trace.debug = '1' and ack_seen and entries = returns and entries < 2
            report "unexpected debug entry" severity failure;
          if entries = 0 then
            if tomasulo then
              assert next_pc > 16#104# and next_pc <= 16#114#
                report "debug halt did not drain already accepted instructions" severity failure;
            else
              assert next_pc = 16#104# report "wrong in-order halt boundary" severity failure;
            end if;
            first_dpc := next_pc;
            halt <= '0';
          else
            assert next_pc = first_dpc + 4 report "single-step did not execute exactly one instruction" severity failure;
          end if;
          entries := entries + 1;
        elsif trace.insn = x"7b200073" then
          assert trace.debug = '1' and entries = returns + 1 and debug_stores = 2 * entries
            and trace.pc_wdata = word_f(next_pc) report "DRET resumed at the wrong PC" severity failure;
          returns := returns + 1;
        elsif pc >= 16#100# and pc <= 16#128# then
          assert trace.debug = '0' and pc = next_pc and entries = returns
            report "application instruction lost, repeated, or executed in debug" severity failure;
          if returns = 1 then
            assert pc = first_dpc report "more than one instruction executed during single-step" severity failure;
          end if;
          next_pc := next_pc + 4;
          if pc = 16#128# then
            assert entries = 2 and returns = 2 and loads = 1 and debug_stores = 4 and app_stores = app_values'length
              report "incomplete debug test" severity failure;
            report "DEBUG PASS halt_dpc=" & to_hstring(word_f(first_dpc)) &
              " step_dpc=" & to_hstring(word_f(first_dpc + 4));
            std.env.finish;
          end if;
        end if;
      end if;

      if data.stb = '1' then
        assert not pending and data.ben = "1111" report "unexpected debug test bus request" severity failure;
        address := to_integer(unsigned(data.addr));
        if data.rw = '0' then
          assert address = 1024 and loads = 0 report "unexpected or repeated LW" severity failure;
          loads := 1;
          remaining := 24;
          pending := true;
        else
          if address = 1052 or address = 1056 then
            assert entries = returns + 1 and debug_stores < 2 * entries and address = 1052 + 4 * (debug_stores mod 2)
              report "unexpected debug CSR store" severity failure;
            if address = 1052 then
              expected := word_f(first_dpc + 4 * returns);
            else
              expected := word_f(3 + returns);
            end if;
            debug_stores := debug_stores + 1;
          else
            assert app_stores < app_values'length and address = 1028 + 4 * app_stores and entries = returns
              and (returns = 2 or (returns = 1 and first_dpc = 16#114# and app_stores = 0))
              report "unexpected application store during debug or step" severity failure;
            expected := app_values(app_stores);
            app_stores := app_stores + 1;
          end if;
          assert data.data = expected report "wrong debug test store at " & to_hstring(data.addr) &
            " expected=" & to_hstring(expected) & " got=" & to_hstring(data.data) severity failure;
          data_rsp.ack <= '1';
        end if;
      end if;

      if pending then
        if remaining = 14 then
          halt <= '1';
        end if;
        if remaining = 0 then
          pending := false;
          data_rsp.ack <= '1';
          data_rsp.data <= x"00000025";
        else
          remaining := remaining - 1;
        end if;
      end if;
    end if;
  end process;
end architecture;

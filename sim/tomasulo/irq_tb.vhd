-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library neorv32;
use neorv32.neorv32_package.all;

entity irq_tb is
  generic (tomasulo : boolean := false);
end entity;

architecture test of irq_tb is
  subtype word_t is std_ulogic_vector(31 downto 0);
  type rom_t is array (0 to 255) of word_t;
  impure function load_rom return rom_t is
    file image : text open read_mode is "irq.hex";
    variable rom : rom_t := (others => x"00000013");
    variable row : line;
    variable i : natural := 0;
  begin
    while not endfile(image) loop
      assert i < rom'length report "IRQ image too large" severity failure;
      readline(image, row);
      hread(row, rom(i));
      i := i + 1;
    end loop;
    return rom;
  end function;
  constant rom : rom_t := load_rom;
  signal clk, rstn, mti : std_ulogic := '0';
  signal fetch, data : bus_req_t;
  signal fetch_rsp, data_rsp : bus_rsp_t := rsp_terminate_c;
  signal trace : trace_port_t;
begin
  clk <= not clk after 5 ns;
  rstn <= '1' after 23 ns;
  cpu: entity neorv32.neorv32_cpu
    generic map (TRACE_PORT_EN => true, CPU_TOMASULO_EN => tomasulo)
    port map (clk_i => clk, rstn_i => rstn, mtime_i => (others => '0'), trace_o => trace,
              sleep_o => open, msi_i => '0', mei_i => '0', mti_i => mti,
              firq_i => (others => '0'), dbi_i => '0', fence_o => open, fenced_i => '1',
              ic_miss_i => '0', dc_miss_i => '0', ibus_req_o => fetch, ibus_rsp_i => fetch_rsp,
              dbus_req_o => data, dbus_rsp_i => data_rsp);

  fetch_model: process(clk)
  begin
    if rising_edge(clk) then
      fetch_rsp <= rsp_terminate_c;
      if fetch.stb = '1' then
        assert unsigned(fetch.addr) < rom'length * 4 report "unexpected instruction address" severity failure;
        fetch_rsp.ack <= '1';
        fetch_rsp.data <= rom(to_integer(unsigned(fetch.addr(9 downto 2))));
      end if;
    end if;
  end process;

  scoreboard: process(clk)
    type words_t is array (natural range <>) of word_t;
    constant app_values : words_t := (x"00000025", x"00000001", x"00000002", x"00000003");
    variable cycles, remaining, loads, app_stores, handler_stores : natural := 0;
    variable next_pc : natural := 16#100#;
    variable resume_pc, address, pc : natural := 0;
    variable order : unsigned(63 downto 0) := (others => '0');
    variable pending, ack_seen, entered, returned, resumed, done : boolean := false;
    variable expected : word_t;
  begin
    if rising_edge(clk) and rstn = '1' then
      cycles := cycles + 1;
      assert cycles < 1000 report "IRQ test timeout" severity failure;
      data_rsp <= rsp_terminate_c;
      if data_rsp.ack = '1' and loads = 1 and not pending then
        ack_seen := true;
      end if;

      if trace.valid = '1' then
        pc := to_integer(unsigned(trace.pc_rdata));
        assert unsigned(trace.order) = order report "missing or duplicate trace event" severity failure;
        order := order + 1;
        assert trace.trap = '0' report "unexpected synchronous trap" severity failure;
        if pc = 16#200# then
          assert not entered and ack_seen and mti = '1' and trace.intr = '1'
            report "timer handler entered at the wrong boundary" severity failure;
          if tomasulo then
            assert next_pc > 16#104# and next_pc <= 16#110#
              report "Tomasulo did not retire accepted ALUs before entering the handler" severity failure;
          else
            assert next_pc = 16#104# report "unexpected in-order interrupt boundary" severity failure;
          end if;
          entered := true;
          resume_pc := next_pc;
        elsif pc = 16#218# then
          assert entered and not returned and handler_stores = 3 and unsigned(trace.pc_wdata) = resume_pc
            report "MRET did not return to the interrupted PC" severity failure;
          returned := true;
        elsif pc >= 16#100# and pc <= 16#120# then
          assert pc = next_pc report "missing or repeated application instruction" severity failure;
          assert not entered or returned report "application instruction retired inside handler" severity failure;
          if returned and not resumed then
            assert pc = resume_pc report "wrong first instruction after MRET" severity failure;
            resumed := true;
          end if;
          next_pc := next_pc + 4;
          if pc = 16#120# then
            assert resumed and done and loads = 1 and app_stores = 4 and handler_stores = 3
              report "incomplete IRQ test" severity failure;
            report "IRQ PASS mepc=" & to_hstring(std_ulogic_vector(to_unsigned(resume_pc, 32)));
            std.env.finish;
          end if;
        end if;
      end if;

      if data.stb = '1' then
        assert not pending and not done and data.ben = "1111" report "unexpected data request" severity failure;
        address := to_integer(unsigned(data.addr));
        if data.rw = '0' then
          assert address = 1024 and loads = 0 report "unexpected or repeated LW" severity failure;
          loads := 1;
          remaining := 24;
          pending := true;
        else
          if address >= 1044 and address <= 1052 then
            assert entered and not returned and address = 1044 + 4 * handler_stores
              report "unexpected handler store" severity failure;
            case handler_stores is
              when 0 => expected := x"80000007"; mti <= '0';
              when 1 => expected := std_ulogic_vector(to_unsigned(resume_pc, 32));
              when others => expected := x"00000000";
            end case;
            handler_stores := handler_stores + 1;
          elsif address = 1056 then
            assert resumed and app_stores = app_values'length report "premature finish store" severity failure;
            expected := x"00000000";
            done := true;
          else
            -- A store request precedes its retirement trace. If MRET resumes
            -- directly at the first store, the trace has not set resumed yet.
            assert returned and (resumed or (resume_pc = 16#110# and app_stores = 0)) and
              app_stores < app_values'length and address = 1028 + 4 * app_stores
              report "unexpected application store at " & to_hstring(data.addr) &
                ", resume PC=" & natural'image(resume_pc) severity failure;
            expected := app_values(app_stores);
            app_stores := app_stores + 1;
          end if;
          assert data.data = expected report "wrong store value at " & to_hstring(data.addr) severity failure;
          data_rsp.ack <= '1';
        end if;
      end if;

      if pending then
        if remaining = 14 then
          mti <= '1';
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

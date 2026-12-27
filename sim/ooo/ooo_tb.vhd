library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library neorv32;
use neorv32.neorv32_package.all;

entity ooo_tb is
  generic (ooo : boolean := true; compressed : boolean := false;
           load_delay : natural := 16; fault : boolean := false; rf_style : natural := 0);
end entity;

architecture test of ooo_tb is
  subtype word_t is std_ulogic_vector(31 downto 0);
  type rom_t is array (0 to 255) of word_t;
  impure function load_rom return rom_t is
    file rom_file : text open read_mode is "window.hex";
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
  -- Expected architectural values in program order for alu_pairs.
  type words_t is array(natural range <>) of word_t;
  constant alu_expected : words_t := (
    x"0000000a", x"7ffffffb", x"7ffffffa", x"7ffffffa", x"00000005", x"80000000",
    x"8000003f", x"fffff805", x"00000001", x"00000000", x"00000001", x"00000001",
    x"80000000", x"80000005", x"00000001", x"00000001", x"ffffffff", x"fc000000",
    x"8000000a", x"7ffff805");
  constant pairs_pc : natural := 16#2a0#;
  constant fallback_pc : natural := pairs_pc + 12 * (alu_expected'length / 2);
  constant rom : rom_t := load_rom;
  signal clk : std_ulogic := '0';
  signal rstn : std_ulogic := '0';
  signal fetch, data : bus_req_t;
  signal fetch_rsp, data_rsp : bus_rsp_t := rsp_terminate_c;
  signal trace : trace_port_t;
  signal first_load : boolean := false;
  signal fence : std_ulogic_vector(2 downto 0);
begin
  clk <= not clk after 5 ns;
  rstn <= '1' after 23 ns;
  cpu: entity neorv32.neorv32_cpu
    generic map (RISCV_ISA_C => compressed, RISCV_ISA_M => true, TRACE_PORT_EN => true,
                 CPU_BTFNT_EN => true, CPU_OOO_EN => ooo, CPU_RF_ARCH_SEL => rf_style)
    port map (clk_i => clk, rstn_i => rstn, mtime_i => (others => '0'), trace_o => trace, sleep_o => open,
              msi_i => '0', mei_i => '0', mti_i => '0', firq_i => (others => '0'), dbi_i => '0',
              fence_o => fence, fenced_i => '1', ic_miss_i => '0', dc_miss_i => '0',
              ibus_req_o => fetch, ibus_rsp_i => fetch_rsp, dbus_req_o => data, dbus_rsp_i => data_rsp);

  process(clk)
  begin
    if rising_edge(clk) then
      fetch_rsp <= rsp_terminate_c;
      if fetch.stb = '1' then
        fetch_rsp.ack <= '1';
        assert unsigned(fetch.addr) < rom'length * 4 report "invalid fetch" severity failure;
        fetch_rsp.data <= rom(to_integer(unsigned(fetch.addr(9 downto 2))));
      end if;
    end if;
  end process;


  -- Observe the registered result boundary inside the real CPU. A retirement-only
  -- comparison cannot distinguish early execution from ordinary in-order ADDs.
  probe: if ooo and load_delay >= 12 generate
    alias completing is << signal .ooo_tb.cpu.ooo_enabled.window_inst.read_pending : std_ulogic >>;
    alias slot is << signal .ooo_tb.cpu.ooo_enabled.window_inst.read_slot : std_ulogic >>;
    alias value is << signal .ooo_tb.cpu.ooo_enabled.window_inst.window_result : word_t >>;
    alias control_bus is << signal .ooo_tb.cpu.ctrl : ctrl_bus_t >>;
    alias from_window is << signal .ooo_tb.cpu.early_alu : std_ulogic >>;
    alias waiting is << signal .ooo_tb.cpu.lsu_wait : std_ulogic >>;
  begin
    process(clk)
      variable observed : boolean := false;
      variable pc, completed : natural := 0;
    begin
      if rising_edge(clk) and control_bus.pc_cur = x"00000108" and control_bus.rf_wb_en = '1' then
        assert from_window = '1' and control_bus.alu_op = alu_op_zero_c
          report "independent ADD must write the buffered result" severity failure;
      end if;
      if rising_edge(clk) and rstn = '1' then
        pc := to_integer(unsigned(control_bus.pc_cur));
        if pc >= pairs_pc and pc < fallback_pc then
          if completing = '1' then
            assert waiting = '1' and value = alu_expected(completed)
              report "wrong result during pending load at " & to_hstring(control_bus.pc_cur) severity failure;
            completed := completed + 1;
          end if;
          if control_bus.rf_wb_en = '1' and control_bus.ir_opcode /= opcode_load_c then
            assert from_window = '1' and control_bus.alu_op = alu_op_zero_c
              report "ALU operation missed early writeback at " & to_hstring(control_bus.pc_cur) severity failure;
          end if;
        elsif pc = fallback_pc then
          assert completed = alu_expected'length severity failure;
          assert completing = '0' report "dependent shift or MUL issued early" severity failure;
        elsif pc = fallback_pc + 4 or pc = fallback_pc + 8 then
          assert from_window = '0' report "bad fallback selection" severity failure;
        end if;
      end if;
      if rising_edge(clk) and first_load then
        if completing = '1' then
          assert slot = '1' and value = x"00000013" and waiting = '1' and not observed
            report "early result must be the independent ADD before response" severity failure;
          observed := true;
          report "EARLY pc=00000108 result=" & to_hstring(value);
        end if;
        if data_rsp.ack = '1' then
          assert observed report "missing early completion before LW response" severity failure;
        end if;
      end if;
    end process;
  end generate;

  process(clk)
    type ints_t is array(natural range <>) of natural;
    constant normal_data : ints_t := (42, 19, 17, 17, 10, 24, 10, 14, 19, 0);
    constant fault_data : ints_t := (16#100#, 5, 0, 0, 0, 0);
    constant fault_offset : ints_t := (44, 48, 52, 56, 60, 40);
    variable cycles, retired, loads, stores, remaining : natural := 0;
    variable pending : boolean := false;
    variable expected, pc, checked : natural := 0;
  begin
    if rising_edge(clk) and rstn = '1' then
      cycles := cycles + 1;
      assert cycles < 2000 report "CPU timeout" severity failure;
      if trace.valid = '1' then
        report "RET " & to_hstring(trace.pc_rdata) & " " & to_hstring(trace.pc_wdata) & " " &
               to_hstring(trace.insn) & " " & to_hstring(trace.rd_addr) & " " & to_hstring(trace.rd_wdata) &
               " trap=" & std_ulogic'image(trace.trap);
        if trace.trap = '1' then
          assert fault and trace.pc_rdata = x"00000100" report "unexpected trap" severity failure;
        else
          retired := retired + 1;
          pc := to_integer(unsigned(trace.pc_rdata));
          if pc >= pairs_pc and pc < fallback_pc and (pc - pairs_pc) mod 12 /= 0 then
            assert trace.rd_wdata = alu_expected(checked) report "bad ALU result at " & to_hstring(trace.pc_rdata) severity failure;
            checked := checked + 1;
          elsif pc = fallback_pc + 4 then
            assert trace.rd_wdata = x"00000009" report "dependent SRLI" severity failure;
          elsif pc = fallback_pc + 8 then
            assert trace.rd_wdata = x"ffffffc1" report "MUL fallback" severity failure;
          end if;
        end if;
      end if;
      data_rsp <= rsp_terminate_c;
      if data_rsp.ack = '1' then first_load <= false; end if;
      if data.stb = '1' then
        assert not pending report "overlapping data transactions" severity failure;
        assert data.ben = "1111" severity failure;
        if data.rw = '0' then
          assert unsigned(data.addr) = 1024 severity failure;
          remaining := load_delay;
          pending := true;
          first_load <= loads = 0;
          loads := loads + 1;
        else
          if fault then
            assert stores < fault_data'length severity failure;
            assert unsigned(data.addr) = 1024 + fault_offset(stores) severity failure;
            expected := fault_data(stores);
          else
            assert stores < normal_data'length severity failure;
            assert unsigned(data.addr) = 1024 + 4 * (stores+1) severity failure;
            expected := normal_data(stores);
          end if;
          assert unsigned(data.data) = expected report "bad store at " & to_hstring(data.addr) &
            " data=" & to_hstring(data.data) severity failure;
          stores := stores + 1;
          data_rsp.ack <= '1';
          if unsigned(data.addr) = 1064 then
            assert (fault and loads = 1) or ((not fault) and loads = 18 and checked = alu_expected'length) severity failure;
            report "OoO PASS cycles=" & natural'image(cycles) & " retired=" & natural'image(retired);
            std.env.finish;
          end if;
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
    end if;
  end process;
end architecture;

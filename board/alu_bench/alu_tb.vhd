library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_package.all;

entity alu_tb is
  generic (shift4 : boolean := true; fast_mul : boolean := true);
end entity;
architecture test of alu_tb is
  signal clk : std_ulogic := '0';
  signal rstn, shift_valid, mul_valid : std_ulogic := '0';
  signal ctrl : ctrl_bus_t := ctrl_bus_terminate_c;
  subtype word is std_ulogic_vector(31 downto 0);
  signal a, b, shift_result, mul_result : word := (others => '0');
  type vectors is array (natural range <>) of word;
  constant inputs : vectors := (x"00000000", x"ffffffff", x"80000000", x"7fffffff", x"55555555", x"a5c317eb");
begin
  clk <= not clk after 5 ns;
  shifter: entity neorv32.neorv32_cpu_alu_shifter
    generic map (FAST_SHIFT_EN => false, SHIFT4_EN => shift4)
    port map (clk, rstn, ctrl, a, b(4 downto 0), shift_result, shift_valid);
  multiplier: entity neorv32.neorv32_cpu_alu_muldiv
    generic map (FAST_MUL_EN => fast_mul, FAST_MUL_REGS => 3, DIVISION_EN => true)
    port map (clk, rstn, ctrl, a, b, mul_result, mul_valid);
  stimulus: process
    procedure tick is begin wait until rising_edge(clk); wait for 1 ns; end;
    procedure check(signal valid : in std_ulogic; signal result : in word; expected : word) is
    begin
      ctrl.alu_cp_alu <= '1'; tick; ctrl.alu_cp_alu <= '0';
      for timeout in 0 to 40 loop exit when valid = '1'; tick; end loop;
      assert valid = '1' report "ALU timeout" severity failure;
      tick;
      assert result = expected report "expected " & to_hstring(expected) & " got " & to_hstring(result) severity failure;
      assert valid = '0' report "duplicate completion" severity failure;
    end;
    variable expected : word;
    variable lhs, rhs : signed(32 downto 0);
    variable product : signed(65 downto 0);
  begin
    tick; rstn <= '1'; tick;
    for op in 0 to 2 loop
      for i in inputs'range loop
        for n in 0 to 31 loop
          a <= inputs(i); b <= std_ulogic_vector(to_unsigned(n,32));
          ctrl.ir_funct3 <= funct3_sr_c; ctrl.ir_funct12 <= (others => '0');
          case op is
            when 0 => ctrl.ir_funct3 <= funct3_sll_c; expected := std_ulogic_vector(shift_left(unsigned(inputs(i)),n));
            when 1 => expected := std_ulogic_vector(shift_right(unsigned(inputs(i)),n));
            when others => ctrl.ir_funct12(10) <= '1'; expected := std_ulogic_vector(shift_right(signed(inputs(i)),n));
          end case;
          check(shift_valid, shift_result, expected);
        end loop;
      end loop;
    end loop;
    -- Abort a long shift, then issue another instruction on the same unit.
    b <= x"0000001f"; ctrl.alu_cp_alu <= '1'; tick; ctrl.alu_cp_alu <= '0';
    ctrl.cpu_trap <= '1'; tick; ctrl.cpu_trap <= '0';
    for n in 0 to 32 loop tick; assert shift_valid = '0' severity failure; end loop;
    ctrl.ir_funct3 <= funct3_sll_c; ctrl.ir_funct12 <= (others => '0');
    a <= x"00000001"; b <= x"00000004"; check(shift_valid, shift_result, x"00000010");
    ctrl.ir_opcode(5) <= '1'; ctrl.ir_funct12(11 downto 5) <= "0000001";
    for op in 0 to 3 loop
      ctrl.ir_funct3 <= std_ulogic_vector(to_unsigned(op,3));
      for i in inputs'range loop
        for j in inputs'range loop
          a <= inputs(i); b <= inputs(j);
          lhs := signed('0' & inputs(i)); rhs := signed('0' & inputs(j));
          if op = 1 or op = 2 then lhs(32) := lhs(31); end if;
          if op = 1 then rhs(32) := rhs(31); end if;
          product := lhs * rhs;
          if op = 0 then expected := std_ulogic_vector(product(31 downto 0));
          else expected := std_ulogic_vector(product(63 downto 32)); end if;
          check(mul_valid, mul_result, expected);
        end loop;
      end loop;
    end loop;
    report "ALU unit tests PASS"; std.env.finish;
  end process;
end architecture;

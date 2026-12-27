-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity neorv32_ooo_prf is
  port (
    clk_i : in std_ulogic;
    read1_i, read2_i : in phys_tag_t;
    data1_o, data2_o : out ooo_word_t;
    write_i : in std_ulogic;
    dst_i : in phys_tag_t;
    value_i : in ooo_word_t
  );
end entity;

architecture rtl of neorv32_ooo_prf is
  constant zero_tag_c : phys_tag_t := (others => '0');
  type registers_t is array (1 to prf_depth_c - 1) of ooo_word_t;
  signal registers : registers_t;

  function index_f(tag : phys_tag_t) return natural is
  begin
    return to_integer(unsigned(tag));
  end function;
begin
  access_prf: process(clk_i)
  begin
    if rising_edge(clk_i) then
      if write_i = '1' and dst_i /= zero_tag_c then
        registers(index_f(dst_i)) <= value_i;
      end if;
      if read1_i = zero_tag_c then
        data1_o <= (others => '0');
      elsif write_i = '1' and read1_i = dst_i then
        data1_o <= value_i;
      else
        data1_o <= registers(index_f(read1_i));
      end if;
      if read2_i = zero_tag_c then
        data2_o <= (others => '0');
      elsif write_i = '1' and read2_i = dst_i then
        data2_o <= value_i;
      else
        data2_o <= registers(index_f(read2_i));
      end if;
    end if;
  end process;
end architecture;
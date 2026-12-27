-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;

package neorv32_ooo_types_pkg is
  constant rob_depth_c : positive := 8;
  constant prf_depth_c : positive := 40;
  subtype rob_id_t is natural range 0 to rob_depth_c - 1;
  subtype ooo_word_t is std_ulogic_vector(31 downto 0);
  subtype arch_reg_t is std_ulogic_vector(4 downto 0);
  subtype phys_tag_t is std_ulogic_vector(5 downto 0);

  type rob_alloc_t is record
    pc, ir : ooo_word_t;
    rd : arch_reg_t;
    dst, old_dst : phys_tag_t;
  end record;
  constant rob_alloc_zero_c : rob_alloc_t := (others => (others => '0'));

  type rob_completion_t is record
    valid : std_ulogic;
    id : rob_id_t;
    dst : phys_tag_t;
    value : ooo_word_t;
    fault : std_ulogic;
    cause : std_ulogic_vector(4 downto 0);
    tval : ooo_word_t;
  end record;
  constant rob_completion_zero_c : rob_completion_t := (
    valid => '0', id => 0, dst => (others => '0'), value => (others => '0'),
    fault => '0', cause => (others => '0'), tval => (others => '0'));
end package;
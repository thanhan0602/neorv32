-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity neorv32_ooo_rename is
  port (
    clk_i, rstn_i, flush_i : in std_ulogic;
    -- alloc_i is the shared ROB/RS/rename acceptance pulse.
    alloc_i : in std_ulogic;
    rs1_i, rs2_i, rd_i : in arch_reg_t;
    src1_o, src2_o, dst_o, old_dst_o : out phys_tag_t;
    alloc_ready_o : out std_ulogic;
    ready_o : out std_ulogic_vector(prf_depth_c - 1 downto 0);
    completion_i : in rob_completion_t;
    commit_i : in std_ulogic;
    commit_entry_i : in rob_alloc_t;
    -- The serial FSM uses only committed mappings, after the window drains.
    serial_rs1_i, serial_rs2_i, serial_rd_i : in arch_reg_t;
    serial_src1_o, serial_src2_o, serial_dst_o : out phys_tag_t
  );
end entity;

architecture rtl of neorv32_ooo_rename is
  subtype bitmap_t is std_ulogic_vector(prf_depth_c - 1 downto 0);
  type map_t is array (0 to 31) of phys_tag_t;
  function tag_f(i : natural) return phys_tag_t is
  begin
    return std_ulogic_vector(to_unsigned(i, phys_tag_t'length));
  end function;
  function index_f(tag : std_ulogic_vector) return natural is
  begin
    return to_integer(unsigned(tag));
  end function;
  function identity_f return map_t is
    variable result : map_t;
  begin
    for i in result'range loop
      result(i) := tag_f(i);
    end loop;
    return result;
  end function;
  function free_f(mapping : map_t) return bitmap_t is
    variable result : bitmap_t := (others => '1');
  begin
    for i in mapping'range loop
      result(index_f(mapping(i))) := '0';
    end loop;
    return result;
  end function;
  constant identity_c : map_t := identity_f;
  signal rat, rrat : map_t;
  signal free_tags, ready : bitmap_t;
begin
  src1_o <= rat(index_f(rs1_i));
  src2_o <= rat(index_f(rs2_i));
  old_dst_o <= rat(index_f(rd_i));
  serial_src1_o <= rrat(index_f(serial_rs1_i));
  serial_src2_o <= rrat(index_f(serial_rs2_i));
  serial_dst_o <= rrat(index_f(serial_rd_i));
  ready_o <= ready;

  find_tag: process(all)
  begin
    dst_o <= tag_f(0);
    alloc_ready_o <= '0';
    if rstn_i = '1' and flush_i = '0' then
      if rd_i = "00000" then
        alloc_ready_o <= '1';
      else
        for i in 1 to prf_depth_c - 1 loop
          if free_tags(i) = '1' then
            dst_o <= tag_f(i);
            alloc_ready_o <= '1';
            exit;
          end if;
        end loop;
      end if;
    end if;
  end process;

  update_maps: process(clk_i, rstn_i)
    variable dst, old_dst, rd : natural;
  begin
    if rstn_i = '0' then
      rat <= identity_c;
      rrat <= identity_c;
      free_tags <= free_f(identity_c);
      ready <= not free_f(identity_c);
    elsif rising_edge(clk_i) then
      if flush_i = '1' then
        rat <= rrat;
        free_tags <= free_f(rrat);
        ready <= not free_f(rrat);
      else
        if completion_i.valid = '1' and completion_i.fault = '0' and completion_i.dst /= tag_f(0) then
          dst := index_f(completion_i.dst);
          assert free_tags(dst) = '0' report "completion for a free physical tag" severity failure;
          ready(dst) <= '1';
        end if;
        if commit_i = '1' and commit_entry_i.rd /= "00000" then
          rd := index_f(commit_entry_i.rd);
          dst := index_f(commit_entry_i.dst);
          old_dst := index_f(commit_entry_i.old_dst);
          assert rrat(rd) = commit_entry_i.old_dst and old_dst /= 0 and dst /= 0 and
            dst /= old_dst and ready(dst) = '1' and free_tags(dst) = '0' and free_tags(old_dst) = '0'
            report "invalid committed rename" severity failure;
          rrat(rd) <= commit_entry_i.dst;
          free_tags(old_dst) <= '1';
          ready(old_dst) <= '0';
        end if;
        if alloc_i = '1' then
          assert alloc_ready_o = '1' report "rename accepted without capacity" severity failure;
          if rd_i /= "00000" and alloc_ready_o = '1' then
            dst := index_f(dst_o);
            rat(index_f(rd_i)) <= dst_o;
            free_tags(dst) <= '0';
            ready(dst) <= '0';
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
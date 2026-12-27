-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity neorv32_ooo_rs is
  port (
    clk_i, rstn_i, flush_i : in std_ulogic;
    alloc_i : in std_ulogic; -- shared acceptance pulse with ROB and rename
    alloc_ready_o : out std_ulogic;
    alloc_id_i : in rob_id_t;
    alloc_pc_i, alloc_ir_i : in ooo_word_t;
    alloc_src1_i, alloc_src2_i, alloc_dst_i : in phys_tag_t;
    alloc_load_i : in std_ulogic;
    tags_ready_i : in std_ulogic_vector(prf_depth_c - 1 downto 0);
    completion_i : in rob_completion_t;
    head_id_i : in rob_id_t;
    load_ready_i : in std_ulogic; -- LSU can accept a new load
    issue_ready_i : in std_ulogic; -- shared PRF read stage can accept one issue
    issue_valid_o, issue_load_o : out std_ulogic;
    issue_id_o : out rob_id_t;
    issue_pc_o, issue_ir_o : out ooo_word_t;
    issue_src1_o, issue_src2_o, issue_dst_o : out phys_tag_t
  );
end entity;

architecture rtl of neorv32_ooo_rs is
  subtype slot_t is natural range 0 to 3;
  type entry_t is record
    valid, load, ready1, ready2 : std_ulogic;
    id : rob_id_t;
    pc, ir : ooo_word_t;
    src1, src2, dst : phys_tag_t;
  end record;
  constant entry_zero_c : entry_t := (
    valid => '0', load => '0', ready1 => '0', ready2 => '0', id => 0,
    pc => (others => '0'), ir => (others => '0'), src1 => (others => '0'),
    src2 => (others => '0'), dst => (others => '0'));
  type queue_t is array (slot_t) of entry_t;
  signal entries : queue_t;
  signal issue_slot, alloc_slot : slot_t;

  function wake_f(tag : phys_tag_t; cdb : rob_completion_t) return std_ulogic is
  begin
    if cdb.valid = '1' and cdb.fault = '0' and cdb.dst = tag and unsigned(tag) /= 0 then
      return '1';
    end if;
    return '0';
  end function;
begin
  select_slots: process(all)
    variable best, space : slot_t;
    variable best_age : natural range 0 to rob_depth_c;
    variable age : rob_id_t;
    variable found_space : boolean;
  begin
    best := 0;
    space := 0;
    best_age := rob_depth_c;
    found_space := false;
    issue_valid_o <= '0';
    alloc_ready_o <= '0';
    if rstn_i = '1' and flush_i = '0' then
      for i in slot_t loop
        if entries(i).valid = '1' and entries(i).ready1 = '1' and entries(i).ready2 = '1' and
           (entries(i).load = '0' or (entries(i).id = head_id_i and load_ready_i = '1')) then
          age := (entries(i).id + rob_depth_c - head_id_i) mod rob_depth_c;
          if age < best_age then
            best := i;
            best_age := age;
          end if;
        end if;
      end loop;
      if best_age < rob_depth_c then
        issue_valid_o <= '1';
      end if;
      for i in slot_t loop
        if entries(i).valid = '0' or (i = best and best_age < rob_depth_c and issue_ready_i = '1') then
          space := i;
          found_space := true;
          exit;
        end if;
      end loop;
      if found_space then
        alloc_ready_o <= '1';
      end if;
    end if;
    issue_slot <= best;
    alloc_slot <= space;
    issue_load_o <= entries(best).load;
    issue_id_o <= entries(best).id;
    issue_pc_o <= entries(best).pc;
    issue_ir_o <= entries(best).ir;
    issue_src1_o <= entries(best).src1;
    issue_src2_o <= entries(best).src2;
    issue_dst_o <= entries(best).dst;
  end process;

  update_entries: process(clk_i, rstn_i)
  begin
    if rstn_i = '0' then
      entries <= (others => entry_zero_c);
    elsif rising_edge(clk_i) then
      if flush_i = '1' then
        entries <= (others => entry_zero_c);
      else
        for i in slot_t loop
          if entries(i).valid = '1' then
            entries(i).ready1 <= entries(i).ready1 or wake_f(entries(i).src1, completion_i);
            entries(i).ready2 <= entries(i).ready2 or wake_f(entries(i).src2, completion_i);
          end if;
        end loop;
        if issue_valid_o = '1' and issue_ready_i = '1' then
          entries(issue_slot) <= entry_zero_c;
        end if;
        if alloc_i = '1' then
          assert alloc_ready_o = '1' report "RS accepted without capacity" severity failure;
          if alloc_ready_o = '1' then
            -- A new consumer must see a completion on the same edge as allocation.
            entries(alloc_slot) <= (
              valid => '1', load => alloc_load_i, id => alloc_id_i, pc => alloc_pc_i, ir => alloc_ir_i,
              src1 => alloc_src1_i, src2 => alloc_src2_i, dst => alloc_dst_i,
              ready1 => tags_ready_i(to_integer(unsigned(alloc_src1_i))) or wake_f(alloc_src1_i, completion_i),
              ready2 => tags_ready_i(to_integer(unsigned(alloc_src2_i))) or wake_f(alloc_src2_i, completion_i));
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
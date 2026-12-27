-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;

library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity neorv32_ooo_rob is
  port (
    clk_i, rstn_i : in std_ulogic;
    -- Assert flush only as part of recovery. Before allowing another allocation,
    -- the caller must drain or suppress every completion from the old window.
    flush_i : in std_ulogic;
    alloc_valid_i : in std_ulogic;
    alloc_i : in rob_alloc_t;
    alloc_ready_o : out std_ulogic;
    alloc_id_o : out rob_id_t;
    completion_i : in rob_completion_t;
    empty_o : out std_ulogic;
    head_id_o : out rob_id_t;
    head_o : out rob_alloc_t;
    head_result_o : out rob_completion_t;
    commit_valid_o : out std_ulogic;
    commit_ready_i : in std_ulogic;
    trap_valid_o : out std_ulogic
  );
end entity;

architecture rtl of neorv32_ooo_rob is
  type entry_t is record
    live : std_ulogic;
    insn : rob_alloc_t;
    result : rob_completion_t; -- valid means execution is complete, including faults
  end record;
  constant entry_zero_c : entry_t := ('0', rob_alloc_zero_c, rob_completion_zero_c);
  type entries_t is array (rob_id_t) of entry_t;
  signal entries : entries_t;
  signal head, tail : rob_id_t;
  signal count : natural range 0 to rob_depth_c;
  signal push, pop : std_ulogic;

  function advance_f(id : rob_id_t) return rob_id_t is
  begin
    if id = rob_id_t'high then
      return rob_id_t'low;
    end if;
    return id + 1;
  end function;
begin
  empty_o <= '1' when count = 0 else '0';
  head_id_o <= head;
  head_o <= entries(head).insn;
  head_result_o <= entries(head).result;
  alloc_id_o <= tail;

  commit_valid_o <= '1' when rstn_i = '1' and flush_i = '0' and entries(head).live = '1' and
    entries(head).result.valid = '1' and entries(head).result.fault = '0' else '0';
  -- Keep trap visible while the caller asserts flush in response to it.
  trap_valid_o <= '1' when rstn_i = '1' and entries(head).live = '1' and
    entries(head).result.valid = '1' and entries(head).result.fault = '1' else '0';
  pop <= commit_valid_o and commit_ready_i;
  alloc_ready_o <= '1' when rstn_i = '1' and flush_i = '0' and trap_valid_o = '0' and
    (count < rob_depth_c or pop = '1') else '0';
  push <= alloc_valid_i and alloc_ready_o;

  update_rob: process(clk_i, rstn_i)
    variable id : rob_id_t;
  begin
    if rstn_i = '0' then
      entries <= (others => entry_zero_c);
      head <= 0;
      tail <= 0;
      count <= 0;
    elsif rising_edge(clk_i) then
      if flush_i = '1' then
        entries <= (others => entry_zero_c);
        head <= 0;
        tail <= 0;
        count <= 0;
      else
        if completion_i.valid = '1' then
          id := completion_i.id;
          assert entries(id).live = '1' and entries(id).result.valid = '0' and
            entries(id).insn.dst = completion_i.dst
            report "unexpected ROB completion" severity failure;
          if entries(id).live = '1' and entries(id).result.valid = '0' and
             entries(id).insn.dst = completion_i.dst then
            entries(id).result <= completion_i;
          end if;
        end if;
        if pop = '1' then
          entries(head) <= entry_zero_c;
          head <= advance_f(head);
        end if;
        if push = '1' then
          -- Allocation wins when full and a commit frees this same slot.
          entries(tail) <= ('1', alloc_i, rob_completion_zero_c);
          tail <= advance_f(tail);
        end if;
        if push = '1' and pop = '0' then
          count <= count + 1;
        elsif pop = '1' and push = '0' then
          count <= count - 1;
        end if;
      end if;
    end if;
  end process;
end architecture;
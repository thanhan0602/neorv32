-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity rob_tb is
end entity;

architecture test of rob_tb is
  signal clk : std_ulogic := '0';
  signal rstn, flush, alloc_valid, commit_ready : std_ulogic := '0';
  signal alloc_ready, empty, commit_valid, trap_valid : std_ulogic;
  signal alloc_id, head_id : rob_id_t;
  signal alloc : rob_alloc_t := rob_alloc_zero_c;
  signal head : rob_alloc_t;
  signal completion : rob_completion_t := rob_completion_zero_c;
  signal head_result : rob_completion_t;

  function word_f(n : natural) return ooo_word_t is
  begin
    return std_ulogic_vector(to_unsigned(n, 32));
  end function;
begin
  clk <= not clk after 5 ns;
  dut: entity neorv32.neorv32_ooo_rob
    port map (clk_i => clk, rstn_i => rstn, flush_i => flush,
              alloc_valid_i => alloc_valid, alloc_i => alloc,
              alloc_ready_o => alloc_ready, alloc_id_o => alloc_id,
              completion_i => completion, empty_o => empty,
              head_id_o => head_id, head_o => head, head_result_o => head_result,
              commit_valid_o => commit_valid, commit_ready_i => commit_ready,
              trap_valid_o => trap_valid);

  stimulus: process
    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;

    procedure push(n : natural; id : rob_id_t) is
    begin
      alloc.pc <= word_f(4 * n);
      alloc_valid <= '1';
      wait for 1 ns;
      assert alloc_ready = '1' and alloc_id = id report "wrong allocation slot" severity failure;
      tick;
      alloc_valid <= '0';
    end procedure;

    procedure complete(id : rob_id_t; n : natural; fault : std_ulogic := '0') is
    begin
      completion <= (valid => '1', id => id, dst => (others => '0'), value => word_f(n),
                     fault => fault, cause => "00101", tval => x"00000400");
      tick;
      completion <= rob_completion_zero_c;
    end procedure;

    procedure expect_head(id : rob_id_t; n : natural) is
    begin
      assert commit_valid = '1' and trap_valid = '0' and head_id = id and
             head.pc = word_f(4 * n) and head_result.value = word_f(n)
        report "incorrect FIFO commit" severity failure;
    end procedure;

    variable base : natural;
  begin
    tick;
    rstn <= '1';
    tick;
    assert empty = '1' and alloc_ready = '1' and commit_valid = '0' severity failure;

    for round in 0 to 3 loop
      base := round * (rob_depth_c + 1);
      for i in rob_id_t loop
        push(base + i, (base + i) mod rob_depth_c);
      end loop;
      assert empty = '0' and alloc_ready = '0' report "ROB did not backpressure when full" severity failure;
      for i in rob_depth_c - 1 downto 1 loop
        complete((base + i) mod rob_depth_c, base + i);
        assert commit_valid = '0' and trap_valid = '0' report "younger completion escaped head" severity failure;
      end loop;
      complete(base mod rob_depth_c, base);
      expect_head(base mod rob_depth_c, base);
      tick;
      expect_head(base mod rob_depth_c, base);

      -- Reuse the retiring head slot on the same edge while the ROB is full.
      commit_ready <= '1';
      push(base + rob_depth_c, base mod rob_depth_c);
      assert alloc_ready = '1' report "missing full-ROB commit/allocation bypass" severity failure;
      for i in 1 to rob_depth_c - 1 loop
        expect_head((base + i) mod rob_depth_c, base + i);
        tick;
      end loop;
      commit_ready <= '0';
      assert empty = '0' and commit_valid = '0' report "reused slot retained old completion" severity failure;
      complete(base mod rob_depth_c, base + rob_depth_c);
      expect_head(base mod rob_depth_c, base + rob_depth_c);
      commit_ready <= '1';
      tick;
      commit_ready <= '0';
      assert empty = '1' and commit_valid = '0' severity failure;
    end loop;

    push(40, 4);
    push(41, 5);
    push(42, 6);
    complete(5, 41, '1');
    assert trap_valid = '0' and commit_valid = '0' report "fault reached trap before head" severity failure;
    complete(4, 40);
    expect_head(4, 40);
    commit_ready <= '1';
    tick;
    assert trap_valid = '1' and commit_valid = '0' and alloc_ready = '0' and head.pc = word_f(164) and
           head_result.cause = "00101" and head_result.tval = x"00000400"
      report "head fault was not exposed precisely" severity failure;

    -- Recovery must win over a simultaneous younger writeback and allocation.
    flush <= '1';
    alloc_valid <= '1';
    complete(6, 42);
    flush <= '0';
    alloc_valid <= '0';
    commit_ready <= '0';
    wait for 1 ns;
    assert empty = '1' and trap_valid = '0' and commit_valid = '0' and alloc_id = 0
      report "flush left live state behind" severity failure;
    push(43, 0);
    assert commit_valid = '0' report "stale completion survived recovery" severity failure;
    complete(0, 43);
    expect_head(0, 43);
    commit_ready <= '1';
    tick;
    assert empty = '1' severity failure;
    report "ROB PASS";
    std.env.finish;
    wait;
  end process;
end architecture;
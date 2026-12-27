-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity rs_tb is
end entity;

architecture test of rs_tb is
  constant zero_tag_c : phys_tag_t := "000000";
  constant shared_tag_c : phys_tag_t := "100000";
  constant arriving_tag_c : phys_tag_t := "100001";
  constant ready_c : std_ulogic_vector(prf_depth_c - 1 downto 0) := (0 => '1', others => '0');
  signal clk : std_ulogic := '0';
  signal rstn, flush, alloc, issue_ready : std_ulogic := '0';
  signal alloc_ready, issue_valid : std_ulogic;
  signal alloc_id, issue_id : rob_id_t := 0;
  signal alloc_src1, alloc_src2 : phys_tag_t := zero_tag_c;
  signal completion : rob_completion_t := rob_completion_zero_c;
begin
  clk <= not clk after 5 ns;
  dut: entity neorv32.neorv32_ooo_rs
    port map (clk_i => clk, rstn_i => rstn, flush_i => flush,
              alloc_i => alloc, alloc_ready_o => alloc_ready, alloc_id_i => alloc_id,
              alloc_pc_i => (others => '0'), alloc_ir_i => (others => '0'),
              alloc_src1_i => alloc_src1, alloc_src2_i => alloc_src2, alloc_dst_i => zero_tag_c,
              alloc_load_i => '0', tags_ready_i => ready_c, completion_i => completion,
              head_id_i => 6, load_ready_i => '1', issue_ready_i => issue_ready,
              issue_valid_o => issue_valid, issue_load_o => open, issue_id_o => issue_id,
              issue_pc_o => open, issue_ir_o => open, issue_src1_o => open, issue_src2_o => open,
              issue_dst_o => open);

  stimulus: process
    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;

    procedure push(id : rob_id_t; src1, src2 : phys_tag_t) is
    begin
      alloc <= '1';
      alloc_id <= id;
      alloc_src1 <= src1;
      alloc_src2 <= src2;
      wait for 1 ns;
      assert alloc_ready = '1' report "RS rejected an available slot" severity failure;
      tick;
      alloc <= '0';
    end procedure;

    procedure expect_issue(id : rob_id_t) is
    begin
      assert issue_valid = '1' and issue_id = id
        report "wrong issue order or missed CDB wakeup for ROB ID " & natural'image(id) severity failure;
    end procedure;

    function broadcast_f(tag : phys_tag_t; fault : std_ulogic := '0') return rob_completion_t is
    begin
      return (valid => '1', id => 6, dst => tag, value => x"00000025", fault => fault,
              cause => (others => '0'), tval => (others => '0'));
    end function;
  begin
    tick;
    rstn <= '1';
    tick;
    -- Exercise both operand ports and put the oldest entry in a later RS slot.
    push(0, shared_tag_c, zero_tag_c);
    push(7, shared_tag_c, shared_tag_c);
    push(2, zero_tag_c, shared_tag_c);
    push(1, shared_tag_c, zero_tag_c);
    assert alloc_ready = '0' and issue_valid = '0' report "full RS did not stall" severity failure;
    completion <= broadcast_f(shared_tag_c, '1');
    tick;
    assert alloc_ready = '0' and issue_valid = '0' report "faulting CDB entry woke consumers" severity failure;
    completion <= broadcast_f(shared_tag_c);
    tick;
    completion <= rob_completion_zero_c;
    expect_issue(7);
    assert alloc_ready = '0' report "full RS accepted despite stalled issue" severity failure;
    tick;
    expect_issue(7);

    -- Issue the oldest entry and refill its slot on the same edge; the new
    -- entry must wake from a simultaneous CDB result even with a stale ready bitmap.
    issue_ready <= '1';
    completion <= broadcast_f(arriving_tag_c);
    push(3, arriving_tag_c, arriving_tag_c);
    completion <= rob_completion_zero_c;
    for id in 0 to 3 loop
      expect_issue(id);
      tick;
    end loop;
    assert issue_valid = '0' and alloc_ready = '1' report "RS lost or duplicated an issue" severity failure;

    issue_ready <= '0';
    push(7, shared_tag_c, zero_tag_c);
    flush <= '1';
    completion <= broadcast_f(shared_tag_c);
    tick;
    flush <= '0';
    completion <= rob_completion_zero_c;
    wait for 1 ns;
    assert issue_valid = '0' and alloc_ready = '1' report "flush left a live RS entry" severity failure;
    report "RS PASS";
    std.env.finish;
    wait;
  end process;
end architecture;
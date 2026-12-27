-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_ooo_types_pkg.all;

entity rename_tb is
end entity;

architecture test of rename_tb is
  constant x5_c : arch_reg_t := "00101";
  constant x0_c : arch_reg_t := "00000";
  signal clk : std_ulogic := '0';
  signal rstn, flush, alloc, commit : std_ulogic := '0';
  signal rd : arch_reg_t := x5_c;
  signal src1, src2, dst, old_dst, serial_src : phys_tag_t;
  signal alloc_ready : std_ulogic;
  signal ready : std_ulogic_vector(prf_depth_c - 1 downto 0);
  signal completion : rob_completion_t := rob_completion_zero_c;
  signal commit_entry : rob_alloc_t := rob_alloc_zero_c;

  function tag_f(n : natural) return phys_tag_t is
  begin
    return std_ulogic_vector(to_unsigned(n, phys_tag_t'length));
  end function;
begin
  clk <= not clk after 5 ns;
  dut: entity neorv32.neorv32_ooo_rename
    port map (clk_i => clk, rstn_i => rstn, flush_i => flush, alloc_i => alloc,
              rs1_i => x5_c, rs2_i => x0_c, rd_i => rd, src1_o => src1, src2_o => src2,
              dst_o => dst, old_dst_o => old_dst, alloc_ready_o => alloc_ready, ready_o => ready,
              completion_i => completion, commit_i => commit, commit_entry_i => commit_entry,
              serial_rs1_i => x5_c, serial_rs2_i => x0_c, serial_rd_i => x5_c,
              serial_src1_o => serial_src, serial_src2_o => open, serial_dst_o => open);

  stimulus: process
    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;
    variable previous : phys_tag_t := tag_f(5);
  begin
    tick;
    rstn <= '1';
    tick;
    assert src1 = tag_f(5) and serial_src = tag_f(5) and src2 = tag_f(0) and ready(0) = '1'
      report "bad reset mapping" severity failure;

    -- Repeated rd=rs1 writes keep all previous versions live until commit.
    for i in 32 to prf_depth_c - 1 loop
      assert alloc_ready = '1' and dst = tag_f(i) and src1 = previous and old_dst = previous
        report "bad source mapping or duplicate allocation" severity failure;
      alloc <= '1';
      tick;
      alloc <= '0';
      assert src1 = tag_f(i) and ready(i) = '0' and serial_src = tag_f(5)
        report "speculative mapping escaped or allocated tag is ready" severity failure;
      previous := tag_f(i);
    end loop;
    assert alloc_ready = '0' report "tag exhaustion did not backpressure" severity failure;
    tick;
    assert alloc_ready = '0' and src1 = previous severity failure;

    rd <= x0_c;
    wait for 1 ns;
    assert alloc_ready = '1' and dst = tag_f(0) and old_dst = tag_f(0)
      report "x0 was blocked by physical tag exhaustion" severity failure;
    alloc <= '1';
    tick;
    alloc <= '0';
    rd <= x5_c;
    wait for 1 ns;
    assert alloc_ready = '0' and src2 = tag_f(0) and ready(0) = '1' severity failure;

    completion <= (valid => '1', id => 0, dst => tag_f(32), value => x"00000017",
                   fault => '0', cause => (others => '0'), tval => (others => '0'));
    tick;
    completion <= rob_completion_zero_c;
    assert ready(32) = '1' and alloc_ready = '0' and serial_src = tag_f(5)
      report "writeback incorrectly freed a tag or committed a mapping" severity failure;
    commit_entry <= (pc => (others => '0'), ir => (others => '0'), rd => x5_c,
                     dst => tag_f(32), old_dst => tag_f(5));
    commit <= '1';
    tick;
    commit <= '0';
    assert serial_src = tag_f(32) and src1 = previous and alloc_ready = '1' and dst = tag_f(5)
      and ready(5) = '0' report "commit failed to reclaim exactly the old committed tag" severity failure;
    alloc <= '1';
    tick;
    alloc <= '0';
    assert src1 = tag_f(5) and alloc_ready = '0' severity failure;

    flush <= '1';
    tick;
    flush <= '0';
    wait for 1 ns;
    assert src1 = tag_f(32) and old_dst = tag_f(32) and serial_src = tag_f(32)
      and ready(32) = '1' report "flush did not restore the committed map" severity failure;
    for i in 32 to prf_depth_c - 1 loop
      if i = 32 then
        assert dst = tag_f(5) and alloc_ready = '1' and ready(5) = '0' severity failure;
      else
        assert dst = tag_f(i) and alloc_ready = '1' and ready(i) = '0'
          report "flush lost a tag or reclaimed a committed tag" severity failure;
      end if;
      alloc <= '1';
      tick;
      alloc <= '0';
    end loop;
    assert alloc_ready = '0' and serial_src = tag_f(32) severity failure;
    report "RENAME PASS";
    std.env.finish;
    wait;
  end process;
end architecture;
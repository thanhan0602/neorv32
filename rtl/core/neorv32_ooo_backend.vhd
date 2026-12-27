-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_package.all;
use neorv32.neorv32_ooo_types_pkg.all;

entity neorv32_ooo_backend is
  generic (BOOT_ADDR : ooo_word_t := (others => '0'));
  port (
    clk_i, rstn_i : in std_ulogic;
    fetch_i : in if_bus_t;
    fetch_ready_o : out std_ulogic;
    serial_i : in ctrl_bus_t;
    serial_ready_i : in std_ulogic; -- FSM can actually accept, with no pending trap
    serial_only_i : in std_ulogic := '0'; -- debug execution and single-step stay in the FSM
    drained_o : out std_ulogic; -- no uncommitted instruction or active load/PRF stage
    redirect_pc_i : in ooo_word_t;
    serial_fetch_o : out if_bus_t;
    serial_pc_o : out ooo_word_t;
    serial_wdata_i : in ooo_word_t;
    rs1_o, rs2_o : out ooo_word_t;
    lsu_ctrl_o : out ctrl_bus_t;
    lsu_addr_o : out ooo_word_t;
    serial_addr_i : in ooo_word_t;
    lsu_wait_i : in std_ulogic;
    lsu_err_i : in std_ulogic_vector(3 downto 0);
    lsu_data_i : in ooo_word_t;
    lsu_owned_o : out std_ulogic;
    early_alu_o : out std_ulogic; -- younger ALU completes while the head load awaits a response
    commit_o, trap_o : out std_ulogic;
    head_o : out rob_alloc_t;
    result_o : out rob_completion_t
  );
end entity;

architecture rtl of neorv32_ooo_backend is
  constant zero_tag_c : phys_tag_t := (others => '0');
  type load_state_t is (idle, request, wait_response, capture, buffered);
  signal load_state : load_state_t;
  signal fetch_pc, operand1, operand2, issue_pc, issue_ir, read_pc, read_ir, load_addr : ooo_word_t;
  signal alloc_entry : rob_alloc_t;
  signal cdb, alu_result, load_result : rob_completion_t;
  signal tags_ready : std_ulogic_vector(prf_depth_c - 1 downto 0);
  signal alloc_id, head_id, issue_id, read_id : rob_id_t;
  signal src1, src2, dst, old_dst, serial_src1, serial_src2, serial_dst : phys_tag_t;
  signal issue_src1, issue_src2, issue_dst, read_dst, prf_addr1, prf_addr2, prf_dst : phys_tag_t;
  signal alloc_rs2 : arch_reg_t;
  signal prf_value : ooo_word_t;
  signal accept, flush, eligible, is_load, rob_ready, rs_ready, rename_ready, rob_empty : std_ulogic;
  signal serial_accept, issue_valid, issue_load, issue_enable, issue_fire, load_ready : std_ulogic;
  signal read_valid, read_load, prf_write, cdb_load : std_ulogic;

  function alu_supported_f(ir : ooo_word_t) return boolean is
    alias op : std_ulogic_vector(6 downto 0) is ir(6 downto 0);
    alias f3 : std_ulogic_vector(2 downto 0) is ir(14 downto 12);
    alias f7 : std_ulogic_vector(6 downto 0) is ir(31 downto 25);
  begin
    case op is
      when opcode_alu_c =>
        return f7 = "0000000" or (f7 = "0100000" and (f3 = funct3_sadd_c or f3 = funct3_sr_c));
      when opcode_alui_c =>
        case f3 is
          when funct3_sll_c => return f7 = "0000000";
          when funct3_sr_c  => return f7 = "0000000" or f7 = "0100000";
          when others       => return true;
        end case;
      when others => return false;
    end case;
  end function;

  function alu_f(ir, a, rs2 : ooo_word_t) return ooo_word_t is
    variable b : ooo_word_t := rs2;
    variable amount : natural range 0 to 31;
  begin
    if ir(6 downto 0) = opcode_alui_c then
      b := std_ulogic_vector(resize(signed(ir(31 downto 20)), 32));
    end if;
    case ir(14 downto 12) is
      when funct3_sadd_c =>
        if ir(6 downto 0) = opcode_alu_c and ir(30) = '1' then
          return std_ulogic_vector(unsigned(a) - unsigned(b));
        else
          return std_ulogic_vector(unsigned(a) + unsigned(b));
        end if;
      when funct3_slt_c  => return (0 => bool_to_ulogic_f(signed(a) < signed(b)), others => '0');
      when funct3_sltu_c => return (0 => bool_to_ulogic_f(unsigned(a) < unsigned(b)), others => '0');
      when funct3_xor_c  => return a xor b;
      when funct3_or_c   => return a or b;
      when funct3_and_c  => return a and b;
      when funct3_sll_c | funct3_sr_c =>
        amount := to_integer(unsigned(b(4 downto 0)));
        if ir(14 downto 12) = funct3_sll_c then
          return std_ulogic_vector(shift_left(unsigned(a), amount));
        elsif ir(30) = '1' then
          return std_ulogic_vector(shift_right(signed(a), amount));
        else
          return std_ulogic_vector(shift_right(unsigned(a), amount));
        end if;
      when others => return (others => '0');
    end case;
  end function;
begin
  flush <= trap_o;
  is_load <= '1' when fetch_i.i32(6 downto 0) = opcode_load_c and fetch_i.i32(14 downto 12) = "010" else '0';
  eligible <= '1' when fetch_i.fault = '0' and fetch_i.compr = '0' and
    serial_only_i = '0' and (is_load = '1' or alu_supported_f(fetch_i.i32)) else '0';
  accept <= fetch_i.valid and eligible and serial_ready_i and not serial_i.if_reset and
    rob_ready and rs_ready and rename_ready;
  serial_accept <= fetch_i.valid and not eligible and rob_empty and serial_ready_i and not serial_i.if_reset;
  fetch_ready_o <= accept or serial_accept;
  serial_fetch_o <= (valid => serial_accept, i32 => fetch_i.i32, i16 => fetch_i.i16,
                     compr => fetch_i.compr, fault => fetch_i.fault);
  serial_pc_o <= fetch_pc;
  drained_o <= '1' when rob_empty = '1' and read_valid = '0' and load_state = idle else '0';

  fetch_position: process(clk_i, rstn_i)
  begin
    if rstn_i = '0' then
      fetch_pc <= BOOT_ADDR(31 downto 2) & "00";
    elsif rising_edge(clk_i) then
      if serial_i.if_reset = '1' then
        fetch_pc <= redirect_pc_i;
      elsif accept = '1' or serial_accept = '1' then
        fetch_pc <= std_ulogic_vector(unsigned(fetch_pc) + 4);
      end if;
    end if;
  end process;

  alloc_rs2 <= fetch_i.i32(24 downto 20) when fetch_i.i32(6 downto 0) = opcode_alu_c else (others => '0');
  alloc_entry <= (pc => fetch_pc, ir => fetch_i.i32, rd => fetch_i.i32(11 downto 7), dst => dst, old_dst => old_dst);

  rob_inst: entity neorv32.neorv32_ooo_rob
    port map (clk_i => clk_i, rstn_i => rstn_i, flush_i => flush,
      alloc_valid_i => accept, alloc_i => alloc_entry, alloc_ready_o => rob_ready, alloc_id_o => alloc_id,
      completion_i => cdb, empty_o => rob_empty, head_id_o => head_id, head_o => head_o,
      head_result_o => result_o, commit_valid_o => commit_o, commit_ready_i => '1', trap_valid_o => trap_o);

  rename_inst: entity neorv32.neorv32_ooo_rename
    port map (clk_i => clk_i, rstn_i => rstn_i, flush_i => flush, alloc_i => accept,
      rs1_i => fetch_i.i32(19 downto 15), rs2_i => alloc_rs2, rd_i => fetch_i.i32(11 downto 7),
      src1_o => src1, src2_o => src2, dst_o => dst, old_dst_o => old_dst,
      alloc_ready_o => rename_ready, ready_o => tags_ready, completion_i => cdb,
      commit_i => commit_o, commit_entry_i => head_o,
      serial_rs1_i => serial_i.rf_rs1, serial_rs2_i => serial_i.rf_rs2, serial_rd_i => serial_i.rf_rd,
      serial_src1_o => serial_src1, serial_src2_o => serial_src2, serial_dst_o => serial_dst);

  load_ready <= '1' when load_state = idle and not (read_valid = '1' and read_load = '1') else '0';
  issue_enable <= rstn_i and not flush;
  issue_fire <= issue_valid and issue_enable;
  rs_inst: entity neorv32.neorv32_ooo_rs
    port map (clk_i => clk_i, rstn_i => rstn_i, flush_i => flush, alloc_i => accept,
      alloc_ready_o => rs_ready, alloc_id_i => alloc_id, alloc_pc_i => fetch_pc, alloc_ir_i => fetch_i.i32,
      alloc_src1_i => src1, alloc_src2_i => src2, alloc_dst_i => dst, alloc_load_i => is_load,
      tags_ready_i => tags_ready, completion_i => cdb, head_id_i => head_id, load_ready_i => load_ready,
      issue_ready_i => issue_enable, issue_valid_o => issue_valid, issue_load_o => issue_load,
      issue_id_o => issue_id, issue_pc_o => issue_pc, issue_ir_o => issue_ir,
      issue_src1_o => issue_src1, issue_src2_o => issue_src2, issue_dst_o => issue_dst);

  prf_addr1 <= issue_src1 when issue_fire = '1' else serial_src1;
  prf_addr2 <= issue_src2 when issue_fire = '1' else serial_src2;
  prf_write <= (cdb.valid and not cdb.fault) or (serial_i.rf_wb_en and rob_empty and not flush);
  prf_dst <= cdb.dst when cdb.valid = '1' else serial_dst;
  prf_value <= cdb.value when cdb.valid = '1' else serial_wdata_i;
  prf_inst: entity neorv32.neorv32_ooo_prf
    port map (clk_i => clk_i, read1_i => prf_addr1, read2_i => prf_addr2, data1_o => operand1,
      data2_o => operand2, write_i => prf_write, dst_i => prf_dst, value_i => prf_value);
  rs1_o <= operand1;
  rs2_o <= operand2;

  issue_pipe: process(clk_i, rstn_i)
  begin
    if rstn_i = '0' then
      read_valid <= '0';
      read_load <= '0';
      read_id <= 0;
      read_dst <= zero_tag_c;
      read_ir <= (others => '0');
      read_pc <= (others => '0');
    elsif rising_edge(clk_i) then
      read_valid <= issue_fire;
      if issue_fire = '1' then
        read_load <= issue_load;
        read_id <= issue_id;
        read_dst <= issue_dst;
        read_ir <= issue_ir;
        read_pc <= issue_pc;
      end if;
    end if;
  end process;

  alu_result <= (valid => read_valid and not read_load, id => read_id, dst => read_dst,
    value => alu_f(read_ir, operand1, operand2), fault => '0', cause => (others => '0'), tval => (others => '0'))
    when read_valid = '1' and read_load = '0' else rob_completion_zero_c;
  -- ALU can finish each cycle. A bounded ROB means it cannot starve the head load:
  -- once the window fills, there are only finitely many younger ALUs left to issue.
  cdb_load <= '1' when flush = '0' and alu_result.valid = '0' and load_state = buffered else '0';
  cdb <= rob_completion_zero_c when flush = '1' else load_result when cdb_load = '1' else alu_result;

  -- Only count completed ALUs strictly before the older LW's bus response.
  -- The LSU only issues a load at the ROB head.
  early_alu_o <= '1' when load_state = wait_response and lsu_wait_i = '1' and
    lsu_err_i(1 downto 0) = "00" and cdb.valid = '1' and alu_result.valid = '1' and
    cdb.id /= head_id else '0';

  load_addr <= std_ulogic_vector(unsigned(operand1) + unsigned(resize(signed(read_ir(31 downto 20)), 32)));
  lsu_owned_o <= '1' when (read_valid = '1' and read_load = '1') or load_state /= idle else '0';
  lsu_addr_o <= load_addr when lsu_owned_o = '1' else serial_addr_i;

  load_control: process(all)
    variable c : ctrl_bus_t;
  begin
    c := serial_i;
    if lsu_owned_o = '1' then
      c.lsu_mo_en := read_valid and read_load and not flush;
      c.lsu_req := bool_to_ulogic_f(load_state = request);
      c.lsu_mi_en := bool_to_ulogic_f(load_state = request or load_state = wait_response);
      c.lsu_rd := '1';
      c.lsu_wr := '0';
      c.ir_funct3 := "010";
      c.ir_opcode := opcode_load_c;
    end if;
    lsu_ctrl_o <= c;
  end process;

  load_pipe: process(clk_i, rstn_i)
  begin
    if rstn_i = '0' then
      load_state <= idle;
      load_result <= rob_completion_zero_c;
    elsif rising_edge(clk_i) then
      if flush = '1' then
        -- A trap can only be raised after the head load response reached the ROB.
        assert load_state = idle report "Tomasulo flush with LSU still active" severity failure;
        load_state <= idle;
        load_result <= rob_completion_zero_c;
      else
        case load_state is
          when idle =>
            if read_valid = '1' and read_load = '1' then
              load_result <= (valid => '0', id => read_id, dst => read_dst, value => (others => '0'),
                fault => '0', cause => (others => '0'), tval => load_addr);
              load_state <= request;
            end if;
          when request | wait_response =>
            if lsu_err_i(0) = '1' or lsu_err_i(1) = '1' then
              load_result.fault <= '1';
              if lsu_err_i(0) = '1' then
                load_result.cause <= "00100";
              else
                load_result.cause <= "00101";
              end if;
              load_result.valid <= '1';
              load_state <= buffered;
            elsif lsu_wait_i = '0' then
              load_state <= capture;
            else
              load_state <= wait_response;
            end if;
          when capture =>
            load_result.value <= lsu_data_i;
            load_result.valid <= '1';
            load_state <= buffered;
          when buffered =>
            if cdb_load = '1' then
              load_state <= idle;
              load_result <= rob_completion_zero_c;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
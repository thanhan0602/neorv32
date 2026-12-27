-- Experimental three-instruction window: a stalled LW and up to two younger RV32I register/immediate ALU instructions.
-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library neorv32;
use neorv32.neorv32_package.all;

entity neorv32_cpu_ooo is
  port (
    clk_i, rstn_i : in std_ulogic;
    ctrl_i        : in ctrl_bus_t; -- backend controls, including architectural dispatch
    lsu_wait_i    : in std_ulogic;
    fetch_i       : in if_bus_t;
    fetch_ready_o : out std_ulogic;
    dispatch_o    : out if_bus_t;
    rs1_addr_o, rs2_addr_o : out std_ulogic_vector(4 downto 0);
    rs1_i, rs2_i : in std_ulogic_vector(31 downto 0);
    early_alu_o  : out std_ulogic; -- dispatched ALU instruction already has a result
    result_o     : out std_ulogic_vector(31 downto 0)
  );
end entity;

architecture rtl of neorv32_cpu_ooo is
  subtype reg_t is std_ulogic_vector(4 downto 0);
  subtype word_t is std_ulogic_vector(31 downto 0);
  type entry_t is record
    valid, done : std_ulogic;
    ir, result  : word_t;
  end record;
  constant empty_c : entry_t := ('0', '0', (others => '0'), (others => '0'));
  type queue_t is array (0 to 1) of entry_t;
  signal q : queue_t;
  signal collect, issue, flush : std_ulogic;
  signal read_pending, read_slot : std_ulogic;
  signal window_result : word_t;

  signal read_ir : word_t;

  -- Accept exactly the RV32I OP and OP-IMM encodings. Other funct7 values
  -- can select an extension operation or a reserved instruction.
  function supported(ir : word_t) return boolean is
    variable f3 : std_ulogic_vector(2 downto 0);
    variable f7 : std_ulogic_vector(6 downto 0);
  begin
    f3 := ir(14 downto 12);
    f7 := ir(31 downto 25);
    case ir(6 downto 0) is
      when opcode_alu_c =>
        return (f7 = "0000000") or ((f7 = "0100000") and ((f3 = funct3_sadd_c) or (f3 = funct3_sr_c)));
      when opcode_alui_c =>
        case f3 is
          when funct3_sll_c => return f7 = "0000000";
          when funct3_sr_c  => return (f7 = "0000000") or (f7 = "0100000");
          when others       => return true; -- all twelve bits belong to the immediate
        end case;
      when others => return false;
    end case;
  end function;

  function depends_on(ir : word_t; rd : reg_t) return boolean is
  begin
    return (rd /= "00000") and ((ir(19 downto 15) = rd) or
           ((ir(6 downto 0) = opcode_alu_c) and (ir(24 downto 20) = rd)));
  end function;
begin
  flush <= ctrl_i.if_reset or ctrl_i.if_predict or ctrl_i.cpu_trap or ctrl_i.cpu_sync_exc;
  -- Stop at any other instruction (including a compressed or faulting instruction).
  collect <= '1' when (ctrl_i.lsu_mi_en = '1') and (lsu_wait_i = '1') and
    (ctrl_i.ir_opcode = opcode_load_c) and (ctrl_i.ir_funct3 = "010") and
    (ctrl_i.cpu_debug = '0') and (flush = '0') and (q(1).valid = '0') and
    (fetch_i.valid = '1') and (fetch_i.fault = '0') and (fetch_i.compr = '0') and
    supported(fetch_i.i32) else '0';
  -- Every older writer is known: the load and, for slot 1, the instruction in slot 0.
  issue <= '1' when (collect = '1') and not depends_on(fetch_i.i32, ctrl_i.rf_rd) and
    ((q(0).valid = '0') or not depends_on(fetch_i.i32, q(0).ir(11 downto 7))) else '0';

  -- Borrow the normal synchronous RF read ports only after the LSU latched its request.
  rs1_addr_o <= fetch_i.i32(19 downto 15) when (issue = '1') else ctrl_i.rf_rs1;
  rs2_addr_o <= fetch_i.i32(24 downto 20) when (issue = '1') else ctrl_i.rf_rs2;
  -- RF reads are synchronous. Select the entry paired with these operands
  -- even when the next instruction is being accepted in the same cycle.
  read_ir <= q(0).ir when (read_slot = '0') else q(1).ir;
  execute: process(read_ir, rs1_i, rs2_i)
    variable b, data : word_t;
    variable fill : std_ulogic;
    variable shifted : signed(32 downto 0);
  begin
    b := rs2_i;
    if read_ir(6 downto 0) = opcode_alui_c then
      b := std_ulogic_vector(resize(signed(read_ir(31 downto 20)), 32));
    end if;
    case read_ir(14 downto 12) is
      when funct3_sadd_c =>
        if (read_ir(6 downto 0) = opcode_alu_c) and (read_ir(30) = '1') then
          window_result <= std_ulogic_vector(unsigned(rs1_i) - unsigned(b));
        else
          window_result <= std_ulogic_vector(unsigned(rs1_i) + unsigned(b));
        end if;
      when funct3_slt_c  => window_result <= (0 => bool_to_ulogic_f(signed(rs1_i) < signed(b)), others => '0');
      when funct3_sltu_c => window_result <= (0 => bool_to_ulogic_f(unsigned(rs1_i) < unsigned(b)), others => '0');
      when funct3_xor_c  => window_result <= rs1_i xor b;
      when funct3_or_c   => window_result <= rs1_i or b;
      when funct3_and_c  => window_result <= rs1_i and b;
      when funct3_sll_c | funct3_sr_c =>
        -- Use one right shifter for both directions.
        data := rs1_i;
        fill := read_ir(30) and rs1_i(31);
        if read_ir(14 downto 12) = funct3_sll_c then
          data := bit_rev_f(data);
        end if;
        shifted := shift_right(signed(fill & data), to_integer(unsigned(b(4 downto 0))));
        data := std_ulogic_vector(shifted(31 downto 0));
        if read_ir(14 downto 12) = funct3_sll_c then
          data := bit_rev_f(data);
        end if;
        window_result <= data;
      when others => window_result <= (others => '0');
    end case;
  end process;

  fetch_ready_o <= collect or (ctrl_i.if_ready and not q(0).valid);
  dispatch_o <= (valid => '1', i32 => q(0).ir, i16 => q(0).ir(15 downto 0), compr => '0', fault => '0')
                when (q(0).valid = '1') else fetch_i;

  window: process(clk_i, rstn_i)
  begin
    if (rstn_i = '0') then
      q <= (others => empty_c);
      read_pending <= '0';
      read_slot <= '0';
      early_alu_o <= '0';
      result_o <= (others => '0');
    elsif rising_edge(clk_i) then
      if (flush = '1') then
        q <= (others => empty_c);
        read_pending <= '0';
        early_alu_o <= '0';
      else
        read_pending <= issue;
        if (collect = '1') then
          read_slot <= q(0).valid;
          if (q(0).valid = '0') then
            q(0) <= ('1', '0', fetch_i.i32, (others => '0'));
          else
            q(1) <= ('1', '0', fetch_i.i32, (others => '0'));
          end if;
        end if;
        if (read_pending = '1') then -- RF operands belong to the previous issue
          if (read_slot = '0') then
            q(0).done <= '1';
            q(0).result <= window_result;
          else
            q(1).done <= '1';
            q(1).result <= window_result;
          end if;
        end if;
        if (ctrl_i.if_ready = '1') then -- architectural dispatch, strictly oldest first
          early_alu_o <= q(0).valid and q(0).done;
          result_o <= q(0).result;
          q(0) <= q(1);
          q(1) <= empty_c;
        end if;
      end if;
    end if;
  end process;
end architecture;

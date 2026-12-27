-- SPDX-License-Identifier: BSD-3-Clause
library ieee;
use ieee.std_logic_1164.all;
library neorv32;
use neorv32.neorv32_package.all;

entity tunnel_dtm_bridge is
  port (
    clk, rstn, tck, tms, tdi, trst, real_dm : in std_logic;
    tdo : out std_logic
  );
end entity;

architecture test of tunnel_dtm_bridge is
  signal req : dmi_req_t;
  signal rsp : dmi_rsp_t;
  signal mock_rsp, rtl_rsp : dmi_rsp_t;
  signal rtl_req : dmi_req_t;
  signal halt_req : std_ulogic_vector(0 downto 0);
  signal ndmrstn : std_ulogic;
begin
  dtm: entity neorv32.neorv32_debug_dtm
    generic map (IDCODE_VERSION => x"1", IDCODE_PARTID => x"1234", IDCODE_MANID => "00000000001")
    port map (clk_i => clk, rstn_i => rstn, jtag_tck_i => tck, jtag_tms_i => tms,
              jtag_tdi_i => tdi, jtag_tdo_o => tdo, jtag_trst_i => trst, dmi_req_o => req,
              dmi_rsp_i => rsp);

  -- Match the EBAZ single-hart configuration. This transport-only test
  -- leaves the hart bus idle and does not model executing the park loop.
  rsp <= rtl_rsp when real_dm = '1' else mock_rsp;
  rtl_req <= req when real_dm = '1' else dmi_req_terminate_c;
  dm: entity neorv32.neorv32_debug_dm
    generic map (NUM_HARTS => 1, AUTHENTICATOR => false)
    port map (clk_i => clk, rstn_i => rstn, dmi_req_i => rtl_req, dmi_rsp_o => rtl_rsp,
              bus_req_i => req_terminate_c, bus_rsp_o => open,
              ndmrstn_o => ndmrstn, halt_req_o => halt_req);

  no_hart_side_effects: process(clk)
  begin
    if rising_edge(clk) and rstn = '1' and real_dm = '1' then
      assert halt_req = "0" and ndmrstn = '1'
        report "Transport-only test unexpectedly requested a hart halt or reset" severity failure;
    end if;
  end process;

  -- Check the request at the DTM boundary, independently of captured TDO.
  mock_dm: process(clk)
    variable transactions : natural range 0 to 17 := 0;
    variable active : boolean := false;
  begin
    if rising_edge(clk) then
      mock_rsp.ack <= '0';
      mock_rsp.data <= (others => '0');
      if rstn = '0' then
        transactions := 0;
        active := false;
      elsif real_dm = '0' and req.op /= dmi_op_nop_c then
        mock_rsp.ack <= '1';
        case transactions is
          when 0 =>
            assert req.op = dmi_op_rd_c and req.addr = "0010110" and req.data = x"00000000"
              report "Wrong initial ABSTRACTCS request" severity failure;
            mock_rsp.data <= x"02000801";
          when 1 =>
            assert req.op = dmi_op_wr_c and req.addr = "0100000" and req.data = x"7b1022f3"
              report "Wrong PROGBUF0 request" severity failure;
          when 2 =>
            assert req.op = dmi_op_wr_c and req.addr = "0100001" and req.data = x"00000013"
              report "Wrong PROGBUF1 request" severity failure;
          when 3 =>
            assert req.op = dmi_op_rd_c and req.addr = "0010110" and req.data = x"00000000"
              report "Wrong final ABSTRACTCS request" severity failure;
            mock_rsp.data <= x"02000801";
          when 4 | 6 | 16 =>
            assert req.op = dmi_op_rd_c and req.addr = "0010000" and req.data = x"00000000"
              report "Wrong DMCONTROL read" severity failure;
            if active then
              mock_rsp.data <= x"00000001";
            end if;
          when 5 | 15 =>
            assert req.op = dmi_op_wr_c and req.addr = "0010000"
              report "Wrong DMCONTROL write" severity failure;
            if transactions = 5 then
              assert not active and req.data = x"00000001" report "Wrong DM activation" severity failure;
              active := true;
            else
              assert active and req.data = x"00000000" report "Wrong DM deactivation" severity failure;
              active := false;
            end if;
          when 7 | 9 | 11 | 13 =>
            assert active and req.op = dmi_op_rd_c and req.addr = "0010110" and req.data = x"00000000"
              report "Wrong active ABSTRACTCS read" severity failure;
            mock_rsp.data <= x"02000801";
          when 8 | 10 | 12 | 14 =>
            assert active and req.op = dmi_op_rd_c and req.addr = "0010001" and req.data = x"00000000"
              report "Wrong running DMSTATUS read" severity failure;
            mock_rsp.data <= x"004c0c83";
          when others =>
            assert false report "Unexpected extra DMI request" severity failure;
        end case;
        if transactions < 17 then
          transactions := transactions + 1;
        end if;
      end if;
    end if;
  end process;
end architecture;

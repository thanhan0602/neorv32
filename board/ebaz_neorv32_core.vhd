library ieee;
use ieee.std_logic_1164.all;

library neorv32;
use neorv32.neorv32_package.all;

entity ebaz_neorv32_core is
  generic (
    CPU_BTFNT_EN : boolean := false;
    CPU_OOO_EN   : boolean := false;
    CPU_TOMASULO_EN : boolean := false;
    CPU_CLOCK_HZ    : positive := 100000000
  );
  port (
    clk         : in  std_ulogic;
    reset_n     : in  std_ulogic;
    jtag_tck    : in  std_ulogic;
    jtag_tms    : in  std_ulogic;
    jtag_tdi    : in  std_ulogic;
    jtag_tdo    : out std_ulogic;
    uart0_txd   : out std_ulogic;
    uart0_rxd   : in  std_ulogic;
    lcd_sclk    : out std_ulogic;
    lcd_mosi    : out std_ulogic;
    lcd_cs_n    : out std_ulogic;
    lcd_dc      : out std_ulogic;
    lcd_reset_n : out std_ulogic;
    buttons     : in  std_ulogic_vector(2 downto 0);
    jtag_trst   : in  std_ulogic := '0' -- active-high reset of the debug transport only
  );
end entity;

architecture rtl of ebaz_neorv32_core is
  signal gpio_out : std_ulogic_vector(31 downto 0);
begin
  lcd_cs_n    <= gpio_out(0);
  lcd_dc      <= gpio_out(1);
  lcd_reset_n <= gpio_out(2);

  cpu: neorv32_top
    generic map (
      CLOCK_FREQUENCY     => CPU_CLOCK_HZ,
      BOOT_MODE_SELECT    => 2,
      OCD_EN              => true,
      OCD_NUM_HW_TRIGGERS => sel_natural_f(CPU_TOMASULO_EN, 0, 2),
      RISCV_ISA_C         => not CPU_TOMASULO_EN,
      RISCV_ISA_M         => not CPU_TOMASULO_EN,
      CPU_BTFNT_EN        => CPU_BTFNT_EN,
      CPU_OOO_EN          => CPU_OOO_EN,
      CPU_TOMASULO_EN     => CPU_TOMASULO_EN,
      CPU_SHIFT4_EN       => work.ebaz_alu_config.shift4_en,
      CPU_FAST_MUL_EN     => work.ebaz_alu_config.fast_mul_en,
      CPU_FAST_MUL_REGS   => 3,
      RISCV_ISA_Zicntr    => true,
      RISCV_ISA_Zihpm     => CPU_TOMASULO_EN,
      HPM_NUM_CNTS       => sel_natural_f(CPU_TOMASULO_EN, 1, 0),
      HPM_CNT_WIDTH      => 32,
      ICACHE_EN           => true,
      ICACHE_NUM_BLOCKS   => 16,
      DCACHE_EN           => true,
      DCACHE_NUM_BLOCKS   => 8,
      CACHE_BLOCK_SIZE    => 64,
      CACHE_BURSTS_EN     => false,
      IMEM_EN            => true,
      IMEM_SIZE          => 131072,
      DMEM_EN            => true,
      DMEM_SIZE          => 32768,
      IO_GPIO_NUM        => 6,
      IO_UART0_EN        => true,
      IO_UART0_RX_FIFO   => 16,
      IO_UART0_TX_FIFO   => 16,
      IO_DMA_EN          => true,
      IO_SPI_EN          => true,
      IO_SPI_FIFO        => 16,
      IO_CLINT_EN        => true
    )
    port map (
      clk_i       => clk,
      rstn_i      => reset_n,
      jtag_tck_i  => jtag_tck,
      jtag_tms_i  => jtag_tms,
      jtag_trst_i => jtag_trst,
      jtag_tdi_i  => jtag_tdi,
      jtag_tdo_o  => jtag_tdo,
      uart0_txd_o => uart0_txd,
      uart0_rxd_i => uart0_rxd,
      gpio_o      => gpio_out,
      gpio_i      => (31 downto 6 => '0') & buttons & "000",
      spi_clk_o   => lcd_sclk,
      spi_dat_o   => lcd_mosi,
      spi_dat_i   => '0'
    );
end architecture;

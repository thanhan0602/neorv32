MARCH=rv32imc_zicsr_zifencei
MABI=ilp32
RISCV_PREFIX=riscv64-unknown-elf-
EFFORT=-Os
USER_FLAGS += --specs=/usr/lib/picolibc/riscv64-unknown-elf/picolibc.specs
USER_FLAGS += -Wl,--defsym,__neorv32_rom_size=16k -Wl,--defsym,__neorv32_ram_size=8k
NEORV32_HOME ?= ../../..
include $(NEORV32_HOME)/sw/common/common.mk

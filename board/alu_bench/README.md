# EBAZ4205 shift and multiply comparison

The serial shifter can retire four bits per step, then one bit for each remaining position. Enable it with `CPU_SHIFT4_EN` and leave `CPU_FAST_SHIFT_EN` false. The EBAZ profile selects this shifter and the existing three-stage DSP multiplier in `board/ebaz_alu_config.vhd` and `board/ebaz_neorv32_core.vhd`.

From the NEORV32 root, run the following commands with GHDL and the RISC-V toolchain on PATH.

    board/alu_bench/test.sh
    make -C sw/example/alu_bench image
    python3 board/alu_bench/stage.py <new-build-root>

Run `vivado -mode batch -source build.tcl` from each staged directory, one at a time. The three directories share the same compiled IMEM image. The `base` profile uses both serial units. The `shift4` profile changes the shifter only. The `dsp` profile also enables the three-stage multiplier.

Load each generated `alu.bit` with Vivado and collect three complete UART frames. For example, from the NEORV32 root on Windows with the board connected over JTAG and UART, replace the paths below with your build location.

    vivado -mode batch -source board/alu_bench/program.tcl -tclargs <build-root>/base/alu.bit
    powershell -NoProfile -ExecutionPolicy Bypass -File board/alu_bench/capture.ps1 -Port COM10 > <build-root>/base/uart.txt

Use the same commands for the other two profiles. With captures saved as plain ASCII or UTF-8, run `python3 board/alu_bench/summarize.py <build-root>`. Volatile PL programming assumes the board already supplies its PS fabric clock and reset.

Each row measures the complete 512-iteration loop, including its branches. Each shift iteration runs SLL, SRA and SRL with the same shift count. Each multiply iteration runs MUL and MULH. UART printing takes place after both counter reads. The summary requires matching instruction counts and checksums across the profiles and uses the median cycle count.

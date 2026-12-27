# NEORV32 RV32 bằng Verilog

Thư mục này dùng luồng chính thức của NEORV32 để chuyển một cấu hình
`neorv32_top` từ VHDL sang Verilog tổng hợp được. CPU NEORV32 là lõi RISC-V
RV32. File `neorv32_cpu_top.v` là điểm tích hợp Verilog cho thiết kế FPGA,
với clock, reset và UART0.

## Cấu hình hiện tại

`neorv32_verilog_wrapper.vhd` đang dùng một cấu hình mẫu khá đầy đủ, gồm RV32
và nhiều extension, bộ nhớ nội, cache, UART cùng các ngoại vi khác. Tham số cấu
hình nằm trong file VHDL này, không phải trong module Verilog đã sinh ra.

Nếu mục tiêu là bản nhỏ để bắt đầu, nên giữ các phần sau bật:

- `RISCV_ISA_C => true`
- `RISCV_ISA_M => true`
- `IMEM_EN => true`
- `DMEM_EN => true`
- `IO_UART0_EN => true`

Các extension hoặc peripheral không dùng có thể tắt trong
`neorv32_verilog_wrapper.vhd` trước khi chuyển đổi.

## Chu trình build

Cần cài GHDL và một simulator Verilog như Icarus Verilog hoặc Verilator.

```sh
cd neorv32/rtl/verilog
make clean
make convert
make sim SIMULATOR=iverilog
```

Lệnh `make convert` tạo `neorv32_verilog_wrapper.v`. Sau đó module
`neorv32_cpu_top` có thể được chọn làm top-level trong Vivado hoặc tool FPGA
khác. Khi thêm file vào project, dùng các file sau:

```text
neorv32_cpu_top.v
neorv32_verilog_wrapper.v
```

Nếu dùng bộ nhớ thay thế bằng Verilog, có thể truyền thêm file module và loại
file VHDL tương ứng:

```sh
make clean convert \
  VHDL_EXCLUDE=neorv32_dmem.vhd \
  VERILOG_SRC=modules/neorv32_dmem.v
```

## Giao tiếp top-level

| Tín hiệu | Hướng | Mô tả |
|---|---|---|
| `clk_i` | vào | Clock hệ thống, phải khớp `CLOCK_FREQUENCY` |
| `rstn_i` | vào | Reset ngoài, active-low |
| `uart0_rxd_i` | vào | Dữ liệu UART0 nhận |
| `uart0_txd_o` | ra | Dữ liệu UART0 truyền |

Với cấu hình mẫu, bootloader NEORV32 phát chuỗi khởi động qua UART0. Đây là
cách nhanh nhất để kiểm tra CPU đã chạy trên mô phỏng hoặc trên FPGA.

## Lưu ý về clock và reset

Giá trị `CLOCK_FREQUENCY` trong wrapper phải bằng clock thực tế của board.
Reset ngoài được đồng bộ thêm hai chu kỳ trong `neorv32_cpu_top.v`. UART0 dùng
giá trị clock đó để tính baud rate.


# Roadmap NEORV32: Tomasulo + ROB + đổi tên thanh ghi

**Trạng thái:** backend Tomasulo MVP đã được tích hợp vào RTL và chạy qua bộ hồi quy GHDL. Các đường dẫn trong nội dung tính từ thư mục `neorv32/`.

## Bật và kiểm thử

- Đặt generic `CPU_TOMASULO_EN => true` và giữ `CPU_OOO_EN => false`. Cả hai mặc định tắt. Cấu hình hiện tại dùng RV32I 32-bit với Zicsr; không bật C, E, M hoặc dự đoán nhánh BTFNT. Đã nối đường IRQ và debug ngoài `Sdext`; trigger phần cứng `Sdtrig` vẫn chưa hỗ trợ trong chế độ Tomasulo.
- Chạy `bash sim/tomasulo/test.sh` với GHDL hỗ trợ VHDL-2008, `rg` và toolchain RISC-V. Đặt `RISCV_PREFIX` nếu dùng tên toolchain khác, `TOMASULO_LOG_DIR` để giữ log/trace và `TOMASULO_SEED` để đổi seed của các mức trễ bổ sung. Chạy `bash sim/ooo/test.sh` để hồi quy chế độ cũ; đặt `OOO_LOG_DIR` để giữ log, trace và phiên bản công cụ.
- Kết quả trên GHDL 5.0.1: 54 lượt MVP cho 27 cặp trace `RET`/`STORE` khớp với in-order, gồm 26 cặp qua 13 mức trễ và một cặp `LW` lệch địa chỉ. 36 lượt hồi quy cũ cho 18 cặp trace `RET` khớp. Với độ trễ 16, probe thấy cả hai kết quả 19 và 20 trước ACK của `LW` ở cả nhánh thành công và lỗi bus. Nhánh lỗi bus xác nhận `mepc = 0x100`, `mcause = 5`, `mtval = 1024` và các thanh ghi đích trẻ giữ giá trị cũ. Nhánh thành công xác nhận `LW x0` vẫn truy cập bus mà không ghi thanh ghi.
- Ba test độc lập ROB, rename và RS đều đạt. Test rename kiểm tra cạn tag, thu hồi tag khi commit và khôi phục RAT từ RRAT khi flush. Test RS kiểm tra backpressure khi đầy, một lần phát CDB đánh thức nhiều lệnh chờ cùng tag và việc cấp ô cùng chu kỳ phát CDB. Ca `LW` lệch địa chỉ xác nhận không có yêu cầu đọc bus hoặc commit lệnh trẻ, với `mepc = 0x100`, `mcause = 4` và `mtval = 1025`.
- Khi có IRQ hoặc yêu cầu halt, Tomasulo ngừng nhận lệnh mới và đợi ROB, tầng đọc PRF và LSU rỗng. `mepc` hoặc `dpc` trỏ tới lệnh đầu tiên chưa nhận. Lõi dùng FSM tuần tự trong debug và single-step. GHDL xác nhận IRQ timer và MRET, halt và DRET, cùng single-step ở cả in-order lẫn Tomasulo. Các test chạy trong `sim/tomasulo/test.sh`, chưa xác minh đường JTAG/DMI của RTL này trên board.
- Bản MVP trước khi thêm IRQ/debug đã qua smoke test UART trên EBAZ ở 50 MHz (WNS +4,433 ns, WHS +0,037 ns); bản MVP 100 MHz không đạt setup timing (WNS −1,186 ns) và không được nạp.
- Bản M6 đạt timing sau route ở 50 MHz (WNS +4,996 ns, WHS +0,051 ns), được nạp vào PL của XC7Z010 qua JTAG mà không ghi flash. Firmware kiểm tra IRQ timer CLINT và `MRET` trả hai dòng `TOMASULO_IRQ_SMOKE_PASS` trên COM10 ở 115200 baud (log `neo-tom-m6.CdmnXE/m6-uart.JuGSYk`). Kết quả này chưa xác nhận debug qua JTAG/DMI.

**Mục tiêu MVP (M0–M5):** khi `LW` chờ bus, một ALU độc lập có thể vượt qua lệnh đang chờ dữ liệu. Khác với [cửa sổ hai lệnh hiện tại](ooo.md), kết quả tạm còn đánh thức được lệnh phụ thuộc tiếp theo trước khi `LW` hoàn thành. Mọi lệnh vẫn commit đúng thứ tự. Nếu `LW` lỗi, không kết quả trẻ hơn nào được công nhận.

## Cấu hình chốt cho MVP

| Thành phần | Quyết định |
|---|---|
| Frontend | RV32I 32-bit, tắt C, E và dự đoán nhánh; tối đa 1 lệnh nhận mỗi chu kỳ |
| Rename | RAT suy đoán và RRAT đã commit, mỗi bảng 32 ánh xạ; free list dạng bitmap |
| PRF | 40 thanh ghi × 32 bit, tag 6 bit, 2 cổng đọc đồng bộ và 1 cổng ghi; `p0` luôn bằng 0 |
| ROB | FIFO vòng 8 ô; 1 commit/chu kỳ; mỗi ô giữ PC, lệnh, rd, tag mới/cũ, trạng thái và thông tin lỗi |
| Tomasulo | 4 ô reservation station (RS), giữ tag và bit ready; chọn lệnh sẵn sàng lâu đời nhất theo khoảng cách đến ROB head |
| Thực thi | 1 ALU, 1 LSU tuần tự; tối đa 1 issue/chu kỳ, 1 bus kết quả chung (CDB) |
| Bộ nhớ | Chỉ `LW` ở đầu ROB được gửi tới LSU; 1 giao dịch đang chờ. Store và các lệnh khác chạy tuần tự sau khi ROB rỗng |

```mermaid
flowchart LR
  F[Fetch + PC] --> D[Decode + Rename]
  D --> Q[RS] --> A[ALU]
  D --> R[ROB]
  R -->|LW ở head| L[LSU]
  A --> W[CDB]
  L --> W
  W -->|tag ready| Q
  W --> P[PRF]
  P -->|toán hạng| A
  P -->|địa chỉ cơ sở| L
  W -->|done hoặc lỗi| R
  R --> C[Commit hoặc trap]
  C --> M[RRAT + free list]
```

## Các mốc triển khai

### M0 — Khóa hành vi tham chiếu

- [ ] Chạy [sim/ooo/test.sh](../sim/ooo/test.sh) bằng GHDL VHDL-2008 và toolchain RISC-V. Lưu phiên bản công cụ, cấu hình, số chu kỳ và trace `RET` trước khi thư mục tạm bị xóa. Giữ nguyên kiểm thử `CPU_OOO_EN` hiện tại.
- [ ] Tạo `sim/tomasulo/` cho test mới. Tách kiểm tra trạng thái kiến trúc khỏi probe nội bộ vì [ooo_tb.vhd](../sim/ooo/ooo_tb.vhd) truy cập trực tiếp `window_inst`. Dùng binary RV32I + Zicsr riêng, không dùng nguyên `window.S` vì có `MUL`.
- [ ] Chốt định dạng đối chiếu: PC, next PC, instruction, rd và dữ liệu ghi hợp lệ, trap, danh sách store theo thứ tự. Không so timestamp hay giá trị bộ đếm chu kỳ.

**Đạt khi:** 36 lượt chạy cũ cho 18 cặp trace khớp; binary MVP chạy được ở chế độ in-order, cả nhánh thành công và lỗi bus.

### M1 — Tách giao diện backend và quyền điều khiển

- [ ] Thêm `CPU_TOMASULO_EN := false` qua `neorv32_package.vhd`, `neorv32_top.vhd`, `neorv32_core_complex.vhd` và [neorv32_cpu.vhd](../rtl/core/neorv32_cpu.vhd). Báo lỗi elaboration nếu bật cả hai chế độ OoO hoặc cấu hình chưa hỗ trợ. Giữ hai đường cũ nguyên vẹn.
- [ ] Tạo `rtl/core/neorv32_ooo_types_pkg.vhd` và `neorv32_ooo_backend.vhd`. Định nghĩa giao tiếp nhận lệnh, issue, completion, commit, flush. Cập nhật `rtl/file_list_core.f` theo thứ tự phụ thuộc mỗi khi thêm module.
- [ ] Tách việc lấy lệnh khỏi `S_DISPATCH` trong [neorv32_cpu_control.vhd](../rtl/core/neorv32_cpu_control.vhd). `if_bus_t` không mang PC: theo dõi PC nhận lệnh riêng, tăng 4 khi handshake thành công, nạp lại khi redirect. Không dùng `ctrl.pc_cur` làm PC chung cho mọi ô ROB.
- [ ] Chốt giao thức chuyển quyền: gặp lệnh ngoài nhóm hỗ trợ thì giữ lệnh tại frontend, ngừng nhận, chờ ROB và các đường thực thi rỗng, rồi giao đúng một lần cho FSM cũ. FSM đọc qua RRAT, ghi kết quả hợp lệ vào PRF tại tag đã commit; không duy trì hai bản register file độc lập. Cập nhật PC và trả quyền sau khi lệnh kết thúc hoặc trap.

**Đạt khi:** chế độ mới chạy được ở dạng chuyển tiếp hoàn toàn qua FSM, không mất hoặc lặp lệnh khi stall, jump hay trap. Hai chế độ cũ vẫn qua M0.

### M2 — ROB 8 ô độc lập

- [ ] Viết `neorv32_ooo_rob.vhd` và `sim/tomasulo/rob_tb.vhd`. Dùng head, tail và count. Completion trả đúng ID; chỉ head hợp lệ và đã xong mới được retire. Lỗi ở head chuyển sang trap, không retire lệnh lỗi.
- [ ] Kiểm tra đầy/rỗng, quay vòng nhiều lần, allocate cùng commit, hoàn thành ngược thứ tự, flush trùng completion. Ưu tiên reset, rồi recovery, rồi cập nhật bình thường.

**Đạt khi:** chuỗi commit trùng FIFO tham chiếu sau khi bỏ lệnh bị hủy; không tái sử dụng ID khi còn phản hồi cũ chưa xử lý.

### M3 — Rename + PRF, vẫn issue theo thứ tự

- [ ] Viết `neorv32_ooo_rename.vhd` và `neorv32_ooo_prf.vhd`. Reset `x0…x31 → p0…p31`, `p32…p39` rảnh. Đọc tag nguồn trước khi đổi đích, kể cả `rd = rs1`. Không cấp tag cho `rd = x0`.
- [ ] Nhận lệnh nguyên tử: chỉ đổi RAT, cấp tag và cấp ô khi đủ mọi tài nguyên cần thiết. Đánh dấu tag mới chưa sẵn sàng. Commit cập nhật RRAT rồi trả tag cũ. Khi hủy toàn bộ lệnh chưa commit, sao chép RRAT về RAT và dựng lại bitmap rảnh từ RRAT.
- [ ] Nối OP/OP-IMM hợp lệ vào ALU theo thứ tự trước. Dùng một nguồn sự kiện commit cho trace và `minstret`, không đếm writeback. Kiểm tra đọc PRF đồng bộ và xung đột đọc/ghi cùng tag.

**Đạt khi:** trace đúng với RAW, WAR, WAW, `x0`, ghi lặp cùng đích, hết tag và chuyển qua lại FSM. Không có tag rảnh nào còn được RAT, RRAT hoặc lệnh đang sống giữ.

### M4 — Tomasulo: chọn lệnh, đánh thức và trả kết quả

- [ ] Viết `neorv32_ooo_rs.vhd`. Chọn tối đa một lệnh đủ nguồn khi ALU sẵn sàng; giữ ROB ID và tag đích qua tầng đọc PRF. Không so ID thô khi ROB quay vòng.
- [ ] Broadcast `{rob_id, dst_tag, value, valid}` để ghi PRF, đánh dấu ROB done và đánh thức mọi nguồn khớp, kể cả RS vừa nhận cùng chu kỳ. Lệnh không ghi rd vẫn phải hoàn thành ROB.
- [ ] Trong testbench, trì hoãn một producer có kiểm soát để chứng minh issue vượt thứ tự; thử nhiều consumer cùng tag, RS đầy và backpressure.

**Đạt khi:** quan sát được lệnh trẻ hoàn thành trước lệnh già đang chờ, nhưng không commit trước. Không dựa vào trace commit đơn thuần để kết luận có OoO.

### M5 — LSU, trap chính xác và nghiệm thu MVP

- [ ] Cho `LW` vào ROB, chỉ gửi một lần ở head khi nguồn ready. Chia sẻ cổng đọc PRF với ALU bằng phân xử issue. Sau khi LSU chốt địa chỉ, cho ALU tiếp tục chạy. `LW x0` vẫn truy cập bus và có thể gây lỗi.
- [ ] Giữ kết quả LSU trong bộ đệm khi trùng writeback ALU; phân xử CDB không mất kết quả. Lỗi căn chỉnh hoặc bus ghi cause và địa chỉ lỗi vào ROB, không phát dữ liệu thành công.
- [ ] Tại trap, chuyển PC của head và thông tin lỗi sang logic trap cũ, hủy cả lệnh lỗi và lệnh trẻ, xóa RS, khôi phục RAT. Chặn phản hồi muộn bằng cách chờ các đường đang bận kết thúc và bỏ kết quả trước khi tái cấp ID/tag. Chưa bật IRQ/debug trong MVP.

**Bài nghiệm thu:** đặt `a1=5`, `a2=7`, `a3=12`, trả dữ liệu `37` sau 16 chu kỳ. Khởi tạo `t0…t3` bằng giá trị đã biết.

| PC | Lệnh | Điều cần quan sát |
|---|---|---|
| `0x100` | `lw t0, 0(a0)` | Giữ ROB head trong khi chờ bus |
| `0x104` | `add t1, t0, a1` | Chờ tag của `t0`, sau đó tính 42 |
| `0x108` | `add t2, a2, a3` | Tính 19 trước phản hồi load |
| `0x10c` | `addi t3, t2, 1` | Nhận tag ready từ CDB, tính 20 trước phản hồi load |

**Đạt khi:** probe thấy cả hai kết quả 19 và 20 trước ACK, commit theo thứ tự PC. Chạy lại với lỗi bus: `mepc=0x100`, `mcause=5`, `t0…t3` không đổi, không có store trẻ. Quét thêm delay 0, 1, 2, 3, 16 và độ trễ ngẫu nhiên; có timeout phát hiện deadlock.

## Sau MVP

| Mốc | Công việc | Điều kiện đạt |
|---|---|---|
| M6 | Chuẩn hóa IRQ, CSR, fence và debug tại ranh giới commit; thêm M rồi C, xử lý độ dài PC 2/4 byte | Trace đúng khi IRQ đến lúc ROB bận; không mất lệnh sau trap/return; chạy được chương trình RV32IMC |
| M7 | Tổng hợp Vivado cho `xc7z010clg400-1`. Thêm lựa chọn tại `board/ebaz_neorv32_core.vhd` sau khi hỗ trợ cấu hình board bật C và M | So sánh in-order, cửa sổ cũ và Tomasulo cùng ISA, clock và binary: LUT, FF, BRAM, DSP, WNS, số chu kỳ, thời gian thực thi. Chỉ chạy board khi đạt timing |
| M8 tùy chọn | Dự đoán nhánh: checkpoint RAT sau rename của branch, lưu ranh giới ROB và nhật ký cấp tag. Khi đoán sai chỉ hủy phần trẻ hơn, không khôi phục mù bitmap cũ | Không mất tag được giải phóng bởi commit cũ hơn; không commit sai đường |
| M9 tùy chọn | LSQ 4 ô: chặn load khi địa chỉ store cũ chưa rõ; chờ hoặc forward khi trùng. Store và MMIO chỉ phát ở head | Kiểm tra alias, byte enable, fence, lỗi bus và side effect đúng một lần |

**Bước tiếp theo:** xác minh halt, resume và single-step qua JTAG/DMI trên EBAZ. Hỗ trợ M và C vẫn là phần còn lại của M6. LSQ và dự đoán nhánh vẫn nằm ngoài MVP.
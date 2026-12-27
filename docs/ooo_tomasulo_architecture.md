# Kiến trúc OoO Tomasulo hiện tại của NEORV32

Backend Tomasulo cho phép lệnh ALU trẻ hoàn thành trong lúc `LW` già hơn chờ bus, nhưng vẫn cập nhật trạng thái kiến trúc theo thứ tự chương trình. Tài liệu này mô tả RTL đang có và kết quả đã đo, không mô tả các tính năng mới chỉ nằm trong roadmap.

**[Mở bản web tương tác](ooo_tomasulo_architecture.html)** · [Roadmap](ooo_tomasulo_rob_roadmap.md) · [Cửa sổ OoO hai ô cũ](ooo.md)

## 1. Phạm vi và cấu hình

Bật `CPU_TOMASULO_EN` và giữ `CPU_OOO_EN` tắt. Hai chế độ loại trừ nhau và mặc định đều tắt. Trong bản Tomasulo đang kiểm thử, frontend dùng lệnh 32 bit; backend nhận `LW` và các mã hóa ALU RV32I hợp lệ thuộc nhóm `OP`/`OP-IMM`. Store, branch, jump, CSR, fence và các lệnh ngoài tập trên đi qua FSM tuần tự sau khi ROB rỗng. C, M, E, BTFNT và trigger phần cứng `Sdtrig` không được hỗ trợ trong cấu hình Tomasulo này. Chưa có LSQ, store forwarding hay thực thi suy đoán qua nhánh.

| Khối | Cấu hình và nhiệm vụ |
|---|---|
| Frontend | Giữ lệnh cho tới handshake. `fetch_pc` là PC của lệnh sắp nhận, tăng 4 khi nhận lệnh và nạp lại khi redirect. |
| RAT và RRAT | Mỗi bảng có 32 ánh xạ. RAT là ánh xạ mới nhất, kể cả chưa commit; RRAT chỉ giữ ánh xạ đã commit. |
| PRF | 40 vị trí 32 bit, tag 6 bit, 2 cổng đọc đồng bộ và 1 cổng ghi, có bypass khi đọc và ghi cùng tag. `p0` đọc luôn bằng 0. |
| RS | 4 ô, giữ tag và bit sẵn sàng. Chọn lệnh sẵn sàng già nhất dựa trên khoảng cách vòng từ ROB head. |
| ROB | 8 ô vòng, lưu PC, lệnh, rd, tag mới/cũ cùng trạng thái kết quả hoặc lỗi. Chỉ head có thể commit hoặc báo trap. |
| Thực thi | Tối đa 1 lệnh nhận và 1 lệnh issue mỗi chu kỳ. ALU và `LW` dùng chung tầng đọc PRF; CDB phát tối đa 1 completion mỗi chu kỳ. |

## 2. Luồng dữ liệu và quyền điều khiển

Sơ đồ dưới đây thể hiện các tầng logic, không gán mỗi khối đúng một chu kỳ. RS có thể chờ toán hạng và `LW` có thể chờ bus nhiều chu kỳ. ROB nhận ô ngay lúc cấp phát, không phải lúc CDB trả kết quả.

```mermaid
flowchart TB
    F["1. Fetch · frontend và fetch_pc"] --> D["2. Decode + rename · RAT và tag rảnh"]
    D -->|Cấp ô và giữ tag nguồn| Q["3. Issue · RS 4 ô chọn lệnh sẵn sàng già nhất"]
    D -->|Cấp ô cùng chu kỳ với RS| R["ROB vòng 8 ô · giữ thứ tự và trạng thái"]
    Q -->|Chốt ROB ID, lệnh và tag đích| P["4. Đọc toán hạng · PRF đồng bộ, 2 cổng đọc"]
    R -.->|LW chỉ issue nếu ở head và LSU rảnh| Q
    P --> A["5a. ALU · OP / OP-IMM"]
    P --> L["5b. LSU · tính địa chỉ LW, gửi yêu cầu và chờ bus"]
    L --> B["Đệm phản hồi hoặc lỗi LW"]
    A --> C["6. CDB · tối đa một completion mỗi chu kỳ"]
    B -->|Chờ nếu ALU đang dùng CDB| C
    C -->|Đánh thức toán hạng theo tag| Q
    C -->|Ghi PRF nếu thành công và đích khác p0| P
    C -->|Đánh dấu hoàn thành hoặc lỗi theo ROB ID| R
    R -->|Head xong và không lỗi| M["7. Commit · cập nhật RRAT, trả tag cũ, trace và minstret"]
    R -->|Head lỗi| T["Trap và flush · phục hồi RAT từ RRAT"]
    D -->|Không vào OoO hoặc đang debug/step · đợi ROB rỗng| S["FSM tuần tự · store, branch, jump, CSR, fence..."]
    S <-->|Đọc và ghi PRF qua ánh xạ RRAT| P
    S <-->|Dùng chung LSU| L
```

1. **Nhận và đổi tên.** Chỉ nhận khi ROB, RS và rename đều sẵn sàng. Tag nguồn và tag đích cũ lấy từ RAT trước khi cập nhật đích. Khi reset, `x0…x31` ánh xạ sang `p0…p31`, còn `p32…p39` rảnh. Ghi `x0` không cấp tag mới.
2. **Issue và thực thi.** RS có thể bỏ qua lệnh đang chờ toán hạng. ALU dùng PRF để lấy nguồn. `LW` chỉ issue khi ở đầu ROB, nguồn địa chỉ sẵn sàng và LSU rảnh. Chỉ một load đang xử lý; ALU trẻ vẫn có thể chạy khi load chờ phản hồi.
3. **Completion.** CDB mang ROB ID, tag và kết quả hoặc thông tin lỗi. Kết quả thành công ghi PRF và đánh thức mọi nguồn đang chờ cùng tag, kể cả khi lệnh vừa được cấp ô cùng chu kỳ. Nếu ALU và load cùng sẵn sàng, ALU dùng CDB trước, kết quả load chờ trong bộ đệm.
4. **Commit.** Chỉ lệnh head hoàn thành không lỗi được retire, tối đa một lệnh mỗi chu kỳ. Với đích khác `x0`, commit cập nhật RRAT và trả tag cũ. Trace và `minstret` dựa trên retirement, không dựa trên writeback suy đoán. FSM cũng dùng PRF chung qua RRAT, không có bản register file thứ hai.

## 3. Ví dụ: `LW` chờ bus

| PC | Lệnh | Hành vi quan sát trong test |
|---|---|---|
| `0x100` | `lw t0, 0(a0)` | Giữ head; khi bus trả thành công, nhận 37. |
| `0x104` | `add t1, t0, a1` | Chờ tag của `t0`; sau đó tính 42. |
| `0x108` | `add t2, a2, a3` | Không phụ thuộc `t0`, hoàn thành với 19 trước ACK. |
| `0x10C` | `addi t3, t2, 1` | Được CDB đánh thức bởi lệnh `0x108`, hoàn thành với 20 trước ACK. |

Khi thành công, thứ tự **commit** vẫn là `0x100 → 0x104 → 0x108 → 0x10C`. Khi bus báo lỗi, các kết quả trẻ đã có trên CDB không trở thành kết quả kiến trúc. Ví dụ minh họa thứ tự sự kiện, không phải lịch theo từng chu kỳ.

## 4. Ngoại lệ, IRQ và debug

- **Ngoại lệ `LW`:** ROB nhận lỗi cùng PC và địa chỉ; không retire lệnh lỗi. Flush hủy ROB và RS chưa commit, khôi phục RAT từ RRAT và dựng lại bitmap tag rảnh. Ca lỗi bus kiểm chứng `mepc=0x100`, `mcause=5`, `mtval=1024`; ca lệch địa chỉ kiểm chứng `mcause=4`, `mtval=1025` và không phát yêu cầu đọc bus. `LW x0` vẫn có thể truy cập bus và báo lỗi.
- **IRQ hoặc halt:** ngừng nhận lệnh mới; chờ ROB rỗng, tầng đọc PRF không còn lệnh và LSU về idle. `mepc` hoặc `dpc` trỏ tới lệnh đầu tiên chưa nhận. Đây là drain các lệnh đã nhận, không phải flush như lỗi `LW`.
- **Debug và single-step:** `serial_only` giữ thực thi trên FSM tuần tự. Single-step kiểm tra đúng một lệnh, không dùng để chứng minh OoO. `MRET` và `DRET` được kiểm tra riêng.

## 5. Bằng chứng và giới hạn phép đo

- **GHDL:** ROB, rename và RS có test độc lập. 54 lượt MVP cho 27 cặp trace `RET`/`STORE` khớp với in-order; 36 lượt hồi quy cũ cho 18 cặp trace `RET` khớp. Probe CDB kiểm tra kết quả 19 và 20 xuất hiện trước ACK; các ca IRQ và debug đạt ở cả in-order lẫn Tomasulo.
- **EBAZ, XC7Z010, 50 MHz:** smoke test riêng xác nhận IRQ timer CLINT và `MRET`. Trên bản Space Invaders có đo HPM, hai khoảng chơi trước và sau debug lần lượt ghi nhận 254 và 260 sự kiện ALU trẻ hoàn thành khi `LW` đầu ROB đang chờ phản hồi, ngoài phần in báo cáo UART. Firmware kiểm thử đặt ba `ADDI` tính vị trí ngay sau `LW` đọc GPIO. HPM event bit 11 đếm completion theo điều kiện này, không đếm retirement hoặc tốc độ tăng thêm.
- **Debug trên cùng bitstream Space Invaders:** XSDB/JTAG ở 250 kHz xác nhận halt, DPC `0xA14 → 0xA18` sau một lệnh, rồi resume; game lại phản hồi trên COM10. Kết quả này không xác nhận GDB/OpenOCD hoặc `Sdtrig`.
- **Vivado sau route:** WNS `+2,331 ns`, WHS `+0,037 ns`. Toàn thiết kế sử dụng 6.612/17.600 LUT, 3.750/35.200 thanh ghi slice, 14/60 ô BRAM và 0/80 DSP. Còn **10.988 LUT, 31.450 thanh ghi slice, 46 ô BRAM và 80 DSP**. Đây không phải chi phí riêng của OoO; chưa có phép so sánh in-order cùng firmware và cấu hình để tách chi phí hay xác định mức tăng tốc.

## 6. Nguồn đối chiếu trong repo

- [Backend và CDB](../rtl/core/neorv32_ooo_backend.vhd), [kiểu dữ liệu](../rtl/core/neorv32_ooo_types_pkg.vhd), [ROB](../rtl/core/neorv32_ooo_rob.vhd), [rename](../rtl/core/neorv32_ooo_rename.vhd), [PRF](../rtl/core/neorv32_ooo_prf.vhd), [RS](../rtl/core/neorv32_ooo_rs.vhd).
- [Tích hợp CPU](../rtl/core/neorv32_cpu.vhd), [FSM điều khiển](../rtl/core/neorv32_cpu_control.vhd), [trace](../rtl/core/neorv32_cpu_trace.vhd), [cấu hình EBAZ](../board/ebaz_neorv32_core.vhd).
- [Bộ hồi quy Tomasulo](../sim/tomasulo/test.sh), [probe CDB](../sim/tomasulo/mvp_tb.vhd), [bộ hồi quy cũ](../sim/ooo/test.sh), [firmware Space Invaders](../sw/example/space_invaders/main.c).
- Log ngoài repo trong thư mục build `neo-game-gpio-ooo.yD9Hgx`: `game-gpio-ooo-uart.owqlzB`, `game-gpio-debug-expanded.20aipN`, `game-gpio-post-debug-uart.Z0iDwL`, `build/smoke_reports/utilization.rpt`, `build/smoke_reports/timing_summary.rpt`.

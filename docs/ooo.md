# Kiến trúc OoO của NEORV32 khi một lệnh LW chờ bộ nhớ

Sơ đồ áp dụng khi bật `CPU_OOO_EN` trên lõi RV32I có 32 thanh ghi. Lệnh `lw` đang thực thi nằm ở backend. Hai ô `q(0)` và `q(1)` giữ tối đa hai lệnh ALU 32-bit ngay sau nó. [Kết nối trong CPU](../rtl/core/neorv32_cpu.vhd#L279)

```mermaid
flowchart TB
    FE["Frontend · lấy lệnh theo thứ tự PC"]
    LW["Backend đang giữ LW<br/>S_MEM_RSP · LSU chờ bus dữ liệu"]
    subgraph WIN["Cửa sổ OoO · neorv32_cpu_ooo"]
        G["Nhận lệnh ALU hợp lệ<br/>Kiểm tra phụ thuộc thanh ghi"]
        Q["q(0) · lệnh cũ hơn　│　q(1) · lệnh trẻ hơn<br/>Mỗi ô giữ valid, ir, done, result"]
        A["ALU chạy sớm<br/>cộng/trừ · logic · so sánh · dịch"]
        G -->|collect · giữ lệnh| Q
        A -->|lưu result và đặt done vào đúng ô| Q
    end
    RF[("Tập thanh ghi x0…x31")]
    D["Backend dispatch theo thứ tự"]
    N["Đường thực thi bình thường"]
    W["Chọn dữ liệu ghi về thanh ghi"]
    FE -->|lệnh kế tiếp| G
    LW -.->|đang chờ và cung cấp rd của LW| G
    G -.->|issue · mượn cổng đọc khi đủ toán hạng| RF
    RF -->|toán hạng đọc đồng bộ| A
    FE -->|đi thẳng khi hàng đợi rỗng| D
    Q -->|xuất q(0) trước| D
    D -->|lệnh chưa tính sớm| N
    N --> W
    D -->|đã tính xong · early_result| W
    LW -->|dữ liệu load khi thành công| W
    W -->|ghi rd theo thứ tự chương trình| RF
```

`collect` giữ lệnh ngay cả khi phải chờ toán hạng. `issue` chỉ cho tính sớm nếu nguồn của lệnh độc lập với `rd` của `lw` và với `rd` của lệnh cũ hơn trong hàng đợi. Lệnh dùng hằng số chỉ kiểm tra `rs1`. Lệnh bị chặn sẽ chạy trên đường thực thi bình thường khi đến lượt. Gặp branch, store, lệnh nén hoặc lệnh ngoài nhóm 19 phép ALU, cửa sổ dừng nhận tại lệnh đó. [Điều kiện nhận và phát lệnh](../rtl/core/neorv32_cpu_ooo.vhd#L42)

## Ba lệnh trong testbench

| PC | Lệnh | Khi bus còn bận | Khi đến lượt ghi thanh ghi |
|---|---|---|---|
| `0x100` | `lw t0, 0(a0)` | Backend chờ phản hồi | Ghi `t0 = 37` |
| `0x104` | `add t1, t0, a1` | `q(0).done = 0` vì cần `t0` | ALU chính tính `37 + 5` rồi ghi `t1 = 42` |
| `0x108` | `add t2, a2, a3` | ALU chạy sớm tính `7 + 12`, lưu `19` vào `q(1)` và đặt `done = 1` | Lệnh dịch lên `q(0)` khi lệnh trước được dispatch. Đến lượt mình, nó dùng kết quả đã lưu để ghi `t2 = 19` |

Nếu bus báo lỗi ở `0x100`, tín hiệu ngoại lệ xóa hai ô và kết quả tạm. Trap handler thấy `mepc = 0x100`, còn `t1` và `t2` giữ giá trị trước chuỗi lệnh. [Chương trình minh họa](../sim/ooo/window.S#L17) · [Logic xóa cửa sổ](../rtl/core/neorv32_cpu_ooo.vhd#L67) · [Testbench kiểm tra](../sim/ooo/ooo_tb.vhd)

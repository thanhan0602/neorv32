# Dự đoán nhánh BTFNT trong NEORV32

[Mở hoạt ảnh tương tác BTFNT](btfnt.html). Trang HTML chạy trực tiếp trong trình duyệt và dùng được ngoại tuyến.

## Đọc dấu của offset

Offset là số byte từ **địa chỉ lệnh nhánh** đến đích. Với `bne t0, zero, đích` ở `0x100`, đích của nhánh lùi 8 byte là `0x0F8`. Đích của nhánh tiến 8 byte là `0x108`. Lệnh kế tiếp theo thứ tự nằm ở `0x104` vì `bne` trong ví dụ dài 4 byte.

| Offset | Bit dấu [31] sau khi mở rộng | Hướng nhánh | PC mà BTFNT chọn |
|---|---|---|---|
| −8 byte | `1` | Lùi | `0x100 − 8 = 0x0F8` |
| +8 byte | `0` | Tiến | `0x100 + 4 = 0x104` |

## Từ dự đoán đến PC thực tế

```mermaid
flowchart TD
    A["S_DISPATCH · đọc offset và bit dấu"] --> B{"Offset âm?"}
    B -->|Có| C["S_EXECUTE · if_predict yêu cầu fetch tại PC + offset"]
    B -->|Không| D["S_EXECUTE · fetch tiếp theo thứ tự"]
    C --> E["S_BRANCH · ALU kiểm tra t0 khác 0"]
    D --> E
    E --> F{"Kết quả khớp dự đoán?"}
    F -->|Có| G["Giữ luồng fetch hiện tại"]
    F -->|Không| H["fetch_redirect · chuyển đến PC thực tế"]
```

1. **`S_DISPATCH`** lưu `pred_taken`. Với offset âm, RTL cũng lưu `pred_target = PC + offset`. [Logic tạo dự đoán](../rtl/core/neorv32_cpu_control.vhd#L308)
2. **`S_EXECUTE`** phát `if_predict` nếu dự đoán nhảy. Frontend xóa FIFO prefetch khi đổi hướng. Nếu bus còn yêu cầu đang chờ, frontend đợi `ack` rồi bỏ phản hồi của luồng cũ. [Phát yêu cầu dự đoán](../rtl/core/neorv32_cpu_control.vhd#L414) · [Xử lý phản hồi bus](../rtl/core/neorv32_cpu_frontend.vhd#L123)
3. **`S_BRANCH`** kiểm tra điều kiện thật. `bne t0, zero` nhảy khi `t0 ≠ 0`. Nếu hướng thực tế khác dự đoán, frontend đổi hướng sang PC thực tế. [Phân giải nhánh](../rtl/core/neorv32_cpu_control.vhd#L470)

| Offset | `t0` | PC dự đoán | PC thực tế | Kết quả |
|---|---:|---|---|---|
| −8 | 1 | `0x0F8` | `0x0F8` | Đúng |
| −8 | 0 | `0x0F8` | `0x104` | Sai. Quay về lệnh kế tiếp |
| +8 | 1 | `0x104` | `0x108` | Sai. Chuyển sang đích nhánh |
| +8 | 0 | `0x104` | `0x104` | Đúng |

Thử **−8 byte và `t0 = 0`** trong hoạt ảnh để thấy trường hợp thoát vòng lặp. Mỗi bước minh họa một sự kiện trong RTL. Thời gian fetch trên FPGA còn phụ thuộc vào trạng thái bus lệnh. Với nhánh nén 16 bit như `c.bnez`, PC tuần tự là `PC + 2` và frontend giữ bit `PC[1]` khi chuyển luồng. [Chọn độ dài lệnh](../rtl/core/neorv32_cpu_control.vhd#L289) · [Căn chỉnh lệnh nén](../rtl/core/neorv32_cpu_frontend.vhd#L224)

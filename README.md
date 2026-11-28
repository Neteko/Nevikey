# Nevikey

Bản fork tuỳ biến từ [Vikey](https://github.com/tonyminibot/Vikey) cho macOS (26.0+, Apple Silicon), chỉnh lại cơ chế gõ song ngữ Anh-Việt và sửa các lỗi nhập liệu trên Spotlight mới lẫn trình duyệt.

Khác với Vikey gốc (tự chuyển qua lại hai chế độ V và E), Nevikey giữ cố định ở chế độ V khi gõ đan xen: gặp từ tiếng Anh bộ gõ tự trả về chữ gốc lúc ngắt từ mà không nhảy sang E, còn khi bạn chủ động bật E thì mọi phím đi thẳng không tự nhảy ngược về V. Bấm `Backspace` ngay sau khi từ vừa tự trả để giữ lại tiếng Việt; chuyển nhanh V/E bằng `⌥Z`.

Các thay đổi chính khác so với bản gốc:
- Xử lý lỗi lặp hoặc mất chữ khi có khung gợi ý tự điền trên Spotlight của macOS 26+ (`Spotlight` và `campo`) cũng như thanh địa chỉ trình duyệt.
- Tắt bộ gõ theo từng app, nhận diện được cả game Windows chạy qua Wine, CrossOver, Whisky và Steam.
- Bỏ qua phím giữ đè (autorepeat) để không làm hỏng chữ đang gõ, tự phục hồi EventTap bằng sự kiện hệ thống (không chạy vòng lặp ngầm) và báo khi có app chiếm Secure Input.

Cam kết không thu thập thông tin người dùng
## Cài đặt

Yêu cầu macOS 26.0 trở lên trên máy Apple Silicon (`arm64`), bàn phím hệ thống để ở `ABC` hoặc `U.S.`.

1. Tải `Nevikey.dmg` trong mục Releases và kéo `Nevikey.app` vào `/Applications`.
2. Bản phát hành dùng chữ ký ad-hoc (không qua Apple Notarization), lần đầu mở cần gỡ cờ cách ly trong Terminal:
   ```bash
   xattr -cr /Applications/Nevikey.app
   ```
3. Mở Nevikey và cấp quyền Trợ năng trong *Cài đặt hệ thống -> Quyền riêng tư & Bảo mật -> Trợ năng*.

## Tự build

Mở trực tiếp `Nevikey.xcodeproj` bằng Xcode hoặc chạy trong Terminal:

```bash
bash tests/run_tests.sh
CODESIGN_IDENTITY="-" bash build.sh
```

Nếu máy có sẵn chứng chỉ `Apple Development`, bỏ `CODESIGN_IDENTITY="-"` để giữ quyền Trợ năng không bị hỏi lại sau mỗi lần build.

## English

Nevikey is a customized macOS fork of [Vikey](https://github.com/tonyminibot/Vikey) by Tony Dinh (built on [OpenKey](https://github.com/tuyenvm/OpenKey) by Tuyen Mai), targeting macOS 26.0+ on Apple Silicon (`arm64`) with the `ABC` or `U.S.` system input source.

Instead of switching modes in both directions, Nevikey uses asymmetric V/E behavior: V mode types Telex Vietnamese and restores English words on word breaks while staying in V mode (press `Backspace` right away to undo), whereas E mode is strict pass-through and never auto-switches back to V. Toggle V/E with `⌥Z`.

Other changes in this fork include safe deletion around inline completion in macOS 26+ Spotlight (`Spotlight` and `campo`) and browser address bars, per-app exclusions with Wine/CrossOver/Whisky/Steam game detection, autorepeat pass-through, event-driven EventTap recovery without background polling, and a Secure Input blocker indicator.

To install from Releases, drag `Nevikey.app` from `Nevikey.dmg` to `/Applications`, run `xattr -cr /Applications/Nevikey.app` once in Terminal, and grant Accessibility permission in *System Settings -> Privacy & Security -> Accessibility*. Build and test from source with the commands above.

## Giấy phép / License

Phát hành theo giấy phép [GPL-3.0](LICENSE). Dự án được fork và phát triển tiếp từ [Vikey](https://github.com/tonyminibot/Vikey) của Tony Dinh (Đinh Quang Trung, [@trungdq88](https://github.com/trungdq88)), dựa trên nền tảng [OpenKey](https://github.com/tuyenvm/OpenKey) của Tuyen Mai. Danh sách đầy đủ nguồn mã và dữ liệu thống kê từ ngữ nằm trong [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md).

## Ủng hộ / Donate

Có thể donate ở đây để sửa lỗi và cập nhật dự án khi macOS ra bản mới nhanh hơn :))

<p>
  <img src="docs/qr.png" alt="Donate QR" width="240">
</p>

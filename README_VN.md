# WinLogCollector

> **Bảng điều khiển SOC & DFIR Windows hoạt động cục bộ (Local-First)** — săn tìm mối đe dọa trực tiếp trên Windows Event Log hoặc file `.evtx` offline, tự động giải mã PowerShell Base64, lập bản đồ MITRE ATT&CK, dựng Cây Tiến trình & chụp Điểm bám trụ máy (Persistence), xử lý theo Playbook NIST SP 800-61 và xuất Báo cáo An ninh HTML tương tác — **100% thuần PowerShell 5.1+**, **không cần Docker, Node.js hay Python** *(kèm tùy chọn triển khai ELK/Kibana 3-container chỉ với 1 lệnh)*.

[🇬🇧 English](README.md) | [🇻🇳 Tiếng Việt](README_VN.md)

[![Release](https://img.shields.io/badge/Version-v1.5.0-blue?style=flat-square)](CHANGELOG.md)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell)](https://docs.microsoft.com/en-us/powershell/)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11%20%7C%20Server-0078D6?style=flat-square&logo=windows)](https://www.microsoft.com/windows)
[![Tests](https://img.shields.io/badge/Pester%20Tests-47%2F47%20Passing-2ea44f?style=flat-square)](tests/Unit/)
[![Zero Dependencies](https://img.shields.io/badge/Phụ%20thuộc%20cục%20bộ-0%20(Thuần%20.NET)-10b981?style=flat-square)](docs/SETUP.md)
[![License](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

![WinLogCollector v1.5.0 — Kết luận 5 giây, Thực tế Máy & Hướng dẫn phân biệt 2 chiều](docs/screenshots/01-verdict-and-findings.png)

---

## Khởi chạy trong 10 giây

**Yêu cầu**: Windows 10/11 hoặc Windows Server (PowerShell 5.1+ tích hợp sẵn). **Không cần quyền Admin, Docker, Node.js hay Python** để bắt đầu.

```powershell
git clone https://github.com/pthanhbinh1654/winlogcollector.git
cd winlogcollector
.\Main.ps1
```

Hoặc bấm đúp trực tiếp file **`Start-WinLogCollector.bat`** (tự mở `http://localhost:8765`).

> [!TIP]
> **Muốn trải nghiệm toàn bộ tính năng SOC & DFIR trong 3 giây ngay trên máy sạch?**
> Trong Web Console, chọn **`Chạy thử mẫu tấn công`** — hệ thống nạp chuỗi Kill Chain 8 giai đoạn (Brute-Force → RDP → Word sinh CMD → PowerShell Base64 → `certutil` LOLBin → cài Service/Task bám trụ → tạo Backdoor Admin → tắt Defender → xóa Audit Log `1102`).

---

## Hệ thống Tài liệu Chi tiết

| Tài liệu | Nội dung chính |
|---|---|
| **[Cài đặt & Chế độ CLI (`docs/SETUP.md`)](docs/SETUP.md)** | Khởi chạy nhanh, tham số dòng lệnh (`-Port`, `-NoBrowser`, `-Silent`, `-LegacyGui`), mã thoát Task Scheduler, chạy Pester test & xử lý sự cố |
| **[Hướng dẫn Sử dụng Trực quan (`docs/USER_GUIDE.md`)](docs/USER_GUIDE.md)** | Hướng dẫn từng bước kèm ảnh chụp thật: quy trình 3 bước, Playbook NIST, Hồ sơ ISO 27035, Ma trận MITRE & Cây Tiến trình |
| **[Kiến trúc & Số đo Benchmark (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md)** | Sơ đồ Mermaid, pipeline phát hiện 26 quy tắc, số liệu benchmark đo thực tế trên Windows 11 & cấu trúc dự án |
| **[Triển khai ELK 1-Click (`docs/ELK_SETUP.md`)](docs/ELK_SETUP.md)** | Stack ELK 3-container tùy chọn (HTTP Gzip + khóa 256-bit) & tự động import Kibana SOC Dashboard |
| **[Bảo mật & Giới hạn (`SECURITY.md`)](SECURITY.md)** | Ranh giới CSRF/CSP localhost, khác biệt Lab vs. Production, giới hạn đã biết & quy trình báo lỗ hổng |
| **[Lịch sử Phiên bản (`CHANGELOG.md`)](CHANGELOG.md)** | Lịch sử SemVer đầy đủ (`v1.0.0` bản gốc đồ án → `v1.5.0` Web Console SOC & DFIR) |

---

## So sánh thẳng thắn — Khi nào nên dùng WinLogCollector?

| Tiêu chí | **WinLogCollector** | **Hayabusa** | **Zircolite** | **Winlogbeat** | **Event Viewer** |
|---|:---:|:---:|:---:|:---:|:---:|
| Không cần cài đặt (thuần PowerShell Windows) | ✅ | Tải file thực thi | Python / binary | Cài dịch vụ | ✅ |
| Web Console cục bộ (`localhost`) theo luồng 3 bước | ✅ | ❌ (CLI) | ❌ (CLI) | ❌ | Giao diện MMC |
| Quét Live + `.evtx` offline + Điểm bám trụ (Persistence) | ✅ | `.evtx` / Live | `.evtx` | Chỉ Live | ✅ (Không Persist) |
| Tự giải mã Base64, Ma trận MITRE & Cây Tiến trình | ✅ | Tóm tắt / HTML | HTML Viewer | Chỉ trên Kibana | ❌ |
| Playbook NIST + Hồ sơ ISO 27035 + Báo cáo HTML Offline | ✅ | ✅ (`-H`) | ✅ (Viewer) | ❌ | ❌ |
| Tùy chọn ELK 1-Click + Cảnh báo Discord/Telegram | ✅ | ❌ | Template | ✅ (Elastic) | ❌ |
| **Phù hợp nhất & Đánh đổi** | **Triage máy trạm, homelab & SMB SOC** (~158 ev/s thuần PS) | **Kho `.evtx` nhiều GB doanh nghiệp** (tốc độ Rust + 3.000+ rule) | **Pipeline Sigma CLI** | **Hệ thống lớn đã có cụm Elastic** | **Xem nhanh log thô của Windows** |

---

## Đóng góp & Giấy phép

Thêm quy tắc Sigma mới tại [`rules/windows_soc_rules.json`](rules/windows_soc_rules.json) hoặc gửi Pull Request — xem [`CONTRIBUTING.md`](CONTRIBUTING.md).
Phát hành theo **Giấy phép MIT** — xem [`LICENSE`](LICENSE).

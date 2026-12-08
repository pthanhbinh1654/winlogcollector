# WinLogCollector

> **Bảng điều khiển SOC & DFIR Windows hoạt động cục bộ (Local-First)** — săn tìm mối đe dọa trực tiếp trên Windows Event Log hoặc file `.evtx` offline, tự động giải mã PowerShell Base64, lập bản đồ MITRE ATT&CK, dựng Cây Tiến trình & chụp điểm bám trụ máy (Persistence), xuất Báo cáo An ninh HTML tương tác — **thuần PowerShell 5.1+**, **không cần Docker, Node.js hay Python** *(kèm tùy chọn triển khai ELK/Kibana 3-container chỉ với 1 lệnh)*.

[🇬🇧 English](README.md) | [🇻🇳 Tiếng Việt](README_VN.md)

[![Release](https://img.shields.io/badge/Version-v1.0.0-blue?style=flat-square)](CHANGELOG.md)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell)](https://docs.microsoft.com/en-us/powershell/)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11%20%7C%20Server-0078D6?style=flat-square&logo=windows)](https://www.microsoft.com/windows)
[![Tests](https://img.shields.io/badge/Pester%20Tests-47%2F47%20Passing-2ea44f?style=flat-square)](tests/Unit/)
[![Zero Dependencies](https://img.shields.io/badge/Phụ%20thuộc%20cục%20bộ-0%20(Thuần%20.NET)-10b981?style=flat-square)](#khởi-chạy-trong-10-giây)
[![License](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

---

## Tại sao dùng WinLogCollector?

Windows ghi hàng nghìn sự kiện bảo mật mỗi giờ — đăng nhập sai hàng loạt, PowerShell chạy mã hóa ẩn, cài đặt Service lạ, thêm tài khoản vào nhóm Administrators — nhưng:
- **Windows Event Viewer** quá chậm và rời rạc khi điều tra sự cố (không có rule phát hiện, không giải mã Base64, không có cây tiến trình hay báo cáo).
- **Agent SIEM như Winlogbeat** bắt buộc dựng nguyên cụm Elasticsearch + Kibana mới xem được cảnh báo đầu tiên.
- **Công cụ DFIR dòng lệnh (Hayabusa / Zircolite)** mạnh khi quét `.evtx` offline nhưng không có Web Console trực tiếp trên máy, không chụp Persistence hệ thống và không kiêm luôn việc đẩy log sang ELK.

**WinLogCollector lấp đúng khoảng trống đó:** bấm đúp 1 file duy nhất để mở **Web Console SOC & DFIR trên `localhost`** sau ~1.3 giây — và khi cần lưu trữ dài hạn, mở rộng lên **ELK 3-container + Kibana SOC Dashboard dựng sẵn** chỉ với 1 lệnh.

---

## Khởi chạy trong 10 giây

**Yêu cầu**: Windows 10/11 hoặc Windows Server (PowerShell 5.1+ tích hợp sẵn). **Không cần Admin, Docker, Node.js hay Python** để bắt đầu.

```powershell
git clone https://github.com/pthanhbinh1654/winlogcollector.git
cd winlogcollector

# Mở Web Console SOC & DFIR cục bộ (tự mở http://localhost:8765)
.\Main.ps1
```

Hoặc bấm đúp trực tiếp file **`Start-WinLogCollector.bat`**.

> [!TIP]
> **Muốn xem đầy đủ sức mạnh trong 3 giây ngay cả khi máy đang sạch?**
> Trong Web Console, bấm nút **`Demo Tấn công`** — hệ thống nạp chuỗi Kill Chain 8 bước chân thực (Brute-Force → RDP → Word sinh CMD → PowerShell Base64 → `certutil` LOLBin → cài Service/Task bám trụ → tạo Backdoor Admin → tắt Defender → xóa Audit Log `1102`) để bạn trải nghiệm ngay Ma trận MITRE ATT&CK, hộp giải mã Base64, Cây Tiến trình, Entity Pivot và Báo cáo HTML tương tác.

### Tùy chọn nâng cao — Cài đặt ELK 3-Container + Tự động Import Kibana Dashboard

Chỉ cần chạy nếu bạn muốn lưu log dài hạn và tìm kiếm KQL trên Kibana (cần Docker Desktop hoặc WSL2 Docker):

```powershell
powershell -ExecutionPolicy Bypass -File ".\setup-elk.ps1" -SendSeedEvent
```

Lệnh này tự sinh khóa `WINLOG_API_KEY` 256-bit vào `deploy/elk/.env`, khởi chạy 3 container `es01` + `logstash01` + `kibana01` (pin `8.13.4`, chỉ mở trên `127.0.0.1`), cài index template `winlogs-template`, tự động import Dashboard **`WinLogCollector | SOC Security Overview`** vào Kibana và kiểm chứng gửi HTTP Gzip có xác thực.

---

## Tính năng cốt lõi

| Nhóm | Chi tiết triển khai |
|---|---|
| **Engine Phát hiện** | **26 quy tắc** chuẩn Sigma gắn MITRE ATT&CK trong [`rules/windows_soc_rules.json`](rules/windows_soc_rules.json) (`WLC-001`..`WLC-025` + tương quan Brute-Force `WLC-BF-001`), bật/tắt từng rule, **Allowlist** bỏ qua cảnh báo giả, **Incident Triage** (`Open` / `Investigating` / `Resolved` / `FalsePositive`) |
| **Kết luận, Thực tế Máy & DFIR** | **Khối Kết luận 5 giây + Bức tranh Thực tế của Máy (lỗi hệ thống 24h, tài khoản Admin & Startup rủi ro, kiểm tra thật Defender/Firewall/Audit 4688/PS 4104/Sysmon %) + Hướng dẫn 2 chiều Bình thường vs Nguy hiểm trên mọi cảnh báo + Checklist Copy-Paste an toàn**, **Giải mã Base64 tự động**, **Ma trận MITRE (tự thu gọn khi sạch)**, **Cây Tiến trình**, **Entity Pivot** & **Rarity Stacking** |
| **Đa nguồn dữ liệu** | Quét trực tiếp Windows Event Log (không cần Admin + nút 1-click nâng quyền mở kênh `Security`), **Quét file / thư mục `.evtx` offline**, **Chụp nhanh Persistence hệ thống** (`Run/RunOnce`, Scheduled Tasks ngoài Microsoft, Services ngoài `System32`, Local Admins), và **Demo Tấn công 1-Click** |
| **Báo cáo & Cảnh báo** | **Báo cáo An ninh HTML Tương tác Offline** (tìm kiếm, lọc mức độ & MITRE, Cây Tiến trình, lệnh Base64 đã giải mã — không CDN ngoài, chống XSS) + cảnh báo thời gian thực miễn phí qua **Discord Webhook** & **Telegram Bot** |
| **Đẩy ELK / SIEM (Tùy chọn)** | Thu thập streaming `EventLogReader`, đóng gói ZIP nguyên tử + kiểm tra SHA-256 trước khi gửi **HTTP Gzip NDJSON + 256-bit API Key**, **Hàng chờ (Queue) / Backoff / Cách ly (Quarantine)** an toàn khi mất mạng, Windows Task Scheduler (`SYSTEM`), giữ tương thích `-LegacyGui` và `-Silent` |

---

## So sánh với các công cụ cùng lĩnh vực

| Tiêu chí | **WinLogCollector** | **Hayabusa** | **Zircolite** | **Winlogbeat** | **Event Viewer** |
|---|:---:|:---:|:---:|:---:|:---:|
| Không cần cài đặt (thuần PowerShell Windows) | ✅ | Tải file thực thi | Python / binary | Cài dịch vụ | ✅ |
| Web Console tương tác trực tiếp (`localhost`) | ✅ | ❌ (CLI) | ❌ (CLI) | ❌ | Giao diện MMC |
| Quét Live Windows + file `.evtx` offline | ✅ | ✅ | ✅ | Chỉ Live | ✅ |
| Tự động giải mã PowerShell Base64 | ✅ | Một phần (rule) | ❌ | ❌ | ❌ |
| Ma trận MITRE Heatmap & Cây Tiến trình | ✅ | Tóm tắt / HTML | HTML Viewer | Chỉ trên Kibana | ❌ |
| Chụp nhanh Điểm bám trụ (Persistence) | ✅ | ❌ | ❌ | ❌ | ❌ |
| Báo cáo HTML tương tác độc lập offline | ✅ | ✅ (`-H`) | ✅ (Viewer) | ❌ | ❌ |
| Tùy chọn đẩy ELK + Queue/Quarantine chống mất log | ✅ (3-container) | ❌ | ❌ | ✅ (Elastic) | ❌ |
| Cảnh báo Discord / Telegram tích hợp sẵn | ✅ | ❌ | Template webhook | Trả phí / Kibana | ❌ |
| **Đánh đổi thẳng thắn** | Thuần PS (~158 ev/s) — hợp triage máy trạm, SMB & homelab SOC | Tốc độ Rust + 3,000+ Sigma rules — hợp kho `.evtx` nhiều GB | Hệ sinh thái Sigma CLI mạnh | Mạnh nhất cho hệ thống lớn đã có sẵn Elastic | Chỉ để xem log thô |

---

## Kiến trúc hệ thống

```mermaid
flowchart LR
    subgraph Sources ["1. Nguồn dữ liệu (Không cần Docker)"]
        S1["Windows Event Log trực tiếp\n(Security, System, PowerShell,\nDefender, Sysmon, TaskScheduler)"]
        S2["File / Thư mục .evtx Offline\n(Điều tra sự cố DFIR)"]
        S3["Persistence máy hiện tại\n(RunKeys, Tasks, Services, Admins)"]
    end

    subgraph Engine ["2. Engine SOC & DFIR Cục bộ (Thuần PowerShell 5.1+)"]
        E1["Sigma-Compatible Rule Engine\n(rules/*.json + Allowlist + Triage)"]
        E2["Giải mã Base64 tự động &\nCây Tiến trình / Entity Pivot"]
        E3["Web Console cục bộ\n(http://localhost:8765 · CSRF)"]
        E4["Báo cáo HTML tương tác Offline\n& Webhook Discord/Telegram"]
    end

    subgraph SIEM ["3. ELK / SIEM 3-Container (Tùy chọn)"]
        Q["ZIP nguyên tử + SHA-256\nQueue Backoff & Quarantine"]
        L["Logstash (:8080)\nHTTP Gzip + 256-bit API Key"]
        ES["Elasticsearch (:9200)\nwinlogs-*"]
        KB["Kibana (:5601)\nDashboard SOC tự động import"]
    end

    S1 --> E1
    S2 --> E1
    S3 --> E3
    E1 --> E2 --> E3
    E2 --> E4
    S1 -.->|Tùy chọn đẩy SIEM| Q -->|POST gzip NDJSON| L --> ES --> KB

    style Sources fill:#0f172a,stroke:#38bdf8,color:#f8fafc
    style Engine fill:#111827,stroke:#10b981,color:#f8fafc
    style SIEM fill:#1e1b4b,stroke:#8b5cf6,color:#f8fafc
```

---

## Số liệu Benchmark đo thực tế

Tất cả số liệu dưới đây được đo trực tiếp trên Windows 11 với Windows PowerShell 5.1 tích hợp sẵn (không ước lượng):

| Tác vụ | Kết quả đo thực tế | Ghi chú |
|---|---:|---|
| Khởi động Web Console (`Main.ps1` → HTTP 200) | **1.27 giây** (`1,272 ms`) | RAM chờ (idle): **129.8 MB** |
| Phân tích kịch bản Demo Attack (26 rule) | **570 ms** | 14 phát hiện, 7 MITRE Tactics, 4 lệnh Base64 tự giải mã |
| Xuất Báo cáo An ninh HTML tương tác offline | **65 ms** | Kích thước **28.8 KB** (chạy hoàn toàn không cần mạng) |
| Quét file `.evtx` offline (3,000 sự kiện / 7.2 MB) | **18.9 giây** (`~158 sự kiện/s`) | RAM đỉnh: **180.9 MB** (26 rule + trích xuất thực thể & độ hiếm) |
| Chụp nhanh Persistence máy hiện tại | **1.36 giây** (`1,356 ms`) | 20 RunKeys, 19 Scheduled Tasks, 35 Services ngoài System32 |
| Tỷ lệ nén HTTP Gzip NDJSON (400 sự kiện thật) | **Tiết kiệm 94.4%** | `678 KB` NDJSON thô → `37.6 KB` payload nén |
| Bộ kiểm thử tự động (`tests/Unit/`) | **44 / 44 pass** | 0 lỗi, 0 cảnh báo PSScriptAnalyzer, đã qua Cleanroom đường dẫn Unicode & 0 lỗi Chrome DevTools |

---

## Các chế độ dòng lệnh

```powershell
# Mặc định: Mở Web Console tại http://localhost:8765
powershell -ExecutionPolicy Bypass -File ".\Main.ps1"

# Chỉ định cổng riêng / chạy không tự mở trình duyệt
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -Port 9000 -NoBrowser

# Chạy ngầm đẩy ELK (dành cho Windows Task Scheduler quyền SYSTEM)
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -Silent

# Giao diện desktop WinForms cũ
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -LegacyGui
```

---

## Bảo mật, Ranh giới & Giới hạn đã biết

- **Mặc định chỉ mở trên máy cục bộ**: Web Console chỉ lắng nghe `http://localhost:<port>/` và bảo vệ mọi API ghi bằng CSRF token theo phiên (`X-WinLog-Token`).
- **Ranh giới Lab vs Production**: Stack ELK tùy chọn tắt xác thực nội bộ Elasticsearch (`xpack.security.enabled=false`) và chỉ bind chặt trên `127.0.0.1` cho mục đích lab/máy trạm cá nhân, đồng thời xác thực tầng nhận Logstash bằng khóa ngẫu nhiên 256-bit (`WINLOG_API_KEY`). Nếu triển khai Production đa máy, cần đặt Logstash sau TLS/HTTPS — xem chi tiết tại [`SECURITY.md`](SECURITY.md) và [`docs/ELK_SETUP.md`](docs/ELK_SETUP.md).
- **Giới hạn đã biết**:
  - **Không thay thế Antivirus/EDR chặn trực tiếp**: WinLogCollector là công cụ soi nhật ký & điều tra sự cố theo yêu cầu/định kỳ, không chặn syscall thời gian thực ở tầng kernel.
  - **Điểm mù mặc định của Windows**: Windows mặc định tắt ghi `CommandLine` trong Event `4688`, tắt ScriptBlock Logging toàn phần (`4104`) và chưa có `Sysmon` — công cụ đọc trực tiếp Registry/OS để báo đúng `% độ phủ thật`.
  - **Tốc độ thuần PowerShell (~158 sự kiện/s)**: Rất gọn cho triage máy trạm, homelab & SMB; với kho `.evtx` nhiều GB doanh nghiệp nên kết hợp thêm Hayabusa (Rust).

### Xử lý nhanh các vướng mắc thường gặp

| Tình huống | Nguyên nhân & Cách xử lý |
|---|---|
| Kênh `Security` báo bị khóa (`BLINDSPOT`) | Tài khoản User thường không có quyền đọc kênh `Security`. Bấm nút **Nâng quyền Admin** ở thanh bên trái, hoặc bấm **Demo Tấn công** để xem đủ tính năng không cần Admin. |
| Quét `.evtx` báo lỗi khi trỏ thẳng vào `System32\winevt\Logs\*.evtx` | Windows khóa file log sống trong thư mục hệ thống. Dùng nút **Quét Máy Live** cho máy hiện tại, hoặc export ra trước bằng `wevtutil epl Application .\sample.evtx`. |
| Cổng `8765` đang bị ứng dụng khác chiếm | Công cụ tự động dò cổng trống tiếp theo (`8765–8779`), hoặc chạy kèm `-Port 9000`. |
| Cài ELK lần đầu chờ Kibana > 60 giây | Lần khởi động nguội đầu tiên của Kibana `8.13.4` mất khoảng 75–90 giây trước khi tự import Dashboard; có thể chạy lại `.\setup-elk.ps1 -SendSeedEvent` an toàn. |

---

## Kiểm thử & Đóng góp

```powershell
# Chạy toàn bộ 39 bài test đơn vị (tương thích cả Pester 3.4 trên PS 5.1 và Pester 5+)
Invoke-Pester -Path ".\tests\Unit"
```

Xem hướng dẫn đóng góp rule Sigma mới tại [`CONTRIBUTING.md`](CONTRIBUTING.md) và lịch sử phiên bản tại [`CHANGELOG.md`](CHANGELOG.md).

## Giấy phép

MIT License — xem [`LICENSE`](LICENSE).

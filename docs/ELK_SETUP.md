# ELK Stack Setup Guide (3-Container HTTP Gzip + API Key)

Tài liệu hướng dẫn triển khai nhanh hệ thống **3-Container ELK Stack (Elasticsearch, Logstash HTTP Ingest, Kibana)** cho **WinLogCollector v0.5.0** — loại bỏ hoàn toàn SFTP/OpenSSH và container giải nén trung gian.

---

## Kiến trúc Pipeline

```
[Windows Agent (Pure PowerShell)]
    │  EventLogReader + XPath (RecordID Checkpoint)
    ▼
[Local ZIP Archive + SHA-256 Manifest]  <-->  [Offline Queue + Backoff + Quarantine]
    │  Verify SHA-256 -> HTTP POST (gzip NDJSON + Basic Auth API Key)
    ▼
[Docker Stack — all ports bound strictly to 127.0.0.1]
 ├── logstash01 (:8080)  ──► Authenticates WINLOG_API_KEY, flattens EventData, strips RawXml
 ├── es01       (:9200)  ──► Stores winlogs-YYYY.MM.DD (with winlogs-template date_detection=false)
 └── kibana01   (:5601)  ──► Visualizes & searches logs at http://127.0.0.1:5601
```

---

## Cài đặt 1 lệnh (Khuyên dùng)

Mở PowerShell tại thư mục gốc của repo (không bắt buộc quyền Administrator nếu dùng Docker Desktop):

```powershell
powershell -ExecutionPolicy Bypass -File ".\setup-elk.ps1" -SendSeedEvent
```

Script tự động thực hiện:
1. Sinh `WINLOG_API_KEY` ngẫu nhiên 256-bit lưu vào `deploy/elk/.env` (git-ignored).
2. Tự phát hiện **Docker Desktop trên Windows** (tự fallback sang **WSL2 Docker** nếu Docker Desktop chưa mở).
3. Khởi động 3 container (`es01`, `logstash01`, `kibana01`) với toàn bộ cổng gắn về `127.0.0.1` và healthcheck đầy đủ.
4. Cài đặt Index Template `winlogs-template` (`date_detection: false`) vào Elasticsearch để tránh lỗi mapping trên trường `EventData.Data0`.
5. Tự tạo/cập nhật `config.json` khớp với `EndpointUrl` và `ApiKey`.
6. Kiểm tra xác thực HTTP 200 với Logstash và gửi 1 sự kiện mẫu (`-SendSeedEvent`).

---

## Cài đặt thủ công (Docker Desktop / Linux / WSL2)

```bash
cd deploy/elk
cp .env.example .env
# Sửa WINLOG_API_KEY trong .env thành chuỗi ngẫu nhiên dài tối thiểu 32 ký tự
docker compose -f docker-compose.elk.yml --env-file .env up -d
```

Sau đó sao chép `config/config.example.json` thành `config.json`, điền `Remote.ApiKey` khớp với `WINLOG_API_KEY` trong `deploy/elk/.env`, rồi chạy `Start-WinLogCollector.bat`.

---

## Lưu ý khi dùng Docker Engine thuần trên WSL2 (không dùng Docker Desktop)

Nếu bạn chạy Docker bên trong WSL2 mà không bật `systemd`, Windows WSL2 có thể tự tắt distro sau vài giây khi đóng terminal WSL. Để giữ Docker chạy ổn định, hãy thêm vào `/etc/wsl.conf` trong WSL rồi chạy `wsl --shutdown`:

```ini
[boot]
systemd=true
```

---

## Xử lý sự cố thường gặp

| Hiện tượng | Nguyên nhân | Cách khắc phục |
|---|---|---|
| `HTTP 401` khi kiểm tra xác thực | `ApiKey` trong `config.json` không khớp `WINLOG_API_KEY` trong `deploy/elk/.env` | Bấm **Đọc từ deploy/elk/.env** ở Mục 4 trên GUI hoặc chạy lại `setup-elk.ps1` |
| Không kết nối được `127.0.0.1:8080` | Logstash đang khởi động JVM (~30–45s) hoặc Docker dừng | Chờ 30s rồi bấm *Kiểm tra cổng TCP*; kiểm tra `docker ps` |
| `400 document_parsing_exception` trên `EventData.Data0` | Index cũ chưa áp dụng `winlogs-template` | Chạy lại `setup-elk.ps1` để cài `winlogs-template` (`date_detection: false`) |

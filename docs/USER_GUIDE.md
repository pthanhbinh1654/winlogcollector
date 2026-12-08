# Visual User Guide (Web Console v1.5.0)

WinLogCollector's Web Console (`http://localhost:8765`) is organized into **3 focused tabs** in the left sidebar, led by a calm **Step 1 → Step 2 → Step 3** investigation workflow designed so both SOC analysts and IT admins can reach an honest conclusion in seconds.

---

## Tab 1 — Machine Triage (`1. Kiểm tra máy`)

### Step 1: Select Data Source & Time Window
- **Data Source**:
  - **`Máy tính này` (Live PC)**: Scans active Windows Event Logs (`Security`, `System`, `Application`, `PowerShell/Operational`, `Windows Defender`, `Sysmon`, `TaskScheduler`).
  - **`File .evtx offline`**: Paste the path to a single exported `.evtx` file or a folder of `.evtx` files for forensic triage without needing Admin privileges.
  - **`Chạy thử mẫu tấn công` (Demo Attack)**: Loads an 8-stage synthetic Windows Kill Chain in-memory (isolated from your real host case record) so you can inspect every feature on a clean machine.
- **Time Window**: Quick presets (`1 giờ`, `6 giờ`, `24 giờ`, `7 ngày`) or **`Tùy chỉnh`** (`From → To` date/time picker with instant inline validation, up to 90 days).

### Step 2: 5-Second Verdict, Host Reality Brief & Findings Accordion

![Step 2 Verdict, Host Reality Brief & 2-Sided Findings Triage](screenshots/01-verdict-and-findings.png)

- **Honest Verdict & Blind-Spot Transparency**: Never shows a misleading green "100% Safe" badge when key visibility is missing (e.g., `Security` log locked, `4688` CommandLine disabled, or `4104` ScriptBlock logging off). Displays exact **`Độ phủ giám sát thật (%)`** read directly from Windows OS/Registry posture.
- **Host Reality Brief**: Even on a clean machine with `0` alerts, Step 2 shows real operational truth:
  - Live **Windows Defender** (`Get-MpComputerStatus`/`WinDefend`) & **Firewall** (`mpssvc` + 3 profiles + GPO) status
  - **Local Administrators** & **Risky Startup/Service** indicator (clickable pill jumps directly to risky Persistence entries)
  - **System/App stability** (errors, warnings, unexpected shutdowns & top failing providers)
- **Collapsible Findings Accordion**: Click any finding row to inspect raw evidence, auto-decoded Base64 payload, **2-sided guidance (`Bình thường khi` vs. `Nguy hiểm thật khi`)**, remediation steps, clickable Entity Pivot chips, Triage status (`Mới` / `Đang xem` / `Đã xử lý` / `Báo động giả`), and 1-click **Allowlist**.

### Step 3: NIST SP 800-61 Playbook, ISO 27035 Case Handoff & Offline HTML Report

![Step 3 NIST SP 800-61 Playbook & ISO 27035 Case Handoff](screenshots/02-playbook-iso-case.png)

- **Actionable Playbook (NIST SP 800-61)**: Prioritized containment, eradication, recovery, evidence preservation, and blind-spot closure steps (`Cô lập`, `Gỡ bám trụ`, `Khôi phục`, `Lưu chứng cứ`, `Đóng điểm mù`) with persistent completion checkboxes and PowerShell-safe copy-paste commands (`net.exe`, `sc.exe`, `netsh.exe` — sanitized against log command injection).
- **ISO 27035 Case Handoff**: Record disposition (`True Positive`, `False Positive`, `Escalate`, `Benign`), analyst name, and handoff notes. Live host cases persist to disk while Demo cases remain isolated in memory.
- **Interactive Offline HTML Report**: Click **`Xem báo cáo HTML`** or **`Tải báo cáo HTML (.html)`** to generate a single self-contained `.html` file (~29 KB, zero external CDN) embedding your verdict, case handoff notes, interactive MITRE filters, Process Tree, and decoded Base64 payloads.

### Advanced Technical Panel (MITRE ATT&CK Heatmap & Attack Story)

![Attack Story, Entity Pivot & 9-Tactic MITRE ATT&CK Heatmap](screenshots/03-mitre-attack-heatmap.png)

Collapsed by default to keep the main view calm; expand **`Xem thêm phân tích kỹ thuật chuyên sâu`** to inspect:
- **Chronological Attack Story** & suspect entity chips
- **Interactive 9-Tactic MITRE ATT&CK Heatmap** (click any technique cell like `T1059.001` or `T1070.001` to filter Step 2 findings)
- **Event Timeline** & **Channel Distribution** charts

---

## Tab 2 — Deep Dive & Host Inspection (`2. Soi sâu sự kiện`)

![Process Tree & Auto-Decoded Base64 PowerShell](screenshots/04-process-tree-base64.png)

Switch across 4 focused forensic sub-tabs (plus 1-click **Export CSV / JSONL**):
1. **`Sự kiện chi tiết`**: Searchable raw event table filterable by severity and Event Log channel.
2. **`Cây tiến trình` (Process Tree)**: Reconstructs `Event 4688` / `Sysmon 1` parent-child chains (`WINWORD.EXE → cmd.exe → powershell.exe → certutil.exe`) with anomaly badges (`Office->Shell`, `Base64 Encoded`, `High-Risk Path`, `LOLBin`) and inline **Auto-Decoded Base64** payloads.
3. **`Thực thể & Độ hiếm` (Entity Pivot & Rarity Stacking)**: Click any User, Source IP, Process, or Service to open the slide-over inspector showing every related finding and raw event; sorted rarest-first (`Count=1` at top) to surface outliers.
4. **`Tự khởi động (Persistence)`**: Live host snapshot of `Run/RunOnce` Registry keys, non-Microsoft Scheduled Tasks, non-System32 Services, and Local Administrators — sorted risky-first with a **`Chỉ hiện mục rủi ro`** filter.

---

## Tab 3 — Settings, Rules, Alerts & ELK (`3. Cài đặt & ELK`)

- **Rules & Allowlist**: Search, enable/disable individual Sigma rules in [`rules/windows_soc_rules.json`](../rules/windows_soc_rules.json), and manage persistent Allowlist suppressions.
- **Real-Time Alerting**: Configure free **Discord Webhook** or **Telegram Bot** notifications for `High`/`Critical` active alerts (resolved/false-positive findings are automatically suppressed).
- **Optional ELK Shipper & Task Scheduler**: Configure `EndpointUrl`, `WINLOG_API_KEY` (1-click load from `deploy/elk/.env`), inspect offline Queue/Quarantine archives, review run history, and manage automated Windows Task Scheduler jobs.

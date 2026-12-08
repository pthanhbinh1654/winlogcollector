# Architecture, Detection Pipeline & Benchmarks

## 1. System Architecture

WinLogCollector is built as a **zero-dependency local Windows application** in native **PowerShell 5.1+ / .NET Framework** (`System.Net.HttpListener`, `System.Diagnostics.Eventing.Reader.EventLogReader`, `System.IO.Compression`), with an optional 3-container ELK/SIEM shipping tier.

```mermaid
flowchart LR
    subgraph Sources ["1. Data Sources (Zero Docker)"]
        S1["Live Windows Channels\n(Security, System, PowerShell,\nDefender, Sysmon, TaskScheduler)"]
        S2["Offline .evtx Files / Folders\n(Forensic Acquisitions)"]
        S3["Live Host Reality & Persistence\n(OS Posture, RunKeys, Tasks, Services, Admins)"]
    end

    subgraph Engine ["2. Local-First SOC & DFIR Engine (Pure PowerShell 5.1+)"]
        E1["Sigma-Compatible Rule Engine\n(25 JSON Rules + Brute-Force + Allowlist + Triage)"]
        E2["Auto Base64 Decoder,\nProcess Tree, Entity Pivot & Rarity"]
        E3["Local Web Console\n(http://localhost:8765 · CSRF · CSP)"]
        E4["NIST Playbook, ISO 27035 Case,\nOffline HTML Report & Discord/Telegram"]
    end

    subgraph SIEM ["3. Optional 3-Container ELK / SIEM"]
        Q["Atomic ZIP + SHA-256\nOffline Queue & Quarantine"]
        L["Logstash (:8080)\nHTTP Gzip + 256-bit API Key"]
        ES["Elasticsearch (:9200)\nwinlogs-*"]
        KB["Kibana (:5601)\nAuto-Imported SOC Dashboard"]
    end

    S1 --> E1
    S2 --> E1
    S3 --> E3
    E1 --> E2 --> E3
    E2 --> E4
    S1 -.->|Optional Shipper| Q -->|POST gzip NDJSON| L --> ES --> KB

    style Sources fill:#0f172a,stroke:#38bdf8,color:#f8fafc
    style Engine fill:#111827,stroke:#10b981,color:#f8fafc
    style SIEM fill:#1e1b4b,stroke:#8b5cf6,color:#f8fafc
```

---

## 2. Key Architectural Decisions & Trade-Offs

| Component | Design Choice | Why & Trade-Off |
|---|---|---|
| **Runtime** | Pure PowerShell 5.1+ & built-in `.NET` | Zero installation footprint on any Windows 10/11/Server host. Trade-off: ~158 events/s throughput vs. compiled Rust (Hayabusa) on multi-GB `.evtx` archives. |
| **Web Server** | `System.Net.HttpListener` (`src/Web/WebServer.ps1`) | Eliminates Node.js/Python dependencies; binds strictly to `http://localhost:<port>/`, enforces `X-WinLog-Token` CSRF header, `X-Frame-Options: DENY`, and `CSP: frame-ancestors 'none'`. |
| **Detection Engine** | External JSON rules (`rules/windows_soc_rules.json`) + `ThreatDetector.ps1` | 25 Sigma-compatible rules (`WLC-001`..`WLC-025`) + dynamic Brute-Force correlation (`WLC-BF-001`/`WLC-BF-LOW`). Supports backtick de-obfuscation, `4688` + `Sysmon 1` parity, and UTF-16LE/UTF-8 Base64 decoding without arbitrary comment bypasses. |
| **Honest Host Reality** | `Get-WinLogHostReality` | Directly queries Defender (`Get-MpComputerStatus`/`WinDefend`), Firewall (`mpssvc` + 3 profiles + GPO), Audit `4688` CommandLine, PS 5.1/7 `4104` ScriptBlock, and Sysmon so visibility gaps are reported honestly (`BLINDSPOT` + `VisibilityPct %`) instead of faking a green "Safe" status. |
| **SIEM Transport** | Streaming `EventLogReader` → Atomic ZIP + SHA-256 → HTTP Gzip NDJSON | Replaced legacy 5-container SFTP + Alpine sidecar with a 3-container ELK stack authenticated by a generated 256-bit `WINLOG_API_KEY`, achieving **94.4% wire compression** while retaining offline Queue, exponential backoff, and Quarantine. |

---

## 3. Measured Benchmarks

All figures below were measured directly on a Windows 11 desktop running built-in Windows PowerShell 5.1:

| Operation | Measured Result | Notes |
|---|---:|---|
| Web Console cold start (`Main.ps1` → HTTP 200) | **1.27 s** (`1,272 ms`) | Idle process RAM: **129.8 MB** |
| Built-in Demo Attack Kill-Chain analysis (26 rules) | **570 ms** | 14 findings, 7 MITRE Tactics, 4 decoded Base64 payloads |
| Interactive Offline HTML Security Report export | **65 ms** | **28.8 KB** self-contained file (offline JS + CSS, zero CDN) |
| Offline `.evtx` forensic scan (3,000 events / 7.2 MB) | **18.9 s** (`~158 ev/s`) | Peak Working Set RAM: **180.9 MB** across 26 rules + entity/rarity extraction |
| Live Host Persistence Snapshot | **1.36 s** (`1,356 ms`) | 20 RunKeys, 19 Tasks, 35 non-System32 Services, Local Admins |
| HTTP Gzip NDJSON compression (400 real events) | **94.4% savings** | `678 KB` raw NDJSON → `37.6 KB` gzipped payload |
| Automated unit test suite (`tests/Unit/`) | **47 / 47 passed** | 0 failed, 0 `PSScriptAnalyzer` errors/warnings, Unicode cleanroom & Chrome CDP verified |

---

## 4. Project Structure

```text
Main.ps1                          # Entry point (Web Console default, -Port, -NoBrowser, -Silent, -LegacyGui)
Start-WinLogCollector.bat         # Hidden double-click launcher (space/quote/Unicode path safe)
setup-elk.ps1                     # Optional 1-click 3-container ELK + Kibana Dashboard provisioner
rules/
└── windows_soc_rules.json        # 25 external Sigma-compatible MITRE ATT&CK rules (with 2-sided guidance)
src/
├── Core/
│   ├── ThreatDetector.ps1        # Rule engine, Base64 decoder, Host Reality, MITRE, Process Tree, EVTX, Persistence, NIST Playbook, HTML Report
│   ├── LogCollector.ps1          # Streaming EventLogReader & XPath RecordId checkpoint engine
│   ├── LogUploader.ps1           # Atomic ZIP + SHA-256 verify + HTTP Gzip NDJSON + Queue/Backoff/Quarantine
│   └── Orchestrator.ps1          # Version 1.5.0, config auto-bootstrap, cycle mutex lock & run history
├── Web/
│   ├── WebServer.ps1             # Native .NET HttpListener + CSRF/CSP-hardened 30-route REST API
│   └── static/                   # Zero-build 3-tab SOC & DFIR UI (index.html, styles.css, app.js)
├── Gui/MainWindow.ps1            # Legacy WinForms desktop UI (-LegacyGui)
└── Utils/                        # Logger (30-day retention), Security (preflight/validator), Helpers
deploy/elk/                       # Optional 3-container ELK (Compose, Logstash pipeline, Kibana NDJSON)
docs/                             # SETUP.md, USER_GUIDE.md, ARCHITECTURE.md, ELK_SETUP.md & screenshots/
tests/Unit/                       # 47 Pester unit & regression tests (compatible with Pester 3.4 & 5+)
```

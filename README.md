# WinLogCollector

> **Local-First Windows SOC & DFIR Web Console** — hunt threats across live Windows Event Logs or offline `.evtx` files, auto-decode Base64 PowerShell, map MITRE ATT&CK kill chains, inspect Process Trees & Host Persistence, and export interactive offline HTML reports — in **100% native PowerShell 5.1+** with **zero Docker, Node.js, or Python required** *(plus an optional 1-click 3-container ELK/Kibana SIEM)*.

[🇬🇧 English](README.md) | [🇻🇳 Tiếng Việt](README_VN.md)

[![Release](https://img.shields.io/badge/Version-v1.0.0-blue?style=flat-square)](CHANGELOG.md)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell)](https://docs.microsoft.com/en-us/powershell/)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11%20%7C%20Server-0078D6?style=flat-square&logo=windows)](https://www.microsoft.com/windows)
[![Tests](https://img.shields.io/badge/Pester%20Tests-47%2F47%20Passing-2ea44f?style=flat-square)](tests/Unit/)
[![Zero Dependencies](https://img.shields.io/badge/Local%20Dependencies-Zero%20(Built--in%20.NET)-10b981?style=flat-square)](#quick-start-10-seconds)
[![License](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

---

## Why WinLogCollector?

Windows records thousands of critical security events every hour — brute-force attempts, encoded PowerShell cradles, suspicious services, privilege escalations — yet:
- **Windows Event Viewer** is painful for incident triage (no threat rules, no Base64 decoding, no process trees, no reports).
- **SIEM agents like Winlogbeat** require deploying and maintaining an entire Elasticsearch + Kibana cluster before you see a single alert.
- **DFIR CLI tools like Hayabusa / Zircolite** are great for offline `.evtx` triage, but don't provide a live interactive local Web Console, host persistence snapshot, or optional SIEM forwarding.

**WinLogCollector bridges the gap:** double-click one file, get a modern **localhost SOC & DFIR Web Console** in ~1.3 seconds — and optionally scale to a **3-container ELK + pre-built Kibana SOC Dashboard** with one command whenever you need long-term retention.

---

## Quick Start (10 Seconds)

**Prerequisites**: Windows 10/11 or Windows Server (built-in PowerShell 5.1+). **No Admin, Docker, Node.js, or Python needed** to start.

```powershell
git clone https://github.com/pthanhbinh1654/winlogcollector.git
cd winlogcollector

# Launch Local-First SOC & DFIR Web Console (auto-opens http://localhost:8765)
.\Main.ps1
```

Or simply double-click **`Start-WinLogCollector.bat`**.

> [!TIP]
> **Want to see every feature in 3 seconds on a clean PC?**
> Open the Web Console and click **`Demo Tấn công` (Demo Attack)** — it loads a realistic 8-stage Windows Kill Chain (Brute-Force → RDP → Word spawning CMD → Base64 PowerShell cradle → `certutil` LOLBin → Service/Task persistence → Backdoor Admin → Defender disabled → Audit Log `1102` cleared) so you can explore the MITRE ATT&CK Heatmap, Auto-Decoded Base64, Process Tree, Entity Pivot, and Interactive HTML Report immediately.

### Optional — 1-Click 3-Container ELK / SIEM + Kibana SOC Dashboard

Only needed if you want centralized long-term log storage & KQL search (requires Docker Desktop or WSL2 Docker):

```powershell
powershell -ExecutionPolicy Bypass -File ".\setup-elk.ps1" -SendSeedEvent
```

This single command generates a random 256-bit `WINLOG_API_KEY` into `deploy/elk/.env`, starts `es01` + `logstash01` + `kibana01` (pinned `8.13.4`, bound strictly to `127.0.0.1`), installs the `winlogs-template` index template, auto-imports `WinLogCollector | SOC Security Overview` into Kibana, and verifies authenticated HTTP Gzip ingestion live.

---

## Core Capabilities

| Category | Features Included |
|---|---|
| **Detection Engine** | 26 MITRE ATT&CK-mapped Sigma-compatible rules in [`rules/windows_soc_rules.json`](rules/windows_soc_rules.json) (`WLC-001`..`WLC-025` + dynamic Brute-Force `WLC-BF-001`), per-rule toggle, persistent **Allowlist**, and **Incident Triage Workflow** (`Open` / `Investigating` / `Resolved` / `FalsePositive`) |
| **Executive Verdict, Host Reality & DFIR** | **5-Second Plain-Language Verdict + Real Host Reality Brief (24h Stability, Local Admins/Startup, Live OS Defender/Firewall/Audit/Sysmon Visibility %) + 2-Sided Benign vs Malicious Guidance on every alert + Prioritized PowerShell-Safe Action Checklist**, **Auto Base64 / `-EncodedCommand` Decoder**, **MITRE ATT&CK Heatmap (auto-collapses when clean)**, **Process Tree** (`4688`/`Sysmon 1`), **1-Click Entity Pivot** & **Rarity Stacking** |
| **Multi-Source Input** | Live Windows Event Logs (non-admin ready + 1-click UAC elevation for `Security`), **Offline `.evtx` File / Folder Scanner**, **Live Host Persistence Snapshot** (`Run/RunOnce` keys, non-Microsoft Tasks, non-System32 Services, Local Admins), and **Built-in 1-Click Demo Attack** |
| **Reporting & Alerting** | **Self-Contained Interactive Offline HTML Security Report** (search, severity & MITRE filters, Process Tree, decoded Base64 — zero external CDN, XSS-hardened) + free real-time **Discord Webhook** & **Telegram Bot** alerts |
| **Optional SIEM Shipper** | Streaming `EventLogReader`, atomic ZIP + SHA-256 pre-send verification, **HTTP Gzip NDJSON + 256-bit API Key**, offline-safe **Queue / Exponential Backoff / Quarantine**, Windows Task Scheduler (`SYSTEM`), and legacy `-LegacyGui` / `-Silent` modes |

---

## How It Compares

| Capability | **WinLogCollector** | **Hayabusa** | **Zircolite** | **Winlogbeat** | **Event Viewer** |
|---|:---:|:---:|:---:|:---:|:---:|
| Zero install / built-in Windows PowerShell | ✅ | Binary download | Python / binary | Service install | ✅ |
| Interactive Local Web Console (`localhost`) | ✅ | ❌ (CLI) | ❌ (CLI) | ❌ | MMC UI |
| Live Windows + Offline `.evtx` scanning | ✅ | ✅ | ✅ | Live only | ✅ |
| Auto Base64 PowerShell decoding | ✅ | Partial (rules) | ❌ | ❌ | ❌ |
| Interactive MITRE Heatmap & Process Tree | ✅ | Summary / HTML | HTML Viewer | Kibana only | ❌ |
| Live Host Persistence Snapshot | ✅ | ❌ | ❌ | ❌ | ❌ |
| Self-contained Interactive HTML Report | ✅ | ✅ (`-H`) | ✅ (Viewer) | ❌ | ❌ |
| Optional ELK Shipper + Offline Queue/Quarantine | ✅ (3-container) | ❌ | ❌ | ✅ (Elastic) | ❌ |
| Built-in Discord / Telegram Alerting | ✅ | ❌ | Webhook templates | Paid / Kibana | ❌ |
| **Honest Trade-Off** | Pure PS (~158 ev/s) — ideal for endpoint triage, SMB & homelab SOC | Rust speed + 3,000+ Sigma rules — best for multi-GB enterprise DFIR | Broad Sigma conversion — best for CLI pipelines | Best for large production fleets with existing Elastic | Built-in OS viewer only |

---

## Architecture

```mermaid
flowchart LR
    subgraph Sources ["1. Data Sources (Zero Docker)"]
        S1["Live Windows Channels\n(Security, System, PowerShell,\nDefender, Sysmon, TaskScheduler)"]
        S2["Offline .evtx Files / Folders\n(Forensic Acquisitions)"]
        S3["Live Host Persistence\n(RunKeys, Tasks, Services, Admins)"]
    end

    subgraph Engine ["2. Local-First SOC & DFIR Engine (Pure PowerShell 5.1+)"]
        E1["Sigma-Compatible Rule Engine\n(rules/*.json + Allowlist + Triage)"]
        E2["Auto Base64 Decoder &\nProcess Tree / Entity Pivot"]
        E3["Local Web Console\n(http://localhost:8765 · CSRF)"]
        E4["Interactive Offline HTML Report\n& Discord/Telegram Webhooks"]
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

## Measured Benchmarks

All figures below were measured directly on a Windows 11 desktop running built-in Windows PowerShell 5.1 (not estimated):

| Operation | Measured Result | Notes |
|---|---:|---|
| Web Console cold start (`Main.ps1` → HTTP 200) | **1.27 s** (`1,272 ms`) | Idle process RAM: **129.8 MB** |
| Built-in Demo Attack Kill-Chain analysis (26 rules) | **570 ms** | 14 findings, 7 MITRE Tactics, 4 decoded Base64 payloads |
| Interactive Offline HTML Security Report export | **65 ms** | **28.8 KB** self-contained file (offline JS + CSS) |
| Offline `.evtx` forensic scan (3,000 events / 7.2 MB) | **18.9 s** (`~158 ev/s`) | Peak Working Set RAM: **180.9 MB** across 26 rules + entity/rarity extraction |
| Live Host Persistence Snapshot | **1.36 s** (`1,356 ms`) | 20 RunKeys, 19 Tasks, 35 non-System32 Services, Local Admins |
| HTTP Gzip NDJSON compression (400 real events) | **94.4% savings** | `678 KB` raw NDJSON → `37.6 KB` gzipped payload |
| Automated unit test suite (`tests/Unit/`) | **44 / 44 passed** | 0 failed, 0 PSScriptAnalyzer errors/warnings, Cleanroom Unicode-path verified, 0 Chrome DevTools errors |

---

## CLI & Modes

```powershell
# Default: Launch Local Web Console on http://localhost:8765
powershell -ExecutionPolicy Bypass -File ".\Main.ps1"

# Custom port / headless server without auto-opening browser
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -Port 9000 -NoBrowser

# Headless ELK collection cycle (for Windows Task Scheduler / SYSTEM)
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -Silent

# Legacy WinForms desktop console
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -LegacyGui
```

<details>
<summary><strong>Exit Codes (<code>-Silent</code> Mode)</strong></summary>

| Exit Code | Meaning |
|---:|---|
| `0` | Cycle completed successfully |
| `10` | Configuration file missing, invalid JSON, or failed validation |
| `11` | Administrator privileges required |
| `12` | Another instance/cycle is already running (mutex lock) |
| `20` | Event Log collection failed on one or more channels |
| `30` | ZIP archive creation failed |
| `40` | Upload failed (archive queued for retry) or queue retry failed |
| `50` | Queue disk limit (`MaxSizeMB`) reached; new collection paused |

</details>

---

## Project Structure

```text
Main.ps1                          # Entry point (Web Console default, -Silent, -LegacyGui)
Start-WinLogCollector.bat         # Double-click launcher
setup-elk.ps1                     # Optional 1-click 3-container ELK + Kibana Dashboard setup
rules/
└── windows_soc_rules.json        # 25 external Sigma-compatible MITRE ATT&CK rules
src/
├── Core/
│   ├── ThreatDetector.ps1        # Rule engine, Base64 decoder, MITRE, Process Tree, EVTX, Persistence, HTML Report
│   ├── LogCollector.ps1          # Streaming EventLogReader & XPath checkpoint engine
│   ├── LogUploader.ps1           # Atomic ZIP + SHA-256 verify + HTTP Gzip + Queue/Quarantine
│   └── Orchestrator.ps1          # Config auto-bootstrap, cycle mutex lock & run history
├── Web/
│   ├── WebServer.ps1             # Native .NET HttpListener + CSRF-protected REST API
│   └── static/                   # Zero-build 4-tab SOC & DFIR UI (index.html, styles.css, app.js)
├── Gui/MainWindow.ps1            # Legacy WinForms desktop UI (-LegacyGui)
└── Utils/                        # Logger (30-day retention), Security (preflight/validator), Helpers
deploy/elk/                       # Optional 3-container ELK (Compose, Logstash pipeline, Kibana NDJSON)
tests/Unit/                       # 39 Pester unit tests (compatible with Pester 3.4 & 5+)
```

---

## Security, Scope & Known Limitations

- **Localhost-only by default**: The Web Console binds strictly to `http://localhost:<port>/` with per-session CSRF token (`X-WinLog-Token`) on all mutating endpoints.
- **Lab vs Production boundary**: The bundled optional ELK stack uses `xpack.security.enabled=false` internally on `127.0.0.1` only (intended for local lab/workstation use) while authenticating Logstash HTTP ingestion with a randomly generated 256-bit `WINLOG_API_KEY`. For multi-host production deployments, place Logstash behind TLS/HTTPS — see [`SECURITY.md`](SECURITY.md) and [`docs/ELK_SETUP.md`](docs/ELK_SETUP.md).
- **Known Limitations**:
  - **Not a real-time AV/EDR blocker**: WinLogCollector is an on-demand / scheduled Windows Event Log & `.evtx` triage tool; it detects and guides response, rather than blocking live kernel syscalls.
  - **Windows default telemetry gaps**: Standard Windows hosts do not enable `Event 4688` CommandLine logging, full `4104` ScriptBlock Logging, or `Sysmon` out of the box — WinLogCollector inspects real OS Registry state and reports exact `VisibilityPct %` instead of hiding blind spots.
  - **Pure PowerShell throughput (~158 ev/s)**: Ideal for workstation triage, homelab, and SMB SOC; for multi-GB enterprise `.evtx` archives, pair with Rust-based Hayabusa.

### Common Troubleshooting

| Issue | Cause & Quick Fix |
|---|---|
| `Security` channel shows as locked (`BLINDSPOT`) | Standard User cannot read Windows `Security` log. Click **Nâng quyền Admin** in the sidebar to relaunch elevated, or click **Demo Tấn công** to explore all features without Admin. |
| Offline `.evtx` scan fails on `C:\Windows\System32\winevt\Logs\*.evtx` | Windows locks live log files in `System32\winevt\Logs`. Use **Quét Máy Live** for the local PC, or export first with `wevtutil epl Application .\sample.evtx`. |
| Port `8765` already in use | WinLogCollector automatically probes the next available localhost port (`8765–8779`), or pass `-Port 9000` explicitly. |
| ELK setup takes >60s on first run | Cold-starting Kibana `8.13.4` typically takes ~75–90s before the SOC Dashboard auto-import completes; re-run `.\setup-elk.ps1 -SendSeedEvent` safely anytime (idempotent). |

---

## Testing & Contributing

```powershell
# Run full unit test suite (Windows PS 5.1 Pester 3.4 & Pester 5+)
Invoke-Pester -Path ".\tests\Unit"
```

Want to add a new Sigma-compatible rule in [`rules/`](rules/) or submit a PR? Read [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`CHANGELOG.md`](CHANGELOG.md).

## License

MIT License — see [`LICENSE`](LICENSE).

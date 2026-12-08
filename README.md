# WinLogCollector

> **Local-First Windows SOC & DFIR Web Console** — hunt threats across live Windows Event Logs or offline `.evtx` files, auto-decode Base64 PowerShell, map MITRE ATT&CK kill chains, inspect Process Trees & Host Persistence, follow a NIST SP 800-61 Playbook, and export interactive offline HTML reports — in **100% native PowerShell 5.1+** with **zero Docker, Node.js, or Python required** *(plus an optional 1-click 3-container ELK/Kibana SIEM)*.

[🇬🇧 English](README.md) | [🇻🇳 Tiếng Việt](README_VN.md)

[![Release](https://img.shields.io/badge/Version-v1.5.0-blue?style=flat-square)](CHANGELOG.md)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell)](https://docs.microsoft.com/en-us/powershell/)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11%20%7C%20Server-0078D6?style=flat-square&logo=windows)](https://www.microsoft.com/windows)
[![Tests](https://img.shields.io/badge/Pester%20Tests-47%2F47%20Passing-2ea44f?style=flat-square)](tests/Unit/)
[![Zero Dependencies](https://img.shields.io/badge/Local%20Dependencies-Zero%20(Built--in%20.NET)-10b981?style=flat-square)](docs/SETUP.md)
[![License](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

![WinLogCollector v1.5.0 — Verdict, Host Reality Brief & 2-Sided Findings Triage](docs/screenshots/01-verdict-and-findings.png)

---

## Quick Start (10 Seconds)

**Prerequisites**: Windows 10/11 or Windows Server (built-in PowerShell 5.1+). **No Admin, Docker, Node.js, or Python required** to launch.

```powershell
git clone https://github.com/pthanhbinh1654/winlogcollector.git
cd winlogcollector
.\Main.ps1
```

Or double-click **`Start-WinLogCollector.bat`** (auto-opens `http://localhost:8765`).

> [!TIP]
> **Want to see every SOC & DFIR feature in 3 seconds on a clean PC?**
> Open the Web Console, select **`Chạy thử mẫu tấn công` (Demo Attack)**, and run it — it loads a realistic 8-stage Windows Kill Chain (Brute-Force → RDP → Word spawning CMD → Base64 PowerShell cradle → `certutil` LOLBin → Service/Task persistence → Backdoor Admin → Defender disabled → Audit Log `1102` cleared).

---

## Documentation Hub

| Guide | What You'll Find |
|---|---|
| **[Setup & CLI Modes (`docs/SETUP.md`)](docs/SETUP.md)** | Local launch, CLI flags (`-Port`, `-NoBrowser`, `-Silent`, `-LegacyGui`), Task Scheduler exit codes, Pester tests & troubleshooting |
| **[Visual User Guide (`docs/USER_GUIDE.md`)](docs/USER_GUIDE.md)** | Step-by-step walkthrough with real screenshots: 3-step Triage, NIST Playbook, ISO 27035 Case Handoff, MITRE Heatmap & Process Tree |
| **[Architecture & Benchmarks (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md)** | Mermaid architecture diagram, 26-rule detection pipeline, measured Windows 11 benchmarks & project structure |
| **[Optional 1-Click ELK Stack (`docs/ELK_SETUP.md`)](docs/ELK_SETUP.md)** | 1-command 3-container Elasticsearch + Logstash HTTP Gzip (256-bit API Key) + auto-imported Kibana SOC Dashboard |
| **[Security & Limitations (`SECURITY.md`)](SECURITY.md)** | Localhost CSRF/CSP boundaries, Lab vs. Production SIEM notes, known limitations & vulnerability reporting |
| **[Changelog (`CHANGELOG.md`)](CHANGELOG.md)** | Full SemVer release history (`v1.0.0` coursework baseline → `v1.5.0` SOC & DFIR console) |

---

## Honest Comparison — When to Use WinLogCollector

| Capability | **WinLogCollector** | **Hayabusa** | **Zircolite** | **Winlogbeat** | **Event Viewer** |
|---|:---:|:---:|:---:|:---:|:---:|
| Zero install (built-in Windows PowerShell) | ✅ | Binary download | Python / binary | Service install | ✅ |
| Local Web Console (`localhost`) + 3-Step Flow | ✅ | ❌ (CLI) | ❌ (CLI) | ❌ | MMC UI |
| Live Windows + Offline `.evtx` + Host Persistence | ✅ | `.evtx` / Live | `.evtx` | Live only | ✅ (No Persist) |
| Auto Base64 Decode, MITRE Heatmap & Process Tree | ✅ | Summary / HTML | HTML Viewer | Kibana only | ❌ |
| NIST Playbook + ISO 27035 Offline HTML Report | ✅ | ✅ (`-H`) | ✅ (Viewer) | ❌ | ❌ |
| Optional 1-Click ELK Shipper + Discord/Telegram | ✅ | ❌ | Templates | ✅ (Elastic) | ❌ |
| **Best Fit & Honest Trade-Off** | **Endpoint triage, homelab & SMB SOC** (~158 ev/s in pure PS) | **Multi-GB enterprise DFIR** (Rust speed + 3,000+ Sigma rules) | **CLI Sigma pipelines** | **Large Elastic production fleets** | **Quick raw OS log viewing** |

---

## Contributing & License

Add custom Sigma-compatible rules in [`rules/windows_soc_rules.json`](rules/windows_soc_rules.json) or open a PR — see [`CONTRIBUTING.md`](CONTRIBUTING.md).
Released under the **MIT License** — see [`LICENSE`](LICENSE).

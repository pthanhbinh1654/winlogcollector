# Changelog

All notable changes to **WinLogCollector** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org/).

---

## [1.5.0] — 2026-12-08

Major feature release transforming WinLogCollector transforming WinLogCollector from a coursework SFTP log shipper into a **Local-First Windows SOC & DFIR Console + Optional 3-Container ELK/SIEM** platform with zero runtime dependencies.

### Added
- **Local-First SOC & DFIR Web Console (`http://localhost:8765`)**: Built on native .NET `System.Net.HttpListener` with CSRF token protection (`X-WinLog-Token`), runs without Administrator privileges (1-click UAC elevation to unlock the `Security` channel), and requires no Docker, Node.js, or Python.
- **External Sigma-Compatible Detection Engine (`rules/windows_soc_rules.json`)**: 25 MITRE ATT&CK-mapped Windows SOC rules (`WLC-001`..`WLC-025`) plus dynamic Brute-Force correlation (`WLC-BF-001`), with per-rule enable/disable persistence, **Allowlist** suppression, and **Incident Triage Workflow** (`Open` / `Investigating` / `Resolved` / `FalsePositive`).
- **Auto Base64 / `-EncodedCommand` Decoder**: Automatically decodes UTF-16LE (`-enc`) and UTF-8 (`FromBase64String`) obfuscated PowerShell payloads in alerts, Process Tree, and exported HTML reports.
- **MITRE ATT&CK Kill-Chain Heatmap Matrix**: Interactive 9-tactic heatmap filtering findings by technique (`T1059.001`, `T1566.001`, `T1070.001`, etc.).
- **Parent-Child Process Tree & Anomaly Flags**: Reconstructs `Event 4688` / `Sysmon 1` lineages with flags (`Office->Shell`, `Base64 Encoded`, `High-Risk Path`, `LOLBin`).
- **1-Click Entity Pivot & Rarity Stacking**: Slide-over entity profiles and frequency-sorted rarity analysis across Users, Source IPs, Processes, and Services.
- **Offline `.evtx` File & Directory Scanner**: Inspect forensic `.evtx` files exported from incident machines without Admin privileges.
- **Live Host Persistence Snapshot**: Captures Registry `Run/RunOnce` keys, non-Microsoft Scheduled Tasks, non-System32 Windows Services, and Local Administrators.
- **Built-in 1-Click Demo Attack Scenario**: Simulates an 8-stage Windows Kill Chain for instant UI and report evaluation on clean machines.
- **Self-Contained Interactive Offline HTML Security Report**: Portable `.html` report with client-side search, severity filters, clickable MITRE Matrix, Process Tree, and decoded Base64 payloads (hardened against XSS in both HTML and embedded JSON).
- **Real-Time Free Alerting**: Native Discord Webhook & Telegram Bot notifications on `High`/`Critical` findings.
- **Auto-Provisioned Kibana SOC Dashboard**: `setup-elk.ps1` automatically imports `deploy/elk/kibana/soc-dashboard.ndjson` (`winlogs-*` Data View + `WinLogCollector | SOC Security Overview`).
- **One-Click Launcher & Open-Source Hygiene**: Added `Start-WinLogCollector.bat`, `SECURITY.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, and GitHub issue/PR templates.

### Changed
- **Transport Architecture**: Replaced the legacy 5-container SFTP + Alpine sidecar extractor stack with a streamlined **3-container ELK stack** (`es01`, `logstash01`, `kibana01`, pinned to `8.13.4`, bound strictly to `127.0.0.1`) receiving **HTTP Gzip NDJSON** authenticated via a generated **256-bit API Key** (`WINLOG_API_KEY`).
- **Streaming Collection Engine**: Refactored `Invoke-WinLogCollection` to stream `EventRecord` objects one-by-one to disk, lowering peak RAM usage on high-volume channels.
- **Pre-Send Integrity Verification**: Verified archive SHA-256 manifest before HTTP upload while preserving offline-safe Queue, exponential backoff, and Quarantine.
- **Log Retention**: Added automatic 30-day cleanup of rotated daily JSONL logs in `src/Utils/Logger.ps1`.
- **Default Entry Point**: `Main.ps1` now launches the Web Console by default; `-Silent` (Task Scheduler) and `-LegacyGui` (WinForms) remain fully supported.

### Security
- Untracked runtime `config.json` from Git and added `deploy/elk/.env` to `.gitignore`.
- Enforced localhost-only binding (`127.0.0.1`) for all Docker ports and random 256-bit `WINLOG_API_KEY` generation via `System.Security.Cryptography.RandomNumberGenerator`.
- Added OWASP-compliant `\u003c` / `\u003e` escaping for embedded JSON payloads inside exported interactive HTML reports.
- Scoped `icacls.exe` permissions using locale-independent SIDs (`*S-1-5-32-544`, `*S-1-5-18`).

### Removed
- Removed legacy coursework artifacts (`archive/`, `loi.md`, duplicate `README.vi.md`) and unused SFTP/Alpine sidecar containers (`sftp01`, `extractor01`).

---

## [1.0.0] — 2026-08-07 — Original Release (CT491 Coursework Baseline)
- Original version (tag `v1.0.0`, commit `6e8c535`; its code still reports internal collector version `0.3.1`).
- WinForms 6-tab GUI, incremental checkpointed Event Log collection, ZIP packaging, SFTP upload with queue/backoff/quarantine, and 5-container SFTP + ELK ingestion.

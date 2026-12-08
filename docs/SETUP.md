# Setup, CLI Modes & Troubleshooting

WinLogCollector runs natively on **Windows 10 / 11** and **Windows Server** using the built-in **Windows PowerShell 5.1+** runtime (or PowerShell 7+). No Docker, Node.js, Python, or Administrator rights are required to start the Local Web Console.

---

## 1. Local Installation (Zero Dependencies)

```powershell
git clone https://github.com/pthanhbinh1654/winlogcollector.git
cd winlogcollector

# Launch Local Web Console (auto-opens http://localhost:8765)
.\Main.ps1
```

Or double-click **`Start-WinLogCollector.bat`** (runs PowerShell hidden without leaving a black console window open; safe on paths with spaces, quotes, or Vietnamese Unicode characters).

- On first run, WinLogCollector automatically copies [`config/config.example.json`](../config/config.example.json) to `config.json` (git-ignored) if missing.
- Standard User mode works immediately for `System`, `Application`, `PowerShell/Operational`, `Windows Defender`, offline `.evtx` scanning, and the built-in **Demo Attack**.
- To unlock the Windows **`Security`** Event Log (`4624/4625/4688/4720/1102`), click **`Nâng quyền Admin`** in the left sidebar for a clean 1-click UAC handoff.

---

## 2. CLI Modes & Automation

```powershell
# Default: Launch Local SOC & DFIR Web Console on http://localhost:8765
powershell -ExecutionPolicy Bypass -File ".\Main.ps1"

# Custom port / headless server without auto-opening browser
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -Port 9000 -NoBrowser

# Headless ELK log shipping cycle (for Windows Task Scheduler / SYSTEM)
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -Silent

# Legacy WinForms desktop console (v1.0.0 compatibility)
powershell -ExecutionPolicy Bypass -File ".\Main.ps1" -LegacyGui
```

### Exit Codes (`-Silent` Mode)

| Exit Code | Meaning |
|---:|---|
| `0` | Collection & upload cycle completed successfully |
| `10` | Configuration file missing, invalid JSON, or schema validation failed |
| `11` | Administrator privileges required for configured channels |
| `12` | Another instance/cycle is already running (mutex lock active) |
| `20` | Event Log collection failed on one or more channels |
| `30` | Atomic ZIP archive creation failed |
| `40` | Upload failed (archive queued for retry) or queue retry failed |
| `50` | Offline queue disk limit (`MaxSizeMB`) reached; new collection paused |

---

## 3. Optional — 1-Click 3-Container ELK / Kibana SIEM

Only needed if you want centralized long-term log storage and KQL search (requires Docker Desktop or WSL2 Docker):

```powershell
powershell -ExecutionPolicy Bypass -File ".\setup-elk.ps1" -SendSeedEvent
```

This single idempotent script generates a 256-bit `WINLOG_API_KEY` into `deploy/elk/.env` (git-ignored), starts `es01` + `logstash01` + `kibana01` (pinned `8.13.4`, bound strictly to `127.0.0.1`), installs `winlogs-template`, auto-imports the **`WinLogCollector | SOC Security Overview`** Kibana dashboard, and verifies authenticated HTTP Gzip ingestion.

For manual Docker/WSL2 instructions and pipeline details, see **[`docs/ELK_SETUP.md`](ELK_SETUP.md)**.

---

## 4. Running Automated Tests & Static Analysis

```powershell
# Run full Pester unit test suite (47/47 tests; compatible with Pester 3.4 on PS 5.1 & Pester 5+)
Invoke-Pester -Path ".\tests\Unit"

# Optional: Run PSScriptAnalyzer (matching GitHub Actions CI — 0 errors, 0 warnings)
".\Main.ps1",".\setup-elk.ps1",".\src",".\tests" | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Recurse -Severity @('Error','Warning') -ExcludeRule 'PSAvoidUsingWriteHost' }
```

---

## 5. Common Troubleshooting

| Issue | Cause & Quick Fix |
|---|---|
| `Security` channel shows as locked (`BLINDSPOT`) | Standard User accounts cannot read Windows `Security` logs. Click **`Nâng quyền Admin`** in the sidebar for 1-click UAC elevation, or run **Demo Attack** to explore all features without Admin. |
| Offline `.evtx` scan fails on `C:\Windows\System32\winevt\Logs\*.evtx` | Windows holds exclusive locks on active log files inside `System32\winevt\Logs`. Use **Live PC Scan (`Máy tính này`)** for the local machine, or export a copy first with `wevtutil epl Application .\sample.evtx`. |
| Port `8765` is already in use | WinLogCollector automatically probes the next available localhost port (`8765–8779`), or specify `-Port 9000` explicitly. |
| ELK first startup takes >60 seconds | Cold-starting Kibana `8.13.4` typically takes ~75–90s before the SOC Dashboard auto-import completes. Re-running `.\setup-elk.ps1 -SendSeedEvent` is safe and idempotent. |
| Windows Defender / SmartScreen prompts on first run | Standard PowerShell execution policy check for downloaded scripts. Run with `powershell -ExecutionPolicy Bypass -File .\Main.ps1` or via `Start-WinLogCollector.bat`. |

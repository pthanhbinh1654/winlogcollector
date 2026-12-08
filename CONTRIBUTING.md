# Contributing to WinLogCollector

Thank you for your interest in improving **WinLogCollector**! Contributions of new Sigma-compatible detection rules, bug fixes, forensic parsers, and documentation improvements are very welcome.

## Development Principles
1. **Zero Runtime Dependencies**: Core local features (Web Console, Threat Engine, EVTX Scanner, HTML Report, Persistence Snapshot) must run on built-in **Windows PowerShell 5.1+** and `.NET Framework 4.8+` without requiring Node.js, Python, or Docker.
2. **Offline & Safe by Default**: Generated HTML reports must work completely offline (no external CDN scripts/fonts) and properly escape untrusted event data.
3. **Measurable & Tested**: Every bug fix or feature should include unit tests in `tests/Unit/` compatible with both **Pester 3.4.0** (built-in Windows PS 5.1) and **Pester 5+** (GitHub Actions CI).

---

## Adding New Detection Rules (`rules/`)

WinLogCollector automatically loads all `*.json` files in [`rules/`](rules/). Each rule is a JSON object:

```json
{
  "id": "WLC-026",
  "title": "Short English Rule Title",
  "titleVi": "Tiêu đề tiếng Việt ngắn gọn",
  "level": "High",
  "tactic": "Execution",
  "technique": "T1059.001",
  "channel": "Microsoft-Windows-PowerShell/Operational",
  "eventIds": [4104],
  "matchFields": ["ScriptBlockText"],
  "regex": "(?i)(your-pattern-here)",
  "excludeRegex": "(?i)(safe-benign-pattern)",
  "descriptionVi": "Giải thích hành vi nguy hiểm cho người dùng cuối.",
  "remediationVi": "Các bước xử lý cụ thể."
}
```

**Supported fields:**
- `level`: `"Critical"`, `"High"`, `"Medium"`, or `"Low"`
- `tactic`: One of the 9 MITRE ATT&CK Kill-Chain tactics (`Initial Access`, `Execution`, `Persistence`, `Privilege Escalation`, `Defense Evasion`, `Credential Access`, `Lateral Movement`, `Command and Control`, `Impact`)
- `channel`: Exact Windows Event Log channel name, or `"*"` to match any channel
- `secondaryField` / `secondaryRegex` *(optional)*: Require a second EventData field to match (e.g., parent process + child process)

Please add a matching test case in [`tests/Unit/ThreatDetector.Tests.ps1`](tests/Unit/ThreatDetector.Tests.ps1) whenever adding a rule.

---

## Running Checks Locally

```powershell
# 1. Run full Pester unit test suite (works on PS 5.1 Pester 3.4 & Pester 5+)
Invoke-Pester -Path ".\tests\Unit"

# 2. Validate JSON rules and configs
Get-ChildItem -Path .\rules, .\config -Filter *.json | ForEach-Object {
    Get-Content $_.FullName -Raw | ConvertFrom-Json | Out-Null
}

# 3. Optional: Run PSScriptAnalyzer (matching CI)
Invoke-ScriptAnalyzer -Path .\Main.ps1, .\setup-elk.ps1, .\src, .\tests -Recurse -Severity @('Error','Warning') -ExcludeRule 'PSAvoidUsingWriteHost'
```

## Pull Request Checklist
- [ ] All Pester unit tests pass (`Invoke-Pester -Path ".\tests\Unit"`)
- [ ] Zero PSScriptAnalyzer errors
- [ ] No hardcoded secrets, API keys, hostnames, or local paths committed (`config.json` and `deploy/elk/.env` stay untracked)
- [ ] Updated `CHANGELOG.md` / docs if behavior changed

---
name: Detection Rule Request
about: Propose a new Windows SOC / MITRE ATT&CK detection rule for rules/
title: "[Rule]: "
labels: enhancement, detection-rule
---

## Rule Summary
- **Windows Event Channel**: (e.g., `Security`, `Sysmon/Operational`, `PowerShell/Operational`)
- **Event ID(s)**: (e.g., `4688`, `4104`)
- **MITRE ATT&CK Tactic & Technique**: (e.g., `Defense Evasion` / `T1562.001`)
- **Suggested Severity**: `Critical` / `High` / `Medium` / `Low`

## Detection Logic
Describe the field(s) and pattern(s) that indicate suspicious behavior, plus any known benign exclusions.

## Sample Event XML / JSON (sanitized)
```json
{
  "EventId": 4688,
  "EventData": {}
}
```

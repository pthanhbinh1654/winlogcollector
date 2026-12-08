# Security Policy & Known Limitations

## Supported Versions

| Version | Status | Notes |
|---|---|---|
| `1.5.x` (Local-First SOC & DFIR Console + HTTP Gzip ELK) | ✅ Supported | Active release on `main` & `v1.5` |
| `1.0.x` (Original WinForms + SFTP baseline) | ❌ Archived | Preserved on branch `v1.0` / tag `v1.0.0` for reference only |

---

## Reporting a Vulnerability

If you discover a security vulnerability in WinLogCollector, please **do not** open a public issue.
Use **GitHub Security Advisories** ("Security" tab → "Report a vulnerability") on this repository so the issue can be assessed and patched privately.

### Recommended Details to Include
1. Affected version / commit hash
2. Detailed description of the vulnerability
3. Minimal reproduction steps (PoC if available)
4. Potential impact

---

## Local Web Console Security Boundaries

1. **Localhost-Only Binding**: `src/Web/WebServer.ps1` binds strictly to `http://localhost:<port>/` — it does not expose a LAN/public network listener.
2. **CSRF & Clickjacking Hardening**: All mutating API endpoints (`POST`) require a per-session random CSRF token (`X-WinLog-Token`), and HTTP responses enforce `X-Frame-Options: DENY` and `Content-Security-Policy: frame-ancestors 'none'`.
3. **Command-Injection & XSS Defenses**:
   - Entities extracted from untrusted Event Logs or `.evtx` files (`IPAddress`, `User`, `ServiceName`) are validated against strict allowlists (`[IPAddress]::TryParse`, no CRLF/metacharacters) before generating copy-paste Admin Playbook commands (`net.exe`/`sc.exe`/`netsh.exe`).
   - Exported offline HTML reports HTML-encode all untrusted fields (`& < > " '`), prohibit inline `onclick` handlers, and escape `<`/`>` (`\u003c`/`\u003e`) inside embedded JSON.
4. **Demo vs. Live Isolation**: Demo Attack triage and ISO 27035 case notes stay strictly in memory and never overwrite the real host `case_record.json`.

---

## Optional ELK Deployment Security Notes (Lab vs. Production)

> **Important**: `config.json` and `deploy/elk/.env` contain your generated `WINLOG_API_KEY` and are git-ignored. **Never commit them.**

1. **Local Lab Default**: `deploy/elk/docker-compose.elk.yml` binds Elasticsearch (`9200`), Logstash (`8080`), and Kibana (`5601`) strictly to `127.0.0.1` and disables internal Elastic X-Pack security (`xpack.security.enabled=false`) for zero-friction local workstation/lab use, while authenticating Logstash HTTP ingestion with a randomly generated 256-bit `WINLOG_API_KEY`. **Do not expose this compose stack directly to a LAN or public network.**
2. **Production / Remote Ingest**: Place Logstash behind an HTTPS reverse proxy (TLS 1.2+), keep `AllowInsecureHttp: false` in `config.json`, rotate `WINLOG_API_KEY` periodically, and enable Elasticsearch/Kibana authentication (`xpack.security.enabled=true`).
3. **Data Directory ACL**: Restrict `C:\ProgramData\WinLogCollector\` to `Administrators` and `SYSTEM` (handled using locale-independent SIDs `*S-1-5-32-544`, `*S-1-5-18`).
4. **Sensitive Event Data**: Event ID `4688` (process command line) and `4104` (PowerShell script blocks) may contain credentials — review and sanitize before sharing exported HTML/CSV/JSONL reports.

---

## Known Limitations

- **Not a real-time AV/EDR blocker**: WinLogCollector is an on-demand / scheduled Windows Event Log & `.evtx` triage tool; it detects threats and guides incident response rather than blocking live kernel syscalls.
- **Windows default telemetry gaps**: Standard Windows hosts do not enable Event `4688` CommandLine auditing, full `4104` ScriptBlock Logging, or `Sysmon` out of the box — WinLogCollector reads real OS Registry posture and surfaces exact `VisibilityPct %` and `BLINDSPOT` warnings instead of hiding gaps.
- **Pure PowerShell throughput (~158 ev/s)**: Ideal for endpoint triage, homelab, and SMB SOC; for multi-GB enterprise `.evtx` collections, pair with Rust-based Hayabusa.

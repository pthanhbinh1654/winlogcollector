# Security Policy

## Supported Versions

| Version | Supported |
|---------|-----------|
| 0.5.x (HTTP Gzip + API Key) | ✅ |
| < 0.5 | ❌ |

## Reporting a Vulnerability

If you discover a security vulnerability in WinLogCollector, please **do not** open a public issue.
Use **GitHub Security Advisories** ("Security" tab -> "Report a vulnerability") on this repository so the issue can be assessed and patched privately.

### Recommended details to include
1. Affected version / commit
2. Detailed description of the vulnerability
3. Minimal reproduction steps (PoC if available)
4. Potential impact

## Deployment Security Notes (Lab vs. Production)

> **Important**: `config.json` and `deploy/elk/.env` contain your generated `WINLOG_API_KEY` and are git-ignored. **Never commit them.**

1. **Local Lab Default**: `deploy/elk/docker-compose.elk.yml` binds Elasticsearch (`9200`), Logstash (`8080`), and Kibana (`5601`) strictly to `127.0.0.1` and disables Elastic X-Pack security for low-friction local learning/testing. **Do not expose this compose stack directly to a LAN or public network.**
2. **Production / Remote Ingest**: Place Logstash behind an HTTPS reverse proxy (TLS 1.2+), keep `AllowInsecureHttp: false` in `config.json`, rotate `WINLOG_API_KEY` periodically, and enable Elasticsearch/Kibana authentication (`xpack.security.enabled=true`).
3. **Data Directory ACL**: Restrict `C:\ProgramData\WinLogCollector\` to `Administrators` and `SYSTEM`.
4. **Sensitive Event Data**: Event ID `4688` (process command line) and `4104` (PowerShell script blocks) may contain credentials — sanitize before sharing exported reports.

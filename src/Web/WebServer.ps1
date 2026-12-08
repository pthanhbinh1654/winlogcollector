# =====================================================
# WebServer.ps1 - Pure PowerShell Local Web Console Server (v1.5.0)
# - Zero Node.js / Zero Python / Zero external dependencies
# - Binds strictly to http://localhost:<Port>/ (works without Admin)
# - Per-session CSRF token (X-WinLog-Token) protects all POST APIs
# =====================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param()

function global:Read-HttpJsonBody {
    param([Parameter(Mandatory)]$Request)
    if (-not $Request.HasEntityBody) { return @{} }
    if ($Request.ContentLength64 -gt 1048576) {
        throw [System.ArgumentException]::new("Payload vượt quá giới hạn 1 MB.")
    }
    $sr = [System.IO.StreamReader]::new($Request.InputStream, [System.Text.Encoding]::UTF8)
    try {
        $raw = $sr.ReadToEnd()
        if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
        try {
            return ($raw | ConvertFrom-Json)
        }
        catch {
            throw [System.ArgumentException]::new("Dữ liệu JSON không hợp lệ.")
        }
    }
    finally {
        $sr.Dispose()
    }
}

function global:Write-HttpBytesResponse {
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][byte[]]$Bytes,
        [string]$ContentType = "application/json; charset=utf-8",
        [int]$StatusCode = 200,
        [hashtable]$ExtraHeaders = @{}
    )
    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.Headers.Add("Cache-Control", "no-store")
    $Response.Headers.Add("X-Content-Type-Options", "nosniff")
    $Response.Headers.Add("X-Frame-Options", "DENY")
    $Response.Headers.Add("Content-Security-Policy", "frame-ancestors 'none'")
    foreach ($hk in $ExtraHeaders.Keys) {
        $Response.Headers.Add($hk, [string]$ExtraHeaders[$hk])
    }
    $Response.ContentLength64 = $Bytes.Length
    $Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
    $Response.OutputStream.Close()
}

function global:Write-HttpJsonResponse {
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)]$Data,
        [int]$StatusCode = 200
    )
    $json = ConvertTo-Json -InputObject $Data -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    Write-HttpBytesResponse -Response $Response -Bytes $bytes -ContentType "application/json; charset=utf-8" -StatusCode $StatusCode
}

function global:Get-WinLogArchiveListPayload {
    param([string]$Directory)
    $list = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-Path -LiteralPath $Directory)) { return @() }
    $zips = @(Get-ChildItem -Path $Directory -Filter "*.zip" -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
    foreach ($z in $zips) {
        $sidecar = [IO.Path]::ChangeExtension($z.FullName, ".queue.json")
        $meta = if (Test-Path -LiteralPath $sidecar -PathType Leaf) {
            try { Get-Content -LiteralPath $sidecar -Raw | ConvertFrom-Json } catch { $null }
        }
        else { $null }
        $cDt = if ($meta -and $meta.createdUtc) { ConvertTo-WinLogLocalTime $meta.createdUtc } else { $z.CreationTime }
        $nDt = if ($meta -and $meta.nextAttemptUtc) { ConvertTo-WinLogLocalTime $meta.nextAttemptUtc } else { $null }
        $list.Add([pscustomobject]@{
                FileName     = $z.Name
                SizeKB       = [math]::Max(1, [math]::Round($z.Length / 1KB, 1))
                Attempt      = if ($meta -and $null -ne $meta.attempt) { [int]$meta.attempt } else { 0 }
                CreatedLocal = if ($cDt) { $cDt.ToString("yyyy-MM-dd HH:mm:ss") } else { "--" }
                NextLocal    = if ($nDt) { $nDt.ToString("HH:mm:ss") } else { "Sẵn sàng" }
                LastError    = if ($meta -and $meta.lastError) { [string]$meta.lastError } else { "" }
            })
    }
    return $list.ToArray()
}

function global:Start-WinLogWebConsole {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [int]$Port = 8765,
        [switch]$NoBrowser
    )

    $staticDir = Join-Path $PSScriptRoot "static"
    if (-not (Test-Path -LiteralPath $staticDir)) {
        throw "Không tìm thấy thư mục giao diện web: $staticDir"
    }

    $repoRoot = if ($Context.MainScriptPath) { Split-Path -Path $Context.MainScriptPath -Parent } else { (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path }
    $rulesDir = Join-Path $repoRoot "rules"
    $sessionToken = New-WinLogApiKey -NumBytes 16
    $script:LastScanReport = $null
    $script:DemoCaseRecord = @{ analyst = ""; disposition = "Open"; notes = ""; completedKeys = @(); updatedAtLocal = "" }
    $script:WebLogBuffer = [System.Collections.Generic.List[object]]::new()

    Initialize-Logger -DataDir $Context.DataDir -Sink {
        param($Message, $Type)
        if ($script:WebLogBuffer.Count -ge 150) { $script:WebLogBuffer.RemoveAt(0) }
        $script:WebLogBuffer.Add([pscustomobject]@{
                Time    = (Get-Date -Format "HH:mm:ss")
                Level   = $Type
                Message = $Message
            })
    }

    # Find an available localhost port starting at $Port
    $listener = $null
    $boundPort = $Port
    for ($tryOffset = 0; $tryOffset -lt 15; $tryOffset++) {
        $candidatePort = $Port + $tryOffset
        $tryListener = New-Object System.Net.HttpListener
        $tryListener.Prefixes.Add("http://localhost:$candidatePort/")
        try {
            $tryListener.Start()
            $listener = $tryListener
            $boundPort = $candidatePort
            break
        }
        catch {
            $tryListener.Close()
        }
    }
    if ($null -eq $listener) {
        throw "Không thể mở cổng Web Console cục bộ (đã thử $Port..$($Port + 14))."
    }

    $consoleUrl = "http://localhost:$boundPort/"
    AddLog "WinLogCollector Web Console v$(Get-WinLogVersion) đang chạy tại $consoleUrl" "SUCCESS"
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host " WINLOGCOLLECTOR WEB CONSOLE v$(Get-WinLogVersion)" -ForegroundColor Cyan
    Write-Host " URL  : $consoleUrl" -ForegroundColor Green
    Write-Host " Mode : $(if (Test-IsAdmin) { 'Administrator (Full Security + System + PowerShell)' } else { 'Standard User (Click Elevate Admin in UI for Security log)' })" -ForegroundColor Yellow
    Write-Host " Nhấn Ctrl+C hoặc bấm 'Tắt máy chủ' trên giao diện để dừng." -ForegroundColor Gray
    Write-Host "==========================================================" -ForegroundColor Cyan

    if (-not $NoBrowser) {
        try { Start-Process $consoleUrl | Out-Null } catch { Write-Verbose $_.Exception.Message }
    }

    $running = $true
    try {
        while ($running -and $listener.IsListening) {
            $asyncCtx = $listener.BeginGetContext($null, $null)
            while (-not $asyncCtx.AsyncWaitHandle.WaitOne(250)) {
                if (-not $running -or -not $listener.IsListening) { break }
            }
            if (-not $running -or -not $listener.IsListening) { break }

            $httpCtx = $null
            try {
                $httpCtx = $listener.EndGetContext($asyncCtx)
            }
            catch {
                continue
            }

            $req = $httpCtx.Request
            $resp = $httpCtx.Response
            $method = $req.HttpMethod.ToUpperInvariant()
            $path = $req.Url.AbsolutePath

            try {
                # CSRF check for all mutating POST requests
                if ($method -eq "POST") {
                    $hdrToken = $req.Headers["X-WinLog-Token"]
                    if ($hdrToken -ne $sessionToken) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Invalid session token." } -StatusCode 403
                        continue
                    }
                }

                # ---- Static Assets ----
                if ($method -eq "GET" -and ($path -eq "/" -or $path -eq "/index.html")) {
                    $htmlRaw = Get-Content -LiteralPath (Join-Path $staticDir "index.html") -Raw -Encoding UTF8
                    $htmlInjected = $htmlRaw.Replace("__WINLOG_SESSION_TOKEN__", $sessionToken)
                    Write-HttpBytesResponse -Response $resp -Bytes ([System.Text.Encoding]::UTF8.GetBytes($htmlInjected)) -ContentType "text/html; charset=utf-8"
                    continue
                }
                if ($method -eq "GET" -and $path -eq "/styles.css") {
                    $cssBytes = [System.IO.File]::ReadAllBytes((Join-Path $staticDir "styles.css"))
                    Write-HttpBytesResponse -Response $resp -Bytes $cssBytes -ContentType "text/css; charset=utf-8"
                    continue
                }
                if ($method -eq "GET" -and $path -eq "/app.js") {
                    $jsBytes = [System.IO.File]::ReadAllBytes((Join-Path $staticDir "app.js"))
                    Write-HttpBytesResponse -Response $resp -Bytes $jsBytes -ContentType "application/javascript; charset=utf-8"
                    continue
                }
                if ($method -eq "GET" -and $path -eq "/favicon.ico") {
                    $svgIcon = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect width="32" height="32" rx="7" fill="#1e293b"/><path d="M16 4l9 4v7c0 6-3.8 10.7-9 13-5.2-2.3-9-7-9-13V8l9-4z" fill="#3b82f6"/><path d="M13 16l2 2 4-5" stroke="#fff" stroke-width="2.2" fill="none" stroke-linecap="round" stroke-linejoin="round"/></svg>'
                    Write-HttpBytesResponse -Response $resp -Bytes ([System.Text.Encoding]::UTF8.GetBytes($svgIcon)) -ContentType "image/svg+xml"
                    continue
                }

                # ---- API: Status & State ----
                if ($method -eq "GET" -and $path -eq "/api/status") {
                    $cfg = $Context.Config
                    $state = Read-CollectorState -StateFile $Context.StateFile
                    $subsView = @(foreach ($s in @($cfg.Collection.Subscriptions)) {
                            $ch = $s.Channel
                            $ckpt = if ($state.PSObject.Properties[$ch] -and $null -ne $state.$ch.LastRecordId) { [long]$state.$ch.LastRecordId } else { 0 }
                            [pscustomobject]@{
                                Channel    = $ch
                                Enabled    = ($s.Enabled -ne $false)
                                EventIDs   = @($s.EventIDs)
                                Checkpoint = $ckpt
                            }
                        })
                    $qItems = Get-WinLogArchiveListPayload -Directory $Context.QueueDir
                    $quarItems = Get-WinLogArchiveListPayload -Directory $Context.QuarantineDir
                    $histRaw = @(Get-WinLogHistory -HistoryFile $Context.HistoryFile -Last 25)
                    $histView = @(foreach ($h in $histRaw) {
                            $dt = ConvertTo-WinLogLocalTime -Value $h.TimeUtc
                            [pscustomobject]@{
                                TimeLocal       = if ($dt) { $dt.ToString("yyyy-MM-dd HH:mm:ss") } else { [string]$h.TimeUtc }
                                Source          = $h.Source
                                Mode            = $h.Mode
                                Collected       = $h.Collected
                                Uploaded        = $h.Uploaded
                                Queued          = $h.Queued
                                DurationSeconds = $h.DurationSeconds
                                ExitCode        = $h.ExitCode
                                ResultText      = ConvertTo-WinLogExitCodeText -Code $h.ExitCode
                            }
                        })
                    $taskSt = Get-WinLogScheduledTaskStatus
                    $payload = [pscustomobject]@{
                        ok            = $true
                        version       = Get-WinLogVersion
                        computer      = $env:COMPUTERNAME
                        isAdmin       = Test-IsAdmin
                        port          = $boundPort
                        dataDir       = $Context.DataDir
                        configPath    = $Context.ConfigPath
                        config        = $cfg
                        subscriptions = $subsView
                        queue         = $qItems
                        queueSizeMB   = Get-WinLogQueueSizeMB -QueueDir $Context.QueueDir
                        quarantine    = $quarItems
                        history       = $histView
                        task          = [pscustomobject]@{
                            Exists         = $taskSt.Exists
                            State          = $taskSt.State
                            LastRunLocal   = if ($taskSt.LastRunTime -and $taskSt.LastRunTime.Year -gt 2000) { $taskSt.LastRunTime.ToString("yyyy-MM-dd HH:mm:ss") } else { "Chưa chạy" }
                            NextRunLocal   = if ($taskSt.NextRunTime -and $taskSt.NextRunTime.Year -gt 2000) { $taskSt.NextRunTime.ToString("yyyy-MM-dd HH:mm:ss") } else { "--" }
                            LastResultText = if ($taskSt.Exists -and $null -ne $taskSt.LastTaskResult) { ConvertTo-WinLogExitCodeText -Code $taskSt.LastTaskResult } else { "--" }
                        }
                        logs          = @($script:WebLogBuffer.ToArray())
                        hasLastScan   = ($null -ne $script:LastScanReport)
                        lastScan      = $script:LastScanReport
                    }
                    Write-HttpJsonResponse -Response $resp -Data $payload
                    continue
                }

                # ---- API: Quick Security Triage Scan (Local-First, Zero Docker, supports custom time range) ----
                if ($method -eq "POST" -and $path -eq "/api/scan") {
                    $body = Read-HttpJsonBody -Request $req
                    $hrs = 24
                    if ($null -ne $body.hours -and -not [string]::IsNullOrWhiteSpace([string]$body.hours)) {
                        $parsedHrs = 0
                        if (-not [int]::TryParse([string]$body.hours, [ref]$parsedHrs) -or $parsedHrs -lt 1 -or $parsedHrs -gt 720) {
                            Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Khoảng giờ quét phải là số nguyên từ 1 đến 720." } -StatusCode 400
                            continue
                        }
                        $hrs = $parsedHrs
                    }
                    $bfThreshold = if ($Context.Config.Alerting -and $Context.Config.Alerting.BruteForceThreshold) { [int]$Context.Config.Alerting.BruteForceThreshold } else { 5 }

                    $scanParams = @{
                        Hours               = $hrs
                        BruteForceThreshold = $bfThreshold
                        RulesDir            = $rulesDir
                        DataDir             = $Context.DataDir
                    }
                    $hasSt = ($null -ne $body.startTime -and -not [string]::IsNullOrWhiteSpace([string]$body.startTime))
                    $hasEn = ($null -ne $body.endTime -and -not [string]::IsNullOrWhiteSpace([string]$body.endTime))
                    if ($hasSt -xor $hasEn) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Cần nhập đầy đủ cả thời gian Từ và Đến." } -StatusCode 400
                        continue
                    }
                    if ($hasSt -and $hasEn) {
                        try {
                            $stDt = [DateTime]::Parse([string]$body.startTime, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
                            $enDt = [DateTime]::Parse([string]$body.endTime, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
                            $stUtc = if ($stDt.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($stDt, [DateTimeKind]::Utc) } else { $stDt.ToUniversalTime() }
                            $enUtc = if ($enDt.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($enDt, [DateTimeKind]::Utc) } else { $enDt.ToUniversalTime() }
                            if ($stUtc -ge $enUtc) {
                                Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Thời gian bắt đầu phải nhỏ hơn thời gian kết thúc." } -StatusCode 400
                                continue
                            }
                            if (($enUtc - $stUtc).TotalDays -gt 90) {
                                Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Khoảng thời gian tùy chỉnh tối đa là 90 ngày." } -StatusCode 400
                                continue
                            }
                            $scanParams["StartTimeUtc"] = $stUtc
                            $scanParams["EndTimeUtc"] = $enUtc
                            AddLog "Bắt đầu quét an ninh tùy chỉnh ($($stUtc.ToLocalTime().ToString('dd/MM HH:mm')) -> $($enUtc.ToLocalTime().ToString('dd/MM HH:mm')))..." "INFO"
                        }
                        catch {
                            Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Định dạng ngày giờ không hợp lệ." } -StatusCode 400
                            continue
                        }
                    }
                    else {
                        AddLog "Bắt đầu quét an ninh cục bộ ($hrs giờ gần nhất)..." "INFO"
                    }

                    $scan = Invoke-WinLogQuickTriageScan @scanParams
                    $script:LastScanReport = $scan
                    AddLog "Hoàn tất quét an ninh: Điểm $($scan.SecurityScore)/100 ($($scan.RiskStatus)) · $($scan.TotalEvents) sự kiện · $(@($scan.Findings).Count) phát hiện." "SUCCESS"

                    # Fire automatic real-time alert if enabled & threshold met (exclude FalsePositive / Resolved!)
                    $alertResult = $null
                    if ($Context.Config.Alerting -and $Context.Config.Alerting.Enabled) {
                        $minSev = [string]$Context.Config.Alerting.MinSeverity
                        $activeScanFindings = @($scan.Findings | Where-Object { $_.Status -notin @("FalsePositive", "Resolved") })
                        $triggerFindings = if ($minSev -eq "Critical") {
                            @($activeScanFindings | Where-Object { $_.Severity -eq "Critical" })
                        }
                        else {
                            @($activeScanFindings | Where-Object { $_.Severity -in @("Critical", "High") })
                        }
                        if ($triggerFindings.Count -gt 0) {
                            $topLines = ($triggerFindings | Select-Object -First 5 | ForEach-Object { "- [$($_.Severity)] $($_.Title)" }) -join "`n"
                            $alertResult = Send-WinLogAlertWebhook -AlertConfig $Context.Config.Alerting `
                                -Title "Phát hiện $($triggerFindings.Count) cảnh báo bảo mật (Điểm: $($scan.SecurityScore)/100)" `
                                -Body $topLines -Severity $triggerFindings[0].Severity
                            AddLog "Cảnh báo Webhook: $($alertResult.Detail)" $(if ($alertResult.Success) { "SUCCESS" } else { "WARNING" })
                        }
                    }

                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; scan = $scan; alert = $alertResult }
                    continue
                }

                # ---- API: Built-in Demo Attack Scenario ----
                if ($method -eq "POST" -and $path -eq "/api/scan/demo") {
                    AddLog "Đang nạp kịch bản Demo Attack (Kill Chain mô phỏng)..." "INFO"
                    $demoScan = Invoke-WinLogDemoAttackScan -RulesDir $rulesDir -DataDir $Context.DataDir
                    $script:LastScanReport = $demoScan
                    AddLog "Đã chạy xong Demo Attack: Điểm $($demoScan.SecurityScore)/100 · $(@($demoScan.Findings).Count) phát hiện trên nhiều kỹ thuật MITRE." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; scan = $demoScan }
                    continue
                }

                # ---- API: Offline .evtx File / Directory Scanner ----
                if ($method -eq "POST" -and $path -eq "/api/scan/evtx") {
                    $body = Read-HttpJsonBody -Request $req
                    $evtxPath = ([string]$body.path).Trim().Trim('"')
                    if ([string]::IsNullOrWhiteSpace($evtxPath)) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Hãy nhập đường dẫn file .evtx hoặc thư mục chứa các file .evtx." } -StatusCode 400
                        continue
                    }
                    try {
                        AddLog "Đang phân tích file .evtx offline: $evtxPath" "INFO"
                        $bfThreshold = if ($Context.Config.Alerting -and $Context.Config.Alerting.BruteForceThreshold) { [int]$Context.Config.Alerting.BruteForceThreshold } else { 5 }
                        $evtxScan = Invoke-WinLogEvtxFileScan -Path $evtxPath -BruteForceThreshold $bfThreshold -RulesDir $rulesDir -DataDir $Context.DataDir
                        $script:LastScanReport = $evtxScan
                        AddLog "Hoàn tất phân tích EVTX: $($evtxScan.TotalEvents) sự kiện · $(@($evtxScan.Findings).Count) phát hiện." "SUCCESS"
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; scan = $evtxScan }
                    }
                    catch {
                        AddLog "Lỗi đọc file .evtx: $($_.Exception.Message)" "ERROR"
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 400
                    }
                    continue
                }

                # ---- API: Live Host Persistence Snapshot (Velociraptor-inspired) ----
                if ($method -eq "GET" -and $path -eq "/api/persistence") {
                    $snap = Get-WinLogPersistenceSnapshot
                    AddLog "Đã chụp nhanh Persistence hệ thống (RunKeys=$(@($snap.RunKeys).Count), Tasks=$(@($snap.ScheduledTasks).Count), NonSystemSvcs=$(@($snap.NonSystemSvcs).Count))." "INFO"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; persistence = $snap }
                    continue
                }

                # ---- API: Sigma-Compatible Rules, Allowlist & Incident Triage State ----
                if ($method -eq "GET" -and $path -eq "/api/rules") {
                    $rList = Import-WinLogDetectionRules -RulesDir $rulesDir -DataDir $Context.DataDir
                    $alList = Get-WinLogAllowlist -DataDir $Context.DataDir
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; rules = $rList; allowlist = $alList }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/rules/toggle") {
                    $body = Read-HttpJsonBody -Request $req
                    $rid = [string]$body.ruleId
                    $en = [bool]$body.enabled
                    $disabled = [System.Collections.Generic.List[string]]::new()
                    foreach ($d in (Get-WinLogDisabledRuleIds -DataDir $Context.DataDir)) { $disabled.Add($d) }
                    if ($en) { [void]$disabled.Remove($rid) }
                    elseif (-not $disabled.Contains($rid)) { $disabled.Add($rid) }
                    Save-WinLogDisabledRuleIds -DataDir $Context.DataDir -DisabledIds $disabled.ToArray()
                    AddLog "Rule $rid đã được $(if($en){'bật'}else{'tắt'})." "INFO"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/triage/status") {
                    $body = Read-HttpJsonBody -Request $req
                    $fp = [string]$body.fingerprint
                    $stVal = [string]$body.status
                    if ($stVal -notin @("Open", "Investigating", "Resolved", "FalsePositive")) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Trạng thái không hợp lệ." } -StatusCode 400
                        continue
                    }
                    $isDemoScan = ($null -ne $script:LastScanReport -and $script:LastScanReport.PSObject.Properties['IsDemo'] -and [bool]$script:LastScanReport.IsDemo)
                    if (-not $isDemoScan) {
                        Set-WinLogFindingState -DataDir $Context.DataDir -Fingerprint $fp -Status $stVal
                    }
                    # Synchronize live LastScanReport counts, score & verdict immediately so HTML export/UI never go stale
                    if ($null -ne $script:LastScanReport) {
                        foreach ($fItem in @($script:LastScanReport.Findings)) {
                            if ($fItem.Fingerprint -eq $fp) { $fItem.Status = $stVal }
                        }
                        $actF = @($script:LastScanReport.Findings | Where-Object { $_.Status -notin @("FalsePositive", "Resolved") })
                        $cN = @($actF | Where-Object { $_.Severity -eq "Critical" }).Count
                        $hN = @($actF | Where-Object { $_.Severity -eq "High" }).Count
                        $mN = @($actF | Where-Object { $_.Severity -eq "Medium" }).Count
                        $lN = @($actF | Where-Object { $_.Severity -eq "Low" }).Count
                        $newSc = [math]::Max(0, 100 - ($cN * 30) - ($hN * 14) - ($mN * 5) - ($lN * 1))
                        $newRk = if ($cN -gt 0 -or $newSc -lt 50) { "NGUY HIỂM" } elseif ($hN -gt 0 -or $newSc -lt 80) { "CẦN CHÚ Ý" } else { "AN TOÀN" }
                        $script:LastScanReport.CriticalCount = $cN
                        $script:LastScanReport.HighCount = $hN
                        $script:LastScanReport.MediumCount = $mN
                        $script:LastScanReport.LowCount = $lN
                        $script:LastScanReport.SecurityScore = $newSc
                        $script:LastScanReport.RiskStatus = $newRk
                        # Recompute MitreMatrix and Entity alert counts from active findings so UI/Suspects never go stale
                        $tacticOrder = @("Initial Access", "Execution", "Persistence", "Privilege Escalation", "Defense Evasion", "Credential Access", "Discovery", "Lateral Movement", "Impact")
                        $sevRank = @{ "Critical" = 4; "High" = 3; "Medium" = 2; "Low" = 1; "Info" = 0 }
                        $newMatrix = foreach ($tac in $tacticOrder) {
                            $tacHits = @($actF | Where-Object { $_.Tactic -eq $tac })
                            $techGroups = @($tacHits | Group-Object -Property Mitre | ForEach-Object {
                                    $topSev = ($_.Group | Sort-Object { $sevRank[$_.Severity] } -Descending | Select-Object -First 1).Severity
                                    [pscustomobject]@{ Technique = $_.Name; Count = $_.Count; Severity = $topSev; Sample = ($_.Group[0].Title) }
                                })
                            [pscustomobject]@{ Tactic = $tac; HitCount = $tacHits.Count; Techniques = $techGroups }
                        }
                        $script:LastScanReport.MitreMatrix = @($newMatrix)
                        if ($script:LastScanReport.Entities) {
                            $actAlertMap = @{}
                            foreach ($af in $actF) {
                                foreach ($en in @($af.Entities)) {
                                    $ek = "$($en.Type)|$($en.Value)"
                                    if (-not $actAlertMap.ContainsKey($ek)) { $actAlertMap[$ek] = 0 }
                                    $actAlertMap[$ek]++
                                }
                            }
                            foreach ($pair in @(@("Users", "User"), @("IPs", "IP"), @("Processes", "Process"), @("Services", "Service"))) {
                                foreach ($entRow in @($script:LastScanReport.Entities.($pair[0]))) {
                                    $ek = "$($pair[1])|$($entRow.Name)"
                                    $entRow.Alerts = if ($actAlertMap.ContainsKey($ek)) { $actAlertMap[$ek] } else { 0 }
                                }
                            }
                        }
                        $hrObj = if ($script:LastScanReport.PSObject.Properties['HostReality']) { $script:LastScanReport.HostReality } else { $null }
                        $skCh = if ($script:LastScanReport.PSObject.Properties['SkippedChannels']) { @($script:LastScanReport.SkippedChannels) } else { @() }
                        $admFlg = if ($script:LastScanReport.PSObject.Properties['IsAdmin']) { [bool]$script:LastScanReport.IsAdmin } else { $false }
                        $script:LastScanReport.Verdict = New-WinLogIncidentVerdict -ScanReport $script:LastScanReport -IsAdmin $admFlg -IsDemo $isDemoScan -SkippedChannels $skCh -HostReality $hrObj
                    }
                    AddLog "Đã cập nhật trạng thái phát hiện [$fp] -> $stVal." "INFO"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; scan = $script:LastScanReport }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/allowlist/add") {
                    $body = Read-HttpJsonBody -Request $req
                    $rid = if ($body.ruleId) { [string]$body.ruleId } else { "*" }
                    $contains = ([string]$body.contains).Trim()
                    if ([string]::IsNullOrWhiteSpace($contains)) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Thiếu chuỗi mẫu cần bỏ qua." } -StatusCode 400
                        continue
                    }
                    $list = [System.Collections.Generic.List[object]]::new()
                    foreach ($item in (Get-WinLogAllowlist -DataDir $Context.DataDir)) { $list.Add($item) }
                    $list.Add([pscustomobject]@{
                            ruleId    = $rid
                            contains  = $contains
                            note      = if ($body.note) { [string]$body.note } else { "Thêm từ UI" }
                            createdAt = (Get-Date).ToString("yyyy-MM-dd HH:mm")
                        })
                    Save-WinLogAllowlist -DataDir $Context.DataDir -Entries $list.ToArray()
                    AddLog "Đã thêm Allowlist: [$rid] chứa '$contains'." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/allowlist/remove") {
                    $body = Read-HttpJsonBody -Request $req
                    $idx = [int]$body.index
                    $arr = @(Get-WinLogAllowlist -DataDir $Context.DataDir)
                    $newArr = [System.Collections.Generic.List[object]]::new()
                    for ($i = 0; $i -lt $arr.Count; $i++) {
                        if ($i -ne $idx) { $newArr.Add($arr[$i]) }
                    }
                    Save-WinLogAllowlist -DataDir $Context.DataDir -Entries $newArr.ToArray()
                    AddLog "Đã xóa 1 mục khỏi Allowlist." "INFO"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true }
                    continue
                }

                # ---- API: SOC Incident Case Record & Playbook Checklist (ISO 27035 / NIST SP 800-61) ----
                # Demo mode stays strictly in-memory ($script:DemoCaseRecord) so it NEVER pollutes real host case_record.json!
                $caseFile = Join-Path $Context.DataDir "case_record.json"
                if ($method -eq "GET" -and $path -eq "/api/case") {
                    $reqDemo = ($req.QueryString["mode"] -eq "demo") -or ($null -ne $script:LastScanReport -and $script:LastScanReport.PSObject.Properties['IsDemo'] -and [bool]$script:LastScanReport.IsDemo -and $req.QueryString["mode"] -ne "live")
                    if ($reqDemo) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; case = $script:DemoCaseRecord; isDemo = $true }
                        continue
                    }
                    $cRec = @{ analyst = ""; disposition = "Open"; notes = ""; completedKeys = @(); updatedAtLocal = "" }
                    if (Test-Path -LiteralPath $caseFile -PathType Leaf) {
                        try {
                            $loaded = Get-Content -LiteralPath $caseFile -Raw -Encoding UTF8 | ConvertFrom-Json
                            if ($loaded) {
                                $cRec.analyst = [string]$loaded.analyst
                                $cRec.disposition = if ($loaded.disposition) { [string]$loaded.disposition } else { "Open" }
                                $cRec.notes = [string]$loaded.notes
                                $cRec.completedKeys = @($loaded.completedKeys | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { [string]$_ })
                                $cRec.updatedAtLocal = [string]$loaded.updatedAtLocal
                            }
                        }
                        catch { Write-Verbose $_.Exception.Message }
                    }
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; case = $cRec; isDemo = $false }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/case/save") {
                    $body = Read-HttpJsonBody -Request $req
                    $disp = if ($body.disposition) { [string]$body.disposition } else { "Open" }
                    if ($disp -notin @("Open", "TruePositive", "FalsePositive", "Escalate", "Benign")) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Kết luận sự cố không hợp lệ." } -StatusCode 400
                        continue
                    }
                    $analystVal = ([string]$body.analyst).Trim()
                    if ($analystVal.Length -gt 80) { $analystVal = $analystVal.Substring(0, 80) }
                    $notesVal = ([string]$body.notes).Trim()
                    if ($notesVal.Length -gt 2000) { $notesVal = $notesVal.Substring(0, 2000) }
                    $keysClean = @(
                        $body.completedKeys |
                        ForEach-Object { ([string]$_).Trim() } |
                        Where-Object { $_ -match '^[a-z0-9\-]{1,40}$' } |
                        Select-Object -Unique -First 30
                    )
                    $isClear = [string]::IsNullOrWhiteSpace($analystVal) -and [string]::IsNullOrWhiteSpace($notesVal) -and $disp -eq "Open" -and $keysClean.Count -eq 0
                    $cRec = @{
                        analyst        = $analystVal
                        disposition    = $disp
                        notes          = $notesVal
                        completedKeys  = $keysClean
                        updatedAtLocal = if ($isClear) { "" } else { (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") }
                    }
                    $isDemoCase = ([bool]$body.isDemo) -or ($null -ne $script:LastScanReport -and $script:LastScanReport.PSObject.Properties['IsDemo'] -and [bool]$script:LastScanReport.IsDemo)
                    if ($isDemoCase) {
                        $script:DemoCaseRecord = $cRec
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; case = $cRec; isDemo = $true }
                        continue
                    }
                    if (-not (Test-Path -LiteralPath $Context.DataDir)) {
                        New-Item -ItemType Directory -Path $Context.DataDir -Force | Out-Null
                    }
                    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
                    $tmpCase = "$caseFile.tmp"
                    [System.IO.File]::WriteAllText($tmpCase, ($cRec | ConvertTo-Json -Depth 4), $utf8NoBom)
                    Move-Item -LiteralPath $tmpCase -Destination $caseFile -Force
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; case = $cRec; isDemo = $false }
                    continue
                }

                # ---- API: Standalone HTML Security Report ----
                if ($method -eq "GET" -and $path -eq "/api/report/html") {
                    if ($null -eq $script:LastScanReport) {
                        $bfDef = if ($Context.Config.Alerting -and $Context.Config.Alerting.BruteForceThreshold) { [int]$Context.Config.Alerting.BruteForceThreshold } else { 5 }
                        $script:LastScanReport = Invoke-WinLogQuickTriageScan -Hours 24 -BruteForceThreshold $bfDef -RulesDir $rulesDir -DataDir $Context.DataDir
                    }
                    $isDemoRpt = ($script:LastScanReport.PSObject.Properties['IsDemo'] -and [bool]$script:LastScanReport.IsDemo)
                    $caseRecForRpt = $null
                    if ($isDemoRpt) {
                        $caseRecForRpt = $script:DemoCaseRecord
                    }
                    elseif (Test-Path -LiteralPath $caseFile -PathType Leaf) {
                        try {
                            $ld = Get-Content -LiteralPath $caseFile -Raw -Encoding UTF8 | ConvertFrom-Json
                            if ($ld) {
                                $caseRecForRpt = @{
                                    analyst        = [string]$ld.analyst
                                    disposition    = if ($ld.disposition) { [string]$ld.disposition } else { "Open" }
                                    notes          = [string]$ld.notes
                                    completedKeys  = @($ld.completedKeys | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { [string]$_ })
                                    updatedAtLocal = [string]$ld.updatedAtLocal
                                }
                            }
                        }
                        catch { Write-Verbose $_.Exception.Message }
                    }
                    $reportDir = Join-Path $Context.DataDir "Reports"
                    $fileName = "WinLogSecurityReport_$($env:COMPUTERNAME)_$(Get-Date -Format 'yyyyMMdd_HHmmss').html"
                    $outPath = Join-Path $reportDir $fileName
                    [void](Export-WinLogHtmlReport -ScanReport $script:LastScanReport -OutputPath $outPath -CaseRecord $caseRecForRpt)
                    $htmlBytes = [System.IO.File]::ReadAllBytes($outPath)
                    # Prune old generated reports (keep latest 15) to avoid unbounded disk growth
                    try {
                        @(Get-ChildItem -Path $reportDir -Filter "*.html" -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -Skip 15) |
                            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
                    }
                    catch { Write-Verbose $_.Exception.Message }
                    $extra = @{}
                    if ($req.QueryString["download"] -eq "1") {
                        $extra["Content-Disposition"] = "attachment; filename=`"$fileName`""
                    }
                    Write-HttpBytesResponse -Response $resp -Bytes $htmlBytes -ContentType "text/html; charset=utf-8" -ExtraHeaders $extra
                    continue
                }

                # ---- API: Export CSV / JSONL ----
                if ($method -eq "GET" -and ($path -eq "/api/export/csv" -or $path -eq "/api/export/jsonl")) {
                    if ($null -eq $script:LastScanReport) {
                        $bfDef = if ($Context.Config.Alerting -and $Context.Config.Alerting.BruteForceThreshold) { [int]$Context.Config.Alerting.BruteForceThreshold } else { 5 }
                        $script:LastScanReport = Invoke-WinLogQuickTriageScan -Hours 24 -BruteForceThreshold $bfDef -RulesDir $rulesDir -DataDir $Context.DataDir
                    }
                    $fmt = if ($path.EndsWith("csv")) { "CSV" } else { "JSONL" }
                    $ext = $fmt.ToLowerInvariant()
                    $tmpOut = Join-Path $env:TEMP ("wlc_webexp_" + [guid]::NewGuid().ToString('N').Substring(0, 8) + ".$ext")
                    try {
                        [void](Export-WinLogLocalReport -Events @($script:LastScanReport.Events) -OutputPath $tmpOut -Format $fmt)
                        $bytes = [System.IO.File]::ReadAllBytes($tmpOut)
                        $ctype = if ($fmt -eq "CSV") { "text/csv; charset=utf-8" } else { "application/x-ndjson; charset=utf-8" }
                        $dlName = "winlog_events_$(Get-Date -Format 'yyyyMMdd_HHmmss').$ext"
                        Write-HttpBytesResponse -Response $resp -Bytes $bytes -ContentType $ctype -ExtraHeaders @{ "Content-Disposition" = "attachment; filename=`"$dlName`"" }
                    }
                    finally {
                        Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
                    }
                    continue
                }

                # ---- API: Config Save / Reload / Sync .env / Gen Key ----
                if ($method -eq "POST" -and $path -eq "/api/config/save") {
                    $body = Read-HttpJsonBody -Request $req
                    # Deep-clone current config before mutating so failed validation NEVER corrupts in-memory state
                    $cfg = ConvertTo-WinLogConfig -InputObject (($Context.Config | ConvertTo-Json -Depth 10) | ConvertFrom-Json)
                    if ($body.Remote) {
                        if ($null -ne $body.Remote.EndpointUrl) { $cfg.Remote.EndpointUrl = ([string]$body.Remote.EndpointUrl).Trim() }
                        if ($null -ne $body.Remote.User) { $cfg.Remote.User = ([string]$body.Remote.User).Trim() }
                        if ($null -ne $body.Remote.ApiKey) { $cfg.Remote.ApiKey = ([string]$body.Remote.ApiKey).Trim() }
                        if ($null -ne $body.Remote.TimeoutSeconds) { $cfg.Remote.TimeoutSeconds = [int]$body.Remote.TimeoutSeconds }
                        if ($null -ne $body.Remote.AllowInsecureHttp) { $cfg.Remote.AllowInsecureHttp = [bool]$body.Remote.AllowInsecureHttp }
                    }
                    if ($body.Ui) {
                        if ($null -ne $body.Ui.KibanaUrl) {
                            $kUrl = ([string]$body.Ui.KibanaUrl).Trim()
                            if ($kUrl -and $kUrl -notmatch '^https?://') {
                                Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "KibanaUrl phải bắt đầu bằng http:// hoặc https://." } -StatusCode 400
                                continue
                            }
                            $cfg.Ui.KibanaUrl = $kUrl
                        }
                    }
                    if ($body.Alerting) {
                        if ($null -ne $body.Alerting.Enabled) { $cfg.Alerting.Enabled = [bool]$body.Alerting.Enabled }
                        if ($null -ne $body.Alerting.MinSeverity) { $cfg.Alerting.MinSeverity = [string]$body.Alerting.MinSeverity }
                        if ($null -ne $body.Alerting.BruteForceThreshold) { $cfg.Alerting.BruteForceThreshold = [math]::Max(1, [int]$body.Alerting.BruteForceThreshold) }
                        if ($null -ne $body.Alerting.DiscordWebhookUrl) { $cfg.Alerting.DiscordWebhookUrl = ([string]$body.Alerting.DiscordWebhookUrl).Trim() }
                        if ($null -ne $body.Alerting.TelegramBotToken) { $cfg.Alerting.TelegramBotToken = ([string]$body.Alerting.TelegramBotToken).Trim() }
                        if ($null -ne $body.Alerting.TelegramChatId) { $cfg.Alerting.TelegramChatId = ([string]$body.Alerting.TelegramChatId).Trim() }
                    }
                    if ($body.Collection) {
                        if ($null -ne $body.Collection.DefaultIntervalMinutes) { $cfg.Collection.DefaultIntervalMinutes = [math]::Max(1, [int]$body.Collection.DefaultIntervalMinutes) }
                        if ($null -ne $body.Collection.RetryQueueBefore) { $cfg.Collection.RetryQueueBefore = [bool]$body.Collection.RetryQueueBefore }
                        if ($null -ne $body.Collection.Subscriptions) {
                            $newSubs = @(foreach ($s in @($body.Collection.Subscriptions)) {
                                    if ([string]::IsNullOrWhiteSpace([string]$s.Channel)) { continue }
                                    @{ Channel = ([string]$s.Channel).Trim(); Enabled = ($s.Enabled -ne $false); EventIDs = @(@($s.EventIDs) | ForEach-Object { [int]$_ }) }
                                })
                            if ($newSubs.Count -gt 0) { $cfg.Collection.Subscriptions = $newSubs }
                        }
                    }
                    if ($body.Queue) {
                        if ($null -ne $body.Queue.MaxSizeMB) { $cfg.Queue.MaxSizeMB = [math]::Max(10, [int]$body.Queue.MaxSizeMB) }
                        if ($null -ne $body.Queue.MaxAttempts) { $cfg.Queue.MaxAttempts = [math]::Max(1, [int]$body.Queue.MaxAttempts) }
                        if ($null -ne $body.Queue.MaxAgeDays) { $cfg.Queue.MaxAgeDays = [math]::Max(1, [int]$body.Queue.MaxAgeDays) }
                    }
                    $val = Test-WinLogCollectorConfig -Config $cfg
                    if (-not $val.IsValid) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = ($val.Errors -join "; ") } -StatusCode 400
                        continue
                    }
                    foreach ($k in $cfg.Keys) { $Context.Config[$k] = $cfg[$k] }
                    Save-WinLogConfig -Config $Context.Config -Path $Context.ConfigPath | Out-Null
                    AddLog "Đã lưu cấu hình vào $($Context.ConfigPath)." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; config = $Context.Config }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/config/reload") {
                    $reloaded = Import-WinLogConfig -Path $Context.ConfigPath
                    foreach ($k in $reloaded.Keys) { $Context.Config[$k] = $reloaded[$k] }
                    AddLog "Đã tải lại cấu hình mới nhất từ $($Context.ConfigPath)." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; config = $Context.Config }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/config/sync-env") {
                    $envPath = Join-Path $repoRoot "deploy\elk\.env"
                    $envCfg = Get-WinLogElkEnvConfig -EnvFilePath $envPath
                    if (-not $envCfg.Exists -or [string]::IsNullOrWhiteSpace($envCfg.ApiKey)) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Không tìm thấy WINLOG_API_KEY trong deploy/elk/.env. Hãy chạy cài đặt ELK 1-Click trước." } -StatusCode 404
                        continue
                    }
                    $Context.Config.Remote.EndpointUrl = "http://127.0.0.1:$($envCfg.IngestPort)"
                    $Context.Config.Remote.User = $envCfg.User
                    $Context.Config.Remote.ApiKey = $envCfg.ApiKey
                    $Context.Config.Ui.KibanaUrl = "http://127.0.0.1:$($envCfg.KibanaPort)"
                    Save-WinLogConfig -Config $Context.Config -Path $Context.ConfigPath | Out-Null
                    AddLog "Đã đồng bộ API Key từ deploy/elk/.env vào config.json." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; config = $Context.Config }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/config/gen-key") {
                    $newKey = New-WinLogApiKey
                    $envPath = Join-Path $repoRoot "deploy\elk\.env"
                    $u = if ($Context.Config.Remote.User) { $Context.Config.Remote.User } else { "winlog" }
                    Save-WinLogElkEnvConfig -EnvFilePath $envPath -ApiKey $newKey -User $u | Out-Null
                    $Context.Config.Remote.ApiKey = $newKey
                    Save-WinLogConfig -Config $Context.Config -Path $Context.ConfigPath | Out-Null
                    AddLog "Đã tạo API Key 256-bit mới và đồng bộ sang deploy/elk/.env & config.json." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; config = $Context.Config }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/preset") {
                    $body = Read-HttpJsonBody -Request $req
                    $presetName = [string]$body.preset
                    $Context.Config.Collection.Subscriptions = Get-WinLogSubscriptionPreset -PresetName $presetName
                    Save-WinLogConfig -Config $Context.Config -Path $Context.ConfigPath | Out-Null
                    AddLog "Đã áp dụng bộ mẫu kênh '$presetName'." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/checkpoint/reset") {
                    $body = Read-HttpJsonBody -Request $req
                    $ch = [string]$body.channel
                    $cleared = Clear-WinLogCollectorCheckpoint -StateFile $Context.StateFile -Channel $ch
                    AddLog $(if ($cleared) { "Đã đặt lại Checkpoint cho kênh '$ch'." } else { "Kênh '$ch' chưa có Checkpoint." }) "INFO"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; cleared = $cleared }
                    continue
                }

                # ---- API: Alerting Test ----
                if ($method -eq "POST" -and $path -eq "/api/alert/test") {
                    $res = Send-WinLogAlertWebhook -AlertConfig $Context.Config.Alerting `
                        -Title "Kiểm tra kết nối Cảnh báo WinLogCollector" `
                        -Body "Cảnh báo thử nghiệm thành công lúc $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')." `
                        -Severity "High"
                    AddLog "Test cảnh báo Webhook: $($res.Detail)" $(if ($res.Success) { "SUCCESS" } else { "ERROR" })
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $res.Success; detail = $res.Detail }
                    continue
                }

                # ---- API: ELK Optional Actions ----
                if ($method -eq "POST" -and $path -eq "/api/elk/test-tcp") {
                    $okTcp = Test-IngestConnectivity -EndpointUrl $Context.Config.Remote.EndpointUrl -TimeoutMs 3000
                    AddLog $(if ($okTcp) { "[TCP OK] Logstash tại $($Context.Config.Remote.EndpointUrl) đang lắng nghe." } else { "[TCP LỖI] Không kết nối được tới $($Context.Config.Remote.EndpointUrl)." }) $(if ($okTcp) { "SUCCESS" } else { "ERROR" })
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $okTcp; endpoint = $Context.Config.Remote.EndpointUrl }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/elk/test-auth") {
                    $r = $Context.Config.Remote
                    $authRes = Test-IngestAuth -EndpointUrl $r.EndpointUrl -User $r.User -ApiKey $r.ApiKey -TimeoutSeconds $r.TimeoutSeconds -AllowInsecureHttp ($r.AllowInsecureHttp -ne $false)
                    AddLog $(if ($authRes.Success) { "[AUTH OK] Xác thực API Key thành công (HTTP $($authRes.StatusCode))." } else { "[AUTH LỖI] $($authRes.Error)" }) $(if ($authRes.Success) { "SUCCESS" } else { "ERROR" })
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $authRes.Success; statusCode = $authRes.StatusCode; error = $authRes.Error }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/elk/setup") {
                    $setupScript = Join-Path $repoRoot "setup-elk.ps1"
                    if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Không tìm thấy setup-elk.ps1" } -StatusCode 404
                        continue
                    }
                    Start-Process powershell.exe -ArgumentList "-NoExit -ExecutionPolicy Bypass -File `"$setupScript`" -SendSeedEvent" | Out-Null
                    AddLog "Đã mở trình cài đặt ELK 1-Click (kèm tự import Kibana Dashboard). Sau khi xong hãy bấm 'Tải lại config.json'." "INFO"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/elk/cycle") {
                    $body = Read-HttpJsonBody -Request $req
                    $mode = if ($body.mode -eq "limited") { "limited" } else { "continuous" }
                    $sTime = $null; $eTime = $null
                    if ($mode -eq "limited") {
                        $mins = if ($body.lookbackMinutes) { [int]$body.lookbackMinutes } else { 60 }
                        $eTime = [DateTime]::UtcNow
                        $sTime = $eTime.AddMinutes(-$mins)
                    }
                    $cycRes = Invoke-WinLogCollectorCycle -Context $Context -Mode $mode -StartTime $sTime -EndTime $eTime `
                        -RetryQueueBefore ($Context.Config.Collection.RetryQueueBefore -ne $false) -Source "WebConsole"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = ($cycRes.ExitCode -eq 0); result = $cycRes }
                    continue
                }

                # ---- API: Queue / Quarantine ----
                if ($method -eq "POST" -and $path -eq "/api/queue/retry-all") {
                    [void](Reset-WinLogQueueBackoff -QueueDir $Context.QueueDir)
                    $r = $Context.Config.Remote
                    $q = $Context.Config.Queue
                    $ret = Invoke-WinLogQueueRetry -QueueDir $Context.QueueDir -QuarantineDir $Context.QuarantineDir `
                        -EndpointUrl $r.EndpointUrl -User $r.User -ApiKey $r.ApiKey -TimeoutSeconds $r.TimeoutSeconds `
                        -AllowInsecureHttp ($r.AllowInsecureHttp -ne $false) `
                        -MaxSizeMB $q.MaxSizeMB -MaxAttempts $q.MaxAttempts -MaxAgeDays $q.MaxAgeDays
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $ret.Success; result = $ret }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/queue/restore") {
                    $body = Read-HttpJsonBody -Request $req
                    $fn = [string]$body.fileName
                    if ($fn -and ($fn -match '[*?\\/]' -or -not $fn.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase))) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Tên file archive không hợp lệ." } -StatusCode 400
                        continue
                    }
                    $cnt = Restore-WinLogQuarantineItem -QuarantineDir $Context.QuarantineDir -QueueDir $Context.QueueDir -FileName $fn
                    AddLog "Đã khôi phục $cnt gói từ Quarantine về Queue." "SUCCESS"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; count = $cnt }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/queue/delete") {
                    $body = Read-HttpJsonBody -Request $req
                    $fn = [string]$body.fileName
                    if ([string]::IsNullOrWhiteSpace($fn) -or $fn -match '[*?\\/]' -or -not $fn.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase)) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Tên file archive cần xóa không hợp lệ." } -StatusCode 400
                        continue
                    }
                    $dir = if ($body.area -eq "Quarantine") { $Context.QuarantineDir } else { $Context.QueueDir }
                    $cnt = Remove-WinLogArchiveItem -Directory $dir -FileName $fn
                    AddLog "Đã xóa $cnt gói khỏi $($body.area)." "WARNING"
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; count = $cnt }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/queue/inspect") {
                    $body = Read-HttpJsonBody -Request $req
                    $fn = [string]$body.fileName
                    if ([string]::IsNullOrWhiteSpace($fn) -or $fn -match '[*?\\/]' -or -not $fn.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase)) {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Tên file archive cần xem không hợp lệ." } -StatusCode 400
                        continue
                    }
                    $dir = if ($body.area -eq "Quarantine") { $Context.QuarantineDir } else { $Context.QueueDir }
                    $sum = Get-WinLogArchiveSummary -ArchivePath (Join-Path $dir $fn) -SampleCount 10
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $sum.Success; summary = $sum }
                    continue
                }

                # ---- API: Task Scheduler ----
                if ($method -eq "POST" -and $path -eq "/api/task/register") {
                    $mainScript = if ($Context.MainScriptPath) { $Context.MainScriptPath } else { Join-Path $repoRoot "Main.ps1" }
                    $reg = Register-WinLogScheduledTask -MainScriptPath $mainScript -ConfigPath $Context.ConfigPath -IntervalMinutes ([int]$Context.Config.Collection.DefaultIntervalMinutes)
                    AddLog $(if ($reg.Success) { "Đã đăng ký Windows Task Scheduler chạy ngầm dưới quyền SYSTEM." } else { "Đăng ký Task thất bại: $($reg.Error)" }) $(if ($reg.Success) { "SUCCESS" } else { "ERROR" })
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $reg.Success; error = $reg.Error }
                    continue
                }
                if ($method -eq "POST" -and $path -eq "/api/task/run") {
                    $run = Start-WinLogScheduledTaskNow
                    AddLog $(if ($run.Success) { "Đã chạy thử Scheduled Task nền." } else { "Không thể chạy thử Task: $($run.Error)" }) $(if ($run.Success) { "SUCCESS" } else { "ERROR" })
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $run.Success; error = $run.Error }
                    continue
                }
                if ($method -eq "POST" -and $path -eq "/api/task/unregister") {
                    $unreg = Unregister-WinLogScheduledTask
                    AddLog $unreg.Message $(if ($unreg.Success) { "SUCCESS" } else { "ERROR" })
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $unreg.Success; message = $unreg.Message }
                    continue
                }

                # ---- API: Elevate Admin (Hidden PowerShell window + WaitForPid handoff!) & Shutdown ----
                if ($method -eq "POST" -and $path -eq "/api/elevate") {
                    $mainScript = if ($Context.MainScriptPath) { $Context.MainScriptPath } else { Join-Path $repoRoot "Main.ps1" }
                    try {
                        Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$mainScript`" -ConfigPath `"$($Context.ConfigPath)`" -Port $boundPort -WaitForPid $PID -NoBrowser" -ErrorAction Stop
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $true; message = "Đang khởi động lại ngầm với quyền Administrator..." }
                        $running = $false
                    }
                    catch {
                        Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 400
                    }
                    continue
                }

                if ($method -eq "POST" -and $path -eq "/api/shutdown") {
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $true }
                    $running = $false
                    continue
                }

                Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = "Not Found: $path" } -StatusCode 404
            }
            catch [System.ArgumentException] {
                try {
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 400
                }
                catch { Write-Verbose $_.Exception.Message }
            }
            catch {
                try {
                    Write-HttpJsonResponse -Response $resp -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
                }
                catch { Write-Verbose $_.Exception.Message }
            }
        }
    }
    finally {
        try { $listener.Stop() } catch { Write-Verbose $_.Exception.Message }
        try { $listener.Close() } catch { Write-Verbose $_.Exception.Message }
    }
}

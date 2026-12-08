# =====================================================
# Helpers.ps1 - Utility: Tien ich ho tro nguoi dung (Zero WinForms)
# - Presets, Channel discovery & Common Windows Event ID reference
# - SSH Key generation, Public Key reader, ssh-keyscan, Docker key injector
# - Queue force-retry / delete, Archive inspector & Quarantine restore
# - Checkpoint inspection & reset
# - Local Event Preview & Export (JSONL / CSV)
# - Windows Task Scheduler registration, status & run-now helpers
# =====================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param()

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function global:Get-WinLogSubscriptionPreset {
    param(
        [ValidateSet("Default", "SecuritySOC", "SystemAndApp", "PowerShellFocus")]
        [string]$PresetName = "Default"
    )

    switch ($PresetName) {
        "SecuritySOC" {
            return @(
                @{ Channel = "Security"; Enabled = $true; EventIDs = @(4624, 4625, 4634, 4648, 4672, 4688, 4697, 4698, 4720, 4726, 4732, 1102) }
                @{ Channel = "System"; Enabled = $true; EventIDs = @(6005, 6006, 6008, 7045) }
                @{ Channel = "Microsoft-Windows-PowerShell/Operational"; Enabled = $true; EventIDs = @(4103, 4104) }
                @{ Channel = "Application"; Enabled = $true; EventIDs = @() }
            )
        }
        "SystemAndApp" {
            return @(
                @{ Channel = "System"; Enabled = $true; EventIDs = @() }
                @{ Channel = "Application"; Enabled = $true; EventIDs = @() }
            )
        }
        "PowerShellFocus" {
            return @(
                @{ Channel = "Microsoft-Windows-PowerShell/Operational"; Enabled = $true; EventIDs = @(4103, 4104) }
                @{ Channel = "Windows PowerShell"; Enabled = $true; EventIDs = @(400, 600, 800) }
            )
        }
        default {
            return @(
                @{ Channel = "Security"; Enabled = $true; EventIDs = @(4624, 4625, 4634, 4647, 4688, 4720, 4732, 1102) }
                @{ Channel = "System"; Enabled = $true; EventIDs = @(6005, 6006, 6008, 7045) }
                @{ Channel = "Application"; Enabled = $true; EventIDs = @() }
                @{ Channel = "Microsoft-Windows-PowerShell/Operational"; Enabled = $true; EventIDs = @(4103, 4104) }
            )
        }
    }
}

function global:Get-CommonWinLogChannel {
    return @(
        "Security",
        "System",
        "Application",
        "Microsoft-Windows-PowerShell/Operational",
        "Windows PowerShell",
        "Microsoft-Windows-TaskScheduler/Operational",
        "Microsoft-Windows-Windows Defender/Operational",
        "Microsoft-Windows-TerminalServices-LocalSessionManager/Operational",
        "Microsoft-Windows-Sysmon/Operational"
    )
}

function global:Get-InstalledWinLogChannel {
    param([string]$Filter = "")
    $result = [System.Collections.Generic.List[string]]::new()
    foreach ($c in (Get-CommonWinLogChannel)) {
        if ([string]::IsNullOrWhiteSpace($Filter) -or $c -like "*$Filter*") {
            $result.Add($c)
        }
    }
    try {
        $sessionLogs = [System.Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogNames()
        foreach ($name in ($sessionLogs | Sort-Object)) {
            if (-not $result.Contains($name)) {
                if ([string]::IsNullOrWhiteSpace($Filter) -or $name -like "*$Filter*") {
                    $result.Add($name)
                }
            }
        }
    }
    catch {
        Write-Verbose "GetLogNames fallback: $($_.Exception.Message)"
    }
    return $result.ToArray()
}

function global:Get-CommonWinEventIdReference {
    return @(
        [pscustomobject]@{ EventId = 4624; Channel = "Security"; Description = "Đăng nhập thành công (Logon Success)" }
        [pscustomobject]@{ EventId = 4625; Channel = "Security"; Description = "Đăng nhập thất bại / Sai mật khẩu (Logon Failure)" }
        [pscustomobject]@{ EventId = 4634; Channel = "Security"; Description = "Đăng xuất phiên làm việc (Logoff)" }
        [pscustomobject]@{ EventId = 4647; Channel = "Security"; Description = "Người dùng chủ động đăng xuất" }
        [pscustomobject]@{ EventId = 4648; Channel = "Security"; Description = "Đăng nhập chỉ định thông tin (RunAs / Explicit Logon)" }
        [pscustomobject]@{ EventId = 4672; Channel = "Security"; Description = "Gán đặc quyền quản trị cao (Special Privileges)" }
        [pscustomobject]@{ EventId = 4688; Channel = "Security"; Description = "Khởi chạy tiến trình mới (Process Created)" }
        [pscustomobject]@{ EventId = 4697; Channel = "Security"; Description = "Cài đặt dịch vụ vào hệ thống (Security Service Install)" }
        [pscustomobject]@{ EventId = 4698; Channel = "Security"; Description = "Tạo Scheduled Task mới" }
        [pscustomobject]@{ EventId = 4720; Channel = "Security"; Description = "Tạo tài khoản người dùng mới" }
        [pscustomobject]@{ EventId = 4726; Channel = "Security"; Description = "Xóa tài khoản người dùng" }
        [pscustomobject]@{ EventId = 4732; Channel = "Security"; Description = "Thêm thành viên vào nhóm bảo mật cục bộ" }
        [pscustomobject]@{ EventId = 1102; Channel = "Security"; Description = "Xóa nhật ký kiểm toán Security (Audit Log Cleared)" }
        [pscustomobject]@{ EventId = 6005; Channel = "System"; Description = "Dịch vụ Event Log khởi động (Máy bật)" }
        [pscustomobject]@{ EventId = 6006; Channel = "System"; Description = "Dịch vụ Event Log dừng (Tắt máy bình thường)" }
        [pscustomobject]@{ EventId = 6008; Channel = "System"; Description = "Tắt máy đột ngột / Mất điện (Unexpected Shutdown)" }
        [pscustomobject]@{ EventId = 7045; Channel = "System"; Description = "Cài đặt Windows Service mới" }
        [pscustomobject]@{ EventId = 4103; Channel = "Microsoft-Windows-PowerShell/Operational"; Description = "Thực thi lệnh / Module PowerShell" }
        [pscustomobject]@{ EventId = 4104; Channel = "Microsoft-Windows-PowerShell/Operational"; Description = "Nội dung khối mã PowerShell (Script Block Logging)" }
    )
}

function global:New-WinLogApiKey {
    param([int]$NumBytes = 32)
    $bytes = New-Object byte[] $NumBytes
    $rng = [System.Security.Cryptography.RNGCryptoServiceProvider]::new()
    try {
        $rng.GetBytes($bytes)
    }
    finally {
        $rng.Dispose()
    }
    return ([BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

function global:Get-WinLogElkEnvConfig {
    param([Parameter(Mandatory)][string]$EnvFilePath)
    $result = @{
        Exists     = $false
        User       = "winlog"
        ApiKey     = ""
        IngestPort = 8080
        ElasticPort = 9200
        KibanaPort = 5601
    }
    if (-not (Test-Path -LiteralPath $EnvFilePath -PathType Leaf)) {
        return [pscustomobject]$result
    }
    $result.Exists = $true
    foreach ($line in [System.IO.File]::ReadAllLines($EnvFilePath)) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) { continue }
        $idx = $trimmed.IndexOf('=')
        if ($idx -lt 1) { continue }
        $k = $trimmed.Substring(0, $idx).Trim()
        $v = $trimmed.Substring($idx + 1).Trim().Trim('"').Trim("'")
        switch ($k) {
            'WINLOG_INGEST_USER' { if ($v) { $result.User = $v } }
            'WINLOG_API_KEY'     { $result.ApiKey = $v }
            'WINLOG_INGEST_PORT' { $p = 0; if ([int]::TryParse($v, [ref]$p)) { $result.IngestPort = $p } }
            'ELASTIC_PORT'       { $p = 0; if ([int]::TryParse($v, [ref]$p)) { $result.ElasticPort = $p } }
            'KIBANA_PORT'        { $p = 0; if ([int]::TryParse($v, [ref]$p)) { $result.KibanaPort = $p } }
        }
    }
    return [pscustomobject]$result
}

function global:Save-WinLogElkEnvConfig {
    param(
        [Parameter(Mandatory)][string]$EnvFilePath,
        [Parameter(Mandatory)][string]$ApiKey,
        [string]$User = "winlog",
        [int]$IngestPort = 8080,
        [int]$ElasticPort = 9200,
        [int]$KibanaPort = 5601
    )
    $dir = Split-Path -Path $EnvFilePath -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
    }
    $content = @(
        "# Generated by WinLogCollector (do not commit to git)"
        "WINLOG_INGEST_USER=$User"
        "WINLOG_API_KEY=$ApiKey"
        "WINLOG_INGEST_PORT=$IngestPort"
        "ELASTIC_PORT=$ElasticPort"
        "KIBANA_PORT=$KibanaPort"
    ) -join "`n"
    $tmp = "$EnvFilePath.tmp"
    [System.IO.File]::WriteAllText($tmp, "$content`n", [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $EnvFilePath -Force
    return $EnvFilePath
}

function global:Reset-WinLogQueueBackoff {
    param(
        [Parameter(Mandatory)][string]$QueueDir,
        [string]$FileName = $null
    )
    if (-not (Test-Path -LiteralPath $QueueDir)) { return 0 }

    $updated = 0
    $nowUtc = [DateTime]::UtcNow.ToString("o")
    $zips = if (-not [string]::IsNullOrWhiteSpace($FileName)) {
        @(Get-ChildItem -Path $QueueDir -Filter $FileName -ErrorAction SilentlyContinue)
    }
    else {
        @(Get-ChildItem -Path $QueueDir -Filter "*.zip" -ErrorAction SilentlyContinue)
    }
    foreach ($z in $zips) {
        $sidecar = [IO.Path]::ChangeExtension($z.FullName, ".queue.json")
        $meta = if (Test-Path -LiteralPath $sidecar -PathType Leaf) {
            try { Get-Content -LiteralPath $sidecar -Raw | ConvertFrom-Json } catch { $null }
        }
        else { $null }

        $newMeta = @{
            attempt        = if ($meta -and $null -ne $meta.attempt) { [int]$meta.attempt } else { 0 }
            createdUtc     = if ($meta -and $meta.createdUtc) { $meta.createdUtc } else { $z.CreationTimeUtc.ToString("o") }
            nextAttemptUtc = $nowUtc
            lastError      = if ($meta -and $meta.lastError) { [string]$meta.lastError } else { "" }
            state          = "Pending"
        }
        Write-QueueSidecar -SidecarPath $sidecar -Metadata $newMeta
        $updated++
    }
    return $updated
}

function global:Restore-WinLogQuarantineItem {
    param(
        [Parameter(Mandatory)][string]$QuarantineDir,
        [Parameter(Mandatory)][string]$QueueDir,
        [string]$FileName = $null
    )

    if (-not (Test-Path -LiteralPath $QuarantineDir)) { return 0 }
    if (-not (Test-Path -LiteralPath $QueueDir)) { New-Item -Path $QueueDir -ItemType Directory -Force | Out-Null }

    $zips = if (-not [string]::IsNullOrWhiteSpace($FileName)) {
        @(Get-ChildItem -Path $QuarantineDir -Filter $FileName -ErrorAction SilentlyContinue)
    }
    else {
        @(Get-ChildItem -Path $QuarantineDir -Filter "*.zip" -ErrorAction SilentlyContinue)
    }

    $restored = 0
    $nowUtc = [DateTime]::UtcNow.ToString("o")
    foreach ($z in $zips) {
        $destZip = Join-Path $QueueDir $z.Name
        Move-Item -LiteralPath $z.FullName -Destination $destZip -Force

        $oldSidecar = [IO.Path]::ChangeExtension($z.FullName, ".queue.json")
        if (Test-Path -LiteralPath $oldSidecar) {
            Remove-Item -LiteralPath $oldSidecar -Force -ErrorAction SilentlyContinue
        }

        $newSidecar = [IO.Path]::ChangeExtension($destZip, ".queue.json")
        Write-QueueSidecar -SidecarPath $newSidecar -Metadata @{
            attempt        = 0
            createdUtc     = $nowUtc
            nextAttemptUtc = $nowUtc
            lastError      = "Khôi phục từ Quarantine"
            state          = "Pending"
        }
        $restored++
    }
    return $restored
}

function global:Remove-WinLogArchiveItem {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [string]$FileName = $null
    )
    if (-not (Test-Path -LiteralPath $Directory)) { return 0 }
    $targets = if (-not [string]::IsNullOrWhiteSpace($FileName)) {
        @(Get-ChildItem -Path $Directory -Filter $FileName -ErrorAction SilentlyContinue)
    }
    else {
        @(Get-ChildItem -Path $Directory -Filter "*.zip" -ErrorAction SilentlyContinue)
    }

    $removed = 0
    foreach ($t in $targets) {
        $sidecar = [IO.Path]::ChangeExtension($t.FullName, ".queue.json")
        Remove-Item -LiteralPath $t.FullName -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $sidecar) {
            Remove-Item -LiteralPath $sidecar -Force -ErrorAction SilentlyContinue
        }
        $removed++
    }
    return $removed
}

function global:Get-WinLogArchiveSummary {
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [int]$SampleCount = 10
    )

    if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf)) {
        return [pscustomobject]@{ Success = $false; Error = "Không tìm thấy file archive: $ArchivePath" }
    }

    $zip = $null
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
        $manifestObj = $null
        $sampleLines = [System.Collections.Generic.List[string]]::new()
        $dataEntryName = ""

        foreach ($entry in $zip.Entries) {
            if ($entry.Name -like "manifest*.json") {
                $sr = [System.IO.StreamReader]::new($entry.Open(), [System.Text.Encoding]::UTF8)
                try {
                    $manifestObj = ($sr.ReadToEnd() | ConvertFrom-Json)
                }
                finally {
                    $sr.Dispose()
                }
            }
            elseif ($entry.Name -like "*.jsonl*" -or $entry.Name -like "*.ready") {
                $dataEntryName = $entry.Name
                $sr = [System.IO.StreamReader]::new($entry.Open(), [System.Text.Encoding]::UTF8)
                try {
                    while ($sampleLines.Count -lt $SampleCount -and -not $sr.EndOfStream) {
                        $line = $sr.ReadLine()
                        if (-not [string]::IsNullOrWhiteSpace($line)) {
                            $sampleLines.Add($line)
                        }
                    }
                }
                finally {
                    $sr.Dispose()
                }
            }
        }

        return [pscustomobject]@{
            Success       = $true
            ArchivePath   = $ArchivePath
            DataEntryName = $dataEntryName
            Manifest      = $manifestObj
            SampleLines   = $sampleLines.ToArray()
            Error         = $null
        }
    }
    catch {
        return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message }
    }
    finally {
        if ($null -ne $zip) { $zip.Dispose() }
    }
}

function global:Clear-WinLogCollectorCheckpoint {
    param(
        [Parameter(Mandatory)][string]$StateFile,
        [string]$Channel = $null
    )

    if (-not (Test-Path -LiteralPath $StateFile -PathType Leaf)) { return $false }

    if ([string]::IsNullOrWhiteSpace($Channel)) {
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
        return $true
    }

    $state = Read-CollectorState -StateFile $StateFile
    $newState = @{}
    $removed = $false
    foreach ($prop in $state.PSObject.Properties) {
        if ($prop.Name -eq $Channel) {
            $removed = $true
            continue
        }
        $newState[$prop.Name] = $prop.Value
    }
    if ($removed) {
        Write-CollectorState -StateFile $StateFile -State $newState
    }
    return $removed
}

function global:Get-WinLogRecentPreview {
    param(
        [Parameter(Mandatory)][string]$Channel,
        [int[]]$EventIDs = @(),
        [int]$MaxEvents = 30
    )

    if (-not (Test-WinLogChannel -Channel $Channel)) {
        return [pscustomobject]@{ Success = $false; Events = @(); Error = "Kênh '$Channel' không tồn tại trên hệ thống này." }
    }

    $xpath = New-WinEventXPathQuery -EventIDs $EventIDs
    $reader = $null
    $items = [System.Collections.Generic.List[object]]::new()
    try {
        $query = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new(
            $Channel,
            [System.Diagnostics.Eventing.Reader.PathType]::LogName,
            $xpath
        )
        # Newest first for interactive preview
        $query.ReverseDirection = $true
        $reader = [System.Diagnostics.Eventing.Reader.EventLogReader]::new($query)
        $count = 0
        while ($count -lt $MaxEvents) {
            $ev = $reader.ReadEvent()
            if ($null -eq $ev) { break }
            try {
                $parsed = ConvertFrom-WinEventRecord -EventRecord $ev
                $summary = ""
                if ($parsed.EventData -and $parsed.EventData.Count -gt 0) {
                    $pairs = @($parsed.EventData.GetEnumerator() | Select-Object -First 3 | ForEach-Object { "$($_.Key)=$($_.Value)" })
                    $summary = ($pairs -join "; ")
                    if ($summary.Length -gt 140) { $summary = $summary.Substring(0, 140) + "..." }
                }
                $items.Add([pscustomobject]@{
                        RecordId       = $parsed.RecordId
                        TimeCreatedUtc = $parsed.TimeCreatedUtc
                        Channel        = $parsed.Channel
                        EventId        = $parsed.EventId
                        Level          = if ($parsed.LevelDisplayName) { $parsed.LevelDisplayName } else { [string]$parsed.Level }
                        Provider       = $parsed.ProviderName
                        Summary        = $summary
                        FullObject     = $parsed
                    })
                $count++
            }
            finally {
                try { $ev.Dispose() } catch { Write-Verbose "Dispose preview event: $($_.Exception.Message)" }
            }
        }
        return [pscustomobject]@{ Success = $true; Events = $items.ToArray(); Error = $null }
    }
    catch {
        return [pscustomobject]@{ Success = $false; Events = @(); Error = $_.Exception.Message }
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
    }
}

function global:Export-WinLogLocalReport {
    param(
        [Parameter(Mandatory)][array]$Events,
        [Parameter(Mandatory)][string]$OutputPath,
        [ValidateSet("CSV", "JSONL")]
        [string]$Format = "CSV"
    )

    $parentDir = Split-Path -Path $OutputPath -Parent
    if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
        New-Item -Path $parentDir -ItemType Directory -Force | Out-Null
    }

    $tmpPath = "$OutputPath.tmp"
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    if ($Format -eq "JSONL") {
        $writer = [System.IO.StreamWriter]::new($tmpPath, $false, $utf8NoBom)
        try {
            foreach ($item in $Events) {
                $obj = if ($item.PSObject.Properties['FullObject'] -and $null -ne $item.FullObject) { $item.FullObject } else { $item }
                $writer.WriteLine((ConvertTo-Json -InputObject $obj -Depth 6 -Compress))
            }
        }
        finally {
            $writer.Dispose()
        }
    }
    else {
        $rows = foreach ($item in $Events) {
            [pscustomobject]@{
                RecordId       = $item.RecordId
                TimeCreatedUtc = $item.TimeCreatedUtc
                Channel        = $item.Channel
                EventId        = $item.EventId
                Level          = $item.Level
                Provider       = $item.Provider
                Summary        = $item.Summary
            }
        }
        $csvLines = @($rows | ConvertTo-Csv -NoTypeInformation)
        [System.IO.File]::WriteAllText($tmpPath, ($csvLines -join "`r`n") + "`r`n", [System.Text.UTF8Encoding]::new($true))
    }

    Move-Item -LiteralPath $tmpPath -Destination $OutputPath -Force
    return [pscustomobject]@{ Success = $true; Path = $OutputPath; Count = $Events.Count }
}

function global:Get-WinLogScheduledTaskStatus {
    param([string]$TaskName = "WinLogCollector_Silent")
    try {
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -eq $task) {
            return [pscustomobject]@{
                Exists         = $false
                State          = "Chưa đăng ký"
                TaskName       = $TaskName
                LastRunTime    = $null
                NextRunTime    = $null
                LastTaskResult = $null
            }
        }
        $info = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            Exists         = $true
            State          = [string]$task.State
            TaskName       = $TaskName
            LastRunTime    = if ($info) { $info.LastRunTime } else { $null }
            NextRunTime    = if ($info) { $info.NextRunTime } else { $null }
            LastTaskResult = if ($info) { $info.LastTaskResult } else { $null }
        }
    }
    catch {
        return [pscustomobject]@{
            Exists         = $false
            State          = "Không rõ ($($_.Exception.Message))"
            TaskName       = $TaskName
            LastRunTime    = $null
            NextRunTime    = $null
            LastTaskResult = $null
        }
    }
}

function global:Register-WinLogScheduledTask {
    param(
        [Parameter(Mandatory)][string]$MainScriptPath,
        [Parameter(Mandatory)][string]$ConfigPath,
        [int]$IntervalMinutes = 3,
        [string]$TaskName = "WinLogCollector_Silent"
    )

    if (-not ((Get-Command Test-IsAdmin -ErrorAction SilentlyContinue) -and (Test-IsAdmin))) {
        return [pscustomobject]@{ Success = $false; Error = "Cần quyền Administrator để đăng ký Windows Task Scheduler." }
    }
    if ($IntervalMinutes -lt 1) {
        return [pscustomobject]@{ Success = $false; Error = "Chu kỳ phải >= 1 phút." }
    }

    try {
        $taskArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$MainScriptPath`" -ConfigPath `"$ConfigPath`" -Silent"
        $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $taskArgs
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
            -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
            -RepetitionDuration (New-TimeSpan -Days 3650)
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
            -Principal $principal -Settings $settings -Force | Out-Null

        return [pscustomobject]@{ Success = $true; Error = $null }
    }
    catch {
        return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message }
    }
}

function global:Start-WinLogScheduledTaskNow {
    param([string]$TaskName = "WinLogCollector_Silent")
    if (-not ((Get-Command Test-IsAdmin -ErrorAction SilentlyContinue) -and (Test-IsAdmin))) {
        return [pscustomobject]@{ Success = $false; Error = "Cần quyền Administrator để chạy Scheduled Task." }
    }
    try {
        Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop
        return [pscustomobject]@{ Success = $true; Error = $null }
    }
    catch {
        return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message }
    }
}

function global:Unregister-WinLogScheduledTask {
    param([string]$TaskName = "WinLogCollector_Silent")
    if (-not ((Get-Command Test-IsAdmin -ErrorAction SilentlyContinue) -and (Test-IsAdmin))) {
        return [pscustomobject]@{ Success = $false; Message = "Cần quyền Administrator để gỡ Scheduled Task." }
    }
    try {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -eq $existing) {
            return [pscustomobject]@{ Success = $true; Message = "Task chưa được đăng ký." }
        }
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        return [pscustomobject]@{ Success = $true; Message = "Đã gỡ bỏ Task '$TaskName'." }
    }
    catch {
        return [pscustomobject]@{ Success = $false; Message = $_.Exception.Message }
    }
}

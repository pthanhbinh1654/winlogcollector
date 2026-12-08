# =====================================================
# Orchestrator.ps1 - Core: Config, Context, Cycle lock, Collection cycle & Run history
# Shared by GUI (background runspace), Silent mode (Task Scheduler) and tests.
# =====================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param()

function global:Get-WinLogVersion { return '1.5.0' }

function global:Get-WinLogConfigValue {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name) -and $null -ne $Object[$Name] -and "$($Object[$Name])" -ne '') { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value -and "$($prop.Value)" -ne '') { return $prop.Value }
    return $Default
}

function global:ConvertTo-WinLogConfig {
    param([Parameter(Mandatory)]$InputObject)

    $remote = Get-WinLogConfigValue $InputObject 'Remote'
    $local = Get-WinLogConfigValue $InputObject 'Local'
    $collection = Get-WinLogConfigValue $InputObject 'Collection'
    $queue = Get-WinLogConfigValue $InputObject 'Queue'
    $uiCfg = Get-WinLogConfigValue $InputObject 'Ui'
    $alertCfg = Get-WinLogConfigValue $InputObject 'Alerting'

    # Backward-compatible migration if loading a legacy SFTP config with Host/Port
    $endpointUrl = [string](Get-WinLogConfigValue $remote 'EndpointUrl' '')
    if ([string]::IsNullOrWhiteSpace($endpointUrl)) {
        $legacyHost = [string](Get-WinLogConfigValue $remote 'Host' '127.0.0.1')
        $endpointUrl = "http://${legacyHost}:8080"
    }

    $subs = [System.Collections.Generic.List[object]]::new()
    $rawSubs = if ($null -ne $collection) { $collection.Subscriptions } else { $null }
    foreach ($s in @($rawSubs)) {
        if ($null -eq $s) { continue }
        $channel = [string](Get-WinLogConfigValue $s 'Channel' '')
        if ([string]::IsNullOrWhiteSpace($channel)) { continue }
        $ids = [System.Collections.Generic.List[int]]::new()
        foreach ($id in @($s.EventIDs)) {
            $n = 0
            if ($null -ne $id -and [int]::TryParse([string]$id, [ref]$n) -and $n -ge 0 -and -not $ids.Contains($n)) {
                $ids.Add($n)
            }
        }
        $subs.Add(@{
                Channel  = $channel.Trim()
                EventIDs = $ids.ToArray()
                Enabled  = [bool](Get-WinLogConfigValue $s 'Enabled' $true)
            })
    }

    return @{
        Remote     = @{
            EndpointUrl       = $endpointUrl.Trim()
            User              = [string](Get-WinLogConfigValue $remote 'User' 'winlog')
            ApiKey            = [string](Get-WinLogConfigValue $remote 'ApiKey' '')
            TimeoutSeconds    = [int](Get-WinLogConfigValue $remote 'TimeoutSeconds' 15)
            AllowInsecureHttp = [bool](Get-WinLogConfigValue $remote 'AllowInsecureHttp' $true)
        }
        Local      = @{
            DataDir = [string](Get-WinLogConfigValue $local 'DataDir' 'C:\ProgramData\WinLogCollector')
        }
        Collection = @{
            Subscriptions          = $subs.ToArray()
            DefaultIntervalMinutes = [int](Get-WinLogConfigValue $collection 'DefaultIntervalMinutes' 3)
            DefaultDurationMinutes = [int](Get-WinLogConfigValue $collection 'DefaultDurationMinutes' 9)
            AutoStartTimer         = [bool](Get-WinLogConfigValue $collection 'AutoStartTimer' $false)
            RetryQueueBefore       = [bool](Get-WinLogConfigValue $collection 'RetryQueueBefore' $true)
        }
        Queue      = @{
            MaxSizeMB   = [int](Get-WinLogConfigValue $queue 'MaxSizeMB' 2048)
            MaxAttempts = [int](Get-WinLogConfigValue $queue 'MaxAttempts' 20)
            MaxAgeDays  = [int](Get-WinLogConfigValue $queue 'MaxAgeDays' 14)
        }
        Ui         = @{
            KibanaUrl      = [string](Get-WinLogConfigValue $uiCfg 'KibanaUrl' 'http://127.0.0.1:5601')
            MinimizeToTray = [bool](Get-WinLogConfigValue $uiCfg 'MinimizeToTray' $true)
        }
        Alerting   = @{
            Enabled             = [bool](Get-WinLogConfigValue $alertCfg 'Enabled' $false)
            MinSeverity         = [string](Get-WinLogConfigValue $alertCfg 'MinSeverity' 'High')
            BruteForceThreshold = [int](Get-WinLogConfigValue $alertCfg 'BruteForceThreshold' 5)
            DiscordWebhookUrl   = [string](Get-WinLogConfigValue $alertCfg 'DiscordWebhookUrl' '')
            TelegramBotToken    = [string](Get-WinLogConfigValue $alertCfg 'TelegramBotToken' '')
            TelegramChatId      = [string](Get-WinLogConfigValue $alertCfg 'TelegramChatId' '')
        }
    }
}

function global:Initialize-WinLogConfigFile {
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [string]$ExamplePath = ""
    )
    if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
        return $false
    }
    if (-not [string]::IsNullOrWhiteSpace($ExamplePath) -and (Test-Path -LiteralPath $ExamplePath -PathType Leaf)) {
        $dir = Split-Path -Path $ConfigPath -Parent
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }
        Copy-Item -LiteralPath $ExamplePath -Destination $ConfigPath -Force
        return $true
    }
    return $false
}

function global:Import-WinLogConfig {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Khong tim thay file cau hinh: $Path"
    }
    $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "File cau hinh rong: $Path"
    }
    $obj = $raw | ConvertFrom-Json -ErrorAction Stop
    return (ConvertTo-WinLogConfig -InputObject $obj)
}

function global:Save-WinLogConfig {
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Path
    )

    $subs = @(foreach ($s in @($Config.Collection.Subscriptions)) {
            if ($null -eq $s -or [string]::IsNullOrWhiteSpace([string]$s.Channel)) { continue }
            [ordered]@{
                Channel  = ([string]$s.Channel).Trim()
                Enabled  = ($s.Enabled -ne $false)
                EventIDs = @(@($s.EventIDs) | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
            }
        })

    $doc = [ordered]@{
        Remote     = [ordered]@{
            EndpointUrl       = [string]$Config.Remote.EndpointUrl
            User              = [string]$Config.Remote.User
            ApiKey            = [string]$Config.Remote.ApiKey
            TimeoutSeconds    = if ($Config.Remote.TimeoutSeconds) { [int]$Config.Remote.TimeoutSeconds } else { 15 }
            AllowInsecureHttp = ($Config.Remote.AllowInsecureHttp -ne $false)
        }
        Local      = [ordered]@{
            DataDir = [string]$Config.Local.DataDir
        }
        Collection = [ordered]@{
            DefaultIntervalMinutes = [int]$Config.Collection.DefaultIntervalMinutes
            DefaultDurationMinutes = [int]$Config.Collection.DefaultDurationMinutes
            AutoStartTimer         = [bool]$Config.Collection.AutoStartTimer
            RetryQueueBefore       = ($Config.Collection.RetryQueueBefore -ne $false)
            Subscriptions          = $subs
        }
        Queue      = [ordered]@{
            MaxSizeMB   = [int]$Config.Queue.MaxSizeMB
            MaxAttempts = [int]$Config.Queue.MaxAttempts
            MaxAgeDays  = [int]$Config.Queue.MaxAgeDays
        }
        Ui         = [ordered]@{
            KibanaUrl      = if ($Config.Ui -and $Config.Ui.KibanaUrl) { [string]$Config.Ui.KibanaUrl } else { 'http://127.0.0.1:5601' }
            MinimizeToTray = if ($Config.Ui -and $null -ne $Config.Ui.MinimizeToTray) { [bool]$Config.Ui.MinimizeToTray } else { $true }
        }
        Alerting   = [ordered]@{
            Enabled             = if ($Config.Alerting -and $null -ne $Config.Alerting.Enabled) { [bool]$Config.Alerting.Enabled } else { $false }
            MinSeverity         = if ($Config.Alerting -and $Config.Alerting.MinSeverity) { [string]$Config.Alerting.MinSeverity } else { 'High' }
            BruteForceThreshold = if ($Config.Alerting -and $Config.Alerting.BruteForceThreshold) { [int]$Config.Alerting.BruteForceThreshold } else { 5 }
            DiscordWebhookUrl   = if ($Config.Alerting -and $Config.Alerting.DiscordWebhookUrl) { [string]$Config.Alerting.DiscordWebhookUrl } else { '' }
            TelegramBotToken    = if ($Config.Alerting -and $Config.Alerting.TelegramBotToken) { [string]$Config.Alerting.TelegramBotToken } else { '' }
            TelegramChatId      = if ($Config.Alerting -and $Config.Alerting.TelegramChatId) { [string]$Config.Alerting.TelegramChatId } else { '' }
        }
    }

    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
    }
    $json = $doc | ConvertTo-Json -Depth 8
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
    return $Path
}

function global:New-WinLogContext {
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$ConfigPath,
        [string]$SrcBase,
        [string]$MainScriptPath
    )
    $dataDir = $Config.Local.DataDir
    $ctx = @{
        Config         = $Config
        ConfigPath     = $ConfigPath
        SrcBase        = $SrcBase
        MainScriptPath = $MainScriptPath
        DataDir        = $dataDir
        ReadyDir       = Join-Path $dataDir 'Ready'
        QueueDir       = Join-Path $dataDir 'Queue'
        QuarantineDir  = Join-Path $dataDir 'Quarantine'
        StateFile      = Join-Path $dataDir 'state.json'
        HistoryFile    = Join-Path $dataDir 'history.jsonl'
    }
    foreach ($d in @($ctx.DataDir, $ctx.ReadyDir, $ctx.QueueDir, $ctx.QuarantineDir)) {
        if (-not (Test-Path -LiteralPath $d)) {
            New-Item -Path $d -ItemType Directory -Force | Out-Null
        }
    }
    return $ctx
}

function global:Test-WinLogExceptionType {
    param($Exception, [type]$Type)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is $Type) { return $true }
        $current = $current.InnerException
    }
    return $false
}

function global:Enter-WinLogCycleLock {
    param(
        [string]$Name = 'Global\WinLogCollector.Cycle',
        [int]$TimeoutMs = 0
    )
    $mutex = $null
    try {
        $created = $false
        $mutex = New-Object System.Threading.Mutex($false, $Name, [ref]$created)
    }
    catch {
        if (Test-WinLogExceptionType -Exception $_.Exception -Type ([System.UnauthorizedAccessException])) {
            try {
                $mutex = [System.Threading.Mutex]::OpenExisting($Name, [System.Security.AccessControl.MutexRights]::Synchronize)
            }
            catch {
                Write-Verbose "Khong mo duoc mutex '$Name': $($_.Exception.Message)"
                return $null
            }
        }
        elseif ($Name -like 'Global\*') {
            return (Enter-WinLogCycleLock -Name ('Local\' + $Name.Substring(7)) -TimeoutMs $TimeoutMs)
        }
        else {
            Write-Verbose "Khong tao duoc mutex '$Name': $($_.Exception.Message)"
            return $null
        }
    }

    try {
        if ($mutex.WaitOne($TimeoutMs)) { return $mutex }
    }
    catch {
        if (Test-WinLogExceptionType -Exception $_.Exception -Type ([System.Threading.AbandonedMutexException])) {
            return $mutex
        }
        Write-Verbose "Loi cho mutex '$Name': $($_.Exception.Message)"
    }
    $mutex.Dispose()
    return $null
}

function global:Exit-WinLogCycleLock {
    param($Mutex)
    if ($null -eq $Mutex) { return }
    try {
        $Mutex.ReleaseMutex()
    }
    catch {
        Write-Verbose "ReleaseMutex: $($_.Exception.Message)"
    }
    $Mutex.Dispose()
}

function global:Add-WinLogHistory {
    param(
        [Parameter(Mandatory)][string]$HistoryFile,
        [Parameter(Mandatory)][hashtable]$Record,
        [int]$MaxEntries = 500
    )
    $dir = Split-Path -Path $HistoryFile -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
    }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $line = ConvertTo-Json -InputObject ([pscustomobject]$Record) -Compress -Depth 4
    for ($i = 0; $i -lt 5; $i++) {
        try {
            [System.IO.File]::AppendAllText($HistoryFile, "$line`n", $utf8)
            break
        }
        catch {
            Start-Sleep -Milliseconds 50
        }
    }

    try {
        $info = Get-Item -LiteralPath $HistoryFile -ErrorAction Stop
        if ($info.Length -gt 256KB) {
            $lines = [System.IO.File]::ReadAllLines($HistoryFile, $utf8)
            if ($lines.Count -gt $MaxEntries) {
                $keep = $lines[($lines.Count - $MaxEntries)..($lines.Count - 1)]
                $tmp = "$HistoryFile.tmp"
                [System.IO.File]::WriteAllLines($tmp, $keep, $utf8)
                Move-Item -LiteralPath $tmp -Destination $HistoryFile -Force
            }
        }
    }
    catch {
        Write-Verbose "Khong the cat gon lich su: $($_.Exception.Message)"
    }
}

function global:Get-WinLogHistory {
    param(
        [Parameter(Mandatory)][string]$HistoryFile,
        [int]$Last = 50
    )
    if (-not (Test-Path -LiteralPath $HistoryFile -PathType Leaf)) { return @() }
    $lines = @(Get-Content -LiteralPath $HistoryFile -Tail $Last -Encoding UTF8 -ErrorAction SilentlyContinue)
    $items = [System.Collections.Generic.List[object]]::new()
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ([string]::IsNullOrWhiteSpace($lines[$i])) { continue }
        try {
            $items.Add(($lines[$i] | ConvertFrom-Json))
        }
        catch {
            Write-Verbose "Bo qua dong lich su hong: $($_.Exception.Message)"
        }
    }
    return $items.ToArray()
}

function global:ConvertTo-WinLogLocalTime {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    if ($Value -is [DateTime]) { return $Value.ToLocalTime() }
    try {
        return ([DateTime]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime()
    }
    catch {
        return $null
    }
}

function global:ConvertTo-WinLogExitCodeText {
    param($Code)
    if ($null -eq $Code -or "$Code" -eq '') { return 'Không rõ' }
    switch ([long]$Code) {
        0 { return 'Thành công' }
        10 { return 'Lỗi cấu hình' }
        11 { return 'Thiếu quyền Administrator' }
        12 { return 'Bỏ qua - đang có lượt chạy khác' }
        20 { return 'Lỗi đọc kênh log' }
        30 { return 'Lỗi nén dữ liệu' }
        40 { return 'Gửi thất bại - đã đưa vào hàng chờ' }
        50 { return 'Hàng chờ đầy - tạm dừng thu thập' }
        99 { return 'Lỗi không mong đợi' }
        267009 { return 'Đang chạy' }
        267011 { return 'Chưa chạy lần nào' }
        default { return "Mã $Code" }
    }
}

function global:New-WinLogCycleResult {
    param(
        [int]$ExitCode,
        [int]$Collected = 0,
        [int]$ReadyFiles = 0,
        [int]$Uploaded = 0,
        [int]$Queued = 0,
        [int]$QueueFailed = 0,
        [string[]]$FailedChannels = @(),
        [bool]$QueueFull = $false
    )
    return [pscustomobject]@{
        Success         = ($ExitCode -eq 0)
        ExitCode        = $ExitCode
        Collected       = $Collected
        ReadyFiles      = $ReadyFiles
        Uploaded        = $Uploaded
        Queued          = $Queued
        QueueFailed     = $QueueFailed
        FailedChannels  = @($FailedChannels)
        QueueFull       = $QueueFull
        DurationSeconds = 0.0
    }
}

function global:Invoke-WinLogCycleCore {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [string]$Mode = "continuous",
        [Nullable[DateTime]]$StartTime = $null,
        [Nullable[DateTime]]$EndTime = $null,
        [bool]$RetryQueueBefore = $true
    )

    $cfg = $Context.Config
    $exitCode = 0
    $uploaded = 0
    $queued = 0

    $sendArgs = @{
        EndpointUrl       = $cfg.Remote.EndpointUrl
        User              = $cfg.Remote.User
        ApiKey            = $cfg.Remote.ApiKey
        Mode              = $Mode
        TimeoutSeconds    = if ($cfg.Remote.TimeoutSeconds) { [int]$cfg.Remote.TimeoutSeconds } else { 15 }
        AllowInsecureHttp = ($cfg.Remote.AllowInsecureHttp -ne $false)
    }
    $retryArgs = @{
        QueueDir          = $Context.QueueDir
        QuarantineDir     = $Context.QuarantineDir
        EndpointUrl       = $cfg.Remote.EndpointUrl
        User              = $cfg.Remote.User
        ApiKey            = $cfg.Remote.ApiKey
        Mode              = $Mode
        TimeoutSeconds    = if ($cfg.Remote.TimeoutSeconds) { [int]$cfg.Remote.TimeoutSeconds } else { 15 }
        AllowInsecureHttp = ($cfg.Remote.AllowInsecureHttp -ne $false)
        MaxSizeMB         = $cfg.Queue.MaxSizeMB
        MaxAttempts       = $cfg.Queue.MaxAttempts
        MaxAgeDays        = $cfg.Queue.MaxAgeDays
    }

    AddLog "=== Bat dau chu ky LogCollector ===" "INFO"

    # Step A: Retry Queue (or check QueueFull)
    $isQueueFull = $false
    if ($RetryQueueBefore) {
        AddLog "1/5. Gui lai cac file trong hang cho..." "INFO"
        $retry1 = Invoke-WinLogQueueRetry @retryArgs
        $isQueueFull = [bool]$retry1.QueueFull
        $uploaded += [int]$retry1.Sent
    }
    else {
        AddLog "1/5. Bo qua gui lai hang cho dau chu ky (theo tuy chon)." "INFO"
        $isQueueFull = ((Get-WinLogQueueSizeMB -QueueDir $Context.QueueDir) -ge $cfg.Queue.MaxSizeMB)
    }

    if ($isQueueFull) {
        AddLog "Hang cho da day ($($cfg.Queue.MaxSizeMB) MB). Tam dung thu thap moi de bao ve o dia." "ERROR"
        return (New-WinLogCycleResult -ExitCode 50 -Uploaded $uploaded -QueueFull $true)
    }

    # Step B: Recover leftover *.zip in ReadyDir (crash recovery)
    $existingZips = @(Get-ChildItem -Path $Context.ReadyDir -Filter "*.zip" -ErrorAction SilentlyContinue)
    if ($existingZips.Count -gt 0) {
        AddLog "2/5. Phuc hoi va gui $($existingZips.Count) file .zip con lai tu lan truoc..." "WARNING"
        foreach ($zipFile in $existingZips) {
            $upResult = Send-WinLogArchive -ArchivePath $zipFile.FullName @sendArgs
            if ($upResult.Success) {
                Remove-Item -LiteralPath $zipFile.FullName -ErrorAction SilentlyContinue
                $uploaded++
                AddLog "Gui phuc hoi thanh cong: $($zipFile.Name)" "SUCCESS"
            }
            else {
                Move-WinLogArchiveToQueue -ArchivePath $zipFile.FullName -QueueDir $Context.QueueDir -LastError $upResult.Error -InitialBackoffMinutes 1 | Out-Null
                $queued++
                AddLog "Gui phuc hoi that bai, da dua vao hang cho: $($zipFile.Name)" "WARNING"
                $exitCode = [math]::Max($exitCode, 40)
            }
        }
    }
    else {
        AddLog "2/5. Khong co file ton dong can phuc hoi." "INFO"
    }

    # Step C: Collect
    AddLog "3/5. Thu thap Event Log moi..." "INFO"
    $collectResult = $null
    try {
        $collectResult = Invoke-WinLogCollection `
            -Subscriptions $cfg.Collection.Subscriptions `
            -OutputDir $Context.ReadyDir -StateFile $Context.StateFile `
            -FallbackStartTime ([DateTime]::UtcNow.AddMinutes(-$cfg.Collection.DefaultIntervalMinutes)) `
            -StartTime $StartTime -EndTime $EndTime
    }
    catch {
        AddLog "Loi ngoai le khi thu thap log: $_" "ERROR"
        return (New-WinLogCycleResult -ExitCode 20 -Uploaded $uploaded -Queued $queued)
    }

    if (-not $collectResult.Success) {
        AddLog "Co kenh thu thap that bai: $($collectResult.FailedChannels -join ', ')" "WARNING"
        $exitCode = [math]::Max($exitCode, 20)
    }

    # Step D: Archive & HTTP Gzip Upload
    $readyFiles = @($collectResult.ReadyFiles)
    if ($readyFiles.Count -gt 0) {
        AddLog "4/5. Nen va gui $($readyFiles.Count) file du lieu qua HTTP gzip..." "INFO"
        foreach ($readyFile in $readyFiles) {
            if (-not (Test-Path -LiteralPath $readyFile -PathType Leaf)) { continue }
            $archive = $null
            try {
                $archive = New-WinLogArchive -JsonlPath $readyFile -DestDir $Context.ReadyDir -HostId $env:COMPUTERNAME
                Remove-Item -LiteralPath $readyFile -ErrorAction SilentlyContinue
            }
            catch {
                AddLog "Loi nen archive cho $readyFile : $_" "ERROR"
                $exitCode = [math]::Max($exitCode, 30)
                continue
            }

            $upload = Send-WinLogArchive -ArchivePath $archive.ZipPath @sendArgs
            if ($upload.Success) {
                Remove-Item -LiteralPath $archive.ZipPath -ErrorAction SilentlyContinue
                $uploaded++
                AddLog "Gui thanh cong: $(Split-Path -Path $archive.ZipPath -Leaf)" "SUCCESS"
            }
            else {
                Move-WinLogArchiveToQueue -ArchivePath $archive.ZipPath -QueueDir $Context.QueueDir -LastError $upload.Error -InitialBackoffMinutes 1 | Out-Null
                $queued++
                AddLog "Gui that bai, da dua vao hang cho: $($upload.Error)" "WARNING"
                $exitCode = [math]::Max($exitCode, 40)
            }
        }
    }
    else {
        AddLog "4/5. Khong co du lieu moi can gui." "INFO"
    }

    # Step E: Final Queue Drain
    AddLog "5/5. Kiem tra hang cho lan cuoi..." "INFO"
    $retry2 = Invoke-WinLogQueueRetry @retryArgs
    $uploaded += [int]$retry2.Sent
    if (-not $retry2.Success -and $retry2.Failed -gt 0 -and $exitCode -eq 0) {
        $exitCode = 40
    }

    AddLog "=== Hoan thanh chu ky. ExitCode: $exitCode ===" "INFO"

    return (New-WinLogCycleResult -ExitCode $exitCode -Collected ([int]$collectResult.RecordCount) `
            -ReadyFiles $readyFiles.Count -Uploaded $uploaded -Queued $queued -QueueFailed ([int]$retry2.Failed) `
            -FailedChannels @($collectResult.FailedChannels) -QueueFull ([bool]$retry2.QueueFull))
}

function global:Invoke-WinLogCollectorCycle {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [string]$Mode = "continuous",
        [Nullable[DateTime]]$StartTime = $null,
        [Nullable[DateTime]]$EndTime = $null,
        [bool]$RetryQueueBefore = $true,
        [string]$Source = 'Manual',
        [string]$LockName = 'Global\WinLogCollector.Cycle'
    )

    $started = [DateTime]::UtcNow
    $lock = Enter-WinLogCycleLock -Name $LockName
    if ($null -eq $lock) {
        AddLog "Mot luot thu thap khac dang chay (Task Scheduler hoac cua so khac). Bo qua lan nay." "WARNING"
        return (New-WinLogCycleResult -ExitCode 12)
    }

    $result = $null
    try {
        $result = Invoke-WinLogCycleCore -Context $Context -Mode $Mode -StartTime $StartTime -EndTime $EndTime -RetryQueueBefore $RetryQueueBefore
    }
    catch {
        AddLog "Loi khong mong doi trong chu ky: $($_.Exception.Message)" "ERROR"
        $result = New-WinLogCycleResult -ExitCode 99
    }
    finally {
        Exit-WinLogCycleLock -Mutex $lock
    }

    if ($null -eq $result -or $result -is [array] -or $null -eq $result.PSObject.Properties['DurationSeconds']) {
        $result = New-WinLogCycleResult -ExitCode 99
    }
    $result.DurationSeconds = [math]::Round(([DateTime]::UtcNow - $started).TotalSeconds, 1)

    if ($Context.HistoryFile) {
        Add-WinLogHistory -HistoryFile $Context.HistoryFile -Record @{
            TimeUtc         = $started.ToString('o')
            Source          = $Source
            Mode            = $Mode
            Collected       = $result.Collected
            Uploaded        = $result.Uploaded
            Queued          = $result.Queued
            ExitCode        = $result.ExitCode
            DurationSeconds = $result.DurationSeconds
            FailedChannels  = @($result.FailedChannels)
        }
    }
    return $result
}

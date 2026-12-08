# =====================================================
# Logger.ps1 - Utility: Logging khong phu thuoc GUI
# Thread-safe daily rotating JSONL file logger + callback sink
# =====================================================

$script:WinLogLoggerState = @{
    LogDir = $null
    Sink   = $null   # [scriptblock]{ param($msg, $level) ... }
}

function global:Initialize-Logger {
    param(
        [string]$DataDir = "C:\ProgramData\WinLogCollector",
        [scriptblock]$Sink = $null,
        [int]$RetentionDays = 30
    )
    if (-not $script:WinLogLoggerState) {
        $script:WinLogLoggerState = @{ LogDir = $null; Sink = $null }
    }
    $logDir = Join-Path $DataDir "Logs"
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -Path $logDir -ItemType Directory -Force | Out-Null
    }
    $script:WinLogLoggerState.LogDir = $logDir
    $script:WinLogLoggerState.Sink = $Sink

    # Clean up old daily log files beyond retention
    if ($RetentionDays -gt 0) {
        try {
            $cutoff = [DateTime]::UtcNow.AddDays(-$RetentionDays)
            Get-ChildItem -Path $logDir -Filter "collector-*.log" -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTimeUtc -lt $cutoff } |
                ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
        }
        catch {
            Write-Verbose "Log retention cleanup notice: $($_.Exception.Message)"
        }
    }
}

function global:Get-WinLogFilePath {
    if ($script:WinLogLoggerState -and $script:WinLogLoggerState.LogDir) {
        return Join-Path $script:WinLogLoggerState.LogDir "collector-$(Get-Date -Format 'yyyy-MM-dd').log"
    }
    return $null
}

function global:AddLog {
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Message = "",
        [string]$Type = "INFO",
        [object]$LogOutput = $null   # Tuong thich nguoc
    )
    [void]$LogOutput

    $timestamp = Get-Date -Format "HH:mm:ss"
    $utcNow = [DateTime]::UtcNow.ToString("o")
    $safeMessage = if ($null -eq $Message) { "" } else { [string]$Message }
    $safeType = if ([string]::IsNullOrWhiteSpace($Type)) { "INFO" } else { [string]$Type }

    # Ghi persistent JSONL log file (tu dong xoay file theo ngay)
    $logFile = Get-WinLogFilePath
    if ($logFile) {
        try {
            $entryObj = [ordered]@{
                timestampUtc = $utcNow
                level        = $safeType
                message      = $safeMessage
            }
            $entry = ($entryObj | ConvertTo-Json -Compress)
            Add-Content -Path $logFile -Value $entry -Encoding UTF8 -ErrorAction Stop
        }
        catch {
            Write-Verbose "Khong the ghi log file '$logFile': $($_.Exception.Message)"
        }
    }

    # GUI sink (scriptblock duoc truyen tu Show-MainWindow)
    if ($script:WinLogLoggerState -and $script:WinLogLoggerState.Sink) {
        try {
            & $script:WinLogLoggerState.Sink $safeMessage $safeType
            return
        }
        catch {
            Write-Verbose "Loi GUI log sink: $($_.Exception.Message)"
        }
    }

    # Fallback: stdout cho Silent mode
    $levelColor = switch ($safeType) {
        "ERROR"   { "Red" }
        "WARNING" { "Yellow" }
        "SUCCESS" { "Green" }
        default   { "White" }
    }
    Write-Host "[$timestamp] [$safeType] $safeMessage" -ForegroundColor $levelColor
}

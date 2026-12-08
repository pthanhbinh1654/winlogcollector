# =====================================================
# Main.ps1 - Single Entry Point & Orchestrator v1.5.0
# - Default Mode : Instant Local Web Console (http://localhost:8765) — zero Docker/Node/Python required
# - -LegacyGui   : Classic WinForms Desktop GUI
# - -Silent      : Unattended Headless Mode for Windows Task Scheduler (Requires Admin)
# =====================================================
param(
    [string]$ConfigPath = "$PSScriptRoot\config.json",
    [switch]$Silent,
    [switch]$LegacyGui,
    [switch]$NoAutoElevate,
    [switch]$NoBrowser,
    [int]$Port = 8765,
    [int]$WaitForPid = 0
)

$ScriptPath = $MyInvocation.MyCommand.Path

# If spawned by /api/elevate, wait briefly for the non-admin parent to release mutex & port cleanly
if ($WaitForPid -gt 0 -and $WaitForPid -ne $PID) {
    $deadline = [DateTime]::UtcNow.AddSeconds(6)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($null -eq (Get-Process -Id $WaitForPid -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 150
    }
    Start-Sleep -Milliseconds 150
}

# ---- 1. Single-Instance Process Guard ----
$instanceMutexName = if ($Silent) { "Local\WinLogCollector.Silent" } else { "Local\WinLogCollector.Console.$Port" }
$createdNew = $false
$mutex = [System.Threading.Mutex]::new($true, $instanceMutexName, [ref]$createdNew)
$ownsMutex = $createdNew

function Clear-CollectorMutex {
    if ($script:ownsMutex -and $null -ne $script:mutex) {
        try {
            $script:mutex.ReleaseMutex()
        }
        catch {
            Write-Verbose "ReleaseMutex notice: $($_.Exception.Message)"
        }
        $script:ownsMutex = $false
    }
    if ($null -ne $script:mutex) {
        $script:mutex.Dispose()
        $script:mutex = $null
    }
}

if (-not $createdNew) {
    Write-Host "[WARN] Single instance enforced. Another instance of WinLogCollector is already running on this mode/port." -ForegroundColor Yellow
    if (-not $Silent -and -not $LegacyGui -and -not $NoBrowser) {
        try { Start-Process "http://localhost:$Port/" } catch { Write-Verbose $_.Exception.Message }
    }
    Clear-CollectorMutex
    exit 12
}

# ---- 2. Admin Check ----
$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltinRole]::Administrator
)
if (-not $IsAdmin) {
    if ($Silent) {
        Write-Error 'Administrator privilege is required. Run this script as Administrator.'
        Clear-CollectorMutex
        exit 11
    }
    if ($LegacyGui -and -not $NoAutoElevate) {
        Clear-CollectorMutex
        $argStr = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" -ConfigPath `"$ConfigPath`" -LegacyGui"
        try {
            Start-Process powershell -Verb RunAs -ArgumentList $argStr -ErrorAction Stop
            exit 0
        }
        catch {
            $recreated = $false
            $mutex = [System.Threading.Mutex]::new($true, $instanceMutexName, [ref]$recreated)
            $ownsMutex = $recreated
        }
    }
}

# ---- 3. Load & Dot-source Core Modules ----
$SrcBase = Join-Path $PSScriptRoot "src"
. (Join-Path $SrcBase "Utils\Logger.ps1")
. (Join-Path $SrcBase "Utils\Security.ps1")
. (Join-Path $SrcBase "Core\LogCollector.ps1")
. (Join-Path $SrcBase "Core\LogUploader.ps1")
. (Join-Path $SrcBase "Core\Orchestrator.ps1")
. (Join-Path $SrcBase "Core\ThreatDetector.ps1")
. (Join-Path $SrcBase "Utils\Helpers.ps1")

# ---- 4. Auto-bootstrap & Validate Config ----
$exampleConfigPath = Join-Path $PSScriptRoot "config\config.example.json"
if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    if (Initialize-WinLogConfigFile -ConfigPath $ConfigPath -ExamplePath $exampleConfigPath) {
        Write-Host "[INFO] Created default config at '$ConfigPath' from config.example.json" -ForegroundColor Cyan
    }
}

$ConfigHT = $null
try {
    $ConfigHT = Import-WinLogConfig -Path $ConfigPath
}
catch {
    Write-Error "Loi doc file cau hinh '$ConfigPath': $($_.Exception.Message)"
    Clear-CollectorMutex
    exit 10
}

$validation = Test-WinLogCollectorConfig -Config $ConfigHT
if (-not $validation.IsValid) {
    Write-Error ("Cau hinh khong hop le:`n - " + ($validation.Errors -join "`n - "))
    Clear-CollectorMutex
    exit 10
}

# If running non-admin and ProgramData DataDir is not writable, gracefully fall back to LocalAppData
if (-not $Silent -and -not $IsAdmin) {
    try {
        if (-not (Test-Path -LiteralPath $ConfigHT.Local.DataDir)) {
            New-Item -Path $ConfigHT.Local.DataDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $probe = Join-Path $ConfigHT.Local.DataDir ".write_test_$([guid]::NewGuid().ToString('N').Substring(0,6))"
        [System.IO.File]::WriteAllText($probe, "ok")
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    }
    catch {
        $ConfigHT.Local.DataDir = Join-Path $env:LOCALAPPDATA "WinLogCollector"
    }
}

Initialize-Logger -DataDir $ConfigHT.Local.DataDir

$resolvedCfgPath = (Resolve-Path -LiteralPath $ConfigPath).Path
$Context = New-WinLogContext -Config $ConfigHT -ConfigPath $resolvedCfgPath -SrcBase $SrcBase -MainScriptPath $ScriptPath

# ---- 5. Entry Point Execution ----
$finalExitCode = 0
try {
    if ($Silent) {
        $result = Invoke-WinLogCollectorCycle `
            -Context $Context `
            -Mode "continuous" `
            -RetryQueueBefore ($ConfigHT.Collection.RetryQueueBefore -ne $false) `
            -Source "Silent"
        $finalExitCode = $result.ExitCode
    }
    elseif ($LegacyGui) {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        [System.Windows.Forms.Application]::EnableVisualStyles()
        . (Join-Path $SrcBase "Gui\MainWindow.ps1")
        Show-MainWindow -Context $Context
    }
    else {
        . (Join-Path $SrcBase "Web\WebServer.ps1")
        Start-WinLogWebConsole -Context $Context -Port $Port -NoBrowser:$NoBrowser
    }
}
finally {
    Clear-CollectorMutex
}

if ($Silent) {
    exit $finalExitCode
}

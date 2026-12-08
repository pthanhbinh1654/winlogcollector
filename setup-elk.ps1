# =====================================================
# setup-elk.ps1 — 1-Command 3-Container ELK Stack Setup (v0.5.0)
# - Supports Docker Desktop on Windows natively (auto-fallback to WSL2 Docker)
# - Generates a random 256-bit WINLOG_API_KEY into deploy/elk/.env (zero hardcoded secrets)
# - Starts Elasticsearch + Logstash HTTP Ingest + Kibana (all bound to 127.0.0.1)
# - Installs Elasticsearch winlogs-template (date_detection: false)
# - Bootstraps & syncs config.json and verifies live HTTP gzip + API Key ingest
# =====================================================
param(
    [switch]$ForceNewApiKey,
    [switch]$SendSeedEvent,
    [int]$WaitTimeoutSeconds = 120
)

$ErrorActionPreference = "Stop"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " WINLOGCOLLECTOR — 1-COMMAND ELK SETUP (HTTP GZIP + KEY)  " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# Dot-source shared modules
$SrcBase = Join-Path $PSScriptRoot "src"
. (Join-Path $SrcBase "Utils\Logger.ps1")
. (Join-Path $SrcBase "Utils\Security.ps1")
. (Join-Path $SrcBase "Core\LogUploader.ps1")
. (Join-Path $SrcBase "Core\Orchestrator.ps1")
. (Join-Path $SrcBase "Utils\Helpers.ps1")

$DeployElkDir   = Join-Path $PSScriptRoot "deploy\elk"
$ComposeSrc     = Join-Path $DeployElkDir "docker-compose.elk.yml"
$PipelineSrc    = Join-Path $DeployElkDir "logstash\pipeline\winlog.conf"
$LogstashCfgSrc = Join-Path $DeployElkDir "logstash\config\logstash.yml"
$EnvFile        = Join-Path $DeployElkDir ".env"
$KibanaBundle   = Join-Path $DeployElkDir "kibana\soc-dashboard.ndjson"
$ConfigFile     = Join-Path $PSScriptRoot "config.json"
$ExampleConfig  = Join-Path $PSScriptRoot "config\config.example.json"

foreach ($reqFile in @($ComposeSrc, $PipelineSrc, $LogstashCfgSrc)) {
    if (-not (Test-Path -LiteralPath $reqFile -PathType Leaf)) {
        throw "Thiếu file triển khai bắt buộc: $reqFile"
    }
}

function Invoke-WslBashScript {
    param(
        [Parameter(Mandatory)][string]$ScriptContent,
        [switch]$AsRoot
    )
    $normalized = ($ScriptContent -replace "`r`n", "`n").TrimEnd("`n") + "`n"
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($normalized))
    $wslArgs = if ($AsRoot) {
        @("-u", "root", "-e", "bash", "-c", "echo $b64 | base64 -d | bash")
    }
    else {
        @("-e", "bash", "-c", "echo $b64 | base64 -d | bash")
    }
    $origEA = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & wsl.exe @wslArgs
        return $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $origEA
    }
}

function ConvertTo-WslPath {
    param([Parameter(Mandatory)][string]$WindowsPath)
    $resolved = (Resolve-Path -LiteralPath $WindowsPath).Path
    $origEA = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $wslPath = (& wsl.exe wslpath -u ($resolved -replace '\\', '/') 2>$null)
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($wslPath)) {
            return $wslPath.Trim()
        }
    }
    finally {
        $ErrorActionPreference = $origEA
    }
    if ($resolved -match '^([A-Za-z]):\\(.*)$') {
        $drive = $Matches[1].ToLowerInvariant()
        $rest = $Matches[2] -replace '\\', '/'
        return "/mnt/$drive/$rest"
    }
    throw "Không thể chuyển đổi đường dẫn sang WSL: $resolved"
}

function Test-NativeDockerReady {
    $dockerCmd = Get-Command "docker.exe" -ErrorAction SilentlyContinue
    if (-not $dockerCmd) { return $false }
    $origEA = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $dockerCmd.Source info 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        $ErrorActionPreference = $origEA
    }
}

# ---- Step 1: Ensure random 256-bit API Key in deploy/elk/.env ----
Write-Host "[1/6] Kiểm tra và tạo Ingest API Key (deploy/elk/.env)..." -ForegroundColor Yellow
$envCfg = Get-WinLogElkEnvConfig -EnvFilePath $EnvFile
$apiKey = $envCfg.ApiKey
$needsNewKey = $ForceNewApiKey -or [string]::IsNullOrWhiteSpace($apiKey) -or $apiKey -like "REPLACE_*"
if ($needsNewKey) {
    $apiKey = New-WinLogApiKey
    Save-WinLogElkEnvConfig -EnvFilePath $EnvFile -ApiKey $apiKey -User $envCfg.User `
        -IngestPort $envCfg.IngestPort -ElasticPort $envCfg.ElasticPort -KibanaPort $envCfg.KibanaPort | Out-Null
    Write-Host "   -> Đã tạo mới WINLOG_API_KEY (256-bit) trong deploy/elk/.env." -ForegroundColor Green
}
else {
    Write-Host "   -> Giữ nguyên WINLOG_API_KEY hiện có trong deploy/elk/.env." -ForegroundColor Green
}

$ingestUser  = $envCfg.User
$ingestPort  = $envCfg.IngestPort
$elasticPort = $envCfg.ElasticPort
$kibanaPort  = $envCfg.KibanaPort
$endpointUrl = "http://127.0.0.1:$ingestPort"
$elasticUrl  = "http://127.0.0.1:$elasticPort"
$kibanaUrl   = "http://127.0.0.1:$kibanaPort"

# ---- Step 2: Detect Docker runtime (Docker Desktop native first, WSL2 fallback) ----
Write-Host "[2/6] Phát hiện môi trường Docker..." -ForegroundColor Yellow
$dockerMode = $null
if (Test-NativeDockerReady) {
    $dockerMode = "NativeWindows"
    Write-Host "   -> Sử dụng Docker Desktop trực tiếp trên Windows." -ForegroundColor Green
}
elseif (Get-Command "wsl.exe" -ErrorAction SilentlyContinue) {
    $startCode = Invoke-WslBashScript -AsRoot -ScriptContent "docker info >/dev/null 2>&1 || service docker status >/dev/null 2>&1 || service docker start"
    $infoCode = Invoke-WslBashScript -ScriptContent "docker info >/dev/null 2>&1"
    if ($infoCode -eq 0) {
        $dockerMode = "WSL2"
        Write-Host "   -> Docker Desktop chưa chạy; tự động chuyển sang Docker Engine trên WSL2." -ForegroundColor Green
    }
    else {
        Write-Warning "WSL Docker exit code: start=$startCode, info=$infoCode"
    }
}

if (-not $dockerMode) {
    throw "Không tìm thấy Docker đang chạy. Hãy mở Docker Desktop trên Windows (hoặc khởi động Docker trong WSL2) rồi chạy lại setup-elk.ps1."
}

# ---- Step 3: Start 3-container ELK Stack ----
Write-Host "[3/6] Khởi động 3 container ELK (es01, logstash01, kibana01)..." -ForegroundColor Yellow
if ($dockerMode -eq "NativeWindows") {
    $origEA = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & docker.exe compose -f $ComposeSrc --env-file $EnvFile up -d --remove-orphans
        $upCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $origEA
    }
    if ($upCode -ne 0) {
        throw "docker compose up -d trên Windows thất bại (exit code $upCode)."
    }
}
else {
    $wslComposeSrc     = (ConvertTo-WslPath -WindowsPath $ComposeSrc) -replace "'", "'`"'`"'"
    $wslPipelineSrc    = (ConvertTo-WslPath -WindowsPath $PipelineSrc) -replace "'", "'`"'`"'"
    $wslLogstashCfgSrc = (ConvertTo-WslPath -WindowsPath $LogstashCfgSrc) -replace "'", "'`"'`"'"
    $wslEnvSrc         = (ConvertTo-WslPath -WindowsPath $EnvFile) -replace "'", "'`"'`"'"

    $wslDeployScript = @"
set -e
mkdir -p ~/elk-winlog/logstash/pipeline ~/elk-winlog/logstash/config
cp '$wslComposeSrc' ~/elk-winlog/docker-compose.elk.yml
cp '$wslPipelineSrc' ~/elk-winlog/logstash/pipeline/winlog.conf
cp '$wslLogstashCfgSrc' ~/elk-winlog/logstash/config/logstash.yml
cp '$wslEnvSrc' ~/elk-winlog/.env
cd ~/elk-winlog
docker compose -f docker-compose.elk.yml --env-file .env up -d --remove-orphans
docker compose -f docker-compose.elk.yml --env-file .env restart logstash
"@
    if ((Invoke-WslBashScript -ScriptContent $wslDeployScript) -ne 0) {
        throw "Đồng bộ và khởi động ELK Stack trên WSL2 thất bại."
    }
}

# ---- Step 4: Wait for Elasticsearch & install winlogs-template ----
Write-Host "[4/6] Chờ Elasticsearch sẵn sàng và cài đặt Index Template (winlogs-template)..." -ForegroundColor Yellow
$deadline = [DateTime]::UtcNow.AddSeconds($WaitTimeoutSeconds)
$esReady = $false
while ([DateTime]::UtcNow -lt $deadline) {
    try {
        $health = Invoke-RestMethod -Uri "$elasticUrl/_cluster/health" -Method Get -TimeoutSec 5 -ErrorAction Stop
        if ($health.status -in @('green', 'yellow')) {
            $esReady = $true
            break
        }
    }
    catch {
        Start-Sleep -Seconds 2
    }
}
if (-not $esReady) {
    throw "Elasticsearch tại $elasticUrl chưa sẵn sàng sau ${WaitTimeoutSeconds}s."
}

$templateBody = '{"index_patterns":["winlogs-*"],"priority":200,"template":{"mappings":{"date_detection":false,"properties":{"@timestamp":{"type":"date"},"TimeCreatedUtc":{"type":"date"},"EventId":{"type":"long"},"RecordId":{"type":"long"},"Level":{"type":"long"},"ProviderProcessId":{"type":"long"}}}}}'
Invoke-RestMethod -Uri "$elasticUrl/_index_template/winlogs-template" -Method Put -ContentType "application/json" -Body $templateBody -TimeoutSec 10 | Out-Null
Write-Host "   -> Đã cài đặt Index Template 'winlogs-template' thành công." -ForegroundColor Green

# ---- Step 5: Bootstrap & update config.json atomically ----
Write-Host "[5/6] Cập nhật config.json khớp với Logstash HTTP Ingest..." -ForegroundColor Yellow
[void](Initialize-WinLogConfigFile -ConfigPath $ConfigFile -ExamplePath $ExampleConfig)
$cfg = Import-WinLogConfig -Path $ConfigFile
$cfg.Remote.EndpointUrl = $endpointUrl
$cfg.Remote.User = $ingestUser
$cfg.Remote.ApiKey = $apiKey
$cfg.Remote.AllowInsecureHttp = $true
$cfg.Ui.KibanaUrl = $kibanaUrl
Save-WinLogConfig -Config $cfg -Path $ConfigFile | Out-Null
Write-Host "   -> Đã cập nhật $ConfigFile (Endpoint: $endpointUrl)." -ForegroundColor Green

# ---- Step 6: Wait for Logstash HTTP Ingest & verify API Key Auth ----
Write-Host "[6/6] Chờ Logstash HTTP Ingest ($endpointUrl) sẵn sàng và kiểm tra xác thực..." -ForegroundColor Yellow
$lsReady = $false
$lastAuthErr = ""
while ([DateTime]::UtcNow -lt $deadline) {
    $probe = Test-IngestAuth -EndpointUrl $endpointUrl -User $ingestUser -ApiKey $apiKey -TimeoutSeconds 5 -AllowInsecureHttp $true
    if ($probe.Success) {
        $lsReady = $true
        break
    }
    $lastAuthErr = $probe.Error
    Start-Sleep -Seconds 3
}
if (-not $lsReady) {
    throw "Logstash HTTP Ingest tại $endpointUrl chưa phản hồi thành công sau ${WaitTimeoutSeconds}s. Lỗi gần nhất: $lastAuthErr"
}
Write-Host "   -> Xác thực API Key với Logstash HTTP (HTTP 200) thành công!" -ForegroundColor Green

if ($SendSeedEvent) {
    $seedObj = [ordered]@{
        SchemaVersion    = "1.0"
        RecordId         = 1
        TimeCreatedUtc   = [DateTime]::UtcNow.ToString("o")
        EventId          = 4624
        Level            = 0
        LevelDisplayName = "Information"
        ProviderName     = "WinLogCollector-Setup"
        Channel          = "Security"
        Computer         = $env:COMPUTERNAME
        EventData        = @{ TargetUserName = "setup-smoke-test"; LogonType = "2" }
    }
    $seedLine = (ConvertTo-Json -InputObject $seedObj -Compress -Depth 4) + "`n"
    $seedBytes = [System.Text.Encoding]::UTF8.GetBytes($seedLine)
    $seedRes = Invoke-WinLogHttpPost -EndpointUrl $endpointUrl -User $ingestUser -ApiKey $apiKey -PayloadBytes $seedBytes -Mode "seed"
    if ($seedRes.Success) {
        Write-Host "   -> Đã gửi 1 sự kiện mẫu (seed event) tới Logstash -> Elasticsearch." -ForegroundColor Green
    }
}

# ---- Step 7: Wait for Kibana & Auto-Import Prebuilt SOC Dashboard ----
$kibanaDashUrl = "$kibanaUrl/app/dashboards#/view/winlogcollector-soc-overview"
if (Test-Path -LiteralPath $KibanaBundle -PathType Leaf) {
    Write-Host "[7/7] Chờ Kibana sẵn sàng và tự động import SOC Dashboard..." -ForegroundColor Yellow
    $kibDeadline = [DateTime]::UtcNow.AddSeconds($WaitTimeoutSeconds)
    $kibReady = $false
    while ([DateTime]::UtcNow -lt $kibDeadline) {
        try {
            $kst = Invoke-RestMethod -Uri "$kibanaUrl/api/status" -Method Get -TimeoutSec 5 -ErrorAction Stop
            if ($kst.status.overall.level -eq "available") {
                $kibReady = $true
                break
            }
        }
        catch {
            Start-Sleep -Seconds 3
        }
    }

    if ($kibReady) {
        try {
            $boundary = "----WinLogBoundary$([guid]::NewGuid().ToString('N'))"
            $fileContent = [System.IO.File]::ReadAllText($KibanaBundle, [System.Text.Encoding]::UTF8)
            $mpBody = "--$boundary`r`nContent-Disposition: form-data; name=`"file`"; filename=`"soc-dashboard.ndjson`"`r`nContent-Type: application/x-ndjson`r`n`r`n$fileContent`r`n--$boundary--`r`n"
            $mpBytes = [System.Text.Encoding]::UTF8.GetBytes($mpBody)
            $impRes = Invoke-RestMethod -Uri "$kibanaUrl/api/saved_objects/_import?overwrite=true" `
                -Method Post -Headers @{ "kbn-xsrf" = "true" } `
                -ContentType "multipart/form-data; boundary=$boundary" `
                -Body $mpBytes -TimeoutSec 20 -ErrorAction Stop
            if ($impRes.success) {
                Write-Host "   -> Đã import tự động Data View (winlogs-*) & Dashboard SOC vào Kibana ($($impRes.successCount) objects)!" -ForegroundColor Green
            }
            else {
                Write-Warning "Kibana import trả về cảnh báo: $($impRes | ConvertTo-Json -Compress)"
            }
        }
        catch {
            Write-Warning "Không thể tự import Kibana Dashboard (bạn vẫn có thể import thủ công deploy/elk/kibana/soc-dashboard.ndjson): $($_.Exception.Message)"
        }
    }
    else {
        Write-Warning "Kibana chưa đạt trạng thái available sau ${WaitTimeoutSeconds}s — bỏ qua bước auto-import Dashboard."
    }
}

$maskedKey = if ($apiKey.Length -ge 10) { $apiKey.Substring(0, 6) + "..." + $apiKey.Substring($apiKey.Length - 4) } else { "***" }
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " HOÀN THÀNH CÀI ĐẶT ELK STACK (3 CONTAINERS - HTTP GZIP)! " -ForegroundColor Green
Write-Host " -> Docker Mode    : $dockerMode" -ForegroundColor White
Write-Host " -> Logstash Ingest: $endpointUrl (User: $ingestUser, Key: $maskedKey)" -ForegroundColor White
Write-Host " -> Elasticsearch  : $elasticUrl" -ForegroundColor White
Write-Host " -> Kibana SOC UI  : $kibanaDashUrl" -ForegroundColor White
Write-Host " -> Tiếp theo      : Nhấp đúp Start-WinLogCollector.bat hoặc chạy Main.ps1" -ForegroundColor Yellow
Write-Host "==========================================================" -ForegroundColor Cyan

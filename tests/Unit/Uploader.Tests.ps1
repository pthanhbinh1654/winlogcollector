# =====================================================
# Uploader.Tests.ps1 - Pester Unit Tests for LogUploader
# Compatible with Pester v3.4.0 (Windows PowerShell 5.1) and Pester v5+ (CI)
# =====================================================

Describe "WinLogCollector Log Archive Creation" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogUploader.ps1")
    }

    It "Should create a valid atomic ZIP archive with JSONL and manifest" {
        $tempDir = Join-Path $env:TEMP "collector_test_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tempDir -ItemType Directory | Out-Null
        $jsonlFile = Join-Path $tempDir "sample.jsonl"
        @'
{"RecordId":1,"EventId":4624,"Channel":"Security"}
{"RecordId":2,"EventId":4625,"Channel":"Security"}
'@ | Set-Content -Path $jsonlFile -Encoding UTF8

        $archiveResult = New-WinLogArchive -JsonlPath $jsonlFile -DestDir $tempDir -HostId "TESTHOST"
        Assert-Equal (Test-Path $archiveResult.ZipPath) $true
        Assert-Equal $archiveResult.RecordCount 2
        Assert-Equal (Test-Path "$($archiveResult.ZipPath).tmp") $false

        # Verify ZIP contains both sample.jsonl and manifest
        $zip = [System.IO.Compression.ZipFile]::OpenRead($archiveResult.ZipPath)
        try {
            $entryNames = @($zip.Entries | ForEach-Object { $_.FullName })
            Assert-Equal ($entryNames -contains "sample.jsonl") $true
            Assert-Equal (@($entryNames | Where-Object { $_ -like "manifest_*.json" }).Count) 1
        }
        finally {
            $zip.Dispose()
        }

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should throw when JSONL path does not exist" {
        $missingPath = Join-Path $env:TEMP "nonexistent_$([System.Guid]::NewGuid().ToString('N')).jsonl"
        Assert-Throw { New-WinLogArchive -JsonlPath $missingPath -DestDir $env:TEMP }
    }
}

Describe "WinLogCollector HTTP Ingest Security & Integrity Validation" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogUploader.ps1")
    }

    It "Should validate EndpointUrl, TLS policy, User, ApiKey and Mode strictly" {
        $errScheme = Test-SafeIngestInput -EndpointUrl "ftp://127.0.0.1:8080" -User "winlog" -ApiKey "secret"
        Assert-Equal ($null -ne $errScheme) $true

        $errRemoteHttp = Test-SafeIngestInput -EndpointUrl "http://10.0.0.99:8080" -User "winlog" -ApiKey "secret" -AllowInsecureHttp $false
        Assert-Equal ($null -ne $errRemoteHttp) $true

        $errMissingKey = Test-SafeIngestInput -EndpointUrl "http://127.0.0.1:8080" -User "winlog" -ApiKey ""
        Assert-Equal ($null -ne $errMissingKey) $true

        $errBadMode = Test-SafeIngestInput -EndpointUrl "http://127.0.0.1:8080" -User "winlog" -ApiKey "secret" -Mode "../etc"
        Assert-Equal ($null -ne $errBadMode) $true

        $okLocal = Test-SafeIngestInput -EndpointUrl "http://127.0.0.1:8080" -User "winlog" -ApiKey "secret" -AllowInsecureHttp $false
        Assert-Equal ($null -eq $okLocal) $true

        $okHttps = Test-SafeIngestInput -EndpointUrl "https://siem.example.com:8080" -User "winlog" -ApiKey "secret" -AllowInsecureHttp $false
        Assert-Equal ($null -eq $okHttps) $true
    }

    It "Should detect tampered ZIP archive via SHA-256 mismatch before upload and compress gzip cleanly" {
        $tempDir = Join-Path $env:TEMP "tamper_test_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
        $jsonlFile = Join-Path $tempDir "events.jsonl"
        '{"RecordId":1,"EventId":4624,"Channel":"Security"}' | Set-Content -Path $jsonlFile -Encoding UTF8

        $arc = New-WinLogArchive -JsonlPath $jsonlFile -DestDir $tempDir -HostId "NODE1"

        # Tamper the JSONL inside the ZIP archive
        $zip = [System.IO.Compression.ZipFile]::Open($arc.ZipPath, [System.IO.Compression.ZipArchiveMode]::Update)
        try {
            $e = $zip.GetEntry("events.jsonl")
            $e.Delete()
            $newEntry = $zip.CreateEntry("events.jsonl")
            $sw = [System.IO.StreamWriter]::new($newEntry.Open(), [System.Text.UTF8Encoding]::new($false))
            try { $sw.Write('{"RecordId":1,"EventId":9999,"Channel":"Tampered"}') } finally { $sw.Dispose() }
        }
        finally {
            $zip.Dispose()
        }

        $res = Send-WinLogArchive -ArchivePath $arc.ZipPath -EndpointUrl "http://127.0.0.1:8080" -User "winlog" -ApiKey "testkey"
        Assert-Equal $res.Success $false
        Assert-Match $res.Error "SHA-256"

        # Verify gzip compression helper
        $raw = [System.Text.Encoding]::UTF8.GetBytes("hello winlogcollector" * 20)
        $gz = ConvertTo-GzipBytes -RawBytes $raw
        Assert-Equal ($gz.Length -gt 0 -and $gz.Length -lt $raw.Length) $true

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "WinLogCollector LogUploader Queue, Backoff & Quarantine" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogUploader.ps1")
    }

    It "Should create sidecar .queue.json with UTC timestamps and optional initial backoff" {
        $tempDir = Join-Path $env:TEMP "uploader_test_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tempDir -ItemType Directory | Out-Null
        $zipFile = Join-Path $tempDir "test_archive.zip"
        "dummy zip content" | Set-Content -Path $zipFile -Encoding UTF8

        $queueDir = Join-Path $tempDir "Queue"
        $queuedZip = Move-WinLogArchiveToQueue -ArchivePath $zipFile -QueueDir $queueDir -LastError "Connection Failed" -InitialBackoffMinutes 5

        Assert-Equal (Test-Path $queuedZip) $true
        $sidecar = [IO.Path]::ChangeExtension($queuedZip, ".queue.json")
        Assert-Equal (Test-Path $sidecar) $true

        $meta = Get-Content -Path $sidecar -Raw | ConvertFrom-Json
        Assert-Equal $meta.lastError "Connection Failed"
        Assert-Equal $meta.state "Pending"

        $parsedCreated = [DateTime]::Parse($meta.createdUtc).ToUniversalTime()
        $parsedNext = [DateTime]::Parse($meta.nextAttemptUtc).ToUniversalTime()
        Assert-Equal $parsedCreated.Kind ([System.DateTimeKind]::Utc)
        Assert-Equal ($parsedNext -gt $parsedCreated.AddMinutes(4)) $true

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should parse backoff nextAttemptUtc accurately with UTC offset" {
        $metaJson = @{
            attempt        = 1
            createdUtc     = [DateTime]::UtcNow.AddDays(-1).ToString("o")
            nextAttemptUtc = [DateTime]::UtcNow.AddMinutes(-5).ToString("o")
            state          = "Pending"
        } | ConvertTo-Json

        $parsedNext = [DateTime]::Parse(($metaJson | ConvertFrom-Json).nextAttemptUtc).ToUniversalTime()
        Assert-Equal ([DateTime]::UtcNow -gt $parsedNext) $true
    }

    It "Should quarantine expired files even when SFTP server is offline and clear QueueFull" {
        $tempDir = Join-Path $env:TEMP "quarantine_test_$([System.Guid]::NewGuid().ToString('N'))"
        $queueDir = Join-Path $tempDir "Queue"
        $quarantineDir = Join-Path $tempDir "Quarantine"
        New-Item -Path $queueDir -ItemType Directory -Force | Out-Null
        Initialize-Logger -DataDir $tempDir -Sink { param($m, $t) [void]$m; [void]$t }

        $zipFile = Join-Path $queueDir "expired_batch.zip"
        "expired content" | Set-Content -Path $zipFile -Encoding UTF8
        $sidecar = [IO.Path]::ChangeExtension($zipFile, ".queue.json")
        Write-QueueSidecar -SidecarPath $sidecar -Metadata @{
            attempt        = 2
            createdUtc     = [DateTime]::UtcNow.AddDays(-20).ToString("o")
            nextAttemptUtc = [DateTime]::UtcNow.AddMinutes(-10).ToString("o")
            lastError      = "Offline"
            state          = "Pending"
        }

        # Use closed local port 1 so Test-IngestConnectivity returns false
        $res = Invoke-WinLogQueueRetry -QueueDir $queueDir -QuarantineDir $quarantineDir `
            -EndpointUrl "http://127.0.0.1:1" -User "winlog" -ApiKey "testkey" `
            -MaxSizeMB 1 -MaxAttempts 20 -MaxAgeDays 14

        Assert-Equal $res.Quarantined 1
        Assert-Equal $res.QueueFull $false
        Assert-Equal (Test-Path (Join-Path $quarantineDir "expired_batch.zip")) $true
        Assert-Equal (Test-Path $zipFile) $false

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should quarantine files exceeding MaxAttempts even when offline" {
        $tempDir = Join-Path $env:TEMP "maxatt_test_$([System.Guid]::NewGuid().ToString('N'))"
        $queueDir = Join-Path $tempDir "Queue"
        $quarantineDir = Join-Path $tempDir "Quarantine"
        New-Item -Path $queueDir -ItemType Directory -Force | Out-Null
        Initialize-Logger -DataDir $tempDir -Sink { param($m, $t) [void]$m; [void]$t }

        $zipFile = Join-Path $queueDir "maxed_batch.zip"
        "content" | Set-Content -Path $zipFile -Encoding UTF8
        $sidecar = [IO.Path]::ChangeExtension($zipFile, ".queue.json")
        Write-QueueSidecar -SidecarPath $sidecar -Metadata @{
            attempt        = 20
            createdUtc     = [DateTime]::UtcNow.AddHours(-1).ToString("o")
            nextAttemptUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString("o")
            lastError      = "Auth error"
            state          = "Pending"
        }

        # Also verify legacy alias Retry-WinLogQueue resolves and works
        $aliasCmd = Get-Alias -Name "Retry-WinLogQueue" -ErrorAction Stop
        Assert-Equal $aliasCmd.Definition "Invoke-WinLogQueueRetry"
        $res = & $aliasCmd -QueueDir $queueDir -QuarantineDir $quarantineDir `
            -EndpointUrl "http://127.0.0.1:1" -User "winlog" -ApiKey "testkey" `
            -MaxSizeMB 2048 -MaxAttempts 20 -MaxAgeDays 14

        Assert-Equal $res.Quarantined 1
        Assert-Equal (Test-Path (Join-Path $quarantineDir "maxed_batch.zip")) $true

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should return false from Test-IngestConnectivity on invalid URL or closed port" {
        Assert-Equal (Test-IngestConnectivity -EndpointUrl "not-a-url") $false
        Assert-Equal (Test-IngestConnectivity -EndpointUrl "") $false
        Assert-Equal (Test-IngestConnectivity -EndpointUrl "http://127.0.0.1:1" -TimeoutMs 500) $false
    }
}

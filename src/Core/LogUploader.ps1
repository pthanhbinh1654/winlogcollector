# =====================================================
# LogUploader.ps1 - Core: Archive, Queue & HTTP Gzip Ingest
# - Atomic ZIP creation (.tmp -> .zip) with SHA-256 manifest
# - Direct Logstash HTTP ingest (gzip NDJSON + Basic Auth API Key)
# - Pre-send SHA-256 integrity verification on archived payloads
# - Offline-safe MaxAgeDays / MaxAttempts quarantine & backoff
# - Accurate post-drain QueueFull calculation
# =====================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
param()

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function global:New-WinLogArchive {
    param(
        [Parameter(Mandatory)][string]$JsonlPath,
        [Parameter(Mandatory)][string]$DestDir,
        [string]$HostId = $env:COMPUTERNAME,
        [DateTime]$StartUtc = [DateTime]::UtcNow,
        [DateTime]$EndUtc = [DateTime]::UtcNow
    )
    if (-not (Test-Path -LiteralPath $JsonlPath -PathType Leaf)) {
        throw "Khong tim thay file JSONL: $JsonlPath"
    }
    if (-not (Test-Path -LiteralPath $DestDir)) {
        New-Item -Path $DestDir -ItemType Directory -Force | Out-Null
    }

    $batchId = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
    $startStr = $StartUtc.ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
    $endStr = $EndUtc.ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
    $safeHost = ($HostId -replace '[/\\: *?"<>|]', '_')
    $baseName = "${safeHost}_${startStr}_${endStr}_${batchId}"
    $zipPath = Join-Path $DestDir "$baseName.zip"
    $zipTmpPath = "$zipPath.tmp"

    $sha256 = (Get-FileHash -LiteralPath $JsonlPath -Algorithm SHA256).Hash

    $recordCount = 0
    foreach ($line in [System.IO.File]::ReadLines($JsonlPath)) {
        if (-not [string]::IsNullOrWhiteSpace($line)) { $recordCount++ }
    }

    $collectorVer = if (Get-Command Get-WinLogVersion -ErrorAction SilentlyContinue) { Get-WinLogVersion } else { "0.5.0" }
    $manifestJson = @{
        schemaVersion    = "1.0"
        collectorVersion = $collectorVer
        batchId          = $batchId
        host             = $HostId
        startUtc         = $StartUtc.ToUniversalTime().ToString("o")
        endUtc           = $EndUtc.ToUniversalTime().ToString("o")
        recordCount      = $recordCount
        eventFileSha256  = $sha256
        contentType      = "application/x-ndjson"
    } | ConvertTo-Json -Depth 4

    $zipArchive = $null
    try {
        if (Test-Path -LiteralPath $zipTmpPath) { Remove-Item -LiteralPath $zipTmpPath -Force }
        $zipArchive = [System.IO.Compression.ZipFile]::Open($zipTmpPath, [System.IO.Compression.ZipArchiveMode]::Create)

        $jsonlLeaf = Split-Path -Path $JsonlPath -Leaf
        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zipArchive,
            $JsonlPath,
            $jsonlLeaf,
            [System.IO.Compression.CompressionLevel]::Optimal
        )

        $manifestEntry = $zipArchive.CreateEntry("manifest_${batchId}.json", [System.IO.Compression.CompressionLevel]::Optimal)
        $entryStream = $manifestEntry.Open()
        $streamWriter = $null
        try {
            $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
            $streamWriter = [System.IO.StreamWriter]::new($entryStream, $utf8NoBom)
            $streamWriter.Write($manifestJson)
        }
        finally {
            if ($null -ne $streamWriter) { $streamWriter.Dispose() }
            elseif ($null -ne $entryStream) { $entryStream.Dispose() }
        }

        $zipArchive.Dispose()
        $zipArchive = $null

        Move-Item -LiteralPath $zipTmpPath -Destination $zipPath -Force
    }
    catch {
        if ($null -ne $zipArchive) {
            try { $zipArchive.Dispose() } catch { Write-Verbose "ZipArchive dispose error: $($_.Exception.Message)" }
        }
        if (Test-Path -LiteralPath $zipTmpPath) {
            Remove-Item -LiteralPath $zipTmpPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }

    return [pscustomobject]@{
        ZipPath     = $zipPath
        BatchId     = $batchId
        RecordCount = $recordCount
    }
}

function global:Test-WinLogLoopbackHost {
    param([string]$HostName)
    if ([string]::IsNullOrWhiteSpace($HostName)) { return $false }
    $h = $HostName.Trim().ToLowerInvariant()
    return ($h -in @('localhost', '127.0.0.1', '::1', '[::1]'))
}

function global:Test-SafeIngestInput {
    param(
        [string]$EndpointUrl,
        [string]$User,
        [string]$ApiKey,
        [string]$Mode = "continuous",
        [int]$TimeoutSeconds = 15,
        [bool]$AllowInsecureHttp = $true,
        [bool]$RequireApiKey = $true
    )

    if ([string]::IsNullOrWhiteSpace($EndpointUrl) -or $EndpointUrl -match '[\r\n\s]') {
        return "EndpointUrl khong hop le hoac dang de trong."
    }

    $uri = $null
    if (-not [System.Uri]::TryCreate($EndpointUrl, [System.UriKind]::Absolute, [ref]$uri)) {
        return "EndpointUrl khong dung dinh dang URL (vd: http://127.0.0.1:8080)."
    }
    if ($uri.Scheme -notin @('http', 'https')) {
        return "EndpointUrl chi ho tro giao thuc http:// hoac https://."
    }
    if ($uri.Scheme -eq 'http' -and -not $AllowInsecureHttp -and -not (Test-WinLogLoopbackHost -HostName $uri.Host)) {
        return "Tu choi gui log qua HTTP khong ma hoa toi may chu ngoai localhost ($($uri.Host)). Hay dung HTTPS hoac bat AllowInsecureHttp."
    }
    if ([string]::IsNullOrWhiteSpace($User) -or $User -match '[\r\n:]') {
        return "User khong hop le (khong duoc rong hoac chua dau ':')."
    }
    if ($RequireApiKey -and [string]::IsNullOrWhiteSpace($ApiKey)) {
        return "Chua cau hinh ApiKey. Hay chay setup-elk.ps1 hoac nhap API Key tai muc Ket noi ELK."
    }
    if ($Mode -notmatch '^[a-zA-Z0-9_-]+$') {
        return "Mode khong hop le: $Mode"
    }
    if ($TimeoutSeconds -lt 1 -or $TimeoutSeconds -gt 300) {
        return "TimeoutSeconds phai tu 1 den 300 giay."
    }
    return $null
}

function global:Test-IngestConnectivity {
    param(
        [string]$EndpointUrl,
        [int]$TimeoutMs = 3000
    )
    if ([string]::IsNullOrWhiteSpace($EndpointUrl)) { return $false }

    $uri = $null
    if (-not [System.Uri]::TryCreate($EndpointUrl, [System.UriKind]::Absolute, [ref]$uri)) {
        return $false
    }
    if ($uri.Scheme -notin @('http', 'https') -or [string]::IsNullOrWhiteSpace($uri.Host) -or $uri.Port -lt 1 -or $uri.Port -gt 65535) {
        return $false
    }

    $tcpClient = $null
    try {
        $tcpClient = [System.Net.Sockets.TcpClient]::new()
        $asyncResult = $tcpClient.BeginConnect($uri.Host, $uri.Port, $null, $null)
        $waitHandle = $asyncResult.AsyncWaitHandle
        try {
            if (-not $waitHandle.WaitOne($TimeoutMs, $false)) {
                return $false
            }
            $tcpClient.EndConnect($asyncResult)
            return $true
        }
        finally {
            $waitHandle.Close()
        }
    }
    catch {
        return $false
    }
    finally {
        if ($null -ne $tcpClient) {
            $tcpClient.Dispose()
        }
    }
}

function global:ConvertTo-GzipBytes {
    param([Parameter(Mandatory)][byte[]]$RawBytes)
    $ms = [System.IO.MemoryStream]::new()
    try {
        $gz = [System.IO.Compression.GZipStream]::new($ms, [System.IO.Compression.CompressionLevel]::Optimal, $true)
        try {
            $gz.Write($RawBytes, 0, $RawBytes.Length)
        }
        finally {
            $gz.Dispose()
        }
        return ,$ms.ToArray()
    }
    finally {
        $ms.Dispose()
    }
}

function global:Invoke-WinLogHttpPost {
    param(
        [Parameter(Mandatory)][string]$EndpointUrl,
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string]$ApiKey,
        [Parameter(Mandatory)][byte[]]$PayloadBytes,
        [string]$Mode = "continuous",
        [string]$BatchId = "",
        [int]$TimeoutSeconds = 15,
        [bool]$AllowInsecureHttp = $true
    )

    $validationError = Test-SafeIngestInput -EndpointUrl $EndpointUrl -User $User -ApiKey $ApiKey `
        -Mode $Mode -TimeoutSeconds $TimeoutSeconds -AllowInsecureHttp $AllowInsecureHttp -RequireApiKey $true
    if ($validationError) {
        return [pscustomobject]@{ Success = $false; StatusCode = 0; Error = $validationError }
    }

    try {
        $gzipBytes = ConvertTo-GzipBytes -RawBytes $PayloadBytes
        $req = [System.Net.HttpWebRequest]::Create($EndpointUrl)
        $req.Method = "POST"
        $req.ContentType = "application/x-ndjson; charset=utf-8"
        $req.Timeout = $TimeoutSeconds * 1000
        $req.ReadWriteTimeout = $TimeoutSeconds * 1000
        $req.KeepAlive = $false
        $req.Headers.Add("Content-Encoding", "gzip")
        $req.Headers.Add("X-WinLog-Mode", $Mode)
        if (-not [string]::IsNullOrWhiteSpace($BatchId)) {
            $req.Headers.Add("X-WinLog-Batch-Id", $BatchId)
        }

        $authToken = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes("${User}:${ApiKey}"))
        $req.Headers.Add("Authorization", "Basic $authToken")
        $req.ContentLength = $gzipBytes.Length

        $reqStream = $req.GetRequestStream()
        try {
            $reqStream.Write($gzipBytes, 0, $gzipBytes.Length)
        }
        finally {
            $reqStream.Dispose()
        }

        $resp = $req.GetResponse()
        try {
            $code = [int]$resp.StatusCode
            if ($code -ge 200 -and $code -lt 300) {
                return [pscustomobject]@{ Success = $true; StatusCode = $code; Error = $null }
            }
            return [pscustomobject]@{ Success = $false; StatusCode = $code; Error = "HTTP status $code tu may chu ingest." }
        }
        finally {
            $resp.Dispose()
        }
    }
    catch [System.Net.WebException] {
        $wex = $_.Exception
        if ($null -ne $wex.Response) {
            $httpResp = $wex.Response
            try {
                $statusCode = [int]$httpResp.StatusCode
                $errMsg = switch ($statusCode) {
                    401 { "Xac thuc API Key that bai (HTTP 401) - kiem tra User/ApiKey trong config.json khop voi deploy/elk/.env." }
                    403 { "Bi tu choi truy cap (HTTP 403) tai $EndpointUrl." }
                    400 { "May chu tu choi du lieu khong hop le (HTTP 400)." }
                    default { "Loi HTTP $statusCode tu $EndpointUrl : $($wex.Message)" }
                }
                return [pscustomobject]@{ Success = $false; StatusCode = $statusCode; Error = $errMsg }
            }
            finally {
                $httpResp.Dispose()
            }
        }
        return [pscustomobject]@{ Success = $false; StatusCode = 0; Error = "Khong the ket noi toi $EndpointUrl : $($wex.Message)" }
    }
    catch {
        return [pscustomobject]@{ Success = $false; StatusCode = 0; Error = $_.Exception.Message }
    }
}

function global:Test-IngestAuth {
    param(
        [Parameter(Mandatory)][string]$EndpointUrl,
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string]$ApiKey,
        [int]$TimeoutSeconds = 10,
        [bool]$AllowInsecureHttp = $true
    )

    # Empty JSON object probe: authenticated at Logstash HTTP ingress, then dropped cleanly by filter
    $probeBytes = [System.Text.Encoding]::UTF8.GetBytes("{}`n")
    return Invoke-WinLogHttpPost -EndpointUrl $EndpointUrl -User $User -ApiKey $ApiKey `
        -PayloadBytes $probeBytes -Mode "probe" -TimeoutSeconds $TimeoutSeconds -AllowInsecureHttp $AllowInsecureHttp
}

function global:Send-WinLogArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ (Test-Path -LiteralPath $_ -PathType Leaf) -and ([IO.Path]::GetExtension($_) -eq '.zip') })]
        [string]$ArchivePath,
        [Parameter(Mandatory)][string]$EndpointUrl,
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string]$ApiKey,
        [string]$Mode = "continuous",
        [int]$TimeoutSeconds = 15,
        [bool]$AllowInsecureHttp = $true
    )

    $zip = $null
    $payloadBytes = $null
    $batchId = ""
    $expectedSha = $null

    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
        $manifestEntry = $null
        $dataEntry = $null
        foreach ($entry in $zip.Entries) {
            if ($entry.Name -like "manifest*.json") { $manifestEntry = $entry }
            elseif ($entry.Name -like "*.jsonl*" -or $entry.Name -like "*.ready") { $dataEntry = $entry }
        }
        if ($null -eq $dataEntry) {
            return [pscustomobject]@{ Success = $false; StatusCode = 0; Error = "Goi ZIP khong chua file du lieu JSONL." }
        }

        if ($null -ne $manifestEntry) {
            $sr = [System.IO.StreamReader]::new($manifestEntry.Open(), [System.Text.Encoding]::UTF8)
            try {
                $manifest = ($sr.ReadToEnd() | ConvertFrom-Json)
                if ($manifest.batchId) { $batchId = [string]$manifest.batchId }
                if ($manifest.eventFileSha256) { $expectedSha = ([string]$manifest.eventFileSha256).ToUpperInvariant() }
            }
            finally {
                $sr.Dispose()
            }
        }

        $dataStream = $dataEntry.Open()
        $ms = [System.IO.MemoryStream]::new()
        try {
            $dataStream.CopyTo($ms)
            $payloadBytes = $ms.ToArray()
        }
        finally {
            $ms.Dispose()
            $dataStream.Dispose()
        }
    }
    catch {
        return [pscustomobject]@{ Success = $false; StatusCode = 0; Error = "Loi doc goi ZIP '$ArchivePath': $($_.Exception.Message)" }
    }
    finally {
        if ($null -ne $zip) { $zip.Dispose() }
    }

    if ($null -ne $expectedSha -and -not [string]::IsNullOrWhiteSpace($expectedSha)) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $actualHash = ([BitConverter]::ToString($sha.ComputeHash($payloadBytes)) -replace '-', '').ToUpperInvariant()
            if ($actualHash -ne $expectedSha) {
                return [pscustomobject]@{ Success = $false; StatusCode = 0; Error = "Loi toan ven du lieu: SHA-256 khong khop manifest ($ArchivePath)." }
            }
        }
        finally {
            $sha.Dispose()
        }
    }

    if ($null -eq $payloadBytes -or $payloadBytes.Length -eq 0) {
        return [pscustomobject]@{ Success = $true; StatusCode = 200; Error = $null }
    }

    return Invoke-WinLogHttpPost -EndpointUrl $EndpointUrl -User $User -ApiKey $ApiKey `
        -PayloadBytes $payloadBytes -Mode $Mode -BatchId $batchId `
        -TimeoutSeconds $TimeoutSeconds -AllowInsecureHttp $AllowInsecureHttp
}

function global:Write-QueueSidecar {
    param(
        [Parameter(Mandatory)][string]$SidecarPath,
        [Parameter(Mandatory)][hashtable]$Metadata
    )
    $tmp = "$SidecarPath.tmp"
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($tmp, ($Metadata | ConvertTo-Json -Depth 4), $utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $SidecarPath -Force
}

function global:Move-WinLogArchiveToQueue {
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string]$QueueDir,
        [string]$LastError = "",
        [int]$InitialBackoffMinutes = 0
    )
    if (-not (Test-Path -LiteralPath $QueueDir)) { New-Item -Path $QueueDir -ItemType Directory -Force | Out-Null }
    $dest = Join-Path $QueueDir (Split-Path -Path $ArchivePath -Leaf)
    Move-Item -LiteralPath $ArchivePath -Destination $dest -Force

    $nowUtc = [DateTime]::UtcNow
    $nextUtc = if ($InitialBackoffMinutes -gt 0) { $nowUtc.AddMinutes($InitialBackoffMinutes) } else { $nowUtc }
    $sidecarPath = [IO.Path]::ChangeExtension($dest, ".queue.json")
    Write-QueueSidecar -SidecarPath $sidecarPath -Metadata @{
        attempt        = 0
        createdUtc     = $nowUtc.ToString("o")
        nextAttemptUtc = $nextUtc.ToString("o")
        lastError      = $LastError
        state          = "Pending"
    }

    return $dest
}

function global:Get-WinLogQueueSizeMB {
    param([string]$QueueDir)
    if (-not (Test-Path -LiteralPath $QueueDir)) { return 0.0 }
    $zips = @(Get-ChildItem -Path $QueueDir -Filter "*.zip" -ErrorAction SilentlyContinue)
    if ($zips.Count -eq 0) { return 0.0 }
    $totalBytes = ($zips | Measure-Object -Property Length -Sum).Sum
    return [math]::Round($totalBytes / 1MB, 2)
}

function global:Invoke-WinLogQueueRetry {
    param(
        [string]$QueueDir,
        [string]$QuarantineDir,
        [string]$EndpointUrl,
        [string]$User,
        [string]$ApiKey,
        [string]$Mode = "continuous",
        [int]$TimeoutSeconds = 15,
        [bool]$AllowInsecureHttp = $true,
        [int]$MaxSizeMB = 2048,
        [int]$MaxAttempts = 20,
        [int]$MaxAgeDays = 14
    )

    if (-not (Test-Path -LiteralPath $QueueDir)) {
        return @{ Success = $true; QueueFull = $false; Sent = 0; Failed = 0; Quarantined = 0 }
    }

    $zips = @(Get-ChildItem -Path $QueueDir -Filter "*.zip" -ErrorAction SilentlyContinue)
    if ($zips.Count -eq 0) {
        return @{ Success = $true; QueueFull = $false; Sent = 0; Failed = 0; Quarantined = 0 }
    }

    $sent = 0
    $failed = 0
    $quarantined = 0
    $eligibleZips = [System.Collections.Generic.List[object]]::new()

    # Step 1: Enforce retention (MaxAgeDays / MaxAttempts) BEFORE network check (offline-safe)
    foreach ($zip in $zips) {
        $sidecarPath = [IO.Path]::ChangeExtension($zip.FullName, ".queue.json")
        $meta = $null
        if (Test-Path -LiteralPath $sidecarPath -PathType Leaf) {
            try {
                $meta = Get-Content -LiteralPath $sidecarPath -Raw -ErrorAction Stop | ConvertFrom-Json
            }
            catch {
                AddLog "Canh bao: Sidecar hong cho $($zip.Name): $($_.Exception.Message)" "WARNING"
            }
        }

        $shouldQuarantine = $false
        $quarantineReason = ""

        $createdUtc = $zip.CreationTimeUtc
        if ($meta -and $meta.createdUtc) {
            try {
                $createdUtc = [DateTime]::Parse($meta.createdUtc).ToUniversalTime()
            }
            catch {
                AddLog "Canh bao: Dinh dang createdUtc khong hop le trong $($zip.Name): $($_.Exception.Message)" "WARNING"
            }
        }
        if ([DateTime]::UtcNow -gt $createdUtc.AddDays($MaxAgeDays)) {
            $shouldQuarantine = $true
            $quarantineReason = "vuot qua MaxAgeDays ($MaxAgeDays ngay)"
        }
        elseif ($meta -and $null -ne $meta.attempt -and [int]$meta.attempt -ge $MaxAttempts) {
            $shouldQuarantine = $true
            $quarantineReason = "da dat MaxAttempts ($MaxAttempts lan)"
        }

        if ($shouldQuarantine) {
            AddLog "File $($zip.Name) $quarantineReason. Chuyen Quarantine." "WARNING"
            if (-not (Test-Path -LiteralPath $QuarantineDir)) { New-Item -Path $QuarantineDir -ItemType Directory -Force | Out-Null }
            Move-Item -LiteralPath $zip.FullName -Destination $QuarantineDir -Force
            if (Test-Path -LiteralPath $sidecarPath) {
                Move-Item -LiteralPath $sidecarPath -Destination $QuarantineDir -Force -ErrorAction SilentlyContinue
            }
            $quarantined++
            continue
        }

        $eligibleZips.Add([pscustomobject]@{
                Zip         = $zip
                SidecarPath = $sidecarPath
                Meta        = $meta
            })
    }

    if ($eligibleZips.Count -eq 0) {
        $finalSizeMB = Get-WinLogQueueSizeMB -QueueDir $QueueDir
        return @{ Success = $true; QueueFull = ($finalSizeMB -ge $MaxSizeMB); Sent = 0; Failed = 0; Quarantined = $quarantined }
    }

    $currentSizeMB = Get-WinLogQueueSizeMB -QueueDir $QueueDir
    if ($currentSizeMB -ge $MaxSizeMB) {
        AddLog "Queue dat $currentSizeMB MB (gioi han $MaxSizeMB MB). Queue da day!" "WARNING"
    }

    AddLog "Queue co $($eligibleZips.Count) file can gui lai..." "INFO"

    if (-not (Test-IngestConnectivity -EndpointUrl $EndpointUrl)) {
        AddLog "Khong ket noi duoc toi $EndpointUrl. Bo qua retry." "WARNING"
        return @{
            Success     = $false
            QueueFull   = ($currentSizeMB -ge $MaxSizeMB)
            Sent        = 0
            Failed      = $eligibleZips.Count
            Quarantined = $quarantined
        }
    }

    foreach ($item in $eligibleZips) {
        $zip = $item.Zip
        $sidecarPath = $item.SidecarPath
        $meta = $item.Meta

        if ($meta -and $meta.nextAttemptUtc) {
            try {
                $nextTime = [DateTime]::Parse($meta.nextAttemptUtc).ToUniversalTime()
                if ([DateTime]::UtcNow -lt $nextTime) {
                    AddLog "Bo qua $($zip.Name) - cho den $($nextTime.ToString('HH:mm:ss')) UTC" "INFO"
                    continue
                }
            }
            catch {
                AddLog "Canh bao: Dinh dang nextAttemptUtc khong hop le cho $($zip.Name): $($_.Exception.Message)" "WARNING"
            }
        }

        $result = Send-WinLogArchive -ArchivePath $zip.FullName -EndpointUrl $EndpointUrl `
            -User $User -ApiKey $ApiKey -Mode $Mode -TimeoutSeconds $TimeoutSeconds -AllowInsecureHttp $AllowInsecureHttp

        if ($result.Success) {
            AddLog "Gui lai thanh cong: $($zip.Name)" "SUCCESS"
            Remove-Item -LiteralPath $zip.FullName -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $sidecarPath -ErrorAction SilentlyContinue
            $sent++
        }
        else {
            $attempt = if ($meta -and $null -ne $meta.attempt) { [int]$meta.attempt + 1 } else { 1 }
            AddLog "Gui lai that bai lan ${attempt}: $($zip.Name) - $($result.Error)" "WARNING"

            if ($attempt -ge $MaxAttempts) {
                if (-not (Test-Path -LiteralPath $QuarantineDir)) { New-Item -Path $QuarantineDir -ItemType Directory -Force | Out-Null }
                Move-Item -LiteralPath $zip.FullName -Destination $QuarantineDir -Force
                if (Test-Path -LiteralPath $sidecarPath) {
                    Move-Item -LiteralPath $sidecarPath -Destination $QuarantineDir -Force -ErrorAction SilentlyContinue
                }
                AddLog "Chuyen $($zip.Name) vao Quarantine sau $MaxAttempts lan that bai." "ERROR"
                $quarantined++
            }
            else {
                $backoffTable = @(1, 2, 5, 15, 30, 60)
                $backoffMin = if ($attempt -le $backoffTable.Count) { $backoffTable[$attempt - 1] } else { 60 }
                $nextAttempt = [DateTime]::UtcNow.AddMinutes($backoffMin)
                Write-QueueSidecar -SidecarPath $sidecarPath -Metadata @{
                    attempt        = $attempt
                    createdUtc     = if ($meta -and $meta.createdUtc) { $meta.createdUtc } else { [DateTime]::UtcNow.ToString("o") }
                    nextAttemptUtc = $nextAttempt.ToString("o")
                    lastError      = $result.Error
                    state          = "Pending"
                }
            }
            $failed++
        }
    }

    $postSizeMB = Get-WinLogQueueSizeMB -QueueDir $QueueDir
    return @{
        Success     = ($failed -eq 0)
        QueueFull   = ($postSizeMB -ge $MaxSizeMB)
        Sent        = $sent
        Failed      = $failed
        Quarantined = $quarantined
    }
}
Set-Alias -Name Retry-WinLogQueue -Value Invoke-WinLogQueueRetry -Scope Global

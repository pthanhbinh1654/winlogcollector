# =====================================================
# LogCollector.ps1 - Core: Thu thap & Parse Event Log
# - Oldest-first XPath pagination (EventLogReader)
# - Safe EventData XML node extraction (no String.GetAttribute bug)
# - Atomic JSONL (UTF-8 no BOM) & state checkpoint writes
# - Historical / Lookback queries preserve continuous checkpoints
# =====================================================

function global:Read-CollectorState {
    param([string]$StateFile)
    if (-not [string]::IsNullOrWhiteSpace($StateFile) -and (Test-Path -Path $StateFile -PathType Leaf)) {
        try {
            $raw = Get-Content -Path $StateFile -Raw -ErrorAction Stop
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                return ($raw | ConvertFrom-Json)
            }
        }
        catch {
            if (Get-Command AddLog -ErrorAction SilentlyContinue) {
                AddLog "Canh bao: Khong the doc state file '$StateFile' ($($_.Exception.Message)). Khoi tao state rong." "WARNING"
            }
        }
    }
    return [pscustomobject]@{}
}

function global:Write-CollectorState {
    param(
        [Parameter(Mandatory)][string]$StateFile,
        [Parameter(Mandatory)][hashtable]$State
    )
    $parentDir = Split-Path -Path $StateFile -Parent
    if ($parentDir -and -not (Test-Path $parentDir)) {
        New-Item -Path $parentDir -ItemType Directory -Force | Out-Null
    }
    $tmp = "$StateFile.tmp"
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $json = $State | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
    Move-Item -Path $tmp -Destination $StateFile -Force
}

# ---- Helper: Parse EventData XML an toan & nhanh (khong dung XPath full-scan, tranh bug unwrap String) ----
function global:ConvertFrom-WinEventXml {
    param(
        [Parameter(Mandatory)][string]$RawXml
    )
    [xml]$xml = $RawXml
    $eventData = [ordered]@{}
    $computer = $null

    $root = $xml.DocumentElement
    if ($null -ne $root) {
        foreach ($section in $root.ChildNodes) {
            if ($section.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
            if ($section.LocalName -eq 'System') {
                foreach ($sysNode in $section.ChildNodes) {
                    if ($sysNode.NodeType -eq [System.Xml.XmlNodeType]::Element -and $sysNode.LocalName -eq 'Computer') {
                        $computer = [string]$sysNode.InnerText
                        break
                    }
                }
            }
            elseif ($section.LocalName -eq 'EventData') {
                foreach ($node in $section.ChildNodes) {
                    if ($node.NodeType -ne [System.Xml.XmlNodeType]::Element -or $node.LocalName -ne 'Data') { continue }
                    $name = $node.GetAttribute('Name')
                    if ([string]::IsNullOrWhiteSpace($name)) {
                        $name = "Data$($eventData.Count)"
                    }
                    elseif ($eventData.Contains($name)) {
                        $suffix = 1
                        while ($eventData.Contains("${name}_${suffix}")) { $suffix++ }
                        $name = "${name}_${suffix}"
                    }
                    $eventData[$name] = [string]$node.InnerText
                }
            }
        }
    }

    return [pscustomobject]@{
        EventData = $eventData
        Computer  = $computer
    }
}

# ---- XML parser: doc theo ten truong, khong dung index ----
function global:ConvertFrom-WinEventRecord {
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [System.Diagnostics.Eventing.Reader.EventRecord]$EventRecord
    )
    process {
        $rawXml = $null
        try {
            $rawXml = $EventRecord.ToXml()
            $parsedXml = ConvertFrom-WinEventXml -RawXml $rawXml

            $timeCreatedUtc = if ($null -ne $EventRecord.TimeCreated) {
                $EventRecord.TimeCreated.ToUniversalTime().ToString('o')
            }
            else {
                $null
            }

            $computer = if (-not [string]::IsNullOrWhiteSpace($parsedXml.Computer)) {
                $parsedXml.Computer
            }
            else {
                $EventRecord.MachineName
            }

            [pscustomobject]@{
                SchemaVersion     = '1.0'
                RecordId          = $EventRecord.RecordId
                TimeCreatedUtc    = $timeCreatedUtc
                EventId           = $EventRecord.Id
                Version           = $EventRecord.Version
                Level             = $EventRecord.Level
                LevelDisplayName  = $EventRecord.LevelDisplayName
                ProviderName      = $EventRecord.ProviderName
                Channel           = $EventRecord.LogName
                Computer          = $computer
                ProviderProcessId = $EventRecord.ProcessId
                SystemUserSid     = if ($EventRecord.UserId) { $EventRecord.UserId.Value } else { $null }
                ActivityId        = if ($EventRecord.ActivityId) { $EventRecord.ActivityId.ToString() } else { $null }
                Keywords          = $EventRecord.Keywords
                EventData         = $parsedXml.EventData
                RawXml            = $rawXml
            }
        }
        catch {
            # Dead-letter: event hong - ghi lai fallback de khong mat RecordId
            $fallbackXml = if ($null -ne $rawXml) {
                $rawXml
            }
            else {
                try { $EventRecord.ToXml() } catch { $null }
            }
            [pscustomobject]@{
                SchemaVersion = '1.0'
                RecordId      = $EventRecord.RecordId
                EventId       = $EventRecord.Id
                Channel       = $EventRecord.LogName
                ParseError    = $_.Exception.Message
                RawXml        = $fallbackXml
            }
        }
    }
}

function global:Test-WinLogChannel {
    param([string]$Channel)
    if ([string]::IsNullOrWhiteSpace($Channel)) { return $false }
    $logConfig = $null
    try {
        $logConfig = [System.Diagnostics.Eventing.Reader.EventLogConfiguration]::new($Channel)
        return ($null -ne $logConfig)
    }
    catch {
        return $false
    }
    finally {
        if ($null -ne $logConfig) {
            $logConfig.Dispose()
        }
    }
}
Set-Alias -Name Test-WinLogChannelExists -Value Test-WinLogChannel -Scope Global

# ---- Build XPath filter (oldest-first, ho tro phan trang theo RecordID + TimeCreated + EventIDs) ----
function global:New-WinEventXPathQuery {
    param(
        [long]$AfterRecordId = 0,
        [Nullable[DateTime]]$StartTimeUtc = $null,
        [Nullable[DateTime]]$EndTimeUtc = $null,
        [int[]]$EventIDs = @()
    )

    $clauses = [System.Collections.Generic.List[string]]::new()

    if ($AfterRecordId -gt 0) {
        $clauses.Add("(EventRecordID > $AfterRecordId)")
    }

    if ($null -ne $StartTimeUtc -and $null -ne $EndTimeUtc) {
        $s = ([DateTime]$StartTimeUtc).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        $e = ([DateTime]$EndTimeUtc).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        $clauses.Add("TimeCreated[@SystemTime>='$s' and @SystemTime<='$e']")
    }
    elseif ($null -ne $StartTimeUtc) {
        $s = ([DateTime]$StartTimeUtc).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        $clauses.Add("TimeCreated[@SystemTime>='$s']")
    }
    elseif ($null -ne $EndTimeUtc) {
        $e = ([DateTime]$EndTimeUtc).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        $clauses.Add("TimeCreated[@SystemTime<='$e']")
    }

    $validIds = @($EventIDs | Where-Object { $_ -ge 0 } | Select-Object -Unique)
    if ($validIds.Count -gt 0) {
        $idOr = ($validIds | ForEach-Object { "EventID=$_" }) -join " or "
        $clauses.Add("($idOr)")
    }

    if ($clauses.Count -eq 0) {
        return "*"
    }
    return "*[System[$($clauses -join ' and ')]]"
}

# ---- Query page theo XPath (oldest-first) ----
function global:Get-WinEventBatch {
    param(
        [string]$Channel,
        [long]$AfterRecordId = 0,
        [DateTime]$FallbackStartTime = [DateTime]::UtcNow.AddMinutes(-60),
        [Nullable[DateTime]]$StartTime = $null,
        [Nullable[DateTime]]$EndTime = $null,
        [int[]]$EventIDs = @(),
        [int]$BatchSize = 5000
    )

    if ($BatchSize -lt 1) {
        return @{ Events = @(); HasMore = $false; Error = "BatchSize phai lon hon hoac bang 1." }
    }

    if (-not (Test-WinLogChannel -Channel $Channel)) {
        return @{ Events = @(); HasMore = $false; Error = "Event Log Channel '$Channel' không tồn tại trên hệ thống này." }
    }

    if ($null -ne $StartTime -and $null -ne $EndTime -and ([DateTime]$StartTime) -gt ([DateTime]$EndTime)) {
        return @{ Events = @(); HasMore = $false; Error = "StartTime khong duoc lon hon EndTime." }
    }

    $xpath = if ($null -ne $StartTime -or $null -ne $EndTime) {
        $effectiveEnd = if ($null -ne $EndTime) { $EndTime } else { [DateTime]::UtcNow }
        New-WinEventXPathQuery -AfterRecordId $AfterRecordId -StartTimeUtc $StartTime -EndTimeUtc $effectiveEnd -EventIDs $EventIDs
    }
    elseif ($AfterRecordId -gt 0) {
        New-WinEventXPathQuery -AfterRecordId $AfterRecordId -EventIDs $EventIDs
    }
    else {
        New-WinEventXPathQuery -StartTimeUtc $FallbackStartTime -EventIDs $EventIDs
    }

    $reader = $null
    try {
        # ReverseDirection = false => oldest first
        $query = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new(
            $Channel,
            [System.Diagnostics.Eventing.Reader.PathType]::LogName,
            $xpath
        )
        $query.ReverseDirection = $false
        $reader = [System.Diagnostics.Eventing.Reader.EventLogReader]::new($query)
        $events = [System.Collections.Generic.List[object]]::new()
        $count = 0
        while ($count -lt $BatchSize) {
            $ev = $reader.ReadEvent()
            if ($null -eq $ev) { break }
            $events.Add($ev)
            $count++
        }
        return @{ Events = $events; HasMore = ($count -eq $BatchSize) }
    }
    catch {
        return @{ Events = @(); HasMore = $false; Error = $_.Exception.Message }
    }
    finally {
        if ($null -ne $reader) {
            $reader.Dispose()
        }
    }
}

# ---- Ham thu thap chinh ----
function global:Invoke-WinLogCollection {
    param(
        [Parameter(Mandatory)][array]$Subscriptions,
        [Parameter(Mandatory)][string]$OutputDir,
        [Parameter(Mandatory)][string]$StateFile,
        [DateTime]$FallbackStartTime = (Get-Date).ToUniversalTime().AddMinutes(-60),
        [Nullable[DateTime]]$StartTime = $null,
        [Nullable[DateTime]]$EndTime = $null,
        [string]$HostId = $env:COMPUTERNAME,
        [int]$BatchSize = 5000
    )

    if (-not (Test-Path $OutputDir)) { New-Item -Path $OutputDir -ItemType Directory -Force | Out-Null }
    $isHistoricalRange = ($null -ne $StartTime -or $null -ne $EndTime)
    $state = Read-CollectorState -StateFile $StateFile
    $stateUpdates = @{}
    $readyFiles = [System.Collections.Generic.List[string]]::new()
    $failedChs = [System.Collections.Generic.List[string]]::new()
    $totalCount = 0
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    # Drain existing .ready files tu chu ky truoc
    $existingReady = @(Get-ChildItem -Path $OutputDir -Filter "*.ready" -ErrorAction SilentlyContinue)
    if ($existingReady.Count -gt 0) {
        AddLog "Phuc hoi $($existingReady.Count) file .ready tu chu ky truoc." "WARNING"
        foreach ($f in $existingReady) { $readyFiles.Add($f.FullName) }
    }

    foreach ($sub in $Subscriptions) {
        $channel = $sub.Channel
        if ($null -ne $sub.Enabled -and $sub.Enabled -eq $false) {
            AddLog "Bo qua channel dang tam tat: $channel" "INFO"
            continue
        }
        $eventIds = @($sub.EventIDs)
        $lastId = if (-not $isHistoricalRange -and $state.$channel) { [long]$state.$channel.LastRecordId } else { 0 }

        $modeDesc = if ($isHistoricalRange) { "Custom/Lookback" } else { "RecordID > $lastId" }
        AddLog "Thu thap channel: $channel ($modeDesc, IDs: $(if($eventIds.Count -gt 0){$eventIds -join ','}else{'tat ca'}))" "INFO"

        $batchId = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
        $chanSafe = $channel -replace '[/\\: *?"<>|]', '_'
        $batchFile = Join-Path $OutputDir "${HostId}_${chanSafe}_${batchId}.jsonl.tmp"
        $readyFile = [IO.Path]::ChangeExtension($batchFile, ".ready")

        $writer = $null
        $reader = $null
        $lastWritten = $lastId
        $count = 0
        $channelError = $null

        try {
            if (-not (Test-WinLogChannel -Channel $channel)) {
                $channelError = "Event Log Channel '$channel' không tồn tại trên hệ thống này."
            }
            elseif ($null -ne $StartTime -and $null -ne $EndTime -and ([DateTime]$StartTime) -gt ([DateTime]$EndTime)) {
                $channelError = "StartTime khong duoc lon hon EndTime."
            }
            else {
                $xpath = if ($isHistoricalRange) {
                    $effectiveEnd = if ($null -ne $EndTime) { $EndTime } else { [DateTime]::UtcNow }
                    New-WinEventXPathQuery -AfterRecordId $lastWritten -StartTimeUtc $StartTime -EndTimeUtc $effectiveEnd -EventIDs $eventIds
                }
                elseif ($lastWritten -gt 0) {
                    New-WinEventXPathQuery -AfterRecordId $lastWritten -EventIDs $eventIds
                }
                else {
                    New-WinEventXPathQuery -StartTimeUtc $FallbackStartTime -EventIDs $eventIds
                }

                # True event-by-event streaming (low constant memory footprint, oldest-first)
                $query = [System.Diagnostics.Eventing.Reader.EventLogQuery]::new(
                    $channel,
                    [System.Diagnostics.Eventing.Reader.PathType]::LogName,
                    $xpath
                )
                $query.ReverseDirection = $false
                $reader = [System.Diagnostics.Eventing.Reader.EventLogReader]::new($query)

                while ($true) {
                    $ev = $reader.ReadEvent()
                    if ($null -eq $ev) { break }
                    try {
                        if ($null -eq $writer) {
                            $writer = [System.IO.StreamWriter]::new($batchFile, $false, $utf8NoBom)
                        }
                        $parsed = ConvertFrom-WinEventRecord -EventRecord $ev
                        $writer.WriteLine((ConvertTo-Json -InputObject $parsed -Depth 6 -Compress))
                        $lastWritten = $ev.RecordId
                        $count++
                        if ($BatchSize -gt 0 -and ($count % $BatchSize) -eq 0) {
                            $writer.Flush()
                        }
                    }
                    catch {
                        $channelError = "Loi ghi Event RecordId $($ev.RecordId): $_"
                        break
                    }
                    finally {
                        try { $ev.Dispose() } catch { Write-Verbose "EventRecord dispose error: $($_.Exception.Message)" }
                    }
                }
            }
        }
        catch {
            $channelError = $_.Exception.Message
        }
        finally {
            if ($null -ne $reader) {
                try { $reader.Dispose() } catch { Write-Verbose "Reader dispose error: $($_.Exception.Message)" }
            }
            if ($null -ne $writer) {
                $writer.Flush()
                $writer.Close()
                $writer.Dispose()
            }
        }

        if ($channelError) {
            AddLog "Loi channel ${channel}: $channelError" "ERROR"
            $failedChs.Add($channel)
            if (Test-Path $batchFile) { Remove-Item -Path $batchFile -ErrorAction SilentlyContinue }
            continue
        }

        if ($count -eq 0) {
            AddLog "Khong co event moi trong $channel" "INFO"
            if (Test-Path $batchFile) { Remove-Item -Path $batchFile -ErrorAction SilentlyContinue }
            continue
        }

        # Atomic rename
        Move-Item -Path $batchFile -Destination $readyFile -Force
        AddLog "Da ghi $count events -> $(Split-Path $readyFile -Leaf)" "SUCCESS"
        $readyFiles.Add($readyFile)
        $totalCount += $count

        # Chi cap nhat incremental checkpoint trong che do continuous (khong ghi de khi truy van lich su)
        if (-not $isHistoricalRange) {
            $stateUpdates[$channel] = @{ LastRecordId = $lastWritten; LastEventTimeUtc = [DateTime]::UtcNow.ToString('o') }
        }
    }

    # Ghi checkpoint chi sau khi file .ready da xac nhan
    if ($stateUpdates.Count -gt 0) {
        $newState = @{}
        $state.PSObject.Properties | ForEach-Object { $newState[$_.Name] = $_.Value }
        $stateUpdates.Keys | ForEach-Object { $newState[$_] = $stateUpdates[$_] }
        Write-CollectorState -StateFile $StateFile -State $newState
    }

    return [pscustomobject]@{
        Success        = ($failedChs.Count -eq 0)
        ReadyFiles     = $readyFiles.ToArray()
        RecordCount    = $totalCount
        FailedChannels = $failedChs.ToArray()
    }
}

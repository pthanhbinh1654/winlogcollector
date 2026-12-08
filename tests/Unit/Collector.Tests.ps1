# =====================================================
# Collector.Tests.ps1 - Pester Unit Tests for WinLogCollector
# Compatible with Pester v3.4.0 (Windows PowerShell 5.1) and Pester v5+ (CI)
# =====================================================

Describe "WinLogCollector State Management" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogCollector.ps1")
    }

    It "Should write and read state checkpoint correctly" {
        $testStateFile = Join-Path $env:TEMP "test_state_$([System.Guid]::NewGuid().ToString('N')).json"
        $stateData = @{
            Security = @{ LastRecordId = 12345; LastEventTimeUtc = "2026-07-28T12:00:00Z" }
        }

        Write-CollectorState -StateFile $testStateFile -State $stateData
        Assert-Equal (Test-Path $testStateFile) $true

        $readState = Read-CollectorState -StateFile $testStateFile
        Assert-Equal $readState.Security.LastRecordId 12345

        Remove-Item $testStateFile -ErrorAction SilentlyContinue
    }

    It "Should gracefully return empty object when state file is corrupt JSON" {
        $corruptFile = Join-Path $env:TEMP "test_corrupt_$([System.Guid]::NewGuid().ToString('N')).json"
        "{ broken json" | Set-Content -Path $corruptFile -Encoding UTF8

        $readState = Read-CollectorState -StateFile $corruptFile
        Assert-Equal ($null -ne $readState) $true
        Assert-Equal (@($readState.PSObject.Properties).Count) 0

        Remove-Item $corruptFile -ErrorAction SilentlyContinue
    }
}

Describe "WinLogCollector XML EventData Parsing" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogCollector.ps1")
    }

    It "Should parse named EventData attributes accurately" {
        $xml = @"
<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event">
  <System><Computer>HOST01</Computer></System>
  <EventData>
    <Data Name="TargetUserName">alice</Data>
    <Data Name="IpAddress">10.0.0.5</Data>
  </EventData>
</Event>
"@
        $parsed = ConvertFrom-WinEventXml -RawXml $xml
        Assert-Equal $parsed.Computer "HOST01"
        Assert-Equal $parsed.EventData["TargetUserName"] "alice"
        Assert-Equal $parsed.EventData["IpAddress"] "10.0.0.5"
    }

    It "Should parse unnamed Data elements without String.GetAttribute error" {
        $xml = @"
<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event">
  <System><Computer>HOST02</Computer></System>
  <EventData>
    <Data>Plain text value 1</Data>
    <Data>Plain text value 2</Data>
  </EventData>
</Event>
"@
        $parsed = ConvertFrom-WinEventXml -RawXml $xml
        Assert-Equal $parsed.Computer "HOST02"
        Assert-Equal $parsed.EventData["Data0"] "Plain text value 1"
        Assert-Equal $parsed.EventData["Data1"] "Plain text value 2"
    }

    It "Should handle missing EventData and duplicate Data names safely" {
        $xmlNoData = @"
<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event">
  <System><Computer>HOST03</Computer></System>
</Event>
"@
        $parsedNoData = ConvertFrom-WinEventXml -RawXml $xmlNoData
        Assert-Equal $parsedNoData.EventData.Count 0

        $xmlDup = @"
<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event">
  <System><Computer>HOST03</Computer></System>
  <EventData>
    <Data Name="Param">first</Data>
    <Data Name="Param">second</Data>
  </EventData>
</Event>
"@
        $parsedDup = ConvertFrom-WinEventXml -RawXml $xmlDup
        Assert-Equal $parsedDup.EventData["Param"] "first"
        Assert-Equal $parsedDup.EventData["Param_1"] "second"
    }
}

Describe "WinLogCollector XPath Query Builder" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogCollector.ps1")
    }

    It "Should combine RecordID, TimeRange, and deduplicated EventIDs in XPath" {
        $s = [DateTime]::SpecifyKind([DateTime]"2026-01-01T00:00:00", [DateTimeKind]::Utc)
        $e = [DateTime]::SpecifyKind([DateTime]"2026-01-02T00:00:00", [DateTimeKind]::Utc)
        $xpath = New-WinEventXPathQuery -AfterRecordId 500 -StartTimeUtc $s -EndTimeUtc $e -EventIDs @(4624, 4625, 4624)

        Assert-Match $xpath "EventRecordID > 500"
        Assert-Match $xpath "2026-01-01T00:00:00.000Z"
        Assert-Match $xpath "2026-01-02T00:00:00.000Z"
        Assert-Match $xpath "EventID=4624 or EventID=4625"
    }
}

Describe "WinLogCollector Preflight & Config Validation" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Security.ps1")
    }

    It "Should return boolean from Admin check" {
        $isAdmin = Test-IsAdmin
        Assert-Equal ($isAdmin -is [bool]) $true
    }

    It "Should validate valid config and reject invalid EndpointUrl or empty subscriptions" {
        $validCfg = @{
            Remote     = @{ EndpointUrl = "http://127.0.0.1:8080"; User = "winlog"; ApiKey = "abc123"; TimeoutSeconds = 15 }
            Local      = @{ DataDir = "C:\ProgramData\WinLogCollector" }
            Collection = @{ DefaultIntervalMinutes = 3; Subscriptions = @(@{ Channel = "System"; EventIDs = @() }) }
            Queue      = @{ MaxSizeMB = 2048; MaxAttempts = 20; MaxAgeDays = 14 }
        }
        $resOk = Test-WinLogCollectorConfig -Config $validCfg
        Assert-Equal $resOk.IsValid $true

        $badCfg = @{
            Remote     = @{ EndpointUrl = "ftp://bad"; User = ""; TimeoutSeconds = 999 }
            Local      = @{ DataDir = "" }
            Collection = @{ DefaultIntervalMinutes = 0; Subscriptions = @() }
            Queue      = @{ MaxSizeMB = 0; MaxAttempts = 20; MaxAgeDays = 14 }
        }
        $resBad = Test-WinLogCollectorConfig -Config $badCfg
        Assert-Equal $resBad.IsValid $false
        Assert-Equal ($resBad.Errors.Count -ge 6) $true
    }
}

Describe "WinLogCollector Channel Validation & Batch Query" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogCollector.ps1")
    }

    It "Should return true for existing channel System (function and backward-compat alias)" {
        Assert-Equal (Test-WinLogChannel -Channel "System") $true
        $aliasCmd = Get-Alias -Name "Test-WinLogChannelExists" -ErrorAction Stop
        Assert-Equal $aliasCmd.Definition "Test-WinLogChannel"
        Assert-Equal (& $aliasCmd -Channel "System") $true
    }

    It "Should return false for non-existent channel" {
        Assert-Equal (Test-WinLogChannel -Channel "InvalidChannelName123_NonExistent") $false
    }

    It "Should return error message when querying non-existent channel in Get-WinEventBatch" {
        $res = Get-WinEventBatch -Channel "InvalidChannelName123_NonExistent" -FallbackStartTime (Get-Date)
        Assert-Equal $res.Events.Count 0
        Assert-Match $res.Error "không tồn tại"
    }

    It "Should reject invalid StartTime > EndTime and BatchSize < 1" {
        $now = [DateTime]::UtcNow
        $resRange = Get-WinEventBatch -Channel "System" -StartTime $now -EndTime $now.AddMinutes(-10)
        Assert-Match $resRange.Error "StartTime"

        $resBatch = Get-WinEventBatch -Channel "System" -BatchSize 0
        Assert-Match $resBatch.Error "BatchSize"
    }

    It "Should preserve continuous checkpoint during historical range collection and emit BOM-free valid JSONL" {
        $tempDir = Join-Path $env:TEMP "wlc_hist_$([System.Guid]::NewGuid().ToString('N'))"
        $readyDir = Join-Path $tempDir "Ready"
        $stateFile = Join-Path $tempDir "state.json"
        New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
        Initialize-Logger -DataDir $tempDir -Sink { param($m, $t) [void]$m; [void]$t }

        # Seed an existing checkpoint
        Write-CollectorState -StateFile $stateFile -State @{
            Application = @{ LastRecordId = 999999999; LastEventTimeUtc = "2026-01-01T00:00:00Z" }
        }

        $subs = @(@{ Channel = "Application"; EventIDs = @() })
        $endUtc = [DateTime]::UtcNow
        $startUtc = $endUtc.AddDays(-7)
        $res = Invoke-WinLogCollection -Subscriptions $subs -OutputDir $readyDir -StateFile $stateFile `
            -StartTime $startUtc -EndTime $endUtc -BatchSize 50

        Assert-Equal $res.Success $true
        # Continuous checkpoint must remain untouched
        $afterState = Read-CollectorState -StateFile $stateFile
        Assert-Equal $afterState.Application.LastRecordId 999999999

        if ($res.ReadyFiles.Count -gt 0) {
            $rf = $res.ReadyFiles[0]
            $bytes = [System.IO.File]::ReadAllBytes($rf)
            # Verify no UTF-8 BOM (0xEF 0xBB 0xBF)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            Assert-Equal $hasBom $false

            $firstObj = (Get-Content -Path $rf -TotalCount 1) | ConvertFrom-Json
            Assert-Equal ($null -eq $firstObj.ParseError) $true
        }

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "WinLogCollector Logger" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
    }

    It "Should write valid JSONL entries including special characters and invoke sink" {
        $tempDir = Join-Path $env:TEMP "wlc_log_$([System.Guid]::NewGuid().ToString('N'))"
        $script:captured = [System.Collections.Generic.List[string]]::new()
        Initialize-Logger -DataDir $tempDir -Sink {
            param($m, $t)
            $script:captured.Add("${t}:${m}")
        }

        AddLog 'Message with "quotes" and \backslash\' "INFO"
        AddLog "" "WARNING"

        $logPath = Get-WinLogFilePath
        Assert-Equal (Test-Path $logPath) $true
        $lines = @(Get-Content -Path $logPath)
        Assert-Equal $lines.Count 2
        $parsed0 = $lines[0] | ConvertFrom-Json
        Assert-Equal $parsed0.level "INFO"
        Assert-Match $parsed0.message "quotes"
        Assert-Equal $script:captured.Count 2

        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

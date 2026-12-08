# =====================================================
# Features.Tests.ps1 - Unit Tests for Orchestrator & User Convenience Helpers
# Compatible with Pester v3.4.0 (Windows PowerShell 5.1) and Pester v5+ (CI)
# =====================================================

Describe "WinLogCollector Orchestrator Config, Lock & History" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Security.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogCollector.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogUploader.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\Orchestrator.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Helpers.ps1")
    }

    It "Should save and re-import config preserving Enabled flags and Ui settings" {
        $tmpDir = Join-Path $env:TEMP "wlc_orch_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null
        $cfgFile = Join-Path $tmpDir "config.json"

        $cfg = ConvertTo-WinLogConfig -InputObject @{
            Remote     = @{ EndpointUrl = "https://10.10.0.5:8080"; User = "soc"; ApiKey = "mykey123"; TimeoutSeconds = 20; AllowInsecureHttp = $false }
            Local      = @{ DataDir = $tmpDir }
            Collection = @{
                DefaultIntervalMinutes = 5
                AutoStartTimer         = $true
                RetryQueueBefore       = $false
                Subscriptions          = @(
                    @{ Channel = "Security"; Enabled = $false; EventIDs = @(4624, 4625) }
                    @{ Channel = "Application"; Enabled = $true; EventIDs = @() }
                )
            }
            Queue      = @{ MaxSizeMB = 1024; MaxAttempts = 10; MaxAgeDays = 7 }
            Ui         = @{ KibanaUrl = "http://10.10.0.5:5601"; MinimizeToTray = $true }
        }

        Save-WinLogConfig -Config $cfg -Path $cfgFile | Out-Null
        $loaded = Import-WinLogConfig -Path $cfgFile

        Assert-Equal $loaded.Remote.EndpointUrl "https://10.10.0.5:8080"
        Assert-Equal $loaded.Remote.ApiKey "mykey123"
        Assert-Equal $loaded.Remote.TimeoutSeconds 20
        Assert-Equal $loaded.Remote.AllowInsecureHttp $false
        Assert-Equal $loaded.Collection.DefaultIntervalMinutes 5
        Assert-Equal $loaded.Collection.AutoStartTimer $true
        Assert-Equal $loaded.Collection.RetryQueueBefore $false
        Assert-Equal $loaded.Collection.Subscriptions[0].Enabled $false
        Assert-Equal $loaded.Collection.Subscriptions[0].EventIDs.Count 2
        Assert-Equal $loaded.Ui.KibanaUrl "http://10.10.0.5:5601"

        # Verify Initialize-WinLogConfigFile auto-bootstraps missing config
        $bootCfg = Join-Path $tmpDir "bootstrapped.json"
        $created = Initialize-WinLogConfigFile -ConfigPath $bootCfg -ExamplePath (Join-Path $script:ProjectRoot "config\config.example.json")
        Assert-Equal $created $true
        Assert-Equal (Test-Path $bootCfg) $true

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should skip disabled subscriptions during Invoke-WinLogCollection" {
        $tmpDir = Join-Path $env:TEMP "wlc_skip_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null
        Initialize-Logger -DataDir $tmpDir -Sink { param($m, $t) [void]$m; [void]$t }

        $subs = @(
            @{ Channel = "NonExistentDisabledChannel_XYZ"; Enabled = $false; EventIDs = @() }
        )
        $res = Invoke-WinLogCollection -Subscriptions $subs -OutputDir (Join-Path $tmpDir "Ready") -StateFile (Join-Path $tmpDir "state.json")
        Assert-Equal $res.Success $true
        Assert-Equal $res.FailedChannels.Count 0

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should enforce mutual exclusion on cycle lock and record run history" {
        $lockName = "Local\WlcTestLock_$([System.Guid]::NewGuid().ToString('N'))"
        $m1 = Enter-WinLogCycleLock -Name $lockName -TimeoutMs 0
        Assert-Equal ($null -ne $m1) $true

        # Run second acquisition on another runspace thread (same thread is re-entrant in .NET Mutex)
        $ps = [powershell]::Create()
        $srcRoot = $script:ProjectRoot
        [void]$ps.AddScript({
                param($Root, $Name)
                . (Join-Path $Root "src\Core\Orchestrator.ps1")
                $m2 = Enter-WinLogCycleLock -Name $Name -TimeoutMs 0
                return ($null -eq $m2)
            }).AddArgument($srcRoot).AddArgument($lockName)
        $blockedOnOtherThread = $ps.Invoke()[0]
        $ps.Dispose()

        Assert-Equal $blockedOnOtherThread $true
        Exit-WinLogCycleLock -Mutex $m1

        $tmpDir = Join-Path $env:TEMP "wlc_histfile_$([System.Guid]::NewGuid().ToString('N'))"
        $histFile = Join-Path $tmpDir "history.jsonl"
        Add-WinLogHistory -HistoryFile $histFile -Record @{
            TimeUtc = [DateTime]::UtcNow.ToString('o'); Source = "Manual"; Mode = "continuous"
            Collected = 42; Uploaded = 1; Queued = 0; ExitCode = 0; DurationSeconds = 1.2
        }
        $hist = @(Get-WinLogHistory -HistoryFile $histFile -Last 10)
        Assert-Equal $hist.Count 1
        Assert-Equal $hist[0].Collected 42
        Assert-Equal (ConvertTo-WinLogExitCodeText -Code 0) "Thành công"

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "WinLogCollector User Convenience Helpers" {
    BeforeAll {
        $script:ProjectRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
        . (Join-Path $script:ProjectRoot "tests\Unit\TestHelpers.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Logger.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Security.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogCollector.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\LogUploader.ps1")
        . (Join-Path $script:ProjectRoot "src\Core\Orchestrator.ps1")
        . (Join-Path $script:ProjectRoot "src\Utils\Helpers.ps1")
    }

    It "Should generate 256-bit API key and round-trip deploy/elk/.env cleanly" {
        $tmpDir = Join-Path $env:TEMP "wlc_env_$([System.Guid]::NewGuid().ToString('N'))"
        $envFile = Join-Path $tmpDir ".env"

        $key1 = New-WinLogApiKey
        $key2 = New-WinLogApiKey
        Assert-Equal $key1.Length 64
        Assert-Equal ($key1 -ne $key2) $true
        Assert-Match $key1 "^[0-9a-f]{64}$"

        Save-WinLogElkEnvConfig -EnvFilePath $envFile -ApiKey $key1 -User "socuser" -IngestPort 8088 -ElasticPort 9201 -KibanaPort 5602 | Out-Null
        $loadedEnv = Get-WinLogElkEnvConfig -EnvFilePath $envFile
        Assert-Equal $loadedEnv.Exists $true
        Assert-Equal $loadedEnv.User "socuser"
        Assert-Equal $loadedEnv.ApiKey $key1
        Assert-Equal $loadedEnv.IngestPort 8088
        Assert-Equal $loadedEnv.KibanaPort 5602

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should inspect ZIP archive summary, reset backoff, restore quarantine, and remove items" {
        $tmpDir = Join-Path $env:TEMP "wlc_qops_$([System.Guid]::NewGuid().ToString('N'))"
        $readyDir = Join-Path $tmpDir "Ready"
        $queueDir = Join-Path $tmpDir "Queue"
        $quarDir = Join-Path $tmpDir "Quarantine"
        New-Item -Path $readyDir, $queueDir, $quarDir -ItemType Directory -Force | Out-Null

        $jsonl = Join-Path $readyDir "batch.jsonl"
        '{"RecordId":101,"EventId":7045,"Channel":"System"}' | Set-Content -Path $jsonl -Encoding UTF8
        $arc = New-WinLogArchive -JsonlPath $jsonl -DestDir $readyDir -HostId "NODE1"

        # Inspect ZIP summary
        $sum = Get-WinLogArchiveSummary -ArchivePath $arc.ZipPath -SampleCount 5
        Assert-Equal $sum.Success $true
        Assert-Equal $sum.Manifest.recordCount 1
        Assert-Equal $sum.SampleLines.Count 1

        # Move to Queue with 30m backoff, then reset backoff
        $queuedPath = Move-WinLogArchiveToQueue -ArchivePath $arc.ZipPath -QueueDir $queueDir -LastError "Timeout" -InitialBackoffMinutes 30
        $resetCount = Reset-WinLogQueueBackoff -QueueDir $queueDir
        Assert-Equal $resetCount 1
        $sidecar = Get-Content ([IO.Path]::ChangeExtension($queuedPath, ".queue.json")) -Raw | ConvertFrom-Json
        $nextUtc = [DateTime]::Parse($sidecar.nextAttemptUtc).ToUniversalTime()
        Assert-Equal ($nextUtc -le [DateTime]::UtcNow.AddSeconds(5)) $true

        # Move to Quarantine, then restore to Queue
        $zipLeaf = Split-Path -Path $queuedPath -Leaf
        Move-Item -Path $queuedPath -Destination (Join-Path $quarDir $zipLeaf) -Force
        $restoredCount = Restore-WinLogQuarantineItem -QuarantineDir $quarDir -QueueDir $queueDir
        Assert-Equal $restoredCount 1
        Assert-Equal (Test-Path (Join-Path $queueDir $zipLeaf)) $true

        # Delete item
        $delCount = Remove-WinLogArchiveItem -Directory $queueDir -FileName $zipLeaf
        Assert-Equal $delCount 1
        Assert-Equal (Test-Path (Join-Path $queueDir $zipLeaf)) $false

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should preview live Application events, export CSV/JSONL, and reset channel checkpoint" {
        $tmpDir = Join-Path $env:TEMP "wlc_prev_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null

        $prev = Get-WinLogRecentPreview -Channel "Application" -MaxEvents 5
        Assert-Equal $prev.Success $true
        if ($prev.Events.Count -gt 0) {
            $csvPath = Join-Path $tmpDir "out.csv"
            $jsonlPath = Join-Path $tmpDir "out.jsonl"

            $rCsv = Export-WinLogLocalReport -Events $prev.Events -OutputPath $csvPath -Format "CSV"
            $rJsonl = Export-WinLogLocalReport -Events $prev.Events -OutputPath $jsonlPath -Format "JSONL"
            Assert-Equal $rCsv.Success $true
            Assert-Equal $rJsonl.Success $true
            Assert-Equal (Test-Path $csvPath) $true
            Assert-Equal (Test-Path $jsonlPath) $true
        }

        $stateFile = Join-Path $tmpDir "state.json"
        Write-CollectorState -StateFile $stateFile -State @{
            System      = @{ LastRecordId = 100 }
            Application = @{ LastRecordId = 200 }
        }
        $cleared = Clear-WinLogCollectorCheckpoint -StateFile $stateFile -Channel "System"
        Assert-Equal $cleared $true
        $after = Read-CollectorState -StateFile $stateFile
        Assert-Equal ($null -eq $after.PSObject.Properties["System"]) $true
        Assert-Equal $after.Application.LastRecordId 200

        $presets = Get-WinLogSubscriptionPreset -PresetName "SecuritySOC"
        Assert-Equal ($presets.Count -ge 3) $true
        $refs = Get-CommonWinEventIdReference
        Assert-Equal ($refs.Count -ge 15) $true

        $report = Get-WinLogPreflightReport -EndpointUrl "http://127.0.0.1:8080" -User "winlog" -ApiKey "" -Channels @("System") -SkipNetwork
        Assert-Equal ($report.Items.Count -ge 4) $true

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Should execute cycle inside isolated Background Runspace without missing cmdlet errors" {
        $tmpDir = Join-Path $env:TEMP "wlc_bgrs_$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null

        $cfg = ConvertTo-WinLogConfig -InputObject @{
            Remote     = @{ EndpointUrl = "http://127.0.0.1:1"; User = "test"; ApiKey = "unitkey" }
            Local      = @{ DataDir = $tmpDir }
            Collection = @{
                DefaultIntervalMinutes = 1
                Subscriptions          = @(
                    @{ Channel = "NonExistentDisabledChannel_BG"; Enabled = $false; EventIDs = @() }
                )
            }
        }
        $ctx = New-WinLogContext -Config $cfg -SrcBase (Join-Path $script:ProjectRoot "src")

        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $rs = [runspacefactory]::CreateRunspace($iss)
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        $q = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()

        $bootstrapText = @'
param($SrcDir, $DataDir, $QueueRef, $WorkBlockText, $ArgMap)
[void]$QueueRef
. (Join-Path $SrcDir "Utils\Logger.ps1")
. (Join-Path $SrcDir "Utils\Security.ps1")
. (Join-Path $SrcDir "Core\LogCollector.ps1")
. (Join-Path $SrcDir "Core\LogUploader.ps1")
. (Join-Path $SrcDir "Core\Orchestrator.ps1")
. (Join-Path $SrcDir "Utils\Helpers.ps1")
$sink = { param($m, $l) $QueueRef.Enqueue([pscustomobject]@{ Message = $m; Level = $l }) }.GetNewClosure()
Initialize-Logger -DataDir $DataDir -Sink $sink
$wb = [scriptblock]::Create($WorkBlockText)
& $wb @ArgMap
'@
        $workText = 'param($Ctx) Invoke-WinLogCollectorCycle -Context $Ctx -Mode "continuous" -RetryQueueBefore $false -Source "UnitBG"'
        [void]$ps.AddScript($bootstrapText).AddArgument($ctx.SrcBase).AddArgument($ctx.DataDir).AddArgument($q).AddArgument($workText).AddArgument(@{ Ctx = $ctx })
        $out = $ps.Invoke()
        $errCount = $ps.Streams.Error.Count
        $ps.Dispose()
        $rs.Dispose()

        Assert-Equal $errCount 0
        Assert-Equal ($out.Count -ge 1) $true
        Assert-Equal $out[$out.Count - 1].ExitCode 0
        Assert-Equal ($q.Count -gt 0) $true

        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# =====================================================
# Security.ps1 - Utility: Admin Check, Config Validation & Preflight Report
# Zero WinForms dependency
# =====================================================

function global:Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltinRole]::Administrator
    )
}

function global:Test-WinLogCollectorConfig {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    if (-not $Config.Remote) {
        $errors.Add("Thieu muc cau hinh 'Remote'.")
    }
    else {
        $endpoint = [string]$Config.Remote.EndpointUrl
        $uri = $null
        if ([string]::IsNullOrWhiteSpace($endpoint) -or -not [System.Uri]::TryCreate($endpoint, [System.UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin @('http', 'https')) {
            $errors.Add("Remote.EndpointUrl phai la URL http:// hoac https:// hop le.")
        }
        if ([string]::IsNullOrWhiteSpace($Config.Remote.User)) {
            $errors.Add("Remote.User khong duoc de trong.")
        }
        $timeout = 0
        if ($null -ne $Config.Remote.TimeoutSeconds) {
            if (-not [int]::TryParse([string]$Config.Remote.TimeoutSeconds, [ref]$timeout) -or $timeout -lt 1 -or $timeout -gt 300) {
                $errors.Add("Remote.TimeoutSeconds phai tu 1 den 300.")
            }
        }
    }

    if (-not $Config.Local -or [string]::IsNullOrWhiteSpace($Config.Local.DataDir)) {
        $errors.Add("Local.DataDir khong duoc de trong.")
    }

    if (-not $Config.Collection) {
        $errors.Add("Thieu muc cau hinh 'Collection'.")
    }
    else {
        if (-not $Config.Collection.Subscriptions -or $Config.Collection.Subscriptions.Count -eq 0) {
            $errors.Add("Collection.Subscriptions phai co it nhat 1 channel.")
        }
        else {
            foreach ($sub in $Config.Collection.Subscriptions) {
                if ([string]::IsNullOrWhiteSpace($sub.Channel)) {
                    $errors.Add("Ton tai subscription co Channel rong.")
                }
            }
        }
        $interval = 0
        if (-not [int]::TryParse([string]$Config.Collection.DefaultIntervalMinutes, [ref]$interval) -or $interval -lt 1) {
            $errors.Add("Collection.DefaultIntervalMinutes phai >= 1.")
        }
    }

    if ($Config.Queue) {
        if ($Config.Queue.MaxSizeMB -lt 1) { $errors.Add("Queue.MaxSizeMB phai >= 1.") }
        if ($Config.Queue.MaxAttempts -lt 1) { $errors.Add("Queue.MaxAttempts phai >= 1.") }
        if ($Config.Queue.MaxAgeDays -lt 1) { $errors.Add("Queue.MaxAgeDays phai >= 1.") }
    }

    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = $errors.ToArray()
    }
}

function global:Get-WinLogPreflightReport {
    param(
        [string]$EndpointUrl = "http://127.0.0.1:8080",
        [string]$User = "winlog",
        [string]$ApiKey = "",
        [string[]]$Channels = @("Security", "System", "Application", "Microsoft-Windows-PowerShell/Operational"),
        [switch]$SkipNetwork
    )

    $items = [System.Collections.Generic.List[object]]::new()

    # 1. Admin check
    $isAdmin = Test-IsAdmin
    $items.Add([pscustomobject]@{
            Item        = "Quyền Administrator"
            Status      = if ($isAdmin) { "OK" } else { "FAIL" }
            Detail      = if ($isAdmin) { "Đang chạy với quyền Administrator" } else { "Đang chạy dưới quyền User thường (không đọc được kênh Security)" }
            Remediation = if ($isAdmin) { "Không cần thao tác" } else { "Nhấn nút 'Chạy quyền Admin' trên thanh công cụ" }
            FixAction   = if ($isAdmin) { "" } else { "ElevateAdmin" }
        })

    # 2. Endpoint URL check
    $uri = $null
    $urlOk = (-not [string]::IsNullOrWhiteSpace($EndpointUrl)) -and [System.Uri]::TryCreate($EndpointUrl, [System.UriKind]::Absolute, [ref]$uri) -and ($uri.Scheme -in @('http', 'https'))
    $isRemotePlainHttp = ($urlOk -and $uri.Scheme -eq 'http' -and ($uri.Host.ToLowerInvariant() -notin @('localhost', '127.0.0.1', '::1')))
    $items.Add([pscustomobject]@{
            Item        = "Logstash HTTP Endpoint"
            Status      = if (-not $urlOk) { "FAIL" } elseif ($isRemotePlainHttp) { "WARN" } else { "OK" }
            Detail      = if (-not $urlOk) { "EndpointUrl không hợp lệ: '$EndpointUrl'" } elseif ($isRemotePlainHttp) { "Đang dùng HTTP không mã hóa tới host từ xa ($($uri.Host))" } else { "Đích nhận log: $EndpointUrl (User: $User)" }
            Remediation = if (-not $urlOk) { "Cấu hình URL hợp lệ (vd: http://127.0.0.1:8080) tại mục 4" } elseif ($isRemotePlainHttp) { "Dùng HTTPS khi gửi log ra ngoài localhost" } else { "Không cần thao tác" }
            FixAction   = if (-not $urlOk) { "OpenIngestTab" } else { "" }
        })

    # 3. API Key check
    $keyOk = (-not [string]::IsNullOrWhiteSpace($ApiKey))
    $items.Add([pscustomobject]@{
            Item        = "Ingest API Key"
            Status      = if ($keyOk) { "OK" } else { "FAIL" }
            Detail      = if ($keyOk) { "Đã cấu hình API Key ($($ApiKey.Length) ký tự)" } else { "Chưa có API Key để xác thực với Logstash" }
            Remediation = if ($keyOk) { "Không cần thao tác" } else { "Chạy 'Cài đặt ELK 1-Click' hoặc bấm 'Tạo/Đồng bộ API Key' tại mục 4" }
            FixAction   = if ($keyOk) { "" } else { "OpenIngestTab" }
        })

    # 4. Channels check
    foreach ($ch in $Channels) {
        if ([string]::IsNullOrWhiteSpace($ch)) { continue }
        $chStatus = "FAIL"
        $chDetail = ""
        $chRemedy = "Kiểm tra lại tên kênh hoặc quyền Administrator"
        try {
            $logInfo = Get-WinEvent -ListLog $ch -ErrorAction Stop
            if ($logInfo.IsEnabled) {
                $chStatus = "OK"
                $chDetail = "Kênh đang bật và có thể đọc"
                $chRemedy = "Không cần thao tác"
            }
            else {
                $chStatus = "WARN"
                $chDetail = "Kênh đang bị tắt (Disabled)"
                $chRemedy = "Bật kênh trong Event Viewer hoặc tạm tắt kênh này trong danh sách"
            }
        }
        catch {
            $chStatus = "FAIL"
            $chDetail = $_.Exception.Message
            if ($ch -eq "Security" -and -not $isAdmin) {
                $chRemedy = "Cần chạy ứng dụng với quyền Administrator để đọc kênh Security"
            }
        }
        $items.Add([pscustomobject]@{
                Item        = "Kênh [$ch]"
                Status      = $chStatus
                Detail      = $chDetail
                Remediation = $chRemedy
                FixAction   = if ($ch -eq "Security" -and -not $isAdmin) { "ElevateAdmin" } else { "" }
            })
    }

    # 5. Network connectivity check
    if (-not $SkipNetwork -and $urlOk) {
        $tcpOk = if (Get-Command Test-IngestConnectivity -ErrorAction SilentlyContinue) {
            Test-IngestConnectivity -EndpointUrl $EndpointUrl -TimeoutMs 2500
        }
        else {
            Test-NetConnection -ComputerName $uri.Host -Port $uri.Port -InformationLevel Quiet -WarningAction SilentlyContinue
        }
        $items.Add([pscustomobject]@{
                Item        = "Kết nối Logstash ($($uri.Host):$($uri.Port))"
                Status      = if ($tcpOk) { "OK" } else { "FAIL" }
                Detail      = if ($tcpOk) { "Kết nối TCP tới $($uri.Host):$($uri.Port) thành công" } else { "Không kết nối được tới $($uri.Host):$($uri.Port)" }
                Remediation = if ($tcpOk) { "Không cần thao tác" } else { "Chạy 'Cài đặt ELK 1-Click' (setup-elk.ps1) hoặc kiểm tra Docker ở mục 4" }
                FixAction   = if ($tcpOk) { "" } else { "OpenIngestTab" }
            })
    }

    $passCount = @($items | Where-Object { $_.Status -eq "OK" }).Count
    $warnCount = @($items | Where-Object { $_.Status -eq "WARN" }).Count
    $failCount = @($items | Where-Object { $_.Status -eq "FAIL" }).Count

    return [pscustomobject]@{
        Passed    = ($failCount -eq 0)
        PassCount = $passCount
        WarnCount = $warnCount
        FailCount = $failCount
        Items     = $items.ToArray()
    }
}

function global:Test-WinLogCollectorPrerequisite {
    param(
        [string]$EndpointUrl = "http://127.0.0.1:8080",
        [string]$User = "winlog",
        [string]$ApiKey = "",
        [string[]]$Channels = @("Security", "System", "Application", "Microsoft-Windows-PowerShell/Operational")
    )

    AddLog "--- Bat dau Preflight Check ---" "INFO"
    $report = Get-WinLogPreflightReport -EndpointUrl $EndpointUrl -User $User -ApiKey $ApiKey -Channels $Channels

    foreach ($row in $report.Items) {
        $lvl = switch ($row.Status) {
            "OK"   { "SUCCESS" }
            "WARN" { "WARNING" }
            default { "ERROR" }
        }
        AddLog "[$($row.Status)] $($row.Item): $($row.Detail)" $lvl
    }

    $logLevel = if ($report.Passed) { "SUCCESS" } else { "ERROR" }
    $resText = if ($report.Passed) { "DAT" } else { "KHONG DAT" }
    AddLog "--- Ket thuc Preflight Check (Ket qua: $resText) ---" $logLevel
    return $report.Passed
}

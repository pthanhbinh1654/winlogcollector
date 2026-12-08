# =====================================================
# MainWindow.ps1 - Modern Guided WinForms Console (v0.4.0)
# - Full cohesive Dark Theme (Sidebar nav, custom dark grids, zero [□] glyphs)
# - Non-blocking background Runspace worker with live log streaming
# - Smart Readiness Assistant, Event Preview/Export, EventID Picker,
#   1-Click SSH Keygen/Keyscan/Docker Inject, Archive Inspector,
#   Task Scheduler integration, System Tray support & Auto-Fix Preflight
# =====================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param()

function Show-MainWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Context
    )

    $Config = $Context.Config
    if (-not $Config.Ui) {
        $Config.Ui = @{ KibanaUrl = 'http://localhost:5601'; MinimizeToTray = $true }
    }

    # ---- Theme Palette (GitHub Dark / Modern Slate) ----
    $clrBgApp       = [System.Drawing.Color]::FromArgb(18, 21, 28)
    $clrBgSidebar   = [System.Drawing.Color]::FromArgb(23, 27, 36)
    $clrBgHeader    = [System.Drawing.Color]::FromArgb(25, 30, 40)
    $clrBgCard      = [System.Drawing.Color]::FromArgb(28, 33, 44)
    $clrBgCardAlt   = [System.Drawing.Color]::FromArgb(34, 40, 54)
    $clrBgInput     = [System.Drawing.Color]::FromArgb(20, 24, 33)
    $clrBgConsole   = [System.Drawing.Color]::FromArgb(13, 16, 22)
    $clrBorder      = [System.Drawing.Color]::FromArgb(48, 56, 74)
    $clrTextPrimary = [System.Drawing.Color]::FromArgb(230, 237, 243)
    $clrTextMuted   = [System.Drawing.Color]::FromArgb(145, 156, 172)
    $clrBlue        = [System.Drawing.Color]::FromArgb(47, 129, 247)
    $clrBlueDark    = [System.Drawing.Color]::FromArgb(31, 95, 188)
    $clrGreen       = [System.Drawing.Color]::FromArgb(38, 148, 72)
    $clrAmber       = [System.Drawing.Color]::FromArgb(210, 153, 34)
    $clrRed         = [System.Drawing.Color]::FromArgb(208, 62, 58)
    $clrSlateBtn    = [System.Drawing.Color]::FromArgb(48, 56, 72)
    $clrCyan        = [System.Drawing.Color]::FromArgb(56, 189, 248)
    $clrLime        = [System.Drawing.Color]::FromArgb(74, 222, 128)

    # ---- Shared Fonts ----
    $fontBase      = New-Object System.Drawing.Font("Segoe UI", 9.25)
    $fontSub       = New-Object System.Drawing.Font("Segoe UI", 8.75)
    $fontBold      = New-Object System.Drawing.Font("Segoe UI", 9.25, [System.Drawing.FontStyle]::Bold)
    $fontNav       = New-Object System.Drawing.Font("Segoe UI", 9.75, [System.Drawing.FontStyle]::Bold)
    $fontTitle     = New-Object System.Drawing.Font("Segoe UI", 13.5, [System.Drawing.FontStyle]::Bold)
    $fontSection   = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
    $fontKpiVal    = New-Object System.Drawing.Font("Segoe UI", 15.5, [System.Drawing.FontStyle]::Bold)
    $fontCountdown = New-Object System.Drawing.Font("Segoe UI", 11.5, [System.Drawing.FontStyle]::Bold)
    $fontConsole   = New-Object System.Drawing.Font("Consolas", 9.25)

    # ---- UI State ----
    $script:LogEntries = [System.Collections.Generic.List[object]]::new()
    $script:LogFilterMode = "ALL"
    $script:LogBox = $null
    $script:PreviewCache = @()
    $script:QueueViewMode = "Queue"   # "Queue" or "Quarantine"
    $script:IsBusy = $false
    $script:NextAutoRunUtc = $null
    $script:ForceExit = $false

    # ---- Thread-safe Background Job Infrastructure ----
    $script:BgLogQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    $script:ActiveJob = $null

    function Format-ConsoleEntry {
        param([string]$TimeStr, [string]$Level, [string]$Message)
        if (-not $script:LogBox -or $script:LogBox.IsDisposed) { return }
        if ($script:LogFilterMode -eq "WARN_ERR" -and $Level -notin @("WARNING", "ERROR")) { return }

        $color = switch ($Level) {
            "ERROR"   { [System.Drawing.Color]::FromArgb(248, 113, 113) }
            "WARNING" { [System.Drawing.Color]::FromArgb(251, 191, 36) }
            "SUCCESS" { [System.Drawing.Color]::FromArgb(74, 222, 128) }
            default   { [System.Drawing.Color]::FromArgb(203, 213, 225) }
        }
        $line = "[$TimeStr] [$Level] $Message`r`n"
        $script:LogBox.SelectionStart = $script:LogBox.TextLength
        $script:LogBox.SelectionLength = 0
        $script:LogBox.SelectionColor = $color
        $script:LogBox.AppendText($line)
        $script:LogBox.ScrollToCaret()
    }

    function Sync-ConsoleFilter {
        if (-not $script:LogBox -or $script:LogBox.IsDisposed) { return }
        $script:LogBox.Clear()
        foreach ($item in $script:LogEntries) {
            Format-ConsoleEntry -TimeStr $item.Time -Level $item.Level -Message $item.Message
        }
    }

    Initialize-Logger -DataDir $Context.DataDir -Sink {
        param($Message, $Type)
        $tStr = Get-Date -Format 'HH:mm:ss'
        $entryObj = [pscustomobject]@{ Time = $tStr; Level = $Type; Message = $Message }
        $uiAction = [Action]{
            if ($script:LogEntries.Count -ge 600) { $script:LogEntries.RemoveAt(0) }
            $script:LogEntries.Add($entryObj)
            Format-ConsoleEntry -TimeStr $entryObj.Time -Level $entryObj.Level -Message $entryObj.Message
        }
        if ($script:LogBox -and -not $script:LogBox.IsDisposed -and $script:LogBox.InvokeRequired) {
            $script:LogBox.BeginInvoke($uiAction) | Out-Null
        }
        else {
            $uiAction.Invoke()
        }
    }

    # ---- Helper: Save Config ----
    function Save-GuiConfiguration {
        $cfgPath = if ($Context.ConfigPath) { $Context.ConfigPath } else { Join-Path $PSScriptRoot "..\..\config.json" }
        try {
            Save-WinLogConfig -Config $Config -Path $cfgPath | Out-Null
            AddLog "Đã lưu cấu hình vào: $cfgPath" "SUCCESS"
            return $true
        }
        catch {
            AddLog "Không thể lưu cấu hình ($cfgPath): $($_.Exception.Message)" "ERROR"
            return $false
        }
    }

    # ---- UI Component Builders ----
    function New-FlatButton {
        param(
            [string]$Text,
            [System.Drawing.Color]$BackColor = $clrSlateBtn,
            [int]$Width = 150,
            [int]$Height = 34
        )
        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = $Text
        $btn.UseMnemonic = $false
        $btn.Font = $fontBold
        $btn.Size = New-Object System.Drawing.Size($Width, $Height)
        $btn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btn.FlatAppearance.BorderSize = 1
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(
            [math]::Min(255, $BackColor.R + 25),
            [math]::Min(255, $BackColor.G + 25),
            [math]::Min(255, $BackColor.B + 25)
        )
        $btn.BackColor = $BackColor
        $btn.ForeColor = [System.Drawing.Color]::White
        $btn.Cursor = [System.Windows.Forms.Cursors]::Hand
        $btn.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
        return $btn
    }

    function New-CardPanel {
        param(
            [string]$Title = "",
            [System.Windows.Forms.DockStyle]$Dock = [System.Windows.Forms.DockStyle]::Fill,
            [int]$Height = 120
        )
        $outer = New-Object System.Windows.Forms.Panel
        $outer.Dock = $Dock
        if ($Dock -ne [System.Windows.Forms.DockStyle]::Fill) { $outer.Height = $Height }
        $outer.BackColor = $clrBorder
        $outer.Padding = New-Object System.Windows.Forms.Padding(1)

        $inner = New-Object System.Windows.Forms.Panel
        $inner.Dock = [System.Windows.Forms.DockStyle]::Fill
        $inner.BackColor = $clrBgCard
        $inner.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 10)
        $outer.Controls.Add($inner)

        $body = New-Object System.Windows.Forms.Panel
        $body.Dock = [System.Windows.Forms.DockStyle]::Fill
        $body.BackColor = $clrBgCard
        $inner.Controls.Add($body)

        $hdrLabel = $null
        $hdrPanel = $null
        if (-not [string]::IsNullOrWhiteSpace($Title)) {
            $hdrPanel = New-Object System.Windows.Forms.Panel
            $hdrPanel.Dock = [System.Windows.Forms.DockStyle]::Top
            $hdrPanel.Height = 28
            $hdrPanel.BackColor = $clrBgCard
            $inner.Controls.Add($hdrPanel)

            $hdrLabel = New-Object System.Windows.Forms.Label
            $hdrLabel.Text = $Title
            $hdrLabel.UseMnemonic = $false
            $hdrLabel.Font = $fontSection
            $hdrLabel.ForeColor = $clrTextPrimary
            $hdrLabel.Location = New-Object System.Drawing.Point(0, 3)
            $hdrLabel.AutoSize = $true
            $hdrPanel.Controls.Add($hdrLabel)
        }

        return @{
            Outer  = $outer
            Inner  = $inner
            Header = $hdrPanel
            Title  = $hdrLabel
            Body   = $body
        }
    }

    function New-DarkGrid {
        param([bool]$ReadOnly = $true)
        $grid = New-Object System.Windows.Forms.DataGridView
        $grid.Dock = [System.Windows.Forms.DockStyle]::Fill
        $grid.BackgroundColor = $clrBgInput
        $grid.BorderStyle = [System.Windows.Forms.BorderStyle]::None
        $grid.GridColor = $clrBorder
        $grid.EnableHeadersVisualStyles = $false
        $grid.RowHeadersVisible = $false
        $grid.AllowUserToAddRows = $false
        $grid.AllowUserToDeleteRows = $false
        $grid.AllowUserToResizeRows = $false
        $grid.AutoSizeColumnsMode = [System.Windows.Forms.DataGridViewAutoSizeColumnsMode]::Fill
        $grid.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
        $grid.MultiSelect = $false
        $grid.ReadOnly = $ReadOnly
        $grid.ColumnHeadersHeight = 32
        $grid.ColumnHeadersHeightSizeMode = [System.Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
        $grid.RowTemplate.Height = 28

        $hdrStyle = New-Object System.Windows.Forms.DataGridViewCellStyle
        $hdrStyle.BackColor = $clrBgCardAlt
        $hdrStyle.ForeColor = $clrTextPrimary
        $hdrStyle.SelectionBackColor = $clrBgCardAlt
        $hdrStyle.SelectionForeColor = $clrTextPrimary
        $hdrStyle.Font = $fontBold
        $hdrStyle.Padding = New-Object System.Windows.Forms.Padding(6, 0, 6, 0)
        $grid.ColumnHeadersDefaultCellStyle = $hdrStyle

        $cellStyle = New-Object System.Windows.Forms.DataGridViewCellStyle
        $cellStyle.BackColor = $clrBgInput
        $cellStyle.ForeColor = $clrTextPrimary
        $cellStyle.SelectionBackColor = $clrBlueDark
        $cellStyle.SelectionForeColor = [System.Drawing.Color]::White
        $cellStyle.Font = $fontBase
        $cellStyle.Padding = New-Object System.Windows.Forms.Padding(6, 0, 6, 0)
        $grid.DefaultCellStyle = $cellStyle

        $altStyle = New-Object System.Windows.Forms.DataGridViewCellStyle
        $altStyle.BackColor = [System.Drawing.Color]::FromArgb(24, 29, 40)
        $altStyle.ForeColor = $clrTextPrimary
        $altStyle.SelectionBackColor = $clrBlueDark
        $altStyle.SelectionForeColor = [System.Drawing.Color]::White
        $grid.AlternatingRowsDefaultCellStyle = $altStyle

        return $grid
    }

    function New-DarkTextBox {
        param([string]$Text = "", [int]$Width = 220)
        $tb = New-Object System.Windows.Forms.TextBox
        $tb.Text = $Text
        $tb.Width = $Width
        $tb.BackColor = $clrBgInput
        $tb.ForeColor = $clrTextPrimary
        $tb.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $tb.Font = $fontBase
        return $tb
    }

    function New-Spacer {
        param([int]$Height = 8)
        $p = New-Object System.Windows.Forms.Panel
        $p.Dock = [System.Windows.Forms.DockStyle]::Top
        $p.Height = $Height
        $p.BackColor = [System.Drawing.Color]::Transparent
        return $p
    }

    # ---- Main Form ----
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "WinLogCollector v$(Get-WinLogVersion) — Bảng điều khiển Thu thập & Đồng bộ Log"
    $form.Size = New-Object System.Drawing.Size(1260, 830)
    $form.MinimumSize = New-Object System.Drawing.Size(1140, 740)
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = $clrBgApp
    $form.ForeColor = $clrTextPrimary
    $form.Font = $fontBase
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $form.Icon = [System.Drawing.SystemIcons]::Shield

    # Enable DoubleBuffered via reflection to eliminate flicker
    $propDb = $form.GetType().GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic)
    if ($propDb) { $propDb.SetValue($form, $true, $null) }

    # ---- Root Dock Layout (Order: Fill first -> Left -> Bottom -> Top) ----
    $pnlMainContent = New-Object System.Windows.Forms.Panel
    $pnlMainContent.Dock = [System.Windows.Forms.DockStyle]::Fill
    $pnlMainContent.BackColor = $clrBgApp
    $pnlMainContent.Padding = New-Object System.Windows.Forms.Padding(14, 12, 14, 10)
    $form.Controls.Add($pnlMainContent)

    $pnlSidebar = New-Object System.Windows.Forms.Panel
    $pnlSidebar.Dock = [System.Windows.Forms.DockStyle]::Left
    $pnlSidebar.Width = 220
    $pnlSidebar.BackColor = $clrBgSidebar
    $form.Controls.Add($pnlSidebar)

    $pnlConsole = New-Object System.Windows.Forms.Panel
    $pnlConsole.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $pnlConsole.Height = 168
    $pnlConsole.BackColor = $clrBgConsole
    $form.Controls.Add($pnlConsole)

    $pnlHeader = New-Object System.Windows.Forms.Panel
    $pnlHeader.Dock = [System.Windows.Forms.DockStyle]::Top
    $pnlHeader.Height = 58
    $pnlHeader.BackColor = $clrBgHeader
    $form.Controls.Add($pnlHeader)

    # ---- Header Bar ----
    $pnlHeaderLine = New-Object System.Windows.Forms.Panel
    $pnlHeaderLine.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $pnlHeaderLine.Height = 1
    $pnlHeaderLine.BackColor = $clrBorder
    $pnlHeader.Controls.Add($pnlHeaderLine)

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "WINLOGCOLLECTOR"
    $lblTitle.Font = $fontTitle
    $lblTitle.ForeColor = $clrBlue
    $lblTitle.Location = New-Object System.Drawing.Point(16, 7)
    $lblTitle.AutoSize = $true
    $pnlHeader.Controls.Add($lblTitle)

    $isAdminNow = Test-IsAdmin
    $roleText = if ($isAdminNow) { "Administrator (Đầy đủ quyền)" } else { "User thường (Hạn chế kênh Security)" }
    $lblSubtitle = New-Object System.Windows.Forms.Label
    $lblSubtitle.Text = "Máy: $env:COMPUTERNAME   |   Phiên bản: $(Get-WinLogVersion)   |   Quyền: $roleText"
    $lblSubtitle.Font = $fontSub
    $lblSubtitle.ForeColor = $clrTextMuted
    $lblSubtitle.Location = New-Object System.Drawing.Point(18, 33)
    $lblSubtitle.AutoSize = $true
    $pnlHeader.Controls.Add($lblSubtitle)

    $pnlHeaderRight = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlHeaderRight.Dock = [System.Windows.Forms.DockStyle]::Right
    $pnlHeaderRight.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $pnlHeaderRight.WrapContents = $false
    $pnlHeaderRight.AutoSize = $true
    $pnlHeaderRight.Padding = New-Object System.Windows.Forms.Padding(8, 12, 12, 0)
    $pnlHeader.Controls.Add($pnlHeaderRight)

    $lblAgentBadge = New-Object System.Windows.Forms.Label
    $lblAgentBadge.Text = "● SẴN SÀNG"
    $lblAgentBadge.UseMnemonic = $false
    $lblAgentBadge.Font = $fontBold
    $lblAgentBadge.ForeColor = $clrLime
    $lblAgentBadge.AutoSize = $true
    $lblAgentBadge.Margin = New-Object System.Windows.Forms.Padding(10, 7, 6, 0)
    $pnlHeaderRight.Controls.Add($lblAgentBadge)

    $btnHdrOpenData = New-FlatButton -Text "Thư mục Data" -BackColor $clrSlateBtn -Width 118 -Height 32
    $pnlHeaderRight.Controls.Add($btnHdrOpenData)

    $btnHdrKibana = New-FlatButton -Text "Mở Kibana Web" -BackColor $clrSlateBtn -Width 126 -Height 32
    $pnlHeaderRight.Controls.Add($btnHdrKibana)

    $btnHdrElevate = New-FlatButton -Text "! Chạy quyền Admin" -BackColor $clrAmber -Width 150 -Height 32
    $btnHdrElevate.Visible = (-not $isAdminNow)
    $pnlHeaderRight.Controls.Add($btnHdrElevate)

    # ---- Bottom Process Log Panel ----
    $script:LogBox = New-Object System.Windows.Forms.RichTextBox
    $script:LogBox.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:LogBox.Font = $fontConsole
    $script:LogBox.BackColor = $clrBgConsole
    $script:LogBox.ForeColor = $clrTextPrimary
    $script:LogBox.ReadOnly = $true
    $script:LogBox.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $pnlConsole.Controls.Add($script:LogBox)

    $pnlConsoleBar = New-Object System.Windows.Forms.Panel
    $pnlConsoleBar.Dock = [System.Windows.Forms.DockStyle]::Top
    $pnlConsoleBar.Height = 32
    $pnlConsoleBar.BackColor = $clrBgHeader
    $pnlConsole.Controls.Add($pnlConsoleBar)

    $lblConsoleTitle = New-Object System.Windows.Forms.Label
    $lblConsoleTitle.Text = "NHẬT KÝ HOẠT ĐỘNG TRỰC TIẾP"
    $lblConsoleTitle.Font = $fontBold
    $lblConsoleTitle.ForeColor = $clrTextMuted
    $lblConsoleTitle.Location = New-Object System.Drawing.Point(14, 7)
    $lblConsoleTitle.AutoSize = $true
    $pnlConsoleBar.Controls.Add($lblConsoleTitle)

    $pnlConsoleTools = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlConsoleTools.Dock = [System.Windows.Forms.DockStyle]::Right
    $pnlConsoleTools.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $pnlConsoleTools.WrapContents = $false
    $pnlConsoleTools.AutoSize = $true
    $pnlConsoleTools.Padding = New-Object System.Windows.Forms.Padding(0, 3, 8, 0)
    $pnlConsoleBar.Controls.Add($pnlConsoleTools)

    $btnLogClear = New-FlatButton -Text "Xóa màn hình" -BackColor $clrSlateBtn -Width 105 -Height 25
    $btnLogCopy = New-FlatButton -Text "Sao chép Log" -BackColor $clrSlateBtn -Width 105 -Height 25
    $btnLogOpenFile = New-FlatButton -Text "Mở file Log" -BackColor $clrSlateBtn -Width 98 -Height 25
    $btnLogFilter = New-FlatButton -Text "Lọc: Tất cả" -BackColor $clrSlateBtn -Width 145 -Height 25
    $pnlConsoleTools.Controls.Add($btnLogClear)
    $pnlConsoleTools.Controls.Add($btnLogCopy)
    $pnlConsoleTools.Controls.Add($btnLogOpenFile)
    $pnlConsoleTools.Controls.Add($btnLogFilter)

    # ---- Left Sidebar Navigation ----
    $pnlSideBorder = New-Object System.Windows.Forms.Panel
    $pnlSideBorder.Dock = [System.Windows.Forms.DockStyle]::Right
    $pnlSideBorder.Width = 1
    $pnlSideBorder.BackColor = $clrBorder
    $pnlSidebar.Controls.Add($pnlSideBorder)

    $lblNavSection = New-Object System.Windows.Forms.Label
    $lblNavSection.Text = "ĐIỀU HƯỚNG CHỨC NĂNG"
    $lblNavSection.Font = $fontSub
    $lblNavSection.ForeColor = $clrTextMuted
    $lblNavSection.Location = New-Object System.Drawing.Point(16, 14)
    $lblNavSection.AutoSize = $true
    $pnlSidebar.Controls.Add($lblNavSection)

    $navDefs = @(
        @{ Index = 0; Title = "1. Tổng quan & Lịch sử" }
        @{ Index = 1; Title = "2. Thu thập & Xem trước" }
        @{ Index = 2; Title = "3. Tự động & Chạy ngầm" }
        @{ Index = 3; Title = "4. Kết nối ELK & API Key" }
        @{ Index = 4; Title = "5. Hàng chờ & Cách ly" }
        @{ Index = 5; Title = "6. Kiểm tra & Khắc phục" }
    )

    $navButtons = [System.Collections.Generic.List[object]]::new()
    $pages = [System.Collections.Generic.List[System.Windows.Forms.Panel]]::new()

    for ($i = 0; $i -lt $navDefs.Count; $i++) {
        $page = New-Object System.Windows.Forms.Panel
        $page.Dock = [System.Windows.Forms.DockStyle]::Fill
        $page.BackColor = $clrBgApp
        $page.Visible = ($i -eq 0)
        $pnlMainContent.Controls.Add($page)
        $pages.Add($page)

        $navRow = New-Object System.Windows.Forms.Panel
        $navRow.Size = New-Object System.Drawing.Size(219, 42)
        $navRow.Location = New-Object System.Drawing.Point(0, (40 + $i * 46))
        $navRow.BackColor = $clrBgSidebar
        $pnlSidebar.Controls.Add($navRow)

        $accentStrip = New-Object System.Windows.Forms.Panel
        $accentStrip.Dock = [System.Windows.Forms.DockStyle]::Left
        $accentStrip.Width = 4
        $accentStrip.BackColor = if ($i -eq 0) { $clrBlue } else { $clrBgSidebar }
        $navRow.Controls.Add($accentStrip)

        $btnNav = New-Object System.Windows.Forms.Button
        $btnNav.Dock = [System.Windows.Forms.DockStyle]::Fill
        $btnNav.Text = "  " + $navDefs[$i].Title
        $btnNav.UseMnemonic = $false
        $btnNav.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $btnNav.Font = $fontNav
        $btnNav.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btnNav.FlatAppearance.BorderSize = 0
        $btnNav.BackColor = if ($i -eq 0) { $clrBgCardAlt } else { $clrBgSidebar }
        $btnNav.ForeColor = if ($i -eq 0) { [System.Drawing.Color]::White } else { $clrTextMuted }
        $btnNav.Cursor = [System.Windows.Forms.Cursors]::Hand
        $btnNav.Tag = $i
        $navRow.Controls.Add($btnNav)
        $btnNav.BringToFront()

        $navButtons.Add(@{ Button = $btnNav; Strip = $accentStrip })
    }

    # Sidebar quick tip box at bottom
    $pnlSideHelp = New-Object System.Windows.Forms.Panel
    $pnlSideHelp.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $pnlSideHelp.Height = 115
    $pnlSideHelp.Padding = New-Object System.Windows.Forms.Padding(14, 10, 14, 10)
    $pnlSideHelp.BackColor = [System.Drawing.Color]::FromArgb(20, 24, 33)
    $pnlSidebar.Controls.Add($pnlSideHelp)

    $lblSideTip = New-Object System.Windows.Forms.Label
    $lblSideTip.Dock = [System.Windows.Forms.DockStyle]::Fill
    $lblSideTip.UseMnemonic = $false
    $lblSideTip.Font = $fontSub
    $lblSideTip.ForeColor = $clrTextMuted
    $lblSideTip.Text = "Mẹo nhanh:`r`n• Chưa cài ELK? Dùng mục 2 để Xem trước & Xuất CSV/JSONL trực tiếp.`r`n• Muốn chạy ngầm khi tắt cửa sổ? Đăng ký Task ở mục 3."
    $pnlSideHelp.Controls.Add($lblSideTip)

    function Select-NavPage {
        param([int]$PageIndex)
        for ($k = 0; $k -lt $pages.Count; $k++) {
            $isSel = ($k -eq $PageIndex)
            $pages[$k].Visible = $isSel
            $navButtons[$k].Button.BackColor = if ($isSel) { $clrBgCardAlt } else { $clrBgSidebar }
            $navButtons[$k].Button.ForeColor = if ($isSel) { [System.Drawing.Color]::White } else { $clrTextMuted }
            $navButtons[$k].Strip.BackColor = if ($isSel) { $clrBlue } else { $clrBgSidebar }
        }
    }

    foreach ($nb in $navButtons) {
        $nb.Button.Add_Click({
                param($btnSrc, $evArgs)
                [void]$evArgs
                $idx = [int]$btnSrc.Tag
                Select-NavPage -PageIndex $idx
                if ($idx -eq 0) { Sync-DashboardView }
                elseif ($idx -eq 1) { Sync-SubscriptionsGrid }
                elseif ($idx -eq 2) { Sync-TaskSchedulerCard }
                elseif ($idx -eq 4) { Sync-ArchiveGrid }
                elseif ($idx -eq 5) { Invoke-PreflightUiCheck -SkipNetwork:$false }
            })
    }

    # =====================================================
    # PAGE 0: TỔNG QUAN & LỊCH SỬ CHẠY
    # =====================================================
    $p0 = $pages[0]

    # Fill control FIRST: History Card
    $cardHistory = New-CardPanel -Title "LỊCH SỬ CÁC LẦN THU THẬP GẦN ĐÂY" -Dock Fill
    $p0.Controls.Add($cardHistory.Outer)

    $btnRefreshHistory = New-FlatButton -Text "↻ Làm mới" -BackColor $clrSlateBtn -Width 100 -Height 25
    $btnRefreshHistory.Dock = [System.Windows.Forms.DockStyle]::Right
    $cardHistory.Header.Controls.Add($btnRefreshHistory)

    $gridHistory = New-DarkGrid -ReadOnly $true
    $gridHistory.Columns.Add("TimeLocal", "Thời gian") | Out-Null
    $gridHistory.Columns.Add("Source", "Nguồn chạy") | Out-Null
    $gridHistory.Columns.Add("Mode", "Chế độ") | Out-Null
    $gridHistory.Columns.Add("Collected", "Sự kiện thu") | Out-Null
    $gridHistory.Columns.Add("Uploaded", "Đã gửi ELK") | Out-Null
    $gridHistory.Columns.Add("Queued", "Vào hàng chờ") | Out-Null
    $gridHistory.Columns.Add("Duration", "Thời lượng") | Out-Null
    $gridHistory.Columns.Add("ResultText", "Trạng thái kết thúc") | Out-Null
    $gridHistory.Columns["TimeLocal"].FillWeight = 135
    $gridHistory.Columns["Source"].FillWeight = 85
    $gridHistory.Columns["Mode"].FillWeight = 85
    $gridHistory.Columns["Collected"].FillWeight = 90
    $gridHistory.Columns["Uploaded"].FillWeight = 90
    $gridHistory.Columns["Queued"].FillWeight = 98
    $gridHistory.Columns["Duration"].FillWeight = 88
    $gridHistory.Columns["ResultText"].FillWeight = 185
    $cardHistory.Body.Controls.Add($gridHistory)

    # Top controls added in reverse top-down order so Dock=Top stacks cleanly!
    # Order of visual appearance from top:
    #   1. Readiness Banner
    #   2. Spacer
    #   3. KPI Row
    #   4. Spacer
    #   5. Quick Actions Bar
    #   6. Spacer
    #   7. History Card (Fill - already at index 0)
    # So we add 6, then 5, then 4, then 3, then 2, then 1!

    $p0.Controls.Add((New-Spacer -Height 10))

    $pnlDashActions = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlDashActions.Dock = [System.Windows.Forms.DockStyle]::Top
    $pnlDashActions.Height = 40
    $pnlDashActions.BackColor = [System.Drawing.Color]::Transparent
    $pnlDashActions.WrapContents = $false
    $p0.Controls.Add($pnlDashActions)

    $btnDashRunOnce   = New-FlatButton -Text "▸ Thu thập & Gửi ngay" -BackColor $clrBlue -Width 190 -Height 36
    $btnDashStartAuto = New-FlatButton -Text "▸ Bật Hẹn giờ Tự động" -BackColor $clrGreen -Width 190 -Height 36
    $btnDashStopAuto  = New-FlatButton -Text "■ Dừng Tự động" -BackColor $clrRed -Width 150 -Height 36
    $btnDashStopAuto.Enabled = $false
    $btnDashGoPreview = New-FlatButton -Text "Xem trước & Xuất Log cục bộ" -BackColor $clrSlateBtn -Width 215 -Height 36
    $btnDashPreflight = New-FlatButton -Text "↻ Kiểm tra Hệ thống" -BackColor $clrSlateBtn -Width 170 -Height 36
    $pnlDashActions.Controls.AddRange(@($btnDashRunOnce, $btnDashStartAuto, $btnDashStopAuto, $btnDashGoPreview, $btnDashPreflight))

    $p0.Controls.Add((New-Spacer -Height 10))

    $tblKpi = New-Object System.Windows.Forms.TableLayoutPanel
    $tblKpi.Dock = [System.Windows.Forms.DockStyle]::Top
    $tblKpi.Height = 96
    $tblKpi.ColumnCount = 4
    $tblKpi.RowCount = 1
    $tblKpi.Margin = New-Object System.Windows.Forms.Padding(0)
    for ($c = 0; $c -lt 4; $c++) {
        $tblKpi.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 25))) | Out-Null
    }
    $p0.Controls.Add($tblKpi)

    function New-KpiCard {
        param([string]$Label, [string]$Value, [string]$Sub, [System.Drawing.Color]$Accent, [int]$RightMargin = 8)
        $wrap = New-Object System.Windows.Forms.Panel
        $wrap.Dock = [System.Windows.Forms.DockStyle]::Fill
        $wrap.Margin = New-Object System.Windows.Forms.Padding(0, 0, $RightMargin, 0)
        $wrap.BackColor = $clrBorder
        $wrap.Padding = New-Object System.Windows.Forms.Padding(1)

        $box = New-Object System.Windows.Forms.Panel
        $box.Dock = [System.Windows.Forms.DockStyle]::Fill
        $box.BackColor = $clrBgCard
        $wrap.Controls.Add($box)

        $topStripe = New-Object System.Windows.Forms.Panel
        $topStripe.Dock = [System.Windows.Forms.DockStyle]::Top
        $topStripe.Height = 3
        $topStripe.BackColor = $Accent
        $box.Controls.Add($topStripe)

        $lTitle = New-Object System.Windows.Forms.Label
        $lTitle.Text = $Label
        $lTitle.UseMnemonic = $false
        $lTitle.Font = $fontSub
        $lTitle.ForeColor = $clrTextMuted
        $lTitle.Location = New-Object System.Drawing.Point(12, 10)
        $lTitle.AutoSize = $true
        $box.Controls.Add($lTitle)

        $lVal = New-Object System.Windows.Forms.Label
        $lVal.Text = $Value
        $lVal.UseMnemonic = $false
        $lVal.Font = $fontKpiVal
        $lVal.ForeColor = $Accent
        $lVal.Location = New-Object System.Drawing.Point(11, 31)
        $lVal.AutoSize = $true
        $box.Controls.Add($lVal)

        $lSub = New-Object System.Windows.Forms.Label
        $lSub.Text = $Sub
        $lSub.UseMnemonic = $false
        $lSub.Font = $fontSub
        $lSub.ForeColor = $clrTextMuted
        $lSub.Location = New-Object System.Drawing.Point(12, 67)
        $lSub.AutoSize = $true
        $box.Controls.Add($lSub)

        return @{ Root = $wrap; Val = $lVal; Sub = $lSub; Stripe = $topStripe }
    }

    $kpi1 = New-KpiCard -Label "SỰ KIỆN ĐÃ THU THẬP" -Value "0" -Sub "Chưa chạy trong phiên này" -Accent $clrBlue -RightMargin 8
    $kpi2 = New-KpiCard -Label "HÀNG CHỜ & CÁCH LY" -Value "0 File" -Sub "Dung lượng: 0 MB / $($Config.Queue.MaxSizeMB) MB" -Accent $clrAmber -RightMargin 8
    $kpi3 = New-KpiCard -Label "LOGSTASH INGEST" -Value "CHƯA THỬ" -Sub "$($Config.Remote.EndpointUrl)" -Accent $clrCyan -RightMargin 8
    $kpi4 = New-KpiCard -Label "TỰ ĐỘNG HÓA" -Value "ĐANG TẮT" -Sub "Task ngầm: Đang kiểm tra..." -Accent $clrLime -RightMargin 0
    $tblKpi.Controls.Add($kpi1.Root, 0, 0)
    $tblKpi.Controls.Add($kpi2.Root, 1, 0)
    $tblKpi.Controls.Add($kpi3.Root, 2, 0)
    $tblKpi.Controls.Add($kpi4.Root, 3, 0)

    $p0.Controls.Add((New-Spacer -Height 10))

    # Smart Readiness Assistant Banner
    $pnlReadyOuter = New-Object System.Windows.Forms.Panel
    $pnlReadyOuter.Dock = [System.Windows.Forms.DockStyle]::Top
    $pnlReadyOuter.Height = 72
    $pnlReadyOuter.BackColor = $clrBorder
    $pnlReadyOuter.Padding = New-Object System.Windows.Forms.Padding(1)
    $p0.Controls.Add($pnlReadyOuter)

    $pnlReadyInner = New-Object System.Windows.Forms.Panel
    $pnlReadyInner.Dock = [System.Windows.Forms.DockStyle]::Fill
    $pnlReadyInner.BackColor = $clrBgCardAlt
    $pnlReadyOuter.Controls.Add($pnlReadyInner)

    $pnlReadyTextWrap = New-Object System.Windows.Forms.Panel
    $pnlReadyTextWrap.Dock = [System.Windows.Forms.DockStyle]::Fill
    $pnlReadyTextWrap.Padding = New-Object System.Windows.Forms.Padding(12, 7, 8, 4)
    $pnlReadyInner.Controls.Add($pnlReadyTextWrap)

    $lblReadyDetail = New-Object System.Windows.Forms.Label
    $lblReadyDetail.Text = "Đang kiểm tra trạng thái cấu hình..."
    $lblReadyDetail.UseMnemonic = $false
    $lblReadyDetail.Font = $fontSub
    $lblReadyDetail.ForeColor = $clrTextMuted
    $lblReadyDetail.Dock = [System.Windows.Forms.DockStyle]::Fill
    $pnlReadyTextWrap.Controls.Add($lblReadyDetail)

    $lblReadyHeadline = New-Object System.Windows.Forms.Label
    $lblReadyHeadline.Text = "TRỢ LÝ THIẾT LẬP NHANH"
    $lblReadyHeadline.UseMnemonic = $false
    $lblReadyHeadline.Font = $fontBold
    $lblReadyHeadline.ForeColor = $clrTextPrimary
    $lblReadyHeadline.Dock = [System.Windows.Forms.DockStyle]::Top
    $lblReadyHeadline.Height = 22
    $pnlReadyTextWrap.Controls.Add($lblReadyHeadline)

    $flwReadyBtns = New-Object System.Windows.Forms.FlowLayoutPanel
    $flwReadyBtns.Dock = [System.Windows.Forms.DockStyle]::Right
    $flwReadyBtns.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $flwReadyBtns.WrapContents = $false
    $flwReadyBtns.AutoSize = $true
    $flwReadyBtns.Padding = New-Object System.Windows.Forms.Padding(6, 18, 10, 0)
    $pnlReadyInner.Controls.Add($flwReadyBtns)

    $btnReadyIngest  = New-FlatButton -Text "Cấu hình ELK & API Key" -BackColor $clrSlateBtn -Width 165 -Height 32
    $btnReadySyncKey = New-FlatButton -Text "Đồng bộ API Key" -BackColor $clrBlue -Width 138 -Height 32
    $btnReadyElevate = New-FlatButton -Text "Chạy quyền Admin" -BackColor $clrAmber -Width 140 -Height 32
    $flwReadyBtns.Controls.AddRange(@($btnReadyIngest, $btnReadySyncKey, $btnReadyElevate))

    $pnlReadyStripe = New-Object System.Windows.Forms.Panel
    $pnlReadyStripe.Dock = [System.Windows.Forms.DockStyle]::Left
    $pnlReadyStripe.Width = 5
    $pnlReadyStripe.BackColor = $clrAmber
    $pnlReadyInner.Controls.Add($pnlReadyStripe)

    # =====================================================
    # PAGE 1: THU THẬP & XEM TRƯỚC TRỰC TIẾP
    # =====================================================
    $p1 = $pages[1]

    # Fill first: Live Event Preview & Local Export Card
    $cardPreview = New-CardPanel -Title "XEM TRƯỚC SỰ KIỆN TRỰC TIẾP & XUẤT FILE CỤC BỘ" -Dock Fill
    $cardPreview.Header.Height = 32
    $p1.Controls.Add($cardPreview.Outer)

    $flwPreviewTools = New-Object System.Windows.Forms.FlowLayoutPanel
    $flwPreviewTools.Dock = [System.Windows.Forms.DockStyle]::Right
    $flwPreviewTools.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $flwPreviewTools.WrapContents = $false
    $flwPreviewTools.AutoSize = $true
    $cardPreview.Header.Controls.Add($flwPreviewTools)

    $btnExportJsonl = New-FlatButton -Text "Xuất JSONL..." -BackColor $clrSlateBtn -Width 112 -Height 26
    $btnExportCsv   = New-FlatButton -Text "Xuất CSV..." -BackColor $clrSlateBtn -Width 105 -Height 26
    $btnPreviewLoad = New-FlatButton -Text "↻ Xem trước kênh chọn (30 sự kiện)" -BackColor $clrBlue -Width 240 -Height 26
    $flwPreviewTools.Controls.AddRange(@($btnExportJsonl, $btnExportCsv, $btnPreviewLoad))

    $gridPreview = New-DarkGrid -ReadOnly $true
    $gridPreview.Columns.Add("TimeLocal", "Thời gian") | Out-Null
    $gridPreview.Columns.Add("Channel", "Kênh") | Out-Null
    $gridPreview.Columns.Add("EventId", "Event ID") | Out-Null
    $gridPreview.Columns.Add("Level", "Mức độ") | Out-Null
    $gridPreview.Columns.Add("Provider", "Nguồn (Provider)") | Out-Null
    $gridPreview.Columns.Add("Summary", "Tóm tắt nội dung (nhấp đúp xem chi tiết JSON)") | Out-Null
    $gridPreview.Columns["TimeLocal"].FillWeight = 115
    $gridPreview.Columns["Channel"].FillWeight = 105
    $gridPreview.Columns["EventId"].FillWeight = 65
    $gridPreview.Columns["Level"].FillWeight = 75
    $gridPreview.Columns["Provider"].FillWeight = 135
    $gridPreview.Columns["Summary"].FillWeight = 260
    $cardPreview.Body.Controls.Add($gridPreview)

    $p1.Controls.Add((New-Spacer -Height 8))

    # Subscriptions Card (Top-middle)
    $cardSubs = New-CardPanel -Title "DANH SÁCH KÊNH THEO DÕI (BỎ TÍCH ĐỂ TẠM TẮT MÀ KHÔNG MẤT EVENT ID)" -Dock Top -Height 222
    $p1.Controls.Add($cardSubs.Outer)

    $gridSubs = New-DarkGrid -ReadOnly $false
    $colSubEnabled = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
    $colSubEnabled.Name = "Enabled"
    $colSubEnabled.HeaderText = "Bật"
    $colSubEnabled.FillWeight = 42

    $colSubChan = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colSubChan.Name = "Channel"
    $colSubChan.HeaderText = "Kênh Event Log (Channel)"
    $colSubChan.FillWeight = 185

    $colSubIDs = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colSubIDs.Name = "EventIDs"
    $colSubIDs.HeaderText = "Event IDs cần lọc (cách nhau dấu phẩy, để trống = Tất cả)"
    $colSubIDs.FillWeight = 230

    $colSubCkpt = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colSubCkpt.Name = "Checkpoint"
    $colSubCkpt.HeaderText = "Checkpoint (RecordID)"
    $colSubCkpt.ReadOnly = $true
    $colSubCkpt.FillWeight = 105

    [void]$gridSubs.Columns.Add($colSubEnabled)
    [void]$gridSubs.Columns.Add($colSubChan)
    [void]$gridSubs.Columns.Add($colSubIDs)
    [void]$gridSubs.Columns.Add($colSubCkpt)
    $cardSubs.Body.Controls.Add($gridSubs)

    $pnlSubsTools = New-Object System.Windows.Forms.Panel
    $pnlSubsTools.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $pnlSubsTools.Height = 36
    $pnlSubsTools.BackColor = $clrBgCard
    $cardSubs.Body.Controls.Add($pnlSubsTools)

    $btnSubSave       = New-FlatButton -Text "Lưu danh sách kênh" -BackColor $clrGreen -Width 155 -Height 28
    $btnSubSave.Dock  = [System.Windows.Forms.DockStyle]::Right
    $pnlSubsTools.Controls.Add($btnSubSave)

    $cmbChannelPicker = New-Object System.Windows.Forms.ComboBox
    $cmbChannelPicker.Location = New-Object System.Drawing.Point(0, 6)
    $cmbChannelPicker.Size = New-Object System.Drawing.Size(255, 26)
    $cmbChannelPicker.BackColor = $clrBgInput
    $cmbChannelPicker.ForeColor = $clrTextPrimary
    $cmbChannelPicker.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    foreach ($chName in (Get-CommonWinLogChannel)) { [void]$cmbChannelPicker.Items.Add($chName) }
    if ($cmbChannelPicker.Items.Count -gt 0) { $cmbChannelPicker.SelectedIndex = 0 }
    $pnlSubsTools.Controls.Add($cmbChannelPicker)

    $btnSubAddChan    = New-FlatButton -Text "+ Thêm kênh" -BackColor $clrSlateBtn -Width 105 -Height 28
    $btnSubAddChan.Location = New-Object System.Drawing.Point(262, 4)
    $btnSubPickIds    = New-FlatButton -Text "+ Chọn Event ID mẫu..." -BackColor $clrSlateBtn -Width 165 -Height 28
    $btnSubPickIds.Location = New-Object System.Drawing.Point(373, 4)
    $btnSubRemove     = New-FlatButton -Text "Xóa dòng" -BackColor $clrSlateBtn -Width 90 -Height 28
    $btnSubRemove.Location = New-Object System.Drawing.Point(544, 4)
    $btnSubResetCkpt  = New-FlatButton -Text "Đặt lại Checkpoint" -BackColor $clrSlateBtn -Width 142 -Height 28
    $btnSubResetCkpt.Location = New-Object System.Drawing.Point(640, 4)
    $pnlSubsTools.Controls.AddRange(@($btnSubAddChan, $btnSubPickIds, $btnSubRemove, $btnSubResetCkpt))

    $p1.Controls.Add((New-Spacer -Height 8))

    # Top Mode & Presets Card
    $cardMode = New-CardPanel -Title "PHẠM VI THU THẬP & BỘ MẪU NHANH (PRESETS)" -Dock Top -Height 106
    $p1.Controls.Add($cardMode.Outer)

    $rbModeCheckpoint = New-Object System.Windows.Forms.RadioButton
    $rbModeCheckpoint.Text = "Tăng dần Checkpoint (Khuyên dùng)"
    $rbModeCheckpoint.Checked = $true
    $rbModeCheckpoint.Location = New-Object System.Drawing.Point(2, 2)
    $rbModeCheckpoint.AutoSize = $true
    $cardMode.Body.Controls.Add($rbModeCheckpoint)

    $rbModeLookback = New-Object System.Windows.Forms.RadioButton
    $rbModeLookback.Text = "Lùi gần nhất:"
    $rbModeLookback.Location = New-Object System.Drawing.Point(248, 2)
    $rbModeLookback.AutoSize = $true
    $cardMode.Body.Controls.Add($rbModeLookback)

    $numLookbackMin = New-Object System.Windows.Forms.NumericUpDown
    $numLookbackMin.Minimum = 1
    $numLookbackMin.Maximum = 10080
    $numLookbackMin.Value = [math]::Max(1, [math]::Min(10080, [int]$Config.Collection.DefaultIntervalMinutes))
    $numLookbackMin.Location = New-Object System.Drawing.Point(352, 1)
    $numLookbackMin.Size = New-Object System.Drawing.Size(62, 24)
    $numLookbackMin.BackColor = $clrBgInput
    $numLookbackMin.ForeColor = $clrTextPrimary
    $cardMode.Body.Controls.Add($numLookbackMin)

    $lblLookUnit = New-Object System.Windows.Forms.Label
    $lblLookUnit.Text = "phút"
    $lblLookUnit.Location = New-Object System.Drawing.Point(418, 4)
    $lblLookUnit.AutoSize = $true
    $cardMode.Body.Controls.Add($lblLookUnit)

    $rbModeCustomRange = New-Object System.Windows.Forms.RadioButton
    $rbModeCustomRange.Text = "Từ:"
    $rbModeCustomRange.Location = New-Object System.Drawing.Point(468, 2)
    $rbModeCustomRange.AutoSize = $true
    $cardMode.Body.Controls.Add($rbModeCustomRange)

    $dtpFromDate = New-Object System.Windows.Forms.DateTimePicker
    $dtpFromDate.Format = [System.Windows.Forms.DateTimePickerFormat]::Custom
    $dtpFromDate.CustomFormat = "yyyy-MM-dd HH:mm"
    $dtpFromDate.Value = (Get-Date).AddHours(-6)
    $dtpFromDate.Location = New-Object System.Drawing.Point(515, 1)
    $dtpFromDate.Size = New-Object System.Drawing.Size(132, 24)
    $cardMode.Body.Controls.Add($dtpFromDate)

    $lblRangeTo = New-Object System.Windows.Forms.Label
    $lblRangeTo.Text = "Đến:"
    $lblRangeTo.Location = New-Object System.Drawing.Point(653, 4)
    $lblRangeTo.AutoSize = $true
    $cardMode.Body.Controls.Add($lblRangeTo)

    $dtpToDate = New-Object System.Windows.Forms.DateTimePicker
    $dtpToDate.Format = [System.Windows.Forms.DateTimePickerFormat]::Custom
    $dtpToDate.CustomFormat = "yyyy-MM-dd HH:mm"
    $dtpToDate.Value = Get-Date
    $dtpToDate.Location = New-Object System.Drawing.Point(688, 1)
    $dtpToDate.Size = New-Object System.Drawing.Size(132, 24)
    $cardMode.Body.Controls.Add($dtpToDate)

    $lblPresetHint = New-Object System.Windows.Forms.Label
    $lblPresetHint.Text = "Bộ mẫu nhanh:"
    $lblPresetHint.ForeColor = $clrTextMuted
    $lblPresetHint.Location = New-Object System.Drawing.Point(2, 33)
    $lblPresetHint.AutoSize = $true
    $cardMode.Body.Controls.Add($lblPresetHint)

    $btnPresetDefault = New-FlatButton -Text "Mẫu Mặc định" -BackColor $clrSlateBtn -Width 118 -Height 27
    $btnPresetDefault.Location = New-Object System.Drawing.Point(102, 29)
    $btnPresetSoc     = New-FlatButton -Text "Mẫu Bảo mật SOC" -BackColor $clrSlateBtn -Width 138 -Height 27
    $btnPresetSoc.Location = New-Object System.Drawing.Point(226, 29)
    $btnPresetPs      = New-FlatButton -Text "Mẫu PowerShell" -BackColor $clrSlateBtn -Width 128 -Height 27
    $btnPresetPs.Location = New-Object System.Drawing.Point(370, 29)
    $btnPresetSysApp  = New-FlatButton -Text "Hệ thống & App (Không cần Admin)" -BackColor $clrSlateBtn -Width 235 -Height 27
    $btnPresetSysApp.Location = New-Object System.Drawing.Point(504, 29)
    $btnCollRunNow    = New-FlatButton -Text "▸ Thu thập ngay" -BackColor $clrBlue -Width 145 -Height 27
    $btnCollRunNow.Location = New-Object System.Drawing.Point(820, 29)
    $cardMode.Body.Controls.AddRange(@($btnPresetDefault, $btnPresetSoc, $btnPresetPs, $btnPresetSysApp, $btnCollRunNow))

    # =====================================================
    # PAGE 2: TỰ ĐỘNG HÓA & WINDOWS TASK SCHEDULER
    # =====================================================
    $p2 = $pages[2]

    $tblAuto = New-Object System.Windows.Forms.TableLayoutPanel
    $tblAuto.Dock = [System.Windows.Forms.DockStyle]::Fill
    $tblAuto.ColumnCount = 2
    $tblAuto.RowCount = 1
    $tblAuto.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 50))) | Out-Null
    $tblAuto.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 50))) | Out-Null
    $p2.Controls.Add($tblAuto)

    # Left: GUI Timer Card
    $cardGuiTimer = New-CardPanel -Title "1. HẸN GIỜ TRÊN GIAO DIỆN (KHI ĐANG MỞ CỬA SỐ / KHAY HỆ THỐNG)" -Dock Fill
    $cardGuiTimer.Outer.Margin = New-Object System.Windows.Forms.Padding(0, 0, 6, 0)
    $tblAuto.Controls.Add($cardGuiTimer.Outer, 0, 0)

    $lblGuiTimerDesc = New-Object System.Windows.Forms.Label
    $lblGuiTimerDesc.Text = "Tự động thu thập và đẩy log theo chu kỳ khi ứng dụng đang mở hoặc thu nhỏ dưới khay hệ thống (System Tray)."
    $lblGuiTimerDesc.ForeColor = $clrTextMuted
    $lblGuiTimerDesc.Location = New-Object System.Drawing.Point(2, 4)
    $lblGuiTimerDesc.Size = New-Object System.Drawing.Size(440, 38)
    $cardGuiTimer.Body.Controls.Add($lblGuiTimerDesc)

    $lblIntervalCap = New-Object System.Windows.Forms.Label
    $lblIntervalCap.Text = "Chu kỳ lặp lại (phút):"
    $lblIntervalCap.Location = New-Object System.Drawing.Point(2, 52)
    $lblIntervalCap.AutoSize = $true
    $cardGuiTimer.Body.Controls.Add($lblIntervalCap)

    $numTimerMin = New-Object System.Windows.Forms.NumericUpDown
    $numTimerMin.Minimum = 1
    $numTimerMin.Maximum = 1440
    $numTimerMin.Value = [math]::Max(1, [math]::Min(1440, [int]$Config.Collection.DefaultIntervalMinutes))
    $numTimerMin.Location = New-Object System.Drawing.Point(145, 50)
    $numTimerMin.Size = New-Object System.Drawing.Size(70, 25)
    $numTimerMin.BackColor = $clrBgInput
    $numTimerMin.ForeColor = $clrTextPrimary
    $cardGuiTimer.Body.Controls.Add($numTimerMin)

    $flwIntervalQuick = New-Object System.Windows.Forms.FlowLayoutPanel
    $flwIntervalQuick.Location = New-Object System.Drawing.Point(225, 48)
    $flwIntervalQuick.Size = New-Object System.Drawing.Size(240, 30)
    $flwIntervalQuick.WrapContents = $false
    foreach ($mVal in @(1, 3, 5, 15)) {
        $bQuick = New-FlatButton -Text "${mVal}p" -BackColor $clrSlateBtn -Width 46 -Height 26
        $bQuick.Tag = $mVal
        $bQuick.Add_Click({
                param($s, $e)
                [void]$e
                $numTimerMin.Value = [int]$s.Tag
            })
        $flwIntervalQuick.Controls.Add($bQuick)
    }
    $cardGuiTimer.Body.Controls.Add($flwIntervalQuick)

    $chkAutoStart = New-Object System.Windows.Forms.CheckBox
    $chkAutoStart.Text = "Tự động bật hẹn giờ ngay khi mở giao diện"
    $chkAutoStart.Checked = [bool]$Config.Collection.AutoStartTimer
    $chkAutoStart.Location = New-Object System.Drawing.Point(4, 92)
    $chkAutoStart.AutoSize = $true
    $cardGuiTimer.Body.Controls.Add($chkAutoStart)

    $chkRetryBefore = New-Object System.Windows.Forms.CheckBox
    $chkRetryBefore.Text = "Tự động gửi lại hàng chờ (Queue) trước mỗi chu kỳ"
    $chkRetryBefore.Checked = ($Config.Collection.RetryQueueBefore -ne $false)
    $chkRetryBefore.Location = New-Object System.Drawing.Point(4, 122)
    $chkRetryBefore.AutoSize = $true
    $cardGuiTimer.Body.Controls.Add($chkRetryBefore)

    $chkMinToTray = New-Object System.Windows.Forms.CheckBox
    $chkMinToTray.Text = "Thu nhỏ xuống khay hệ thống (System Tray) khi bấm đóng cửa sổ lúc đang chạy tự động"
    $chkMinToTray.Checked = ($Config.Ui.MinimizeToTray -ne $false)
    $chkMinToTray.Location = New-Object System.Drawing.Point(4, 152)
    $chkMinToTray.Size = New-Object System.Drawing.Size(445, 40)
    $cardGuiTimer.Body.Controls.Add($chkMinToTray)

    $pnlLiveCountdown = New-Object System.Windows.Forms.Panel
    $pnlLiveCountdown.Location = New-Object System.Drawing.Point(2, 202)
    $pnlLiveCountdown.Size = New-Object System.Drawing.Size(445, 74)
    $pnlLiveCountdown.BackColor = $clrBgInput
    $pnlLiveCountdown.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $cardGuiTimer.Body.Controls.Add($pnlLiveCountdown)

    $lblLiveTimerState = New-Object System.Windows.Forms.Label
    $lblLiveTimerState.Text = "Trạng thái: ĐANG TẮT"
    $lblLiveTimerState.Font = $fontCountdown
    $lblLiveTimerState.ForeColor = $clrTextMuted
    $lblLiveTimerState.Location = New-Object System.Drawing.Point(12, 11)
    $lblLiveTimerState.AutoSize = $true
    $pnlLiveCountdown.Controls.Add($lblLiveTimerState)

    $lblLiveNextRun = New-Object System.Windows.Forms.Label
    $lblLiveNextRun.Text = "Đếm ngược lần chạy tiếp theo: Chưa kích hoạt"
    $lblLiveNextRun.ForeColor = $clrTextMuted
    $lblLiveNextRun.Location = New-Object System.Drawing.Point(12, 42)
    $lblLiveNextRun.AutoSize = $true
    $pnlLiveCountdown.Controls.Add($lblLiveNextRun)

    $btnAutoStart = New-FlatButton -Text "▸ Bật Hẹn giờ" -BackColor $clrGreen -Width 138 -Height 34
    $btnAutoStart.Location = New-Object System.Drawing.Point(2, 292)
    $btnAutoStop  = New-FlatButton -Text "■ Dừng" -BackColor $clrRed -Width 95 -Height 34
    $btnAutoStop.Location = New-Object System.Drawing.Point(148, 292)
    $btnAutoStop.Enabled = $false
    $btnSaveAuto  = New-FlatButton -Text "Lưu cài đặt" -BackColor $clrBlue -Width 125 -Height 34
    $btnSaveAuto.Location = New-Object System.Drawing.Point(251, 292)
    $cardGuiTimer.Body.Controls.AddRange(@($btnAutoStart, $btnAutoStop, $btnSaveAuto))

    # Right: Windows Task Scheduler Card
    $cardSchTask = New-CardPanel -Title "2. CHẠY NGẦM WINDOWS TASK SCHEDULER (KHÔNG CẦN MỞ CỬA SỔ)" -Dock Fill
    $cardSchTask.Outer.Margin = New-Object System.Windows.Forms.Padding(6, 0, 0, 0)
    $tblAuto.Controls.Add($cardSchTask.Outer, 1, 0)

    $lblTaskDesc = New-Object System.Windows.Forms.Label
    $lblTaskDesc.Text = "Đăng ký tác vụ hệ thống chạy ngầm dưới tài khoản SYSTEM định kỳ theo số phút bên trái. Hoạt động bền bỉ ngay cả khi bạn đóng ứng dụng hoặc khởi động lại máy."
    $lblTaskDesc.ForeColor = $clrTextMuted
    $lblTaskDesc.Location = New-Object System.Drawing.Point(2, 4)
    $lblTaskDesc.Size = New-Object System.Drawing.Size(445, 54)
    $cardSchTask.Body.Controls.Add($lblTaskDesc)

    $pnlTaskInfo = New-Object System.Windows.Forms.Panel
    $pnlTaskInfo.Location = New-Object System.Drawing.Point(2, 64)
    $pnlTaskInfo.Size = New-Object System.Drawing.Size(445, 165)
    $pnlTaskInfo.BackColor = $clrBgInput
    $pnlTaskInfo.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $cardSchTask.Body.Controls.Add($pnlTaskInfo)

    $lblTaskName   = New-Object System.Windows.Forms.Label
    $lblTaskName.Text = "Tên tác vụ: WinLogCollector_Silent"
    $lblTaskName.Font = $fontBold
    $lblTaskName.Location = New-Object System.Drawing.Point(12, 12)
    $lblTaskName.AutoSize = $true
    $pnlTaskInfo.Controls.Add($lblTaskName)

    $lblTaskState  = New-Object System.Windows.Forms.Label
    $lblTaskState.Text = "Trạng thái: Đang kiểm tra..."
    $lblTaskState.Location = New-Object System.Drawing.Point(12, 42)
    $lblTaskState.AutoSize = $true
    $pnlTaskInfo.Controls.Add($lblTaskState)

    $lblTaskLast   = New-Object System.Windows.Forms.Label
    $lblTaskLast.Text = "Lần chạy gần nhất: --"
    $lblTaskLast.Location = New-Object System.Drawing.Point(12, 70)
    $lblTaskLast.AutoSize = $true
    $pnlTaskInfo.Controls.Add($lblTaskLast)

    $lblTaskResult = New-Object System.Windows.Forms.Label
    $lblTaskResult.Text = "Kết quả gần nhất: --"
    $lblTaskResult.Location = New-Object System.Drawing.Point(12, 98)
    $lblTaskResult.AutoSize = $true
    $pnlTaskInfo.Controls.Add($lblTaskResult)

    $lblTaskNext   = New-Object System.Windows.Forms.Label
    $lblTaskNext.Text = "Lần chạy kế tiếp: --"
    $lblTaskNext.Location = New-Object System.Drawing.Point(12, 126)
    $lblTaskNext.AutoSize = $true
    $pnlTaskInfo.Controls.Add($lblTaskNext)

    $btnTaskRegister   = New-FlatButton -Text "Đăng ký / Cập nhật Task" -BackColor $clrGreen -Width 195 -Height 34
    $btnTaskRegister.Location = New-Object System.Drawing.Point(2, 240)
    $btnTaskRunNow     = New-FlatButton -Text "Chạy thử Task ngay" -BackColor $clrBlue -Width 160 -Height 34
    $btnTaskRunNow.Location = New-Object System.Drawing.Point(205, 240)
    $btnTaskUnregister = New-FlatButton -Text "Gỡ bỏ Task" -BackColor $clrRed -Width 120 -Height 34
    $btnTaskUnregister.Location = New-Object System.Drawing.Point(2, 284)
    $btnTaskRefresh    = New-FlatButton -Text "↻ Làm mới trạng thái" -BackColor $clrSlateBtn -Width 165 -Height 34
    $btnTaskRefresh.Location = New-Object System.Drawing.Point(130, 284)
    $cardSchTask.Body.Controls.AddRange(@($btnTaskRegister, $btnTaskRunNow, $btnTaskUnregister, $btnTaskRefresh))

    $cardGuiTimer.Body.Add_Resize({
            $lblGuiTimerDesc.Width = [math]::Max(300, $cardGuiTimer.Body.ClientSize.Width - 8)
            $chkMinToTray.Width = [math]::Max(300, $cardGuiTimer.Body.ClientSize.Width - 8)
        })
    $cardSchTask.Body.Add_Resize({
            $lblTaskDesc.Width = [math]::Max(300, $cardSchTask.Body.ClientSize.Width - 8)
        })

    # =====================================================
    # PAGE 3: KẾT NỐI LOGSTASH HTTP INGEST, API KEY & ELK 1-CLICK
    # =====================================================
    $p3 = $pages[3]

    # Fill first: 1-Click ELK Setup & API Key Assistant Card
    $cardSshTools = New-CardPanel -Title "CÔNG CỤ THIẾT LẬP ELK 3-CONTAINER 1-CLICK (HTTP GZIP + API KEY)" -Dock Fill
    $p3.Controls.Add($cardSshTools.Outer)

    function Add-GuidedToolRow {
        param($Parent, [int]$Top, [string]$StepTitle, [string]$StepDesc)
        $row = New-Object System.Windows.Forms.Panel
        $row.Dock = [System.Windows.Forms.DockStyle]::Top
        $row.Height = 68
        $row.BackColor = $clrBgInput
        [void]$Top

        $txtWrap = New-Object System.Windows.Forms.Panel
        $txtWrap.Dock = [System.Windows.Forms.DockStyle]::Fill
        $txtWrap.Padding = New-Object System.Windows.Forms.Padding(12, 8, 8, 4)
        $row.Controls.Add($txtWrap)

        $lD = New-Object System.Windows.Forms.Label
        $lD.Text = $StepDesc
        $lD.UseMnemonic = $false
        $lD.Font = $fontSub
        $lD.ForeColor = $clrTextMuted
        $lD.Dock = [System.Windows.Forms.DockStyle]::Fill
        $txtWrap.Controls.Add($lD)

        $lT = New-Object System.Windows.Forms.Label
        $lT.Text = $StepTitle
        $lT.UseMnemonic = $false
        $lT.Font = $fontBold
        $lT.ForeColor = $clrTextPrimary
        $lT.Dock = [System.Windows.Forms.DockStyle]::Top
        $lT.Height = 22
        $txtWrap.Controls.Add($lT)

        $flw = New-Object System.Windows.Forms.FlowLayoutPanel
        $flw.Dock = [System.Windows.Forms.DockStyle]::Right
        $flw.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
        $flw.WrapContents = $false
        $flw.AutoSize = $true
        $flw.Padding = New-Object System.Windows.Forms.Padding(6, 17, 10, 0)
        $row.Controls.Add($flw)

        $Parent.Controls.Add($row)
        return @{ Row = $row; Buttons = $flw }
    }

    $step3Obj = Add-GuidedToolRow -Parent $cardSshTools.Body -Top 144 `
        -StepTitle "Bước 3 — Tải lại cấu hình sau khi chạy cài đặt ELK" `
        -StepDesc "Nếu bạn vừa chạy setup-elk.ps1 ở cửa sổ ngoài, bấm nút này để nạp API Key và Endpoint mới nhất từ config.json vào giao diện."
    $btnToolReloadCfg = New-FlatButton -Text "↻ Tải lại config.json" -BackColor $clrSlateBtn -Width 175 -Height 32
    $step3Obj.Buttons.Controls.AddRange(@($btnToolReloadCfg))
    $cardSshTools.Body.Controls.Add((New-Spacer -Height 8))

    $step2Obj = Add-GuidedToolRow -Parent $cardSshTools.Body -Top 74 `
        -StepTitle "Bước 2 — Triển khai trọn gói ELK Stack 3 container (Elasticsearch + Logstash HTTP + Kibana)" `
        -StepDesc "Chạy tự động setup-elk.ps1 (ưu tiên Docker Desktop trên Windows, tự fallback WSL2; tạo API Key, cài Index Template & kiểm tra ingest)."
    $btnToolOpenKibana = New-FlatButton -Text "Mở Kibana (:5601)" -BackColor $clrSlateBtn -Width 145 -Height 32
    $btnToolRunElkSetup = New-FlatButton -Text "▸ Chạy cài đặt ELK 1-Click" -BackColor $clrGreen -Width 195 -Height 32
    $step2Obj.Buttons.Controls.AddRange(@($btnToolOpenKibana, $btnToolRunElkSetup))
    $cardSshTools.Body.Controls.Add((New-Spacer -Height 8))

    $step1Obj = Add-GuidedToolRow -Parent $cardSshTools.Body -Top 4 `
        -StepTitle "Bước 1 — Quản lý API Key xác thực Logstash (256-bit)" `
        -StepDesc "Đọc API Key hiện tại từ deploy/elk/.env hoặc tạo mới API Key ngẫu nhiên và đồng bộ sang cả config.json & deploy/elk/.env."
    $btnToolGenApiKey  = New-FlatButton -Text "Tạo API Key mới" -BackColor $clrSlateBtn -Width 145 -Height 32
    $btnToolSyncEnvKey = New-FlatButton -Text "Đọc từ deploy/elk/.env" -BackColor $clrBlue -Width 185 -Height 32
    $step1Obj.Buttons.Controls.AddRange(@($btnToolGenApiKey, $btnToolSyncEnvKey))

    $p3.Controls.Add((New-Spacer -Height 10))

    # Top: Logstash HTTP Ingest Connection Settings Card
    $cardSftpConn = New-CardPanel -Title "THÔNG SỐ KẾT NỐI LOGSTASH HTTP INGEST & KIBANA" -Dock Top -Height 242
    $p3.Controls.Add($cardSftpConn.Outer)

    function Add-LabeledInput {
        param($Parent, [string]$Label, [string]$Value, [int]$Left, [int]$Top, [int]$LabelW = 125, [int]$InputW = 200, [bool]$MaskInput = $false)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Label
        $l.Location = New-Object System.Drawing.Point($Left, ($Top + 3))
        $l.Size = New-Object System.Drawing.Size($LabelW, 20)
        $l.ForeColor = $clrTextMuted
        $Parent.Controls.Add($l)

        $tb = New-DarkTextBox -Text $Value -Width $InputW
        $tb.Location = New-Object System.Drawing.Point(($Left + $LabelW), $Top)
        if ($MaskInput) { $tb.UseSystemPasswordChar = $true }
        $Parent.Controls.Add($tb)
        return $tb
    }

    $txtIngestUrl     = Add-LabeledInput -Parent $cardSftpConn.Body -Label "Endpoint URL:" -Value $Config.Remote.EndpointUrl -Left 2 -Top 6 -LabelW 115 -InputW 285
    $txtIngestUser    = Add-LabeledInput -Parent $cardSftpConn.Body -Label "Username:" -Value $Config.Remote.User -Left 420 -Top 6 -LabelW 80 -InputW 145
    $txtIngestTimeout = Add-LabeledInput -Parent $cardSftpConn.Body -Label "Timeout (s):" -Value ([string]$Config.Remote.TimeoutSeconds) -Left 665 -Top 6 -LabelW 88 -InputW 70

    $txtKibanaUrl     = Add-LabeledInput -Parent $cardSftpConn.Body -Label "Kibana URL:" -Value $Config.Ui.KibanaUrl -Left 2 -Top 42 -LabelW 115 -InputW 285

    $chkAllowInsecureHttp = New-Object System.Windows.Forms.CheckBox
    $chkAllowInsecureHttp.Text = "Cho phép HTTP không mã hóa (chỉ dùng cho Lab / localhost)"
    $chkAllowInsecureHttp.Checked = ($Config.Remote.AllowInsecureHttp -ne $false)
    $chkAllowInsecureHttp.Location = New-Object System.Drawing.Point(420, 44)
    $chkAllowInsecureHttp.AutoSize = $true
    $cardSftpConn.Body.Controls.Add($chkAllowInsecureHttp)

    $txtIngestApiKey  = Add-LabeledInput -Parent $cardSftpConn.Body -Label "Ingest API Key:" -Value $Config.Remote.ApiKey -Left 2 -Top 78 -LabelW 115 -InputW 565 -MaskInput $true
    $btnToggleApiKey  = New-FlatButton -Text "Hiện" -BackColor $clrSlateBtn -Width 64 -Height 25
    $btnToggleApiKey.Location = New-Object System.Drawing.Point(690, 77)
    $btnCopyApiKey    = New-FlatButton -Text "Copy" -BackColor $clrSlateBtn -Width 64 -Height 25
    $btnCopyApiKey.Location = New-Object System.Drawing.Point(760, 77)
    $cardSftpConn.Body.Controls.AddRange(@($btnToggleApiKey, $btnCopyApiKey))

    $flwSftpActions = New-Object System.Windows.Forms.FlowLayoutPanel
    $flwSftpActions.Location = New-Object System.Drawing.Point(2, 148)
    $flwSftpActions.Size = New-Object System.Drawing.Size(920, 40)
    $flwSftpActions.WrapContents = $false
    $cardSftpConn.Body.Controls.Add($flwSftpActions)

    $btnIngestTestTcp   = New-FlatButton -Text "1. Kiểm tra cổng TCP" -BackColor $clrBlue -Width 168 -Height 34
    $btnIngestTestAuth  = New-FlatButton -Text "2. Thử xác thực API Key" -BackColor $clrBlue -Width 195 -Height 34
    $btnIngestFillLocal = New-FlatButton -Text "Điền mẫu ELK Local (:8080)" -BackColor $clrSlateBtn -Width 210 -Height 34
    $btnIngestSave      = New-FlatButton -Text "Lưu cấu hình kết nối" -BackColor $clrGreen -Width 175 -Height 34
    $flwSftpActions.Controls.AddRange(@($btnIngestTestTcp, $btnIngestTestAuth, $btnIngestFillLocal, $btnIngestSave))

    # =====================================================
    # PAGE 4: HÀNG CHỜ QUEUE & KHU CÁCH LY QUARANTINE
    # =====================================================
    $p4 = $pages[4]

    # Fill first: Archive Grid Card
    $cardArchive = New-CardPanel -Title "DANH SÁCH GÓI LOG ĐANG CHỜ GỬI LẠI (QUEUE)" -Dock Fill
    $p4.Controls.Add($cardArchive.Outer)

    $gridArchive = New-DarkGrid -ReadOnly $true
    $gridArchive.Columns.Add("FileName", "Tên gói (.zip)") | Out-Null
    $gridArchive.Columns.Add("SizeKB", "Dung lượng") | Out-Null
    $gridArchive.Columns.Add("Attempt", "Lần thử") | Out-Null
    $gridArchive.Columns.Add("CreatedLocal", "Tạo lúc") | Out-Null
    $gridArchive.Columns.Add("NextLocal", "Thử lại lúc") | Out-Null
    $gridArchive.Columns.Add("LastError", "Nguyên nhân lỗi gần nhất") | Out-Null
    $gridArchive.Columns["FileName"].FillWeight = 175
    $gridArchive.Columns["SizeKB"].FillWeight = 92
    $gridArchive.Columns["Attempt"].FillWeight = 68
    $gridArchive.Columns["CreatedLocal"].FillWeight = 115
    $gridArchive.Columns["NextLocal"].FillWeight = 115
    $gridArchive.Columns["LastError"].FillWeight = 230
    $cardArchive.Body.Controls.Add($gridArchive)

    $flwArchiveActions = New-Object System.Windows.Forms.FlowLayoutPanel
    $flwArchiveActions.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $flwArchiveActions.Height = 40
    $flwArchiveActions.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
    $flwArchiveActions.WrapContents = $false
    $cardArchive.Body.Controls.Add($flwArchiveActions)

    $btnArcRetryAll   = New-FlatButton -Text "↻ Gửi lại tất cả ngay" -BackColor $clrBlue -Width 172 -Height 32
    $btnArcRetryOne   = New-FlatButton -Text "Gửi gói đang chọn" -BackColor $clrSlateBtn -Width 150 -Height 32
    $btnArcInspect    = New-FlatButton -Text "Xem nội dung gói ZIP" -BackColor $clrSlateBtn -Width 168 -Height 32
    $btnArcRestore    = New-FlatButton -Text "Khôi phục về Hàng chờ" -BackColor $clrGreen -Width 175 -Height 32
    $btnArcRestore.Visible = $false
    $btnArcDeleteOne  = New-FlatButton -Text "Xóa gói chọn" -BackColor $clrRed -Width 118 -Height 32
    $btnArcOpenFolder = New-FlatButton -Text "Mở thư mục" -BackColor $clrSlateBtn -Width 110 -Height 32
    $flwArchiveActions.Controls.AddRange(@($btnArcRetryAll, $btnArcRetryOne, $btnArcInspect, $btnArcRestore, $btnArcDeleteOne, $btnArcOpenFolder))

    $p4.Controls.Add((New-Spacer -Height 8))

    # Top Switcher + Retention Policy Bar
    $cardQueueTop = New-CardPanel -Title "" -Dock Top -Height 54
    $p4.Controls.Add($cardQueueTop.Outer)

    $btnViewQueue      = New-FlatButton -Text "Hàng chờ Queue (0)" -BackColor $clrBlue -Width 175 -Height 32
    $btnViewQueue.Location = New-Object System.Drawing.Point(0, 2)
    $btnViewQuarantine = New-FlatButton -Text "Khu cách ly Quarantine (0)" -BackColor $clrSlateBtn -Width 205 -Height 32
    $btnViewQuarantine.Location = New-Object System.Drawing.Point(183, 2)
    $cardQueueTop.Body.Controls.AddRange(@($btnViewQueue, $btnViewQuarantine))

    $pnlQueuePolicy = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlQueuePolicy.Dock = [System.Windows.Forms.DockStyle]::Right
    $pnlQueuePolicy.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $pnlQueuePolicy.WrapContents = $false
    $pnlQueuePolicy.AutoSize = $true
    $pnlQueuePolicy.Padding = New-Object System.Windows.Forms.Padding(0, 3, 0, 0)
    $cardQueueTop.Body.Controls.Add($pnlQueuePolicy)

    function New-InlineNum {
        param([string]$Caption, [int]$Min, [int]$Max, [int]$Val, [int]$Width = 62)
        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = $Caption
        $lbl.ForeColor = $clrTextMuted
        $lbl.AutoSize = $true
        $lbl.Margin = New-Object System.Windows.Forms.Padding(6, 5, 2, 0)
        $num = New-Object System.Windows.Forms.NumericUpDown
        $num.Minimum = $Min
        $num.Maximum = $Max
        $num.Value = [math]::Max($Min, [math]::Min($Max, $Val))
        $num.Width = $Width
        $num.BackColor = $clrBgInput
        $num.ForeColor = $clrTextPrimary
        $num.Margin = New-Object System.Windows.Forms.Padding(0, 2, 4, 0)
        $pnlQueuePolicy.Controls.Add($lbl)
        $pnlQueuePolicy.Controls.Add($num)
        return $num
    }

    $numQueueMaxMB   = New-InlineNum -Caption "Giới hạn MB:" -Min 10 -Max 65536 -Val $Config.Queue.MaxSizeMB -Width 68
    $numQueueMaxAtt  = New-InlineNum -Caption "Lần thử:" -Min 1 -Max 200 -Val $Config.Queue.MaxAttempts -Width 52
    $numQueueMaxDays = New-InlineNum -Caption "Lưu (ngày):" -Min 1 -Max 365 -Val $Config.Queue.MaxAgeDays -Width 52
    $btnSaveQueueCfg = New-FlatButton -Text "Lưu ngưỡng" -BackColor $clrGreen -Width 105 -Height 28
    $btnSaveQueueCfg.Margin = New-Object System.Windows.Forms.Padding(4, 0, 0, 0)
    $pnlQueuePolicy.Controls.Add($btnSaveQueueCfg)

    # =====================================================
    # PAGE 5: KIỂM TRA HỆ THỐNG & TỰ ĐỘNG KHẮC PHỤC
    # =====================================================
    $p5 = $pages[5]

    $cardPreGrid = New-CardPanel -Title "BẢNG KIỂM TRA TIỀN ĐIỀU KIỆN & HƯỚNG DẪN KHẮC PHỤC" -Dock Fill
    $p5.Controls.Add($cardPreGrid.Outer)

    $gridPreflight = New-DarkGrid -ReadOnly $true
    $gridPreflight.Columns.Add("CheckItem", "Hạng mục kiểm tra") | Out-Null
    $gridPreflight.Columns.Add("Status", "Trạng thái") | Out-Null
    $gridPreflight.Columns.Add("Details", "Chi tiết hiện tại") | Out-Null
    $gridPreflight.Columns.Add("Remediation", "Hướng dẫn / Khắc phục đề xuất") | Out-Null
    $gridPreflight.Columns["CheckItem"].FillWeight = 145
    $gridPreflight.Columns["Status"].FillWeight = 75
    $gridPreflight.Columns["Details"].FillWeight = 200
    $gridPreflight.Columns["Remediation"].FillWeight = 230
    $cardPreGrid.Body.Controls.Add($gridPreflight)

    $p5.Controls.Add((New-Spacer -Height 8))

    $cardPreTop = New-CardPanel -Title "" -Dock Top -Height 54
    $p5.Controls.Add($cardPreTop.Outer)

    $flwPreFixes = New-Object System.Windows.Forms.FlowLayoutPanel
    $flwPreFixes.Dock = [System.Windows.Forms.DockStyle]::Right
    $flwPreFixes.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $flwPreFixes.WrapContents = $false
    $flwPreFixes.AutoSize = $true
    $flwPreFixes.Padding = New-Object System.Windows.Forms.Padding(0, 1, 0, 0)
    $cardPreTop.Body.Controls.Add($flwPreFixes)

    $btnPreFixElevate = New-FlatButton -Text "Chạy quyền Admin" -BackColor $clrAmber -Width 142 -Height 32
    $btnPreFixElevate.Visible = (-not $isAdminNow)
    $btnPreFixSyncKey = New-FlatButton -Text "Đồng bộ API Key" -BackColor $clrSlateBtn -Width 138 -Height 32
    $btnPreFixOpenElk = New-FlatButton -Text "Mở cấu hình ELK" -BackColor $clrSlateBtn -Width 138 -Height 32
    $btnPreRunCheck   = New-FlatButton -Text "↻ Kiểm tra lại" -BackColor $clrBlue -Width 130 -Height 32
    $flwPreFixes.Controls.AddRange(@($btnPreFixElevate, $btnPreFixSyncKey, $btnPreFixOpenElk, $btnPreRunCheck))

    $lblPreSummary = New-Object System.Windows.Forms.Label
    $lblPreSummary.Text = "Nhấn 'Kiểm tra lại' để đánh giá toàn bộ điều kiện vận hành."
    $lblPreSummary.UseMnemonic = $false
    $lblPreSummary.Font = $fontBold
    $lblPreSummary.Location = New-Object System.Drawing.Point(4, 8)
    $lblPreSummary.AutoSize = $true
    $cardPreTop.Body.Controls.Add($lblPreSummary)

    # =====================================================
    # MODAL DIALOG HELPERS (Text Viewer & Event ID Picker)
    # =====================================================
    function Show-DetailDialog {
        param([string]$DialogTitle, [string]$BodyText, [switch]$AllowCopy)
        $dlg = New-Object System.Windows.Forms.Form
        $dlg.Text = $DialogTitle
        $dlg.Size = New-Object System.Drawing.Size(780, 520)
        $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
        $dlg.BackColor = $clrBgApp
        $dlg.ForeColor = $clrTextPrimary
        $dlg.Font = $fontBase
        $dlg.Padding = New-Object System.Windows.Forms.Padding(12)

        $rtb = New-Object System.Windows.Forms.RichTextBox
        $rtb.Dock = [System.Windows.Forms.DockStyle]::Fill
        $rtb.BackColor = $clrBgConsole
        $rtb.ForeColor = $clrTextPrimary
        $rtb.Font = $fontConsole
        $rtb.ReadOnly = $true
        $rtb.BorderStyle = [System.Windows.Forms.BorderStyle]::None
        $rtb.Text = $BodyText
        $dlg.Controls.Add($rtb)

        $pnlFoot = New-Object System.Windows.Forms.FlowLayoutPanel
        $pnlFoot.Dock = [System.Windows.Forms.DockStyle]::Bottom
        $pnlFoot.Height = 42
        $pnlFoot.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
        $pnlFoot.Padding = New-Object System.Windows.Forms.Padding(0, 8, 0, 0)
        $dlg.Controls.Add($pnlFoot)

        $btnClose = New-FlatButton -Text "Đóng" -BackColor $clrSlateBtn -Width 95 -Height 32
        $btnClose.Add_Click({ $dlg.Close() })
        $dlg.CancelButton = $btnClose
        $pnlFoot.Controls.Add($btnClose)

        if ($AllowCopy) {
            $btnCopyContent = New-FlatButton -Text "Sao chép vào Clipboard" -BackColor $clrBlue -Width 185 -Height 32
            $btnCopyContent.Add_Click({
                    [System.Windows.Forms.Clipboard]::SetText($BodyText)
                    AddLog "Đã sao chép nội dung vào Clipboard." "SUCCESS"
                }.GetNewClosure())
            $pnlFoot.Controls.Add($btnCopyContent)
        }

        try { $dlg.ShowDialog($form) | Out-Null }
        finally { $dlg.Dispose() }
    }

    # =====================================================
    # DATA SYNC & VIEW REFRESH FUNCTIONS
    # =====================================================
    function Sync-HistoryGrid {
        $gridHistory.Rows.Clear()
        if (-not $Context.HistoryFile) { return }
        $records = @(Get-WinLogHistory -HistoryFile $Context.HistoryFile -Last 40)
        foreach ($rec in $records) {
            $localDt = ConvertTo-WinLogLocalTime -Value $rec.TimeUtc
            $timeTxt = if ($localDt) { $localDt.ToString("yyyy-MM-dd HH:mm:ss") } else { [string]$rec.TimeUtc }
            $durTxt = if ($null -ne $rec.DurationSeconds) { "$($rec.DurationSeconds)s" } else { "--" }
            $resTxt = ConvertTo-WinLogExitCodeText -Code $rec.ExitCode
            $idx = $gridHistory.Rows.Add($timeTxt, $rec.Source, $rec.Mode, $rec.Collected, $rec.Uploaded, $rec.Queued, $durTxt, $resTxt)
            if ($null -ne $rec.ExitCode -and [int]$rec.ExitCode -eq 0) {
                $gridHistory.Rows[$idx].Cells["ResultText"].Style.ForeColor = $clrLime
            }
            elseif ($null -eq $rec.ExitCode -or [int]$rec.ExitCode -ge 20) {
                $gridHistory.Rows[$idx].Cells["ResultText"].Style.ForeColor = $clrAmber
            }
        }
    }

    function Sync-ArchiveGrid {
        $qCount = if (Test-Path -LiteralPath $Context.QueueDir) { @(Get-ChildItem -Path $Context.QueueDir -Filter "*.zip" -ErrorAction SilentlyContinue).Count } else { 0 }
        $quarCount = if (Test-Path -LiteralPath $Context.QuarantineDir) { @(Get-ChildItem -Path $Context.QuarantineDir -Filter "*.zip" -ErrorAction SilentlyContinue).Count } else { 0 }
        $qSizeMB = Get-WinLogQueueSizeMB -QueueDir $Context.QueueDir

        $btnViewQueue.Text = "Hàng chờ Queue ($qCount)"
        $btnViewQuarantine.Text = "Khu cách ly Quarantine ($quarCount)"
        $btnViewQueue.BackColor = if ($script:QueueViewMode -eq "Queue") { $clrBlue } else { $clrSlateBtn }
        $btnViewQuarantine.BackColor = if ($script:QueueViewMode -eq "Quarantine") { $clrAmber } else { $clrSlateBtn }

        $isQMode = ($script:QueueViewMode -eq "Queue")
        $cardArchive.Title.Text = if ($isQMode) { "DANH SÁCH GÓI LOG ĐANG CHỜ GỬI LẠI ($($Context.QueueDir))" } else { "DANH SÁCH GÓI LOG BỊ CÁCH LY DO QUÁ HẠN / QUÁ SỐ LẦN THỬ ($($Context.QuarantineDir))" }
        $btnArcRetryAll.Visible = $isQMode
        $btnArcRetryOne.Visible = $isQMode
        $btnArcRestore.Visible = (-not $isQMode)
        $btnArcDeleteOne.Text = if ($isQMode) { "Xóa gói chọn" } else { "Xóa / Dọn Cách ly" }

        $targetDir = if ($isQMode) { $Context.QueueDir } else { $Context.QuarantineDir }
        $gridArchive.Rows.Clear()
        if (Test-Path -LiteralPath $targetDir) {
            $zips = @(Get-ChildItem -Path $targetDir -Filter "*.zip" -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
            foreach ($z in $zips) {
                $kb = if ($z.Length -ge 1MB) { "$([math]::Round($z.Length / 1MB, 2)) MB" } else { "$([math]::Max(1, [math]::Round($z.Length / 1KB, 1))) KB" }
                $sidecar = [IO.Path]::ChangeExtension($z.FullName, ".queue.json")
                $meta = if (Test-Path -LiteralPath $sidecar -PathType Leaf) {
                    try { Get-Content -LiteralPath $sidecar -Raw | ConvertFrom-Json } catch { $null }
                }
                else { $null }

                $att = if ($meta -and $null -ne $meta.attempt) { $meta.attempt } else { 0 }
                $cDt = if ($meta -and $meta.createdUtc) { ConvertTo-WinLogLocalTime $meta.createdUtc } else { $z.CreationTime }
                $nDt = if ($meta -and $meta.nextAttemptUtc) { ConvertTo-WinLogLocalTime $meta.nextAttemptUtc } else { $null }
                $cStr = if ($cDt) { $cDt.ToString("MM-dd HH:mm:ss") } else { "--" }
                $nStr = if (-not $isQMode) { "Đã cách ly" } elseif ($nDt) { $nDt.ToString("HH:mm:ss") } else { "Sẵn sàng" }
                $errStr = if ($meta -and $meta.lastError) { [string]$meta.lastError } else { "" }

                $gridArchive.Rows.Add($z.Name, $kb, $att, $cStr, $nStr, $errStr) | Out-Null
            }
        }

        # Update KPI 2
        $kpi2.Val.Text = "$qCount chờ · $quarCount cách ly"
        $kpi2.Sub.Text = "Dung lượng Queue: $qSizeMB / $($Config.Queue.MaxSizeMB) MB"
        $kpi2.Val.ForeColor = if ($quarCount -gt 0) { $clrRed } elseif ($qCount -gt 0) { $clrAmber } else { $clrLime }
    }

    function Sync-SubscriptionsGrid {
        $gridSubs.Rows.Clear()
        $state = Read-CollectorState -StateFile $Context.StateFile
        foreach ($sub in $Config.Collection.Subscriptions) {
            $enabled = ($sub.Enabled -ne $false)
            $idsStr = if ($sub.EventIDs -and @($sub.EventIDs).Count -gt 0) { (@($sub.EventIDs) -join ", ") } else { "" }
            $ch = $sub.Channel
            $ckpt = if ($state.PSObject.Properties[$ch] -and $null -ne $state.$ch.LastRecordId) {
                [string]$state.$ch.LastRecordId
            }
            else { "Chưa có (0)" }
            $gridSubs.Rows.Add($enabled, $ch, $idsStr, $ckpt) | Out-Null
        }
    }

    function Sync-TaskSchedulerCard {
        $st = Get-WinLogScheduledTaskStatus
        $lblTaskState.Text = "Trạng thái: $($st.State)"
        $lblTaskState.ForeColor = if ($st.Exists) { $clrLime } else { $clrAmber }
        $lblTaskLast.Text = "Lần chạy gần nhất: " + $(if ($st.LastRunTime -and $st.LastRunTime.Year -gt 2000) { $st.LastRunTime.ToString("yyyy-MM-dd HH:mm:ss") } else { "Chưa chạy" })
        $lblTaskResult.Text = "Kết quả gần nhất: " + $(if ($null -ne $st.LastTaskResult -and $st.Exists) { ConvertTo-WinLogExitCodeText -Code $st.LastTaskResult } else { "--" })
        $lblTaskNext.Text = "Lần chạy kế tiếp: " + $(if ($st.NextRunTime -and $st.NextRunTime.Year -gt 2000) { $st.NextRunTime.ToString("yyyy-MM-dd HH:mm:ss") } else { "--" })

        if (-not $autoTimer.Enabled) {
            $kpi4.Val.Text = if ($st.Exists) { "TASK NGẦM" } else { "ĐANG TẮT" }
            $kpi4.Val.ForeColor = if ($st.Exists) { $clrCyan } else { $clrTextMuted }
            $kpi4.Sub.Text = "Task Scheduler: $($st.State)"
        }
    }

    function Sync-ReadinessBanner {
        $hasAdmin = Test-IsAdmin
        $hasUrl = (-not [string]::IsNullOrWhiteSpace($Config.Remote.EndpointUrl))
        $hasKey = (-not [string]::IsNullOrWhiteSpace($Config.Remote.ApiKey))

        $btnReadyElevate.Visible = (-not $hasAdmin)
        $btnReadySyncKey.Visible = (-not $hasKey)

        $issues = [System.Collections.Generic.List[string]]::new()
        if (-not $hasAdmin) { $issues.Add("Chưa có quyền Admin (kênh Security sẽ bị từ chối)") }
        if (-not $hasUrl)   { $issues.Add("Chưa cấu hình Logstash Endpoint URL") }
        if (-not $hasKey)   { $issues.Add("Chưa có Ingest API Key (hãy chạy ELK 1-Click hoặc Đồng bộ từ .env)") }

        if ($issues.Count -eq 0) {
            $pnlReadyStripe.BackColor = $clrGreen
            $lblReadyHeadline.Text = "✓ HỆ THỐNG ĐÃ ĐỦ ĐIỀU KIỆN CƠ BẢN ĐỂ THU THẬP & GỬI LOG"
            $lblReadyHeadline.ForeColor = $clrLime
            $lblReadyDetail.Text = "Nhấn 'Thu thập & Gửi ngay' bên dưới để chạy ngay, hoặc bật Hẹn giờ / Task ngầm ở mục 3."
        }
        else {
            $pnlReadyStripe.BackColor = $clrAmber
            $lblReadyHeadline.Text = "! CẦN HOÀN TẤT $($issues.Count) BƯỚC ĐỂ GỬI ELK (CÓ THỂ XEM TRƯỚC LOG Ở MỤC 2)"
            $lblReadyHeadline.ForeColor = $clrAmber
            $lblReadyDetail.Text = ($issues -join "   •   ")
        }
    }

    function Sync-DashboardView {
        $kpi3.Sub.Text = "$($Config.Remote.EndpointUrl)"
        Sync-ReadinessBanner
        Sync-ArchiveGrid
        Sync-HistoryGrid
        Sync-TaskSchedulerCard
    }

    function Invoke-PreflightUiCheck {
        param([bool]$SkipNetwork = $false)
        $enabledChs = @($Config.Collection.Subscriptions | Where-Object { $_.Enabled -ne $false } | ForEach-Object { $_.Channel })
        $report = Get-WinLogPreflightReport `
            -EndpointUrl $Config.Remote.EndpointUrl -User $Config.Remote.User `
            -ApiKey $Config.Remote.ApiKey -Channels $enabledChs -SkipNetwork:$SkipNetwork

        $gridPreflight.Rows.Clear()
        foreach ($r in $report.Items) {
            $stText = switch ($r.Status) {
                "OK"   { "✓ ĐẠT" }
                "WARN" { "! CẢNH BÁO" }
                default { "✕ LỖI" }
            }
            $rowIdx = $gridPreflight.Rows.Add($r.Item, $stText, $r.Detail, $r.Remediation)
            $cellClr = switch ($r.Status) {
                "OK"   { $clrLime }
                "WARN" { $clrAmber }
                default { [System.Drawing.Color]::FromArgb(248, 113, 113) }
            }
            $gridPreflight.Rows[$rowIdx].Cells["Status"].Style.ForeColor = $cellClr
        }

        $lblPreSummary.Text = "Tổng kết:  Đạt $($report.PassCount)   ·   Cảnh báo $($report.WarnCount)   ·   Cần xử lý $($report.FailCount)"
        $lblPreSummary.ForeColor = if ($report.FailCount -eq 0) { $clrLime } else { $clrAmber }

        if (-not $SkipNetwork) {
            $netRow = $report.Items | Where-Object { $_.Item -like "Kết nối Logstash*" } | Select-Object -First 1
            if ($netRow) {
                if ($netRow.Status -eq "OK") {
                    $kpi3.Val.Text = "ONLINE"
                    $kpi3.Val.ForeColor = $clrLime
                }
                else {
                    $kpi3.Val.Text = "OFFLINE"
                    $kpi3.Val.ForeColor = $clrRed
                }
            }
        }
        Sync-ReadinessBanner
    }

    # =====================================================
    # NON-BLOCKING BACKGROUND RUNNER (RUNSPACE)
    # =====================================================
    $bgPollTimer = New-Object System.Windows.Forms.Timer
    $bgPollTimer.Interval = 150

    function Start-BackgroundUiJob {
        param(
            [Parameter(Mandatory)][string]$BusyLabel,
            [Parameter(Mandatory)][scriptblock]$WorkerScript,
            [hashtable]$WorkerArgs = @{},
            [scriptblock]$OnComplete = $null
        )
        if ($script:IsBusy) {
            AddLog "Hệ thống đang xử lý tác vụ trước đó, vui lòng đợi giây lát..." "WARNING"
            return
        }

        $script:IsBusy = $true
        $lblAgentBadge.Text = "● $($BusyLabel.ToUpper())"
        $lblAgentBadge.ForeColor = $clrAmber
        $btnDashRunOnce.Enabled = $false
        $btnCollRunNow.Enabled = $false

        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $rs = [runspacefactory]::CreateRunspace($iss)
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        $srcBase = if ($Context.SrcBase) { $Context.SrcBase } else { (Resolve-Path (Join-Path $PSScriptRoot "..")).Path }
        $logQueue = $script:BgLogQueue
        $workText = $WorkerScript.ToString()

        $bootstrapText = @'
param($SrcDir, $DataDir, $QueueRef, $WorkBlockText, $ArgMap)
[void]$QueueRef
. (Join-Path $SrcDir "Utils\Logger.ps1")
. (Join-Path $SrcDir "Utils\Security.ps1")
. (Join-Path $SrcDir "Core\LogCollector.ps1")
. (Join-Path $SrcDir "Core\LogUploader.ps1")
. (Join-Path $SrcDir "Core\Orchestrator.ps1")
. (Join-Path $SrcDir "Utils\Helpers.ps1")

$sinkClosure = {
    param($Msg, $Lvl)
    $QueueRef.Enqueue([pscustomobject]@{ Message = $Msg; Level = $Lvl })
}.GetNewClosure()
Initialize-Logger -DataDir $DataDir -Sink $sinkClosure

$wb = [scriptblock]::Create($WorkBlockText)
& $wb @ArgMap
'@

        [void]$ps.AddScript($bootstrapText).AddArgument($srcBase).AddArgument($Context.DataDir).AddArgument($logQueue).AddArgument($workText).AddArgument($WorkerArgs)
        $asyncHandle = $ps.BeginInvoke()

        $script:ActiveJob = @{
            PowerShell = $ps
            Runspace   = $rs
            Handle     = $asyncHandle
            OnComplete = $OnComplete
        }
        $bgPollTimer.Start()
    }

    $bgPollTimer.Add_Tick({
            $logItem = $null
            while ($script:BgLogQueue.TryDequeue([ref]$logItem)) {
                $tNow = Get-Date -Format 'HH:mm:ss'
                $entryObj = [pscustomobject]@{ Time = $tNow; Level = $logItem.Level; Message = $logItem.Message }
                if ($script:LogEntries.Count -ge 600) { $script:LogEntries.RemoveAt(0) }
                $script:LogEntries.Add($entryObj)
                Format-ConsoleEntry -TimeStr $entryObj.Time -Level $entryObj.Level -Message $entryObj.Message
            }

            if ($null -ne $script:ActiveJob -and $script:ActiveJob.Handle.IsCompleted) {
                $bgPollTimer.Stop()
                $job = $script:ActiveJob
                $script:ActiveJob = $null
                $output = $null
                try {
                    $resCollection = $job.PowerShell.EndInvoke($job.Handle)
                    if ($resCollection -and $resCollection.Count -gt 0) {
                        $output = $resCollection[$resCollection.Count - 1]
                    }
                    foreach ($errRec in $job.PowerShell.Streams.Error) {
                        AddLog "Lỗi tác vụ nền: $($errRec.Exception.Message)" "ERROR"
                    }
                }
                catch {
                    AddLog "Ngoại lệ tác vụ nền: $($_.Exception.Message)" "ERROR"
                }
                finally {
                    $job.PowerShell.Dispose()
                    if ($job.Runspace) { $job.Runspace.Dispose() }
                    $script:IsBusy = $false
                    $btnDashRunOnce.Enabled = $true
                    $btnCollRunNow.Enabled = $true
                    Sync-TimerBannerState
                }

                # Drain any final log entries enqueued right as the worker finished
                while ($script:BgLogQueue.TryDequeue([ref]$logItem)) {
                    $tNow = Get-Date -Format 'HH:mm:ss'
                    $entryObj = [pscustomobject]@{ Time = $tNow; Level = $logItem.Level; Message = $logItem.Message }
                    if ($script:LogEntries.Count -ge 600) { $script:LogEntries.RemoveAt(0) }
                    $script:LogEntries.Add($entryObj)
                    Format-ConsoleEntry -TimeStr $entryObj.Time -Level $entryObj.Level -Message $entryObj.Message
                }

                if ($null -ne $job.OnComplete) {
                    & $job.OnComplete $output
                }
            }
        })

    # =====================================================
    # AUTO TIMER & LIVE COUNTDOWN (1s TICK)
    # =====================================================
    $autoTimer = New-Object System.Windows.Forms.Timer
    $autoTimer.Interval = 1000

    function Sync-TimerBannerState {
        if ($autoTimer.Enabled -and $null -ne $script:NextAutoRunUtc) {
            $remain = $script:NextAutoRunUtc - [DateTime]::UtcNow
            if ($remain.TotalSeconds -lt 0) { $remain = [TimeSpan]::Zero }
            $mmss = "{0:D2}:{1:D2}" -f [int][math]::Floor($remain.TotalMinutes), $remain.Seconds
            if (-not $script:IsBusy) {
                $lblAgentBadge.Text = "● TỰ ĐỘNG ($mmss)"
                $lblAgentBadge.ForeColor = $clrCyan
            }
            $lblLiveTimerState.Text = "Trạng thái: ĐANG CHẠY TỰ ĐỘNG"
            $lblLiveTimerState.ForeColor = $clrLime
            $lblLiveNextRun.Text = "Chạy chu kỳ tiếp theo sau: $mmss (mỗi $($numTimerMin.Value) phút)"
            $kpi4.Val.Text = "CÒN $mmss"
            $kpi4.Val.ForeColor = $clrCyan
            $kpi4.Sub.Text = "Hẹn giờ GUI: Mỗi $($numTimerMin.Value) phút"

            $btnDashStartAuto.Enabled = $false
            $btnDashStopAuto.Enabled = $true
            $btnAutoStart.Enabled = $false
            $btnAutoStop.Enabled = $true
        }
        else {
            if (-not $script:IsBusy) {
                $lblAgentBadge.Text = "● SẴN SÀNG"
                $lblAgentBadge.ForeColor = $clrLime
            }
            $lblLiveTimerState.Text = "Trạng thái: ĐANG TẮT"
            $lblLiveTimerState.ForeColor = $clrTextMuted
            $lblLiveNextRun.Text = "Đếm ngược lần chạy tiếp theo: Chưa kích hoạt"
            $btnDashStartAuto.Enabled = $true
            $btnDashStopAuto.Enabled = $false
            $btnAutoStart.Enabled = $true
            $btnAutoStop.Enabled = $false
            Sync-TaskSchedulerCard
        }
    }

    function Invoke-CycleInBackground {
        param([string]$Source = "Manual")
        $sTime = $null
        $eTime = $null
        $runMode = "continuous"

        if ($Source -eq "Manual") {
            if ($rbModeCustomRange.Checked) {
                if ($dtpFromDate.Value -gt $dtpToDate.Value) {
                    AddLog "Khoảng thời gian không hợp lệ: 'Từ' phải nhỏ hơn hoặc bằng 'Đến'." "ERROR"
                    return
                }
                $sTime = $dtpFromDate.Value.ToUniversalTime()
                $eTime = $dtpToDate.Value.ToUniversalTime()
                $runMode = "limited"
            }
            elseif ($rbModeLookback.Checked) {
                $mins = [int]$numLookbackMin.Value
                $eTime = [DateTime]::UtcNow
                $sTime = $eTime.AddMinutes(-$mins)
                $runMode = "limited"
            }
        }

        Start-BackgroundUiJob -BusyLabel "Đang thu thập..." `
            -WorkerArgs @{
                Ctx         = $Context
                Mode        = $runMode
                Start       = $sTime
                End         = $eTime
                RetryBefore = [bool]$chkRetryBefore.Checked
                Src         = $Source
            } `
            -WorkerScript {
                param($Ctx, $Mode, $Start, $End, $RetryBefore, $Src)
                Invoke-WinLogCollectorCycle -Context $Ctx -Mode $Mode -StartTime $Start -EndTime $End -RetryQueueBefore $RetryBefore -Source $Src
            } `
            -OnComplete {
                param($res)
                if ($res) {
                    $kpi1.Val.Text = [string]$res.Collected
                    $kpi1.Sub.Text = "Gửi: $($res.Uploaded) · Queue: $($res.Queued) ($($res.DurationSeconds)s)"
                    if ($res.Uploaded -gt 0) {
                        $kpi3.Val.Text = "ONLINE"
                        $kpi3.Val.ForeColor = $clrLime
                    }
                    elseif ($res.ExitCode -eq 40) {
                        $kpi3.Val.Text = "OFFLINE / LỖI"
                        $kpi3.Val.ForeColor = $clrRed
                    }
                }
                Sync-DashboardView
                Sync-SubscriptionsGrid
            }
    }

    $autoTimer.Add_Tick({
            if ($null -eq $script:NextAutoRunUtc) { return }
            if ([DateTime]::UtcNow -ge $script:NextAutoRunUtc -and -not $script:IsBusy) {
                $script:NextAutoRunUtc = [DateTime]::UtcNow.AddMinutes([int]$numTimerMin.Value)
                Invoke-CycleInBackground -Source "Timer"
            }
            Sync-TimerBannerState
        })

    $actionStartAuto = {
        $script:NextAutoRunUtc = [DateTime]::UtcNow.AddMinutes([int]$numTimerMin.Value)
        $autoTimer.Start()
        Sync-TimerBannerState
        AddLog "Đã bật hẹn giờ tự động mỗi $($numTimerMin.Value) phút." "SUCCESS"
    }

    $actionStopAuto = {
        $autoTimer.Stop()
        $script:NextAutoRunUtc = $null
        Sync-TimerBannerState
        AddLog "Đã dừng hẹn giờ tự động trên giao diện." "WARNING"
    }

    # =====================================================
    # SYSTEM TRAY (NOTIFYICON)
    # =====================================================
    $trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $miOpen = $trayMenu.Items.Add("Mở bảng điều khiển")
    $miRun  = $trayMenu.Items.Add("Thu thập & Gửi ngay")
    [void]$trayMenu.Items.Add("-")
    $miExit = $trayMenu.Items.Add("Thoát hẳn WinLogCollector")

    $notifyIcon = New-Object System.Windows.Forms.NotifyIcon
    $notifyIcon.Icon = [System.Drawing.SystemIcons]::Shield
    $notifyIcon.Text = "WinLogCollector Agent"
    $notifyIcon.ContextMenuStrip = $trayMenu
    $notifyIcon.Visible = $false

    $restoreFromTray = {
        $form.Show()
        $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
        $form.Activate()
        $notifyIcon.Visible = $false
    }
    $notifyIcon.Add_DoubleClick($restoreFromTray)
    $miOpen.Add_Click($restoreFromTray)
    $miRun.Add_Click({ Invoke-CycleInBackground -Source "Manual" })
    $miExit.Add_Click({
            $script:ForceExit = $true
            $form.Close()
        })

    # =====================================================
    # WIRE ALL USER ACTIONS & CONVENIENCE BUTTONS
    # =====================================================
    function Invoke-SelfElevation {
        $mainPath = if ($Context.MainScriptPath -and (Test-Path -LiteralPath $Context.MainScriptPath)) {
            $Context.MainScriptPath
        }
        else {
            Join-Path $PSScriptRoot "..\..\Main.ps1"
        }
        $cfgArg = if ($Context.ConfigPath) { " -ConfigPath `"$($Context.ConfigPath)`"" } else { "" }
        try {
            Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$mainPath`"$cfgArg" -ErrorAction Stop
            $script:ForceExit = $true
            $form.Close()
        }
        catch {
            AddLog "Không thể nâng quyền Administrator: $($_.Exception.Message)" "WARNING"
        }
    }

    function Open-SafeTarget {
        param([string]$Target)
        try { Start-Process $Target | Out-Null }
        catch { AddLog "Không thể mở '$Target': $($_.Exception.Message)" "ERROR" }
    }

    # Header & Console Tools
    $btnHdrElevate.Add_Click({ Invoke-SelfElevation })
    $btnReadyElevate.Add_Click({ Invoke-SelfElevation })
    $btnPreFixElevate.Add_Click({ Invoke-SelfElevation })
    $btnHdrOpenData.Add_Click({ Open-SafeTarget $Context.DataDir })
    $btnHdrKibana.Add_Click({ Open-SafeTarget $txtKibanaUrl.Text.Trim() })
    $btnToolOpenKibana.Add_Click({ Open-SafeTarget $txtKibanaUrl.Text.Trim() })

    $btnLogClear.Add_Click({
            $script:LogEntries.Clear()
            $script:LogBox.Clear()
        })
    $btnLogCopy.Add_Click({
            if ($script:LogBox.TextLength -gt 0) {
                [System.Windows.Forms.Clipboard]::SetText($script:LogBox.Text)
                AddLog "Đã sao chép toàn bộ nhật ký vào Clipboard." "SUCCESS"
            }
        })
    $btnLogOpenFile.Add_Click({
            $lf = Get-WinLogFilePath
            if ($lf -and (Test-Path -LiteralPath $lf)) { Open-SafeTarget $lf }
            else { Open-SafeTarget (Join-Path $Context.DataDir "Logs") }
        })
    $btnLogFilter.Add_Click({
            if ($script:LogFilterMode -eq "ALL") {
                $script:LogFilterMode = "WARN_ERR"
                $btnLogFilter.Text = "Lọc: Chỉ Lỗi/Cảnh báo"
                $btnLogFilter.BackColor = $clrAmber
            }
            else {
                $script:LogFilterMode = "ALL"
                $btnLogFilter.Text = "Lọc: Tất cả"
                $btnLogFilter.BackColor = $clrSlateBtn
            }
            Sync-ConsoleFilter
        })

    # Dashboard Shortcuts
    $btnDashRunOnce.Add_Click({ Invoke-CycleInBackground -Source "Manual" })
    $btnCollRunNow.Add_Click({ Invoke-CycleInBackground -Source "Manual" })
    $btnDashStartAuto.Add_Click($actionStartAuto)
    $btnDashStopAuto.Add_Click($actionStopAuto)
    $btnAutoStart.Add_Click($actionStartAuto)
    $btnAutoStop.Add_Click($actionStopAuto)
    $btnRefreshHistory.Add_Click({ Sync-HistoryGrid })
    $btnDashGoPreview.Add_Click({
            Select-NavPage -PageIndex 1
            Sync-SubscriptionsGrid
        })
    $btnDashPreflight.Add_Click({
            Select-NavPage -PageIndex 5
            Invoke-PreflightUiCheck -SkipNetwork:$false
        })
    $btnReadyIngest.Add_Click({ Select-NavPage -PageIndex 3 })
    $btnPreFixOpenElk.Add_Click({ Select-NavPage -PageIndex 3 })

    # Page 1: Presets, Channel Picker, EventID Picker, Checkpoint Reset, Preview & Export
    function Set-PresetToGrid {
        param([string]$PresetName, [string]$Label)
        $Config.Collection.Subscriptions = Get-WinLogSubscriptionPreset -PresetName $PresetName
        Sync-SubscriptionsGrid
        AddLog "Đã nạp bộ mẫu '$Label' vào bảng. Nhấn 'Lưu danh sách kênh' nếu muốn lưu cố định." "INFO"
    }
    $btnPresetDefault.Add_Click({ Set-PresetToGrid -PresetName "Default" -Label "Mặc định" })
    $btnPresetSoc.Add_Click({ Set-PresetToGrid -PresetName "SecuritySOC" -Label "Bảo mật SOC" })
    $btnPresetPs.Add_Click({ Set-PresetToGrid -PresetName "PowerShellFocus" -Label "PowerShell" })
    $btnPresetSysApp.Add_Click({ Set-PresetToGrid -PresetName "SystemAndApp" -Label "Hệ thống & App" })

    $btnSubAddChan.Add_Click({
            $chText = $cmbChannelPicker.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($chText)) { return }
            foreach ($r in $gridSubs.Rows) {
                if ([string]$r.Cells["Channel"].Value -eq $chText) {
                    AddLog "Kênh '$chText' đã có sẵn trong danh sách." "WARNING"
                    return
                }
            }
            $gridSubs.Rows.Add($true, $chText, "", "Chưa có (0)") | Out-Null
        })

    $btnSubPickIds.Add_Click({
            if ($gridSubs.SelectedRows.Count -eq 0) {
                AddLog "Hãy chọn 1 dòng kênh trong bảng trước khi chọn Event ID mẫu." "WARNING"
                return
            }
            $selRow = $gridSubs.SelectedRows[0]
            $ch = [string]$selRow.Cells["Channel"].Value
            $curIds = [string]$selRow.Cells["EventIDs"].Value

            # Open custom Event ID picker dialog (PS 5.1 compatible)
            $dlg = New-Object System.Windows.Forms.Form
            $dlg.Text = "Chọn nhanh Event ID phổ biến — Kênh: $ch"
            $dlg.Size = New-Object System.Drawing.Size(720, 480)
            $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
            $dlg.BackColor = $clrBgApp
            $dlg.ForeColor = $clrTextPrimary
            $dlg.Font = $fontBase
            $dlg.Padding = New-Object System.Windows.Forms.Padding(12)

            $existingSet = @{}
            foreach ($tok in ($curIds -split ',')) {
                $n = 0
                if ([int]::TryParse($tok.Trim(), [ref]$n) -and $n -gt 0) { $existingSet[$n] = $true }
            }

            $gRef = New-DarkGrid -ReadOnly $false
            $cPick = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
            $cPick.Name = "Pick"; $cPick.HeaderText = "Chọn"; $cPick.FillWeight = 45
            $cId   = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
            $cId.Name = "EventId"; $cId.HeaderText = "Event ID"; $cId.ReadOnly = $true; $cId.FillWeight = 65
            $cCh   = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
            $cCh.Name = "Channel"; $cCh.HeaderText = "Kênh gợi ý"; $cCh.ReadOnly = $true; $cCh.FillWeight = 135
            $cDesc = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
            $cDesc.Name = "Desc"; $cDesc.HeaderText = "Ý nghĩa sự kiện"; $cDesc.ReadOnly = $true; $cDesc.FillWeight = 230
            [void]$gRef.Columns.Add($cPick)
            [void]$gRef.Columns.Add($cId)
            [void]$gRef.Columns.Add($cCh)
            [void]$gRef.Columns.Add($cDesc)

            $refs = Get-CommonWinEventIdReference
            $sortedRefs = @($refs | Sort-Object @{ Expression = { if ($_.Channel -eq $ch) { 0 } else { 1 } } }, EventId)
            foreach ($itemRef in $sortedRefs) {
                $gRef.Rows.Add([bool]$existingSet[$itemRef.EventId], $itemRef.EventId, $itemRef.Channel, $itemRef.Description) | Out-Null
            }
            $dlg.Controls.Add($gRef)

            $pFoot = New-Object System.Windows.Forms.FlowLayoutPanel
            $pFoot.Dock = [System.Windows.Forms.DockStyle]::Bottom
            $pFoot.Height = 42
            $pFoot.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
            $pFoot.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
            $dlg.Controls.Add($pFoot)

            $bCancel = New-FlatButton -Text "Hủy" -BackColor $clrSlateBtn -Width 90 -Height 32
            $bCancel.Add_Click({ $dlg.Close() })
            $dlg.CancelButton = $bCancel
            $bClearAll = New-FlatButton -Text "Lấy Tất cả (Xóa lọc)" -BackColor $clrSlateBtn -Width 160 -Height 32
            $bClearAll.Add_Click({
                    $selRow.Cells["EventIDs"].Value = ""
                    $dlg.Close()
                })
            $bOk = New-FlatButton -Text "Áp dụng vào dòng chọn" -BackColor $clrGreen -Width 185 -Height 32
            $bOk.Add_Click({
                    $gRef.EndEdit() | Out-Null
                    $picked = [System.Collections.Generic.List[int]]::new()
                    foreach ($rr in $gRef.Rows) {
                        if ([bool]$rr.Cells["Pick"].Value) { $picked.Add([int]$rr.Cells["EventId"].Value) }
                    }
                    foreach ($oldK in $existingSet.Keys) {
                        $inCat = @($refs | Where-Object { $_.EventId -eq $oldK }).Count -gt 0
                        if (-not $inCat -and -not $picked.Contains($oldK)) { $picked.Add($oldK) }
                    }
                    $selRow.Cells["EventIDs"].Value = ($picked.ToArray() -join ", ")
                    $dlg.Close()
                })
            $pFoot.Controls.AddRange(@($bCancel, $bClearAll, $bOk))

            try { $dlg.ShowDialog($form) | Out-Null }
            finally { $dlg.Dispose() }
        })

    $btnSubRemove.Add_Click({
            if ($gridSubs.SelectedRows.Count -gt 0) {
                $gridSubs.Rows.RemoveAt($gridSubs.SelectedRows[0].Index)
            }
        })

    $btnSubResetCkpt.Add_Click({
            if ($gridSubs.SelectedRows.Count -eq 0) {
                AddLog "Hãy chọn 1 dòng kênh để đặt lại Checkpoint." "WARNING"
                return
            }
            $ch = [string]$gridSubs.SelectedRows[0].Cells["Channel"].Value
            if (Clear-WinLogCollectorCheckpoint -StateFile $Context.StateFile -Channel $ch) {
                AddLog "Đã đặt lại Checkpoint về 0 cho kênh '$ch'." "SUCCESS"
                Sync-SubscriptionsGrid
            }
            else {
                AddLog "Kênh '$ch' chưa có Checkpoint nào được lưu." "INFO"
            }
        })

    function Read-SubscriptionsFromGrid {
        $gridSubs.EndEdit() | Out-Null
        $list = [System.Collections.Generic.List[object]]::new()
        $badTokens = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $gridSubs.Rows) {
            $ch = ([string]$row.Cells["Channel"].Value).Trim()
            if ([string]::IsNullOrWhiteSpace($ch)) { continue }
            $enabled = [bool]$row.Cells["Enabled"].Value
            $idsRaw = [string]$row.Cells["EventIDs"].Value
            $ids = [System.Collections.Generic.List[int]]::new()
            if (-not [string]::IsNullOrWhiteSpace($idsRaw)) {
                foreach ($tok in ($idsRaw -split ',')) {
                    $tr = $tok.Trim()
                    if ([string]::IsNullOrWhiteSpace($tr)) { continue }
                    $parsed = 0
                    if ([int]::TryParse($tr, [ref]$parsed) -and $parsed -ge 0) {
                        if (-not $ids.Contains($parsed)) { $ids.Add($parsed) }
                    }
                    else {
                        $badTokens.Add("${ch}: '$tr'")
                    }
                }
            }
            $list.Add(@{ Channel = $ch; Enabled = $enabled; EventIDs = $ids.ToArray() })
        }
        return @{ Subs = $list.ToArray(); Errors = $badTokens.ToArray() }
    }

    $btnSubSave.Add_Click({
            $parsedSubs = Read-SubscriptionsFromGrid
            if ($parsedSubs.Errors.Count -gt 0) {
                AddLog "Event ID không hợp lệ: $($parsedSubs.Errors -join ', '). Chỉ nhập số nguyên không âm." "ERROR"
                return
            }
            if ($parsedSubs.Subs.Count -eq 0) {
                AddLog "Danh sách phải có ít nhất 1 kênh Event Log." "ERROR"
                return
            }
            $Config.Collection.Subscriptions = $parsedSubs.Subs
            Save-GuiConfiguration | Out-Null
            Sync-SubscriptionsGrid
            Sync-ReadinessBanner
        })

    # Live Preview & Export
    $btnPreviewLoad.Add_Click({
            $ch = "Application"
            $ids = @()
            if ($gridSubs.SelectedRows.Count -gt 0) {
                $sel = $gridSubs.SelectedRows[0]
                $ch = ([string]$sel.Cells["Channel"].Value).Trim()
                $idsTxt = [string]$sel.Cells["EventIDs"].Value
                if (-not [string]::IsNullOrWhiteSpace($idsTxt)) {
                    $ids = @(foreach ($t in ($idsTxt -split ',')) {
                            $n = 0
                            if ([int]::TryParse($t.Trim(), [ref]$n) -and $n -ge 0) { $n }
                        })
                }
            }
            AddLog "Đang tải xem trước 30 sự kiện mới nhất từ kênh '$ch'..." "INFO"
            $prev = Get-WinLogRecentPreview -Channel $ch -EventIDs $ids -MaxEvents 30
            $gridPreview.Rows.Clear()
            if (-not $prev.Success) {
                AddLog "Không thể đọc kênh '$ch': $($prev.Error)" "ERROR"
                return
            }
            $script:PreviewCache = @($prev.Events)
            foreach ($evItem in $script:PreviewCache) {
                $dtLoc = ConvertTo-WinLogLocalTime $evItem.TimeCreatedUtc
                $tDisp = if ($dtLoc) { $dtLoc.ToString("yyyy-MM-dd HH:mm:ss") } else { [string]$evItem.TimeCreatedUtc }
                $gridPreview.Rows.Add($tDisp, $evItem.Channel, $evItem.EventId, $evItem.Level, $evItem.Provider, $evItem.Summary) | Out-Null
            }
            AddLog "Đã tải $($script:PreviewCache.Count) sự kiện mới nhất của kênh '$ch'. Nhấp đúp dòng bất kỳ để xem JSON chi tiết." "SUCCESS"
        })

    $gridPreview.Add_CellDoubleClick({
            param($s, $evArgs)
            [void]$s
            if ($evArgs.RowIndex -lt 0 -or $evArgs.RowIndex -ge $script:PreviewCache.Count) { return }
            $item = $script:PreviewCache[$evArgs.RowIndex]
            $jsonPretty = ConvertTo-Json -InputObject $item.FullObject -Depth 6
            Show-DetailDialog -DialogTitle "Chi tiết Sự kiện — RecordId $($item.RecordId) (EventId $($item.EventId))" -BodyText $jsonPretty -AllowCopy
        })

    function Invoke-PreviewExport {
        param([string]$Format)
        if (-not $script:PreviewCache -or $script:PreviewCache.Count -eq 0) {
            AddLog "Hãy bấm 'Xem trước kênh chọn' để tải dữ liệu trước khi xuất file." "WARNING"
            return
        }
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $ext = $Format.ToLowerInvariant()
        $sfd.Filter = if ($Format -eq "CSV") { "CSV Files (*.csv)|*.csv" } else { "JSON Lines (*.jsonl)|*.jsonl" }
        $sfd.FileName = "winlog_preview_$(Get-Date -Format 'yyyyMMdd_HHmmss').$ext"
        try {
            if ($sfd.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
                $exp = Export-WinLogLocalReport -Events $script:PreviewCache -OutputPath $sfd.FileName -Format $Format
                if ($exp.Success) {
                    AddLog "Đã xuất $($exp.Count) sự kiện ra file: $($exp.Path)" "SUCCESS"
                }
            }
        }
        finally { $sfd.Dispose() }
    }
    $btnExportCsv.Add_Click({ Invoke-PreviewExport -Format "CSV" })
    $btnExportJsonl.Add_Click({ Invoke-PreviewExport -Format "JSONL" })

    # Page 2: Automation & Task Scheduler
    $btnSaveAuto.Add_Click({
            $Config.Collection.DefaultIntervalMinutes = [int]$numTimerMin.Value
            $Config.Collection.AutoStartTimer = [bool]$chkAutoStart.Checked
            $Config.Collection.RetryQueueBefore = [bool]$chkRetryBefore.Checked
            $Config.Ui.MinimizeToTray = [bool]$chkMinToTray.Checked
            Save-GuiConfiguration | Out-Null
            Sync-TimerBannerState
        })

    $btnTaskRefresh.Add_Click({ Sync-TaskSchedulerCard })
    $btnTaskRegister.Add_Click({
            $mainScript = if ($Context.MainScriptPath) { $Context.MainScriptPath } else { Join-Path $PSScriptRoot "..\..\Main.ps1" }
            $cfgFile = if ($Context.ConfigPath) { $Context.ConfigPath } else { Join-Path $PSScriptRoot "..\..\config.json" }
            $reg = Register-WinLogScheduledTask -MainScriptPath $mainScript -ConfigPath $cfgFile -IntervalMinutes ([int]$numTimerMin.Value)
            if ($reg.Success) {
                AddLog "Đã đăng ký Windows Scheduled Task chạy ngầm mỗi $($numTimerMin.Value) phút dưới quyền SYSTEM." "SUCCESS"
            }
            else {
                AddLog "Đăng ký Task thất bại: $($reg.Error)" "ERROR"
            }
            Sync-TaskSchedulerCard
        })
    $btnTaskRunNow.Add_Click({
            $stNow = Start-WinLogScheduledTaskNow
            if ($stNow.Success) {
                AddLog "Đã kích hoạt chạy thử Scheduled Task nền. Nhấn 'Làm mới' ở Lịch sử sau vài giây để xem kết quả." "SUCCESS"
            }
            else {
                AddLog "Không thể chạy thử Task: $($stNow.Error)" "ERROR"
            }
            Sync-TaskSchedulerCard
        })
    $btnTaskUnregister.Add_Click({
            $unreg = Unregister-WinLogScheduledTask
            AddLog $unreg.Message $(if ($unreg.Success) { "SUCCESS" } else { "ERROR" })
            Sync-TaskSchedulerCard
        })

    # Page 3: Logstash HTTP Ingest, API Key & ELK 1-Click Tools
    function Get-RepoRootUi {
        if ($Context.MainScriptPath) { return (Split-Path -Path $Context.MainScriptPath -Parent) }
        return (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
    }

    function Read-ValidTimeoutUi {
        $t = 0
        if ([int]::TryParse($txtIngestTimeout.Text.Trim(), [ref]$t) -and $t -ge 1 -and $t -le 300) { return $t }
        return $null
    }

    function Sync-IngestInputsFromConfig {
        $txtIngestUrl.Text = [string]$Config.Remote.EndpointUrl
        $txtIngestUser.Text = [string]$Config.Remote.User
        $txtIngestApiKey.Text = [string]$Config.Remote.ApiKey
        $txtIngestTimeout.Text = [string]$Config.Remote.TimeoutSeconds
        $chkAllowInsecureHttp.Checked = ($Config.Remote.AllowInsecureHttp -ne $false)
        $txtKibanaUrl.Text = [string]$Config.Ui.KibanaUrl
    }

    $btnToggleApiKey.Add_Click({
            $txtIngestApiKey.UseSystemPasswordChar = (-not $txtIngestApiKey.UseSystemPasswordChar)
            $btnToggleApiKey.Text = if ($txtIngestApiKey.UseSystemPasswordChar) { "Hiện" } else { "Ẩn" }
        })

    $btnCopyApiKey.Add_Click({
            $kVal = $txtIngestApiKey.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($kVal)) {
                AddLog "Chưa có API Key để sao chép." "WARNING"
                return
            }
            [System.Windows.Forms.Clipboard]::SetText($kVal)
            AddLog "Đã sao chép Ingest API Key vào Clipboard." "SUCCESS"
        })

    $btnIngestFillLocal.Add_Click({
            $txtIngestUrl.Text = "http://127.0.0.1:8080"
            $txtIngestUser.Text = "winlog"
            $txtIngestTimeout.Text = "15"
            $txtKibanaUrl.Text = "http://127.0.0.1:5601"
            $chkAllowInsecureHttp.Checked = $true
            AddLog "Đã điền thông số mặc định cho ELK Local (Logstash HTTP http://127.0.0.1:8080)." "INFO"
        })

    $btnIngestSave.Add_Click({
            $tVal = Read-ValidTimeoutUi
            if ($null -eq $tVal) {
                AddLog "Timeout phải là số nguyên từ 1 đến 300 giây." "ERROR"
                return
            }
            $uVal = $txtIngestUrl.Text.Trim()
            $uriCheck = $null
            if ([string]::IsNullOrWhiteSpace($uVal) -or -not [System.Uri]::TryCreate($uVal, [System.UriKind]::Absolute, [ref]$uriCheck) -or $uriCheck.Scheme -notin @('http', 'https')) {
                AddLog "Endpoint URL phải là địa chỉ http:// hoặc https:// hợp lệ." "ERROR"
                return
            }
            if ([string]::IsNullOrWhiteSpace($txtIngestUser.Text)) {
                AddLog "Username không được để trống." "ERROR"
                return
            }
            $Config.Remote.EndpointUrl = $uVal
            $Config.Remote.User = $txtIngestUser.Text.Trim()
            $Config.Remote.ApiKey = $txtIngestApiKey.Text.Trim()
            $Config.Remote.TimeoutSeconds = $tVal
            $Config.Remote.AllowInsecureHttp = [bool]$chkAllowInsecureHttp.Checked
            $Config.Ui.KibanaUrl = $txtKibanaUrl.Text.Trim()
            if (Save-GuiConfiguration) {
                Sync-DashboardView
            }
        })

    $btnIngestTestTcp.Add_Click({
            $uVal = $txtIngestUrl.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($uVal)) {
                AddLog "Endpoint URL không được để trống." "ERROR"
                return
            }
            Start-BackgroundUiJob -BusyLabel "Kiểm tra TCP..." `
                -WorkerArgs @{ Url = $uVal } `
                -WorkerScript { param($Url) Test-IngestConnectivity -EndpointUrl $Url -TimeoutMs 3000 } `
                -OnComplete {
                    param($ok)
                    if ($ok) {
                        AddLog "[TCP OK] Máy chủ Logstash tại $($txtIngestUrl.Text.Trim()) đang lắng nghe!" "SUCCESS"
                        $kpi3.Val.Text = "ONLINE"
                        $kpi3.Val.ForeColor = $clrLime
                    }
                    else {
                        AddLog "[TCP LỖI] Không thể kết nối tới $($txtIngestUrl.Text.Trim()). Hãy chạy setup-elk.ps1 hoặc kiểm tra Docker." "ERROR"
                        $kpi3.Val.Text = "OFFLINE"
                        $kpi3.Val.ForeColor = $clrRed
                    }
                }
        })

    $btnIngestTestAuth.Add_Click({
            $tVal = Read-ValidTimeoutUi
            if ($null -eq $tVal) { $tVal = 10 }
            Start-BackgroundUiJob -BusyLabel "Thử xác thực API Key..." `
                -WorkerArgs @{
                    Url   = $txtIngestUrl.Text.Trim()
                    U     = $txtIngestUser.Text.Trim()
                    Key   = $txtIngestApiKey.Text.Trim()
                    T     = $tVal
                    Allow = [bool]$chkAllowInsecureHttp.Checked
                } `
                -WorkerScript {
                    param($Url, $U, $Key, $T, $Allow)
                    Test-IngestAuth -EndpointUrl $Url -User $U -ApiKey $Key -TimeoutSeconds $T -AllowInsecureHttp $Allow
                } `
                -OnComplete {
                    param($authRes)
                    if ($authRes -and $authRes.Success) {
                        AddLog "[INGEST AUTH OK] Kết nối & xác thực API Key với Logstash HTTP (HTTP $($authRes.StatusCode)) thành công!" "SUCCESS"
                        $kpi3.Val.Text = "ONLINE"
                        $kpi3.Val.ForeColor = $clrLime
                    }
                    else {
                        $errTxt = if ($authRes) { $authRes.Error } else { "Không xác định" }
                        AddLog "[INGEST AUTH LỖI] $errTxt" "ERROR"
                        $kpi3.Val.Text = "LỖI XÁC THỰC"
                        $kpi3.Val.ForeColor = $clrRed
                    }
                }
        })

    $actionSyncEnvKey = {
        $envPath = Join-Path (Get-RepoRootUi) "deploy\elk\.env"
        $envCfg = Get-WinLogElkEnvConfig -EnvFilePath $envPath
        if (-not $envCfg.Exists -or [string]::IsNullOrWhiteSpace($envCfg.ApiKey)) {
            AddLog "Không tìm thấy WINLOG_API_KEY trong '$envPath'. Hãy bấm 'Chạy cài đặt ELK 1-Click' hoặc 'Tạo API Key mới'." "WARNING"
            return
        }
        $Config.Remote.EndpointUrl = "http://127.0.0.1:$($envCfg.IngestPort)"
        $Config.Remote.User = $envCfg.User
        $Config.Remote.ApiKey = $envCfg.ApiKey
        $Config.Ui.KibanaUrl = "http://127.0.0.1:$($envCfg.KibanaPort)"
        Sync-IngestInputsFromConfig
        if (Save-GuiConfiguration) {
            AddLog "Đã đồng bộ API Key và cổng từ deploy/elk/.env vào config.json." "SUCCESS"
            Sync-DashboardView
        }
    }
    $btnToolSyncEnvKey.Add_Click($actionSyncEnvKey)
    $btnReadySyncKey.Add_Click($actionSyncEnvKey)
    $btnPreFixSyncKey.Add_Click($actionSyncEnvKey)

    $btnToolGenApiKey.Add_Click({
            $newKey = New-WinLogApiKey
            $envPath = Join-Path (Get-RepoRootUi) "deploy\elk\.env"
            $uName = if ([string]::IsNullOrWhiteSpace($txtIngestUser.Text)) { "winlog" } else { $txtIngestUser.Text.Trim() }
            try {
                Save-WinLogElkEnvConfig -EnvFilePath $envPath -ApiKey $newKey -User $uName | Out-Null
                $Config.Remote.ApiKey = $newKey
                $Config.Remote.User = $uName
                $txtIngestApiKey.Text = $newKey
                Save-GuiConfiguration | Out-Null
                Sync-DashboardView
                AddLog "Đã tạo API Key 256-bit mới và ghi đồng bộ sang deploy/elk/.env & config.json. Hãy chạy lại setup-elk.ps1 để Logstash áp dụng khóa mới." "SUCCESS"
            }
            catch {
                AddLog "Không thể tạo API Key: $($_.Exception.Message)" "ERROR"
            }
        })

    $btnToolReloadCfg.Add_Click({
            $cfgPath = if ($Context.ConfigPath) { $Context.ConfigPath } else { Join-Path (Get-RepoRootUi) "config.json" }
            try {
                $reloaded = Import-WinLogConfig -Path $cfgPath
                foreach ($k in $reloaded.Keys) { $Config[$k] = $reloaded[$k] }
                Sync-IngestInputsFromConfig
                Sync-SubscriptionsGrid
                Sync-DashboardView
                AddLog "Đã tải lại cấu hình mới nhất từ: $cfgPath" "SUCCESS"
            }
            catch {
                AddLog "Không thể tải lại cấu hình: $($_.Exception.Message)" "ERROR"
            }
        })

    $btnToolRunElkSetup.Add_Click({
            $setupScript = Join-Path (Get-RepoRootUi) "setup-elk.ps1"
            if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
                AddLog "Không tìm thấy setup-elk.ps1 tại: $setupScript" "ERROR"
                return
            }
            try {
                Start-Process powershell.exe -ArgumentList "-NoExit -ExecutionPolicy Bypass -File `"$setupScript`"" -ErrorAction Stop
                AddLog "Đã mở cửa sổ PowerShell chạy cài đặt ELK 1-Click. Sau khi xong, bấm 'Tải lại config.json' để cập nhật API Key." "INFO"
            }
            catch {
                AddLog "Không thể khởi chạy setup-elk.ps1: $($_.Exception.Message)" "WARNING"
            }
        })

    # Page 4: Queue & Quarantine Management
    $btnViewQueue.Add_Click({
            $script:QueueViewMode = "Queue"
            Sync-ArchiveGrid
        })
    $btnViewQuarantine.Add_Click({
            $script:QueueViewMode = "Quarantine"
            Sync-ArchiveGrid
        })
    $btnSaveQueueCfg.Add_Click({
            $Config.Queue.MaxSizeMB = [int]$numQueueMaxMB.Value
            $Config.Queue.MaxAttempts = [int]$numQueueMaxAtt.Value
            $Config.Queue.MaxAgeDays = [int]$numQueueMaxDays.Value
            Save-GuiConfiguration | Out-Null
            Sync-ArchiveGrid
        })
    $btnArcOpenFolder.Add_Click({
            $dir = if ($script:QueueViewMode -eq "Queue") { $Context.QueueDir } else { $Context.QuarantineDir }
            Open-SafeTarget $dir
        })

    $btnArcRetryAll.Add_Click({
            Start-BackgroundUiJob -BusyLabel "Gửi lại hàng chờ..." `
                -WorkerArgs @{ Ctx = $Context } `
                -WorkerScript {
                    param($Ctx)
                    [void](Reset-WinLogQueueBackoff -QueueDir $Ctx.QueueDir)
                    $c = $Ctx.Config
                    Invoke-WinLogQueueRetry -QueueDir $Ctx.QueueDir -QuarantineDir $Ctx.QuarantineDir `
                        -EndpointUrl $c.Remote.EndpointUrl -User $c.Remote.User -ApiKey $c.Remote.ApiKey `
                        -TimeoutSeconds $c.Remote.TimeoutSeconds -AllowInsecureHttp ($c.Remote.AllowInsecureHttp -ne $false) `
                        -MaxSizeMB $c.Queue.MaxSizeMB -MaxAttempts $c.Queue.MaxAttempts -MaxAgeDays $c.Queue.MaxAgeDays
                } `
                -OnComplete {
                    param($r)
                    if ($r) {
                        AddLog "Hoàn tất gửi lại Queue: Đã gửi=$($r.Sent), Lỗi=$($r.Failed), Cách ly=$($r.Quarantined)" "INFO"
                    }
                    Sync-ArchiveGrid
                }
        })

    $btnArcRetryOne.Add_Click({
            if ($gridArchive.SelectedRows.Count -eq 0) {
                AddLog "Hãy chọn 1 gói .zip trong bảng để gửi lại." "WARNING"
                return
            }
            $fName = [string]$gridArchive.SelectedRows[0].Cells["FileName"].Value
            $fullZip = Join-Path $Context.QueueDir $fName
            if (-not (Test-Path -LiteralPath $fullZip -PathType Leaf)) { return }
            Start-BackgroundUiJob -BusyLabel "Đang gửi $fName..." `
                -WorkerArgs @{ Z = $fullZip; F = $fName; Cfg = $Config } `
                -WorkerScript {
                    param($Z, $F, $Cfg)
                    $upRes = Send-WinLogArchive -ArchivePath $Z -EndpointUrl $Cfg.Remote.EndpointUrl `
                        -User $Cfg.Remote.User -ApiKey $Cfg.Remote.ApiKey `
                        -TimeoutSeconds $Cfg.Remote.TimeoutSeconds -AllowInsecureHttp ($Cfg.Remote.AllowInsecureHttp -ne $false)
                    return @{ Upload = $upRes; ZipPath = $Z; FileName = $F }
                } `
                -OnComplete {
                    param($resObj)
                    $up = if ($resObj) { $resObj.Upload } else { $null }
                    $targetZip = if ($resObj) { $resObj.ZipPath } else { $null }
                    $targetName = if ($resObj) { $resObj.FileName } else { "" }
                    if ($up -and $up.Success -and $targetZip) {
                        Remove-Item -LiteralPath $targetZip -Force -ErrorAction SilentlyContinue
                        Remove-Item -LiteralPath ([IO.Path]::ChangeExtension($targetZip, ".queue.json")) -Force -ErrorAction SilentlyContinue
                        AddLog "Đã gửi thành công gói: $targetName" "SUCCESS"
                    }
                    else {
                        $err = if ($up) { $up.Error } else { "Không rõ" }
                        AddLog "Gửi gói '$targetName' thất bại: $err" "ERROR"
                    }
                    Sync-ArchiveGrid
                }
        })

    $btnArcInspect.Add_Click({
            if ($gridArchive.SelectedRows.Count -eq 0) {
                AddLog "Hãy chọn 1 gói .zip trong bảng để xem nội dung." "WARNING"
                return
            }
            $fName = [string]$gridArchive.SelectedRows[0].Cells["FileName"].Value
            $baseDir = if ($script:QueueViewMode -eq "Queue") { $Context.QueueDir } else { $Context.QuarantineDir }
            $sum = Get-WinLogArchiveSummary -ArchivePath (Join-Path $baseDir $fName) -SampleCount 12
            if (-not $sum.Success) {
                AddLog "Không thể đọc gói ZIP: $($sum.Error)" "ERROR"
                return
            }
            $manifestStr = ConvertTo-Json -InputObject $sum.Manifest -Depth 5
            $samples = ($sum.SampleLines -join "`r`n`r`n")
            $reportTxt = "=== THÔNG TIN MANIFEST ===`r`n$manifestStr`r`n`r`n=== MẪU SỰ KIỆN BÊN TRONG ($($sum.DataEntryName)) ===`r`n$samples"
            Show-DetailDialog -DialogTitle "Nội dung gói ZIP — $fName" -BodyText $reportTxt -AllowCopy
        })

    $btnArcRestore.Add_Click({
            $selName = if ($gridArchive.SelectedRows.Count -gt 0) { [string]$gridArchive.SelectedRows[0].Cells["FileName"].Value } else { $null }
            $countRestored = Restore-WinLogQuarantineItem -QuarantineDir $Context.QuarantineDir -QueueDir $Context.QueueDir -FileName $selName
            AddLog "Đã khôi phục $countRestored gói từ Khu cách ly về Hàng chờ Queue." "SUCCESS"
            Sync-ArchiveGrid
        })

    $btnArcDeleteOne.Add_Click({
            $dir = if ($script:QueueViewMode -eq "Queue") { $Context.QueueDir } else { $Context.QuarantineDir }
            if ($gridArchive.SelectedRows.Count -gt 0) {
                $fName = [string]$gridArchive.SelectedRows[0].Cells["FileName"].Value
                $ans = [System.Windows.Forms.MessageBox]::Show($form, "Xóa vĩnh viễn gói '$fName'?", "Xác nhận xóa", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
                if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
                    $delCount = Remove-WinLogArchiveItem -Directory $dir -FileName $fName
                    AddLog "Đã xóa $delCount gói khỏi $($script:QueueViewMode)." "WARNING"
                    Sync-ArchiveGrid
                }
            }
            elseif ($script:QueueViewMode -eq "Quarantine") {
                $ans = [System.Windows.Forms.MessageBox]::Show($form, "Xóa toàn bộ các gói trong Khu cách ly (Quarantine)?", "Xác nhận dọn sạch", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
                if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
                    $delCount = Remove-WinLogArchiveItem -Directory $dir
                    AddLog "Đã dọn sạch $delCount gói trong Khu cách ly." "WARNING"
                    Sync-ArchiveGrid
                }
            }
        })

    # Page 5: Preflight
    $btnPreRunCheck.Add_Click({ Invoke-PreflightUiCheck -SkipNetwork:$false })

    # Expose automation hooks on Form.Tag for testing & visual verification
    $form.Tag = @{
        SelectPage    = { param([int]$Idx) Select-NavPage -PageIndex $Idx }
        RunPreflight  = { param([bool]$SkipNet = $true) Invoke-PreflightUiCheck -SkipNetwork:$SkipNet }
        LoadPreview   = {
            # Select Application row for non-admin preview demo
            foreach ($r in $gridSubs.Rows) {
                if ([string]$r.Cells["Channel"].Value -eq "Application") { $r.Selected = $true; break }
            }
            $btnPreviewLoad.PerformClick()
        }
        PageCount     = $pages.Count
    }

    # Form Lifecycle
    $form.Add_Shown({
            Sync-DashboardView
            Sync-SubscriptionsGrid
            Invoke-PreflightUiCheck -SkipNetwork:$true
            AddLog "Bảng điều khiển WinLogCollector v$(Get-WinLogVersion) đã sẵn sàng." "SUCCESS"
            if ($chkAutoStart.Checked) {
                & $actionStartAuto
            }
        })

    $form.Add_FormClosing({
            param($s, $closeArgs)
            [void]$s
            if (-not $script:ForceExit -and $autoTimer.Enabled -and $chkMinToTray.Checked -and $closeArgs.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
                $closeArgs.Cancel = $true
                $form.Hide()
                $notifyIcon.Visible = $true
                $notifyIcon.ShowBalloonTip(2500, "WinLogCollector đang chạy ngầm", "Hẹn giờ tự động vẫn đang hoạt động. Nhấp đúp biểu tượng ở khay hệ thống để mở lại.", [System.Windows.Forms.ToolTipIcon]::Info)
                return
            }

            $autoTimer.Stop()
            $autoTimer.Dispose()
            $bgPollTimer.Stop()
            $bgPollTimer.Dispose()
            if ($null -ne $script:ActiveJob) {
                try { $script:ActiveJob.PowerShell.Stop() } catch { Write-Verbose $_.Exception.Message }
                try { $script:ActiveJob.PowerShell.Dispose() } catch { Write-Verbose $_.Exception.Message }
                if ($script:ActiveJob.Runspace) {
                    try { $script:ActiveJob.Runspace.Dispose() } catch { Write-Verbose $_.Exception.Message }
                }
                $script:ActiveJob = $null
            }
            $notifyIcon.Visible = $false
            $notifyIcon.Dispose()
            $trayMenu.Dispose()
            @($fontBase, $fontSub, $fontBold, $fontNav, $fontTitle, $fontSection, $fontKpiVal, $fontCountdown, $fontConsole) | ForEach-Object {
                if ($null -ne $_) { $_.Dispose() }
            }
        })

    $form.ShowDialog() | Out-Null
}

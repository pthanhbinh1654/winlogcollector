# =====================================================
# TestHelpers.ps1 - Pester v3 / v4 / v5 compatible assertion helpers
# =====================================================

function global:Assert-Equal {
    param(
        $Actual,
        $Expected
    )
    $pesterMod = Get-Module Pester | Select-Object -First 1
    if ($pesterMod -and $pesterMod.Version.Major -ge 4) {
        $Actual | Should -Be $Expected
    }
    else {
        $Actual | Should Be $Expected
    }
}

function global:Assert-Match {
    param(
        [string]$Actual,
        [string]$Pattern
    )
    $pesterMod = Get-Module Pester | Select-Object -First 1
    if ($pesterMod -and $pesterMod.Version.Major -ge 4) {
        $Actual | Should -Match $Pattern
    }
    else {
        $Actual | Should Match $Pattern
    }
}

function global:Assert-Throw {
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock
    )
    $pesterMod = Get-Module Pester | Select-Object -First 1
    if ($pesterMod -and $pesterMod.Version.Major -ge 4) {
        $ScriptBlock | Should -Throw
    }
    else {
        $ScriptBlock | Should Throw
    }
}

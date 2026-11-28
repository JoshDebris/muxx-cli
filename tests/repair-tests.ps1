#requires -version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root "src\output.ps1")
. (Join-Path $root "src\commands.ps1")
$script:MuxxVersion = "1.0.4"

function Get-MuxxUserPathState {
    [pscustomobject]@{Value=$script:userPath; Kind=$script:userKind}
}
function Set-MuxxUserPathValue($Value, $Kind) {
    $script:userPath = $Value
    $script:userKind = $Kind
}
function Get-MuxxToolRegistry {
    @{Id="php"; Name="PHP"; Command="php"}
    @{Id="jq"; Name="jq"; Command="jq"}
    @{Id="fd"; Name="fd"; Command="fd"}
    @{Id="msbuild"; Name="MSBuild"; Command="MSBuild.exe"}
}
function Get-MuxxRepairLocations($Tool) {
    $bin = if ($Tool.Id -eq "msbuild") { $msbuild } elseif ($Tool.Id -eq "fd") { $existing } else { $shared }
    Join-Path $bin ($Tool.Id + ".exe")
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $temp ("muxx-repair-" + [guid]::NewGuid().ToString("N"))
$oldSession = $env:Path
$oldFixtureVar = $env:MUXX_TEST_BIN
try {
    $shared = Join-Path $fixture "shared"
    $msbuild = Join-Path $fixture "visual studio"
    $existing = Join-Path $fixture "existing"
    $backups = Join-Path $fixture "backups"
    New-Item -ItemType Directory -Path $shared,$msbuild,$existing -Force | Out-Null
    New-Item -ItemType File -Path (Join-Path $shared "php.exe"),(Join-Path $shared "jq.exe"),
        (Join-Path $existing "fd.exe"),(Join-Path $msbuild "msbuild.exe") | Out-Null
    $env:MUXX_TEST_BIN = $existing
    $before = '"%MUXX_TEST_BIN%\"'
    $env:Path = "$existing;C:\session-only"
    $script:userPath = $before
    $script:userKind = "ExpandString"

    Invoke-MuxxPathRepair @("--path","--dry-run") $backups
    if ($script:userPath -cne $before -or (Test-Path -LiteralPath $backups) -or $env:Path -ne "$existing;C:\session-only") {
        throw "Dry-run changed PATH or created a backup."
    }

    Invoke-MuxxPathRepair @("--path","--yes") $backups
    $expected = "$before;$shared"
    if ($script:userPath -cne $expected -or $script:userKind -ne "ExpandString" -or $env:Path -ne "$existing;C:\session-only;$shared") {
        throw "Apply did not preserve existing entries, deduplicate the shared directory, or skip MSBuild."
    }
    Invoke-MuxxPathRepair @("--path","--yes") $backups
    $files = @(Get-ChildItem -LiteralPath $backups -File)
    if ($files.Count -ne 1) { throw "Repeated repair created a second backup." }
    $saved = Get-Content -LiteralPath $files[0].FullName -Raw | ConvertFrom-Json
    if ($saved.Before -cne $before -or $saved.After -cne $expected) { throw "Backup is incorrect." }

    $script:userPath += ";C:\newer-edit"
    $failure = $null
    try { Invoke-MuxxPathRepair @("--path","--undo") $backups } catch { $failure = $_.Exception.Message }
    if ($failure -notlike "User PATH changed*" -or $script:userPath -cne "$expected;C:\newer-edit") {
        throw "Undo overwrote a newer edit."
    }
    $script:userPath = $expected
    $env:Path += ";C:\another-session-entry"
    Invoke-MuxxPathRepair @("--path","--undo") $backups
    if ($script:userPath -cne $before -or $script:userKind -ne "ExpandString" -or
        $env:Path -ne "$existing;C:\session-only;C:\another-session-entry") {
        throw "Undo did not restore User PATH and preserve unrelated session entries."
    }
} finally {
    $env:Path = $oldSession
    $env:MUXX_TEST_BIN = $oldFixtureVar
    $resolved = Resolve-Path -LiteralPath $fixture -ErrorAction SilentlyContinue
    if ($resolved -and $resolved.ProviderPath -eq $fixture -and
        (Split-Path -Parent $resolved.ProviderPath).TrimEnd('\') -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $resolved.ProviderPath -Recurse -Force
    }
}
Write-Host "PATH repair tests passed."

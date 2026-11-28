#requires -version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root "src\output.ps1")
. (Join-Path $root "src\commands.ps1")
$script:MuxxVersion = "1.0.5"

function Get-MuxxUserPathState {
    [pscustomobject]@{Value=$script:userPath; Kind=$script:userKind}
}
function Set-MuxxUserPathValue($Value, $Kind) {
    $script:userPath = $Value
    $script:userKind = $Kind
}
function Get-MuxxToolRegistry {
    @{Id="php"; Name="PHP"; Command="muxx-fixture-php"}
    @{Id="jq"; Name="jq"; Command="muxx-fixture-jq"}
    @{Id="fd"; Name="fd"; Command="muxx-fixture-fd"}
    @{Id="ripgrep"; Name="ripgrep"; Command="muxx-fixture-rg"}
    @{Id="portable"; Name="Portable"; Command="muxx-fixture-portable"}
    @{Id="msbuild"; Name="MSBuild"; Command="MSBuild.exe"}
}
function Get-MuxxRepairLocations($Tool, $PersistentKeys) {
    $bin = switch ($Tool.Id) {
        "msbuild" { $script:msbuild }
        "fd" { $script:existing }
        "ripgrep" { $script:conflicting }
        "portable" { $script:portable }
        default { $script:shared }
    }
    $file = if ($Tool.Id -eq "msbuild") { $Tool.Command } else { $Tool.Command + ".exe" }
    [pscustomobject]@{Source=(Join-Path $bin $file); Repairable=($Tool.Id -ne "msbuild")}
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $temp ("muxx-repair-" + [guid]::NewGuid().ToString("N"))
$oldSession = $env:Path
$oldFixtureVar = $env:MUXX_TEST_BIN
try {
    $shared = Join-Path $fixture "shared"
    $msbuild = Join-Path $fixture "visual studio"
    $existing = Join-Path $fixture "existing"
    $conflicting = Join-Path $fixture "conflict"
    $portable = Join-Path $fixture "portable"
    $sessionBin = Join-Path $fixture "session-only"
    $backups = Join-Path $fixture "backups"
    New-Item -ItemType Directory -Path $shared,$msbuild,$existing,$conflicting,$portable,$sessionBin -Force | Out-Null
    New-Item -ItemType File -Path (Join-Path $shared "muxx-fixture-php.exe"),(Join-Path $shared "muxx-fixture-jq.exe"),
        (Join-Path $existing "muxx-fixture-fd.exe"),(Join-Path $msbuild "MSBuild.exe"),
        (Join-Path $conflicting "muxx-fixture-rg.exe"),(Join-Path $conflicting "muxx-test-clash.EXE"),
        (Join-Path $existing "muxx-test-clash.cmd"),(Join-Path $portable "muxx-fixture-portable.exe"),
        (Join-Path $sessionBin "muxx-fixture-portable.cmd") | Out-Null
    $env:MUXX_TEST_BIN = $existing
    $before = '"%MUXX_TEST_BIN%\"'
    $env:Path = "$existing;$sessionBin"
    $script:userPath = $before
    $script:userKind = "ExpandString"

    $preview = (Invoke-MuxxPathRepair @("--path","--dry-run") $backups 6>&1 | ForEach-Object { $_.ToString() }) -join "\n"
    if ($preview -notmatch 'Possible command conflict.*muxx-test-clash' -or
        $preview -notmatch 'Portable\s+Possible command conflict; User PATH only' -or
        $preview -notmatch 'MSBuild\s+Manual review required') {
        throw "Preview must report command collisions and MSBuild manual review."
    }
    if ($script:userPath -cne $before -or (Test-Path -LiteralPath $backups) -or $env:Path -ne "$existing;$sessionBin") {
        throw "Dry-run changed PATH or created a backup."
    }

    Invoke-MuxxPathRepair @("--path","--yes") $backups
    $expected = "$before;$shared;$portable"
    if ($script:userPath -cne $expected -or $script:userKind -ne "ExpandString") {
        throw "Unexpected simulated User PATH ($script:userKind): $script:userPath"
    }
    if ($env:Path -ne "$existing;$sessionBin;$shared") { throw "Unexpected test-session PATH: $env:Path" }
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
        $env:Path -ne "$existing;$sessionBin;C:\another-session-entry") {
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

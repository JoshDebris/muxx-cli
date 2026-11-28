#requires -version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
foreach ($module in "output","commands") { . (Join-Path $root "src\$module.ps1") }
$script:MuxxVersion = "1.0.6"

function Get-MuxxStoredPathState($Scope) {
    [pscustomobject]@{Value=$script:values[$Scope]; Kind="ExpandString"}
}
function Set-MuxxStoredPathValue($Scope, $Value, $Kind) {
    if ($Scope -ne "User" -or $Kind -ne "ExpandString") { throw "Unexpected registry write" }
    $script:values[$Scope] = $Value
}
function Get-MuxxPathVariables($Scope) { @{MUXROOT=$script:fixture} }

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$script:fixture = Join-Path $temp ("muxx-clean-" + [guid]::NewGuid().ToString("N"))
$savedSession = $env:Path
try {
    $machine = @(1..18 | ForEach-Object { "%MUXROOT%\m$_" })
    $overlap = @(1..16 | ForEach-Object { '"{0}\M{1}\"' -f $script:fixture.ToUpperInvariant(), $_ })
    $missing = @(1..3 | ForEach-Object { "%MUXROOT%\missing$_" })
    $retained = @(1..17 | ForEach-Object { "%MUXROOT%\u$_\" }) +
        @('\\muxx-test.invalid\share\bin', '%MUX_UNRESOLVED%\bin', '')
    $before = ($overlap + $missing + $retained + @(Join-Path $script:fixture "U1")) -join ";"
    $expected = $retained -join ";"
    $script:values = @{Machine=($machine -join ";"); User=$before}
    $backups = Join-Path $script:fixture "backups"
    $directories = @(4..18 | ForEach-Object { Join-Path $script:fixture "m$_" }) +
        @(1..17 | ForEach-Object { Join-Path $script:fixture "u$_" }) +
        @(Join-Path $script:fixture "process-only")
    New-Item -ItemType Directory -Path $directories -Force | Out-Null
    $env:Path = "$($directories[-1]);$($directories[0]);$($directories[0]);$(Join-Path $script:fixture 'u1')"
    $processBefore = $env:Path

    $report = (Invoke-MuxxPathCommand @("--check") $backups 6>&1 | ForEach-Object { $_.ToString() }) -join "\n"
    if ($report -notmatch '18 entries, 3 invalid' -or $report -notmatch '40 entries, 6 invalid, 3 unverified, 1 duplicate within scope, 16 shared' -or
        $report -notmatch '4 entries, 0 invalid, 0 unverified, 1 duplicate within scope, 3 shared') {
        throw "Unexpected PATH analysis: $report"
    }
    $preview = (Invoke-MuxxPathCommand @("--clean","--dry-run") $backups 6>&1 | ForEach-Object { $_.ToString() }) -join "\n"
    if ($preview -notmatch 'Would remove 20 entries from User PATH' -or $script:values.User -cne $before -or (Test-Path -LiteralPath $backups)) {
        throw "Dry-run changed state or proposed unexpected removals: $preview"
    }
    $machinePreview = (Invoke-MuxxPathCommand @("--clean","--dry-run","--machine") $backups 6>&1 | ForEach-Object { $_.ToString() }) -join "\n"
    if ($machinePreview -notmatch 'Would remove 3 entries from Machine PATH') { throw "Unexpected Machine preview" }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            $blocked = $false
            try { Invoke-MuxxPathCommand @("--clean","--yes","--machine") $backups }
            catch { $blocked = $_.Exception.Message -like "*require an elevated terminal*" }
            if (-not $blocked -or (Test-Path -LiteralPath $backups)) { throw "Machine cleanup requires elevation." }
        }
    } finally { $identity.Dispose() }

    Invoke-MuxxPathCommand @("--clean","--yes") $backups
    Invoke-MuxxPathCommand @("--clean","--yes") $backups
    $files = @(Get-ChildItem -LiteralPath $backups -File)
    if ($script:values.User -cne $expected -or $script:values.Machine -cne ($machine -join ";") -or
        $env:Path -cne $processBefore -or $files.Count -ne 1) {
        throw "Cleanup did not preserve entries, ordering, scopes or idempotence."
    }
    $backup = Get-Content -LiteralPath $files[0].FullName -Raw | ConvertFrom-Json
    if ($backup.Before -cne $before -or $backup.After -cne $expected) { throw "Cleanup backup is incorrect." }
    $script:values.User += ";newer-edit"
    $blocked = $false
    try { Invoke-MuxxPathCommand @("--undo") $backups } catch { $blocked = $_.Exception.Message -like "User PATH changed since cleanup*" }
    if (-not $blocked -or $script:values.User -cne "$expected;newer-edit") { throw "Undo overwrote a later PATH edit." }
    $script:values.User = $expected
    Invoke-MuxxPathCommand @("--undo") $backups
    if ($script:values.User -cne $before -or $env:Path -cne $processBefore) { throw "Undo did not restore the original User PATH." }
} finally {
    $env:Path = $savedSession
    $resolved = Resolve-Path -LiteralPath $script:fixture -ErrorAction SilentlyContinue
    if ($resolved -and $resolved.ProviderPath -eq $script:fixture -and
        (Split-Path -Parent $resolved.ProviderPath).TrimEnd('\') -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $resolved.ProviderPath -Recurse -Force
    }
}
Write-Host "PATH cleanup tests passed."

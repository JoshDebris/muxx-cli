#requires -version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root "src\utils.ps1")

$summary = Get-MuxxPowerShellSummary
if ($summary.Runtime -ne $PSVersionTable.PSVersion.ToString()) { throw "The runtime version is incorrect." }
if ($PSVersionTable.PSEdition -eq "Desktop" -and $summary.Windows -ne $summary.Runtime) {
    throw "Windows PowerShell did not report its running version."
}
if ($PSVersionTable.PSVersion.Major -eq 7 -and $summary.Runtime -notin $summary.Core7) {
    throw "The running PowerShell 7 is absent from the discovered versions."
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $temp ("muxx-runtime-" + [guid]::NewGuid().ToString("N"))
$preferred = Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$standard = @($env:ProgramW6432,$env:ProgramFiles,[Environment]::GetEnvironmentVariable("ProgramFiles(x86)") | Where-Object { $_ } |
    Where-Object { Test-Path -LiteralPath (Join-Path $_ "PowerShell\7\pwsh.exe") -PathType Leaf } |
    Select-Object -First 1)
try {
    New-Item -ItemType Directory -Path $fixture -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $root "muxx.cmd") -Destination $fixture
    $driver = Join-Path $fixture "probe.cmd"
    @'
@echo off
setlocal DisableDelayedExpansion
set "ProgramFiles=%~dp0missing"
set "ProgramW6432=%~dp0missing"
set "ProgramFiles(x86)=%~dp0missing"
set "PATH=%SystemRoot%\System32"
if "%~1"=="standard" set "ProgramFiles=%~2"
if "%~1"=="path" set "PATH=%~2"
set "ERRORLEVEL=99"
"%~dp0muxx.cmd" check --json "two words" "bang!"
'@ | Set-Content -LiteralPath $driver -Encoding ASCII
    @'
$processArgs = [Environment]::GetCommandLineArgs()
[ordered]@{major=$PSVersionTable.PSVersion.Major; noProfile=($processArgs -contains "-NoProfile"); tokens=@($args)} |
    ConvertTo-Json -Compress
exit 37
'@ | Set-Content -LiteralPath (Join-Path $fixture "muxx.ps1") -Encoding UTF8

    function Assert-MuxxLauncher {
        param([int]$Major, [string]$Scenario, [string]$Location)
        $line = & $driver $Scenario $Location
        if ($LASTEXITCODE -ne 37) { throw "The launcher lost the runtime's exit code." }
        $result = $line | ConvertFrom-Json
        if ($result.major -ne $Major -or -not $result.noProfile -or
            ($result.tokens -join '|') -cne 'check|--json|two words|bang!') {
            throw "$Scenario expected PowerShell $Major with unchanged arguments and no profile. Got: $line"
        }
    }

    Assert-MuxxLauncher 5 "fallback" ""

    if ($standard.Count) {
        Assert-MuxxLauncher 7 "standard" $standard[0]
    }
    if ($preferred) {
        Assert-MuxxLauncher 7 "path" (Split-Path -Parent $preferred.Source)
    }
} finally {
    $resolved = Resolve-Path -LiteralPath $fixture -ErrorAction SilentlyContinue
    if ($resolved -and $resolved.ProviderPath -eq $fixture -and
        (Split-Path -Parent $resolved.ProviderPath).TrimEnd('\') -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $resolved.ProviderPath -Recurse -Force
    }
}
Write-Host "Runtime and launcher tests passed."

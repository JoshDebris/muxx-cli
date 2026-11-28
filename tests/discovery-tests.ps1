#requires -version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
foreach ($module in "output","utils","registry","checker","doctor","commands") {
    . (Join-Path $root "src\$module.ps1")
}
$script:MuxxRoot = $root
$script:MuxxVersion = "1.0.5"

function Get-MuxxCommonInstallRoots { $fixture }
function Invoke-MuxxProcess {
    param([string]$FilePath, [string[]]$Arguments, [int]$TimeoutSeconds)
    $version = switch ([IO.Path]::GetFileName($FilePath)) {
        "git.exe" { "git version 2.41.0.windows.3" }
        "rg.exe" { "ripgrep 14.1.1" }
    }
    [pscustomobject]@{Success=($null -ne $version); TimedOut=$false; Output=$version}
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $temp ("muxx-discovery-" + [guid]::NewGuid().ToString("N"))
$oldPath = $env:Path
$oldCmder = $env:CMDER_ROOT
$oldConEmu = $env:ConEmuDir
$oldLocal = $env:LOCALAPPDATA
try {
    $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
    $env:CMDER_ROOT = $null
    $env:ConEmuDir = $null
    $env:LOCALAPPDATA = Join-Path $fixture "appdata"
    $cmder = Join-Path $fixture "Portable Console Custom Name"
    $gitDir = Join-Path $cmder "vendor\git-for-windows\cmd"
    $mingwDir = Join-Path $cmder "vendor\git-for-windows\mingw64\bin"
    $bin = Join-Path $cmder "bin"
    $external = Join-Path $fixture "standalone"
    New-Item -ItemType Directory -Path $gitDir,$mingwDir,$bin,$external -Force | Out-Null
    $git = Join-Path $gitDir "git.exe"
    $rg = Join-Path $bin "rg.exe"
    $mingwGit = Join-Path $mingwDir "git.exe"
    $externalGit = Join-Path $external "git.exe"
    New-Item -ItemType File -Path (Join-Path $cmder "Cmder.exe"),(Join-Path $cmder "vendor\init.bat"),
        $git,$rg,$mingwGit,$externalGit | Out-Null

    if ($cmder -notin @(Get-MuxxCmderRoots)) { throw "Portable Cmder root was not discovered without session variables." }
    $script:MuxxCmderRoots = @($cmder)
    foreach ($case in @(@{Id="git"; Path=$git; Version="2.41.0.windows.3"}, @{Id="ripgrep"; Path=$rg; Version="14.1.1"})) {
        $tool = Find-MuxxTool $case.Id
        $result = Test-MuxxTool $tool -ResolveVersion
        $repair = @(Get-MuxxRepairLocations $tool)
        if (-not $result.Installed -or $result.Status -ne "Warning" -or $result.Path -ne $case.Path -or
            $result.Version -ne $case.Version -or $result.Discovery -ne "Cmder" -or
            $repair.Count -ne 1 -or $repair[0].Source -ne $case.Path -or -not $repair[0].Repairable) {
            throw "Check and PATH repair disagree about $($case.Id)."
        }
        $where = (Invoke-MuxxWhereCommand @($case.Id) 6>&1 | ForEach-Object { $_.ToString() }) -join "\n"
        if ($where -notlike "*$($case.Path)*") { throw "where did not report $($case.Id)." }
        if ((Get-DoctorTool $case.Id).Source -ne $case.Path) { throw "doctor did not resolve $($case.Id)." }
    }

    $tool = Find-MuxxTool "git"
    $env:Path = "$external;$env:Path"
    $selected = Resolve-MuxxToolCommand $tool
    if (-not $selected.OnPath -or $selected.Source -ne $externalGit -or @(Get-MuxxRepairLocations $tool @($external)).Count) {
        throw "Standalone Git on PATH did not retain precedence."
    }
    $repair = @(Get-MuxxRepairLocations $tool)
    if ($repair.Count -ne 1 -or $repair[0].Source -ne $git) {
        throw "A session-only standalone Git hid the durable Cmder candidate."
    }
    $env:Path = "$gitDir;$mingwDir;$bin;$env:SystemRoot\System32;$env:SystemRoot"
    $selected = Resolve-MuxxToolCommand $tool
    $repair = @(Get-MuxxRepairLocations $tool)
    if (-not $selected.OnPath -or $repair.Count -ne 1 -or $repair[0].Source -ne $git -or
        @(Get-MuxxRepairLocations $tool @($gitDir)).Count) {
        throw "Git visible only inside Cmder must be eligible for User PATH repair exactly once."
    }
    $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
    Remove-Item -LiteralPath $git
    $fallback = Resolve-MuxxToolCommand $tool
    if ($fallback.Source -ne $mingwGit -or $fallback.Repairable) {
        throw "MinGW Git must be detected with manual PATH review."
    }
} finally {
    $env:Path = $oldPath
    $env:CMDER_ROOT = $oldCmder
    $env:ConEmuDir = $oldConEmu
    $env:LOCALAPPDATA = $oldLocal
    $resolved = Resolve-Path -LiteralPath $fixture -ErrorAction SilentlyContinue
    if ($resolved -and $resolved.ProviderPath -eq $fixture -and
        (Split-Path -Parent $resolved.ProviderPath).TrimEnd('\') -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $resolved.ProviderPath -Recurse -Force
    }
}
Write-Host "Tool discovery tests passed."

#requires -version 5.1
$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "src\output.ps1")
. (Join-Path (Split-Path -Parent $PSScriptRoot) "src\updater.ps1")

function Get-MuxxLatestVersion { "1.0.5" }
function Invoke-WebRequest {
    param($Uri, $OutFile, [switch]$UseBasicParsing, $ErrorAction)
    if ($Uri -notlike "*/archive/refs/tags/v1.0.5.zip") { throw "Expected a tagged ZIP: $Uri" }
    if ($scenario -eq "download") {
        throw "Simulated download failure"
    }
    Microsoft.PowerShell.Management\Copy-Item -LiteralPath $package -Destination $OutFile
}
function Copy-Item {
    param($LiteralPath, $Destination, [switch]$Force, $ErrorAction)
    Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
    if ($scenario -eq "replace" -and $LiteralPath -like '*\staged\*' -and $Destination -like '*\src\utils.ps1') {
        throw "Simulated replacement failure"
    }
}

$script:MuxxVersion = "1.0.4"
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
foreach ($scenario in @("download", "replace", "success", "preserve-launcher")) {
    $script:MuxxRoot = Join-Path $tempRoot ("muxx-updater-test-" + [guid]::NewGuid().ToString("N"))
    try {
        New-Item -ItemType Directory -Path (Join-Path $script:MuxxRoot "src") -Force | Out-Null
        $entry = Join-Path $script:MuxxRoot "muxx.ps1"
        $utils = Join-Path $script:MuxxRoot "src\utils.ps1"
        $launcher = Join-Path $script:MuxxRoot "muxx.cmd"
        if ($scenario -eq "preserve-launcher") {
            Set-Content -LiteralPath $launcher -Value "existing launcher"
        }
        $introduced = Join-Path $script:MuxxRoot "src\introduced.ps1"
        Set-Content -LiteralPath $entry, $utils -Value "old"
        $archiveRoot = Join-Path $script:MuxxRoot "muxx-cli-1.0.5"
        New-Item -ItemType Directory -Path (Join-Path $archiveRoot "src") -Force | Out-Null
        foreach ($name in @("muxx.ps1","muxx.cmd","help.txt","uninstall.ps1","src\utils.ps1","src\introduced.ps1")) {
            Set-Content -LiteralPath (Join-Path $archiveRoot $name) -Value "new"
        }
        $package = Join-Path $script:MuxxRoot "fixture.zip"
        Compress-Archive -LiteralPath $archiveRoot -DestinationPath $package

        $failure = $null
        try { Invoke-MuxxUpdate } catch { $failure = $_.Exception.Message }

        if ($scenario -in "success", "preserve-launcher") {
            if ($failure) { throw $failure }
            $expectedLauncher = if ($scenario -eq "preserve-launcher") { "existing launcher" } else { "new" }
            if ((Get-Content -LiteralPath $entry) -ne "new" -or (Get-Content -LiteralPath $utils) -ne "new" -or
                (Get-Content -LiteralPath $launcher) -ne $expectedLauncher -or (Get-Content -LiteralPath $introduced) -ne "new") {
                throw "Update did not install the new files or handle the launcher as expected"
            }
        } else {
            $expectedError = if ($scenario -eq "download") { "download" } else { "replacement" }
            if ($failure -notlike "*Simulated $expectedError failure*") { throw "Unexpected update result: $failure" }
            if ((Get-Content -LiteralPath $entry) -ne "old" -or (Get-Content -LiteralPath $utils) -ne "old" -or
                (Test-Path -LiteralPath $launcher) -or (Test-Path -LiteralPath $introduced)) {
                throw "Update left mixed files after $scenario failure"
            }
        }
        if (Get-ChildItem -LiteralPath $script:MuxxRoot -Force -Filter ".muxx-update-*") {
            throw "Temporary update files remain after $scenario"
        }
    } finally {
        $resolved = Resolve-Path -LiteralPath $script:MuxxRoot -ErrorAction SilentlyContinue
        if ($resolved -and $resolved.ProviderPath -eq $script:MuxxRoot -and
            (Split-Path -Parent $resolved.ProviderPath).TrimEnd('\') -eq $tempRoot.TrimEnd('\')) {
            Remove-Item -LiteralPath $resolved.ProviderPath -Recurse -Force
        }
    }
}
Write-Host "Updater tests passed."

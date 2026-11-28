#requires -version 5.1
$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "src\updater.ps1")

function Get-MuxxLatestVersion { "1.0.4" }
function Invoke-WebRequest {
    param($Uri, $OutFile, [switch]$UseBasicParsing, $ErrorAction)
    if ($scenario -eq "download" -and $Uri -match '/src/utils\.ps1\?') {
        throw "Simulated download failure"
    }
    Set-Content -LiteralPath $OutFile -Value "new"
}
function Copy-Item {
    param($LiteralPath, $Destination, [switch]$Force, $ErrorAction)
    Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
    if ($scenario -eq "replace" -and $LiteralPath -like '*\staged\*' -and $Destination -like '*\src\utils.ps1') {
        throw "Simulated replacement failure"
    }
}

$script:MuxxVersion = "1.0.3"
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
foreach ($scenario in @("download", "replace", "success")) {
    $script:MuxxRoot = Join-Path $tempRoot ("muxx-updater-test-" + [guid]::NewGuid().ToString("N"))
    try {
        New-Item -ItemType Directory -Path (Join-Path $script:MuxxRoot "src") -Force | Out-Null
        $entry = Join-Path $script:MuxxRoot "muxx.ps1"
        $utils = Join-Path $script:MuxxRoot "src\utils.ps1"
        $launcher = Join-Path $script:MuxxRoot "muxx.cmd"
        Set-Content -LiteralPath $entry, $utils -Value "old"

        $failure = $null
        try { Invoke-MuxxUpdate } catch { $failure = $_.Exception.Message }

        if ($scenario -eq "success") {
            if ($failure) { throw $failure }
            if ((Get-Content -LiteralPath $entry) -ne "new" -or (Get-Content -LiteralPath $utils) -ne "new" -or
                -not (Test-Path -LiteralPath $launcher)) { throw "Update did not publish all files" }
        } else {
            $expectedError = if ($scenario -eq "download") { "download" } else { "replacement" }
            if ($failure -notlike "*Simulated $expectedError failure*") { throw "Unexpected update result: $failure" }
            if ((Get-Content -LiteralPath $entry) -ne "old" -or (Get-Content -LiteralPath $utils) -ne "old" -or
                (Test-Path -LiteralPath $launcher)) { throw "Update left mixed files after $scenario failure" }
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

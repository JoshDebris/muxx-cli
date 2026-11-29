#requires -version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root "src\output.ps1")
$script:MuxxVersion = "1.0.8"

Initialize-MuxxOutput -NoColor -Ascii
if ((Get-MuxxOutput).Color -or (Get-MuxxGlyph Success) -ne "+") { throw "Plain output options were ignored." }

function Get-MuxxWidth { $script:testWidth }
$script:testWidth = 24
$narrow = (Write-MuxxStatus "Warning" "MSBuild" "Installed, but not on PATH" 6>&1 |
    ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
if ($narrow -notmatch "MSBuild" -or $narrow -notmatch "Installed, but not on PATH") {
    throw "The narrow layout lost status details."
}

$script:testWidth = 80
$script:MuxxOutput.Color = $true
$script:MuxxOutput.Interactive = $true
$header = @(Write-MuxxHeader "Environment Check" -Banner 6>&1)
if ($script:MuxxBanner.Count -ne 8 -or @($script:MuxxBanner | Where-Object Length -ne 63).Count -or
    $header.Count -ne 10 -or $header[0].MessageData.ForegroundColor -ne [ConsoleColor]::Cyan -or
    $header[8].ToString() -ne "MUXX-CLI v$script:MuxxVersion") {
    throw "The banner dimensions, accent or version placement changed."
}
$script:MuxxOutput.Color = $false
$monochrome = @(Write-MuxxHeader "Environment Check" -Banner 6>&1)
if ($monochrome.Count -ne 10 -or $monochrome[0].MessageData.ForegroundColor -eq [ConsoleColor]::Cyan) {
    throw "The monochrome banner is missing or colored."
}
$script:MuxxOutput.NoBanner = $true
if (@(Write-MuxxHeader "Environment Check" -Banner 6>&1).Count -ne 2) { throw "--no-banner was ignored." }
$script:MuxxOutput.NoBanner = $false
$script:testWidth = 62
if (@(Write-MuxxHeader "Environment Check" -Banner 6>&1).Count -ne 2) { throw "The banner overflowed a narrow terminal." }
$script:testWidth = 80
$script:MuxxOutput.Interactive = $false
if (@(Write-MuxxHeader "Environment Check" -Banner 6>&1).Count -ne 2) { throw "Banner printed outside an interactive terminal." }
$script:MuxxOutput.Color = $true
$missing = @(Write-MuxxStatus "NotInstalled" "Tool" 6>&1)
$warning = @(Write-MuxxStatus "Warning" "Tool" 6>&1)
$success = @(Write-MuxxStatus "Installed" "Tool" 6>&1)
$failed = @(Write-MuxxError "Actual error" 6>&1)
if ($missing[0].MessageData.ForegroundColor -ne [ConsoleColor]::Yellow -or
    $missing[-1].MessageData.ForegroundColor -ne [ConsoleColor]::Yellow -or
    $warning[0].MessageData.ForegroundColor -ne [ConsoleColor]::DarkYellow -or
    $success[0].MessageData.ForegroundColor -ne [ConsoleColor]::Green -or
    $failed[0].MessageData.ForegroundColor -ne [ConsoleColor]::Red) {
    throw "Semantic status colors do not match the terminal palette."
}
$stopwatch = [Diagnostics.Stopwatch]::StartNew()
$summary = @(Write-MuxxSummary @() $stopwatch 6>&1)
$zeroWarnings = $summary | Where-Object { $_.MessageData.Message -eq "0 warnings" } | Select-Object -First 1
if (-not $zeroWarnings -or $zeroWarnings.MessageData.ForegroundColor -ne [ConsoleColor]::Gray) {
    throw "The zero-warning summary must use a neutral color."
}

$cli = Join-Path $root "muxx.cmd"
$compact = @(& $cli --no-banner)
if ($LASTEXITCODE -ne 0 -or $compact -contains $script:MuxxBanner[0] -or $compact[0] -notmatch '^MUXX-CLI v') {
    throw "The quick check failed to accept --no-banner."
}
$plain = (& $cli check git --ascii --no-color) -join [Environment]::NewLine
if ($LASTEXITCODE -ne 0 -or $plain -notmatch 'Coverage\s+\[[#.]+\]\s+\d+%' -or
    $plain.Contains([string][char]27) -or $plain.Contains([string][char]0x2713)) {
    throw "Redirected check output is not plain text."
}

$requested = (& $cli where git --color) -join [Environment]::NewLine
if ($LASTEXITCODE -ne 0 -or $requested -notmatch 'Tool Location' -or $requested.Contains([string][char]27)) {
    throw "--color must be accepted and keep redirected output plain."
}

function Invoke-JsonCase {
    param([string[]]$Tokens, [int]$ExpectedExit = 0)
    $lines = & $cli @Tokens
    if ($LASTEXITCODE -ne $ExpectedExit) { throw "Unexpected exit code for $($Tokens -join ' ')." }
    $text = $lines -join [Environment]::NewLine
    if ($text.Contains([string][char]27) -or $text -notmatch '^\s*\{') { throw "JSON is mixed with terminal output." }
    ConvertFrom-Json -InputObject $text
}

$check = Invoke-JsonCase @("--json","check","git","muxx-invalid-tool")
if ($check.command -ne "check" -or @($check.tools).Count -ne 1 -or $check.tools[0].Id -ne "git" -or
    $check.unknown -notcontains "muxx-invalid-tool" -or ($check.summary.installed + $check.summary.warnings + $check.summary.missing) -ne 1) {
    throw "The check JSON is missing tool data."
}
$where = Invoke-JsonCase @("where","git","--json")
if ($where.command -ne "where" -or $where.tool.Id -ne "git") { throw "The where JSON is missing tool data." }
$path = Invoke-JsonCase @("path","--check","--json")
if ($path.command -ne "path" -or @($path.scopes.PSObject.Properties).Count -ne 3) { throw "PATH JSON is missing scopes." }
$failure = Invoke-JsonCase @("where","muxx-invalid-tool","--json") 1
if ($failure.error -notlike "Unknown tool:*") { throw "JSON errors lost the original message." }
$blocked = Invoke-JsonCase @("path","--clean","--yes","--json") 1
if ($blocked.error -notlike "*PATH analysis only*") { throw "JSON mode should reject mutating PATH operations." }
$unicode = [char]::ConvertFromUtf32(0x1F600)
$encoded = ConvertTo-MuxxJson @{message=$unicode}
if ($encoded -match '[^\x00-\x7F]' -or (ConvertFrom-Json -InputObject $encoded).message -cne $unicode) {
    throw "Legacy console encoding can corrupt JSON data."
}
Write-Host "UI output tests passed."

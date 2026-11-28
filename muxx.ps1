#requires -version 5.1
[CmdletBinding(PositionalBinding=$false)]
param(
    [Parameter(Position=0, ValueFromRemainingArguments=$true)][string[]]$Tokens,
    [string]$Command,
    [string[]]$CommandArgs
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
$script:MuxxRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:MuxxVersion = "1.0.8"

@("output","utils","registry","checker","installer","updater","doc","doctor","commands") | ForEach-Object {
    $file = Join-Path $script:MuxxRoot "src\$_.ps1"
    if (-not (Test-Path -LiteralPath $file)) { throw "Required MUXX file is missing: $file" }
    . $file
}

try {
    # powershell.exe -File can report an internal pipeline even in a native console.
    $nativeFile = $false
    $processArguments = [Environment]::GetCommandLineArgs()
    for ($i = 1; $i -lt ($processArguments.Length - 1); $i++) {
        if ($processArguments[$i] -eq "-File") {
            $nativeFile = [IO.Path]::GetFullPath($processArguments[$i + 1]) -eq $PSCommandPath
            break
        }
    }
    $plainOutput = -not $nativeFile -and $MyInvocation.PipelineLength -gt 1
    Invoke-MuxxCommand -Command $Command -Arguments (@($CommandArgs) + @($Tokens)) -PlainOutput:$plainOutput
}
catch { Write-MuxxError $_.Exception.Message; exit 1 }

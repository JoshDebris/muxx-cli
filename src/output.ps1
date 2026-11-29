$script:MuxxOutput = $null
$script:MuxxProgressLength = 0
$script:MuxxBanner = @'
'##::::::::::::::::'###:::'###'###:::'###:###::::###:###::::###
. ##::::::::::::::: ####:'#### ###::: ###:.###::###::.###::###:
:. ##:::::::::::::: ########## ###::: ###::.######::::.######::
::. ##::::::::::::: ########## ###::: ###:::.####::::::.####:::
:: ##:::::::::::::: ### ## ### ###::: ###:::######:::::######::
: ##::::::::::::::: ###.:: ### ###::: ###::###:.###:::###:.###:
 ##::::'########::: ###::: ###. ########::###:::.###:###:::.###
..:::::.......:::::..:::::..:::.......::::.::::::..::..:::::..:
'@ -split '\r?\n'

function Initialize-MuxxOutput {
    param([switch]$NoColor, [switch]$Ascii, [switch]$Json, [switch]$Plain, [switch]$Color, [switch]$NoBanner)
    $consoleOutput = $false
    $interactive = $false
    $unicode = $false
    try {
        $consoleOutput = -not $Json -and -not $Plain -and $Host.Name -eq "ConsoleHost" -and
            -not [Console]::IsInputRedirected -and
            -not [Console]::IsOutputRedirected -and
            -not ([Environment]::GetCommandLineArgs() -icontains "-NonInteractive")
        $interactive = $consoleOutput -and [Console]::WindowWidth -gt 0 -and
            ($env:TERM -ne "dumb" -or $env:WT_SESSION -or $env:ConEmuPID)
    } catch {}
    try { $unicode = $consoleOutput -and [Console]::OutputEncoding.CodePage -eq 65001 } catch {}
    $script:MuxxOutput = [pscustomobject]@{
        Interactive = $interactive
        # Write-Host uses native console colors and does not require ANSI or a TERM setting.
        Color = $consoleOutput -and -not $NoColor -and ($Color -or -not $env:NO_COLOR)
        Unicode = $unicode -and -not $Ascii
        Json = [bool]$Json
        NoBanner = [bool]$NoBanner
        Style = (Get-Variable -Name PSStyle -ValueOnly -ErrorAction SilentlyContinue)
    }
}

function Get-MuxxOutput {
    if ($null -eq $script:MuxxOutput) { Initialize-MuxxOutput }
    $script:MuxxOutput
}

function Get-MuxxWidth {
    if ((Get-MuxxOutput).Interactive) {
        try { return [Math]::Max(12, [Console]::WindowWidth - 1) } catch {}
    }
    80
}

function Write-MuxxLine {
    param([AllowNull()]$Text = "", [ConsoleColor]$ForegroundColor, [switch]$NoNewline)
    $outputMode = Get-MuxxOutput
    if ($outputMode.Json) { return }
    if ($outputMode.Color -and $PSBoundParameters.ContainsKey("ForegroundColor")) {
        $style = $outputMode.Style
        if ($style -and $style.OutputRendering -eq "PlainText") {
            try {
                # PowerShell 7 also interprets NO_COLOR. Honor MUXX's explicit override.
                $style.OutputRendering = "Ansi"
                Write-Host $Text -ForegroundColor $ForegroundColor -NoNewline:$NoNewline
            } finally { $style.OutputRendering = "PlainText" }
        } else {
            Write-Host $Text -ForegroundColor $ForegroundColor -NoNewline:$NoNewline
        }
    } else {
        Write-Host $Text -NoNewline:$NoNewline
    }
}

function Get-MuxxGlyph {
    param([ValidateSet("Success","Warning","Missing","Error")][string]$Status)
    $unicode = (Get-MuxxOutput).Unicode
    switch ($Status) {
        "Success" { if ($unicode) { [char]0x2713 } else { "+" } }
        "Warning" { "!" }
        "Missing" { "-" }
        "Error" { if ($unicode) { [char]0x00D7 } else { "x" } }
    }
}

function Write-MuxxHeader {
    param([string]$Subtitle, [switch]$Banner)
    if ($Banner) {
        $outputMode = Get-MuxxOutput
        if ($outputMode.Interactive -and -not $outputMode.NoBanner -and (Get-MuxxWidth) -ge 63) {
            foreach ($line in $script:MuxxBanner) {
                Write-MuxxLine $line -ForegroundColor Cyan
            }
        }
    }
    $title = "MUXX-CLI v$script:MuxxVersion"
    if (-not $Subtitle) {
        Write-MuxxLine $title -ForegroundColor Cyan
    } elseif ($title.Length + $Subtitle.Length + 5 -le (Get-MuxxWidth)) {
        Write-MuxxLine $title -ForegroundColor Cyan -NoNewline
        Write-MuxxLine "  /  $Subtitle" -ForegroundColor Gray
    } else {
        Write-MuxxLine $title -ForegroundColor Cyan
        Write-MuxxLine $Subtitle -ForegroundColor Gray
    }
}

function Write-MuxxSection {
    param([string]$Title)
    Write-MuxxLine
    Write-MuxxLine $Title.ToUpperInvariant() -ForegroundColor DarkCyan
}

function Write-MuxxKeyValue {
    param([string]$Label, [AllowNull()]$Value, [ConsoleColor]$ForegroundColor)
    $width = Get-MuxxWidth
    $column = [Math]::Min(18, [Math]::Max(8, [int]($width / 3)))
    if ($Label.Length -ge $column -or $column + ([string]$Value).Length -gt $width) {
        Write-MuxxLine $Label -ForegroundColor Gray
        $text = "  $Value"
    } else {
        Write-MuxxLine ($Label.PadRight($column)) -ForegroundColor Gray -NoNewline
        $text = [string]$Value
    }
    if ($PSBoundParameters.ContainsKey("ForegroundColor")) {
        Write-MuxxLine $text -ForegroundColor $ForegroundColor
    } else { Write-MuxxLine $text }
}

function Write-MuxxStatus {
    param([string]$Status,[string]$Name,[string]$Detail="")
    $width = Get-MuxxWidth
    $layout = switch ($Status) {
        "Installed" { @{Text="Installed"; Color="Green"; Glyph="Success"} }
        "NotInstalled" { @{Text="Not installed"; Color="Yellow"; Glyph="Missing"} }
        default { @{Text="Warning"; Color="DarkYellow"; Glyph="Warning"} }
    }
    $label = "$(Get-MuxxGlyph $layout.Glyph) $Name"
    $column = [Math]::Min(18, [Math]::Max(12, [int]($width / 3)))
    $compact = $column + 13 -gt $width -or $label.Length -ge $column
    if ($compact) {
        Write-MuxxLine $label -ForegroundColor $layout.Color
        Write-MuxxLine "  $($layout.Text)" -ForegroundColor $layout.Color
        if ($Detail) { Write-MuxxLine "  $Detail" }
        return
    }
    Write-MuxxLine "$(Get-MuxxGlyph $layout.Glyph) " -ForegroundColor $layout.Color -NoNewline
    Write-MuxxLine ($Name.PadRight($column - 2)) -NoNewline
    if (-not $Detail) {
        Write-MuxxLine $layout.Text -ForegroundColor $layout.Color
    } elseif ($column + 15 + $Detail.Length -le $width) {
        Write-MuxxLine ($layout.Text.PadRight(15)) -ForegroundColor $layout.Color -NoNewline
        Write-MuxxLine $Detail
    } else {
        Write-MuxxLine $layout.Text -ForegroundColor $layout.Color
        Write-MuxxLine "  $Detail"
    }
}

function Write-MuxxProgress {
    param([int]$Current,[int]$Total,[string]$Activity)
    if (-not (Get-MuxxOutput).Interactive) { return }
    $width = Get-MuxxWidth
    $text = "[$Current/$Total] $Activity"
    if ($text.Length -gt $width) { $text = $text.Substring(0, $width) }
    $length = [Math]::Min($width,[Math]::Max($script:MuxxProgressLength,$text.Length))
    try {
        [Console]::Write([string][char]13 + $text.PadRight($length))
        $script:MuxxProgressLength = $length
    } catch {}
}

function Clear-MuxxProgress {
    if (-not $script:MuxxProgressLength) { return }
    try { [Console]::Write(([string][char]13 + (" " * [Math]::Min((Get-MuxxWidth),$script:MuxxProgressLength)) + [string][char]13)) }
    catch {}
    $script:MuxxProgressLength = 0
}

function Write-MuxxError {
    param([string]$Message)
    if ((Get-MuxxOutput).Json) {
        ConvertTo-MuxxJson ([ordered]@{version=$script:MuxxVersion; error=$Message})
    } else { Write-MuxxLine "MUXX error: $Message" -ForegroundColor Red }
}

function Get-MuxxCheckSummary {
    param([object[]]$Results,[Diagnostics.Stopwatch]$Stopwatch)
    $ok = @($Results | Where-Object Status -eq "Installed").Count
    $missing = @($Results | Where-Object Status -eq "NotInstalled").Count
    $warnings = @($Results | Where-Object Status -eq "Warning").Count
    $score = if ($Results.Count) { [Math]::Round(100 * $ok / $Results.Count) } else { 0 }
    [ordered]@{installed=$ok; missing=$missing; warnings=$warnings; coverage=$score; elapsedSeconds=$Stopwatch.Elapsed.TotalSeconds}
}

function Write-MuxxCheckJson {
    param([string]$Scope,[object[]]$Results,[Diagnostics.Stopwatch]$Stopwatch,[string[]]$Unknown=@())
    Write-MuxxJson "check" @{
        scope=$Scope
        tools=@($Results | Select-Object Id,Name,Category,Status,Installed,Version,Path,Message,OnPath,Discovery,Repairable)
        unknown=$Unknown
        summary=(Get-MuxxCheckSummary $Results $Stopwatch)
    }
}

function Write-MuxxSummary {
    param([object[]]$Results,[Diagnostics.Stopwatch]$Stopwatch)
    if ((Get-MuxxOutput).Json) { return }
    $summary = Get-MuxxCheckSummary $Results $Stopwatch
    Write-MuxxSection "Summary"
    Write-MuxxLine "$($summary.installed) installed" -ForegroundColor Green -NoNewline
    Write-MuxxLine "  /  " -ForegroundColor DarkGray -NoNewline
    $warningColor = if ($summary.warnings) { "DarkYellow" } else { "Gray" }
    Write-MuxxLine "$($summary.warnings) warnings" -ForegroundColor $warningColor -NoNewline
    Write-MuxxLine "  /  " -ForegroundColor DarkGray -NoNewline
    Write-MuxxLine "$($summary.missing) missing" -ForegroundColor Yellow
    $cells = [Math]::Min(12, [Math]::Max(4, (Get-MuxxWidth)-27))
    $filled = [int][Math]::Round($summary.coverage * $cells / 100)
    $unicode = (Get-MuxxOutput).Unicode
    $fullCell = if ($unicode) { [string][char]0x2588 } else { "#" }
    $emptyCell = if ($unicode) { [string][char]0x2591 } else { "." }
    Write-MuxxLine "Coverage  [" -NoNewline
    if ($filled) { Write-MuxxLine ($fullCell * $filled) -ForegroundColor Cyan -NoNewline }
    if ($filled -lt $cells) { Write-MuxxLine ($emptyCell * ($cells-$filled)) -ForegroundColor DarkGray -NoNewline }
    Write-MuxxLine "] $($summary.coverage)%" -NoNewline
    Write-MuxxLine ("  /  {0:N2}s" -f $summary.elapsedSeconds) -ForegroundColor Gray
}

function Write-MuxxJson {
    param([string]$Command,[System.Collections.IDictionary]$Data)
    $response = [ordered]@{version=$script:MuxxVersion; command=$Command}
    foreach ($key in $Data.Keys) { $response[$key] = $Data[$key] }
    ConvertTo-MuxxJson $response
}

function ConvertTo-MuxxJson {
    param($Data)
    $json = ConvertTo-Json -InputObject $Data -Depth 8
    # Preserve Unicode data even when the caller's native stdout uses a legacy code page.
    [regex]::Replace($json, '[^\x00-\x7F]', {
        param($match)
        '\u{0:x4}' -f [int][char]$match.Value
    })
}

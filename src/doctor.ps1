# ---------------------------------------------------------------------------
# Doctor result accumulators  (reset by Invoke-MuxxDoctor each run)
# ---------------------------------------------------------------------------
$script:_DocPassed   = 0
$script:_DocWarnings = 0
$script:_DocProblems = 0
$script:_DocFixes    = [System.Collections.Generic.List[string]]::new()

function Add-DoctorPass {
    param([string]$Text)
    Write-MuxxLine "$(Get-MuxxGlyph Success) " -ForegroundColor Green -NoNewline
    Write-MuxxLine $Text
    $script:_DocPassed++
}

function Add-DoctorWarn {
    param([string]$Text, [string]$Fix = "")
    Write-MuxxLine "! " -ForegroundColor DarkYellow -NoNewline
    Write-MuxxLine $Text
    $script:_DocWarnings++
    if ($Fix) { [void]$script:_DocFixes.Add($Fix) }
}

function Add-DoctorFail {
    param([string]$Text, [string]$Fix = "")
    Write-MuxxLine "$(Get-MuxxGlyph Error) " -ForegroundColor Red -NoNewline
    Write-MuxxLine $Text
    $script:_DocProblems++
    if ($Fix) { [void]$script:_DocFixes.Add($Fix) }
}

function Add-DoctorMissing {
    param([string]$Text, [string]$Fix, [switch]$Optional)
    Write-MuxxLine "$(Get-MuxxGlyph Missing) $Text" -ForegroundColor Yellow
    if ($Optional) { $script:_DocWarnings++ } else { $script:_DocProblems++ }
    if ($Fix) { [void]$script:_DocFixes.Add($Fix) }
}

# ---------------------------------------------------------------------------
# Sections
# ---------------------------------------------------------------------------

function Get-DoctorTool {
    param([string]$Id)
    Resolve-MuxxToolCommand (Find-MuxxTool $Id)
}

function Write-DoctorToolLocation {
    param([string]$Name, $Command)
    if ($Command.OnPath) {
        Add-DoctorPass "$Name is on PATH"
    } elseif ($Command.Repairable) {
        Add-DoctorWarn "$Name is installed outside PATH ($($Command.Source))" "muxx repair --path --dry-run"
    } else {
        Add-DoctorWarn "$Name is installed outside PATH ($($Command.Source)); manual review required"
    }
}

function Invoke-DoctorPathSection {
    Write-MuxxSection "PATH"

    $muxxDir   = $script:MuxxRoot
    $pathParts = @($env:Path -split ";" | Where-Object { $_ })

    # MUXX in PATH
    if ($pathParts -contains $muxxDir) {
        Add-DoctorPass "MUXX directory found in PATH"
    } else {
        Add-DoctorFail "MUXX directory not in PATH"
    }

    foreach ($toolId in @("python", "ripgrep", "msbuild")) {
        $tool = Find-MuxxTool $toolId
        $cmd = Resolve-MuxxToolCommand $tool
        if ($cmd) { Write-DoctorToolLocation $tool.Name $cmd }
    }

    # Duplicate PATH entries
    $uniqueCount = (@($pathParts | Select-Object -Unique)).Count
    $dupCount    = $pathParts.Count - $uniqueCount
    if ($dupCount -gt 0) {
        Add-DoctorWarn "$dupCount duplicate PATH $(if($dupCount -eq 1){'entry'}else{'entries'}) found"
    } else {
        Add-DoctorPass "No duplicate PATH entries"
    }
}

function Invoke-DoctorPhpSection {
    Write-MuxxSection "PHP"

    $phpCmd = Get-DoctorTool "php"

    if ($phpCmd) {
        Write-DoctorToolLocation "PHP" $phpCmd

        # Composer
        $composerCmd = Get-DoctorTool "composer"
        if ($composerCmd) {
            Write-DoctorToolLocation "Composer" $composerCmd
        } else {
            Add-DoctorMissing "Composer not found" "muxx install composer"
        }

    } else {
        Add-DoctorMissing "PHP not found" "muxx install php"
    }
}

function Invoke-DoctorNodeSection {
    Write-MuxxSection "NODE.JS"

    $nodeCmd = Get-DoctorTool "node"

    if ($nodeCmd) {
        Write-DoctorToolLocation "Node.js" $nodeCmd

        $npmCmd = Get-DoctorTool "npm"

        if ($npmCmd) {
            Write-DoctorToolLocation "npm" $npmCmd

            # npm should live in the same directory as node
            $nodeDir = Split-Path -Parent $nodeCmd.Source
            $npmDir  = Split-Path -Parent $npmCmd.Source
            if ($nodeDir -eq $npmDir) {
                Add-DoctorPass "npm belongs to current Node.js installation"
            } else {
                Add-DoctorWarn "npm path differs from node path (may indicate multiple Node installs)"
            }
        } else {
            Add-DoctorMissing "npm not found" "Reinstall Node.js from nodejs.org"
        }
    } else {
        Add-DoctorMissing "Node.js not found" "muxx install node"
    }
}

function Invoke-DoctorDockerSection {
    Write-MuxxSection "DOCKER"

    $dockerCmd = Get-DoctorTool "docker"

    if ($dockerCmd) {
        Write-DoctorToolLocation "Docker" $dockerCmd
    } else {
        Add-DoctorMissing "Docker not found" "muxx install docker"
    }

    # WSL
    $wslCmd = Get-DoctorTool "wsl"
    if ($wslCmd) {
        Write-DoctorToolLocation "WSL" $wslCmd
        if (-not $dockerCmd) {
            Add-DoctorWarn "Docker can be installed, prerequisites look good"
        }
    } else {
        Add-DoctorMissing "WSL not found (recommended for Docker on Windows)" -Optional
    }
}

function Invoke-DoctorGitSection {
    Write-MuxxSection "GIT"

    $gitCmd = Get-DoctorTool "git"

    if ($gitCmd) {
        Write-DoctorToolLocation "Git" $gitCmd

        # user.name
        try {
            $name = (& $gitCmd.Source config --global user.name 2>$null)
            if ($name) {
                Add-DoctorPass "User name configured ($name)"
            } else {
                Add-DoctorFail "User name not configured" 'git config --global user.name "Your Name"'
            }
        } catch {
            Add-DoctorWarn "Could not read git user.name"
        }

        # user.email
        try {
            $email = (& $gitCmd.Source config --global user.email 2>$null)
            if ($email) {
                Add-DoctorPass "User email configured ($email)"
            } else {
                Add-DoctorFail "User email not configured" 'git config --global user.email "you@example.com"'
            }
        } catch {
            Add-DoctorWarn "Could not read git user.email"
        }
    } else {
        Add-DoctorMissing "Git not found" "muxx install git"
    }
}

function Invoke-DoctorPowerShellSection {
    Write-MuxxSection "POWERSHELL"

    $ver = $PSVersionTable.PSVersion
    if ($ver.Major -ge 7) {
        Add-DoctorPass "PowerShell $($ver.ToString()) detected"
    } else {
        Add-DoctorPass "Windows PowerShell $($ver.ToString()) detected"
    }

    # Execution policy
    try {
        $policy     = Get-ExecutionPolicy
        $restricted = @("Restricted", "AllSigned")
        if ($restricted -contains $policy) {
            Add-DoctorFail "Execution policy is $policy - MUXX scripts may be blocked" "Set-ExecutionPolicy RemoteSigned -Scope CurrentUser"
        } else {
            Add-DoctorPass "Execution policy allows MUXX ($policy)"
        }
    } catch {
        Add-DoctorWarn "Could not read execution policy"
    }

    # UTF-8 / Unicode console output check
    $isPSCore = $ver.Major -ge 6
    $enc      = [Console]::OutputEncoding
    $isUtf8   = ($enc.CodePage -eq 65001) -or ($OutputEncoding.CodePage -eq 65001) -or $isPSCore -or $env:WT_SESSION -or $env:CMDER_ROOT

    if ($isUtf8) {
        Add-DoctorPass "UTF-8 / Unicode console output available"
    } else {
        Add-DoctorWarn "Console encoding is $($enc.EncodingName) (CodePage $($enc.CodePage)) - external tool output may require UTF-8"
    }
}

function Invoke-DoctorMuxxSection {
    Write-MuxxSection "MUXX"

    $dir = $script:MuxxRoot

    if (-not (Test-Path $dir)) {
        Add-DoctorFail "Installation directory not found ($dir)"
        return
    }
    Add-DoctorPass "Installation directory found"

    # Source files
    $sourceFiles = @(
        "muxx.ps1", "muxx.cmd", "help.txt",
        "src\output.ps1", "src\utils.ps1", "src\registry.ps1",
        "src\checker.ps1", "src\installer.ps1", "src\updater.ps1",
        "src\doc.ps1", "src\doctor.ps1", "src\commands.ps1"
    )
    $missing = @($sourceFiles | Where-Object { -not (Test-Path (Join-Path $dir $_)) })
    if ($missing.Count -eq 0) {
        Add-DoctorPass "All source files present"
    } else {
        Add-DoctorFail "$($missing.Count) source file(s) missing" "muxx update"
    }

    # MUXX in PATH
    $pathParts = @($env:Path -split ";" | Where-Object { $_ })
    if ($pathParts -contains $dir) {
        Add-DoctorPass "MUXX available in PATH"
    } else {
        Add-DoctorFail "MUXX not in PATH"
    }

    # GitHub API reachable
    try {
        $headers = @{ "User-Agent" = "muxx-cli/$($script:MuxxVersion)" }
        $null = Invoke-RestMethod -Uri "https://api.github.com/repos/JoshDebris/muxx-cli/releases/latest" -Headers $headers -UseBasicParsing -ErrorAction Stop
        Add-DoctorPass "Update check reachable"
    } catch {
        Add-DoctorWarn "Update check not reachable (GitHub API)"
    }
}

# ---------------------------------------------------------------------------
# Main entry point
# ---------------------------------------------------------------------------

function Invoke-MuxxDoctor {
    $sw = [Diagnostics.Stopwatch]::StartNew()

    # Reset all accumulators
    $script:_DocPassed   = 0
    $script:_DocWarnings = 0
    $script:_DocProblems = 0
    $script:_DocFixes    = [System.Collections.Generic.List[string]]::new()

    Write-MuxxHeader "Environment Doctor"
    Invoke-DoctorPathSection
    Invoke-DoctorPhpSection
    Invoke-DoctorNodeSection
    Invoke-DoctorDockerSection
    Invoke-DoctorGitSection
    Invoke-DoctorPowerShellSection
    Invoke-DoctorMuxxSection

    # Diagnosis summary
    $sw.Stop()
    Write-MuxxSection "Diagnosis"
    Write-MuxxLine "$script:_DocPassed passed  /  $script:_DocWarnings warnings  /  $script:_DocProblems problems"

    if ($script:_DocFixes.Count -gt 0) {
        Write-MuxxSection "Recommended fixes"
        foreach ($fix in ($script:_DocFixes | Select-Object -Unique)) {
            Write-MuxxLine "  $fix" -ForegroundColor Cyan
        }
    }

    Write-MuxxLine ("Doctor completed in {0:N2} seconds." -f $sw.Elapsed.TotalSeconds) -ForegroundColor DarkGray
}

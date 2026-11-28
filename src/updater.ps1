function Get-MuxxLatestVersion {
    try {
        $headers = @{ "User-Agent" = "muxx-cli/$script:MuxxVersion" }
        $release = Invoke-RestMethod -Uri "https://api.github.com/repos/JoshDebris/muxx-cli/releases/latest" -Headers $headers -UseBasicParsing -ErrorAction Stop
        return $release.tag_name -replace '^v', ''
    } catch {
        throw "Could not fetch latest version from GitHub: $($_.Exception.Message)"
    }
}

function Invoke-MuxxUpdate {
    $repository = "JoshDebris/muxx-cli"
    $dir        = $script:MuxxRoot
    $current    = $script:MuxxVersion

    Write-Host ""
    Write-Host ("Current version".PadRight(20)) -ForegroundColor DarkGray -NoNewline
    Write-Host "v$current"

    Write-Host ("Checking GitHub...".PadRight(20)) -ForegroundColor DarkGray -NoNewline
    $latest = Get-MuxxLatestVersion
    Write-Host "v$latest"
    Write-Host ""

    $pass = [char]0x2713
    if ($current -eq $latest) {
        Write-Host "$pass Already up to date." -ForegroundColor Green
        return
    }

    Write-Host "Updating MUXX..." -ForegroundColor Yellow
    Write-Host ""

    if ($latest -notmatch '^\d+\.\d+\.\d+$') {
        throw "Invalid release version: $latest"
    }
    $archiveUrl = "https://github.com/$repository/archive/refs/tags/v$latest.zip"
    $prevProgress = $ProgressPreference
    $workDir = Join-Path $dir (".muxx-update-" + [guid]::NewGuid().ToString("N"))
    $backup = Join-Path $workDir "backup"
    $attempted = New-Object 'System.Collections.Generic.List[string]'
    $keepBackup = $false
    $lockName = "Global\MuxxUpdate-" + ($dir.ToUpperInvariant() -replace '[\\/]', '|')
    $updateLock = New-Object System.Threading.Mutex($false, $lockName)
    $ownsLock = $false

    try {
        try {
            $ownsLock = $updateLock.WaitOne(0)
        } catch [System.Threading.AbandonedMutexException] {
            $ownsLock = $true
        }
        if (-not $ownsLock) { throw "Another update is already running." }
        $ProgressPreference = "SilentlyContinue"

        New-Item -ItemType Directory -Path $workDir -ErrorAction Stop | Out-Null
        $archive = Join-Path $workDir "release.zip"
        $expanded = Join-Path $workDir "staged"
        Invoke-WebRequest -Uri $archiveUrl -OutFile $archive -UseBasicParsing -ErrorAction Stop
        Expand-Archive -LiteralPath $archive -DestinationPath $expanded -ErrorAction Stop
        $roots = @(Get-ChildItem -LiteralPath $expanded -Directory -ErrorAction Stop)
        if ($roots.Count -ne 1) { throw "Unexpected release archive layout." }
        $staging = $roots[0].FullName
        $source = Join-Path $staging "src"
        $modules = @(Get-ChildItem -LiteralPath $source -File -Filter "*.ps1" -ErrorAction Stop)
        if (-not $modules.Count) { throw "The release archive contains no MUXX modules." }
        $files = @($modules | ForEach-Object { "src/$($_.Name)" }) + @("help.txt","uninstall.ps1","muxx.cmd","muxx.ps1")

        foreach ($f in $files) {
            $download = Join-Path $staging $f
            if (-not (Test-Path -LiteralPath $download -PathType Leaf)) {
                throw "Required release file is missing: $f"
            }
            Unblock-File -LiteralPath $download -ErrorAction SilentlyContinue
        }

        # cmd.exe can resume reading the running batch file after PowerShell exits.
        # Keep the installed launcher and only restore it if it is missing.
        if (Test-Path -LiteralPath (Join-Path $dir "muxx.cmd") -PathType Leaf) {
            $files = @($files | Where-Object { $_ -ne "muxx.cmd" })
        }

        foreach ($f in $files) {
            $target = Join-Path $dir $f
            if (Test-Path -LiteralPath $target -PathType Container) {
                throw "Expected a file at $target"
            }
            if (Test-Path -LiteralPath $target) {
                $saved = Join-Path $backup $f
                New-Item -ItemType Directory -Path (Split-Path -Parent $saved) -Force -ErrorAction Stop | Out-Null
                Copy-Item -LiteralPath $target -Destination $saved -ErrorAction Stop
            }
        }

        foreach ($f in $files) {
            $target = Join-Path $dir $f
            New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force -ErrorAction Stop | Out-Null
            $attempted.Add($f)
            Copy-Item -LiteralPath (Join-Path $staging $f) -Destination $target -Force -ErrorAction Stop
        }
    } catch {
        $updateError = $_.Exception.Message
        $restoreErrors = @()
        for ($i = $attempted.Count - 1; $i -ge 0; $i--) {
            $f = $attempted[$i]
            $target = Join-Path $dir $f
            $saved = Join-Path $backup $f
            try {
                if (Test-Path -LiteralPath $saved) {
                    Copy-Item -LiteralPath $saved -Destination $target -Force -ErrorAction Stop
                } elseif (Test-Path -LiteralPath $target) {
                    Remove-Item -LiteralPath $target -Force -ErrorAction Stop
                }
            } catch {
                $restoreErrors += "$($f): $($_.Exception.Message)"
            }
        }
        if ($restoreErrors.Count) {
            $keepBackup = $true
            throw "Update failed: $updateError. Rollback failed: $($restoreErrors -join '; '). Backup retained at $backup"
        }
        throw "Update failed: $updateError"
    } finally {
        $ProgressPreference = $prevProgress
        if (-not $keepBackup -and (Test-Path -LiteralPath $workDir)) {
            $resolvedWorkDir = (Resolve-Path -LiteralPath $workDir).ProviderPath
            if ($resolvedWorkDir -eq [IO.Path]::GetFullPath($workDir)) {
                Remove-Item -LiteralPath $resolvedWorkDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        if ($ownsLock) { $updateLock.ReleaseMutex() }
        $updateLock.Dispose()
    }

    Write-Host "$pass Files updated" -ForegroundColor Green
    Write-Host ""
    Write-Host "MUXX-CLI updated to v$latest" -ForegroundColor Cyan
    Write-Host "Open a new terminal to use the updated version." -ForegroundColor DarkGray
}

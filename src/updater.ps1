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

    $files = @(
        "muxx.ps1",
        "muxx.cmd",
        "help.txt",
        "uninstall.ps1",
        "src/output.ps1",
        "src/utils.ps1",
        "src/registry.ps1",
        "src/checker.ps1",
        "src/installer.ps1",
        "src/updater.ps1",
        "src/doc.ps1",
        "src/doctor.ps1",
        "src/repair.ps1",
        "src/commands.ps1"
    )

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

    $base         = "https://raw.githubusercontent.com/$repository/refs/tags/v$latest"
    $cacheBust    = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $prevProgress = $ProgressPreference
    $workDir = Join-Path $dir (".muxx-update-" + [guid]::NewGuid().ToString("N"))
    $staging = Join-Path $workDir "staged"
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

        foreach ($f in $files) {
            $download = Join-Path $staging $f
            New-Item -ItemType Directory -Path (Split-Path -Parent $download) -Force -ErrorAction Stop | Out-Null
            Invoke-WebRequest -Uri "$base/$($f)?cb=$cacheBust" -OutFile $download -UseBasicParsing -ErrorAction Stop
            Unblock-File -LiteralPath $download -ErrorAction SilentlyContinue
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

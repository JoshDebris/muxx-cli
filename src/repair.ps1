function Get-MuxxUserPathState {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Environment")
    try {
        if ($key -and $key.GetValueNames() -contains "Path") {
            return [pscustomobject]@{
                Value = $key.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                Kind = [string]$key.GetValueKind("Path")
            }
        }
        [pscustomobject]@{Value=$null; Kind=$null}
    } finally {
        if ($key) { $key.Dispose() }
    }
}

function Set-MuxxUserPathValue {
    param([AllowNull()]$Value, [string]$Kind)
    [Environment]::SetEnvironmentVariable("Path", $Value, "User")
    if ($Kind -eq "ExpandString" -or ($Kind -eq "String" -and $Value -eq "")) {
        # Windows PowerShell's .NET API writes a plain string and treats empty as deletion.
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Environment")
        try { $key.SetValue("Path", $Value, [Microsoft.Win32.RegistryValueKind]$Kind) }
        finally { $key.Dispose() }
    }
}

function Get-MuxxPathKey {
    param([string]$Entry)
    $expanded = [Environment]::ExpandEnvironmentVariables($Entry.Trim().Trim('"'))
    if ($expanded -notmatch '^(?:[A-Za-z]:[\\/]|\\\\)') { return }
    try { [IO.Path]::GetFullPath($expanded).TrimEnd('\','/') }
    catch [ArgumentException] {}
    catch [NotSupportedException] {}
    catch [IO.PathTooLongException] {}
}

function Add-MuxxPathDirectories {
    param([AllowNull()][string]$Value, [string[]]$Directories)
    if (-not $Directories.Count) { return $Value }
    if (-not $Value) { return ($Directories -join ";") }
    "$Value;$($Directories -join ';')"
}

function Get-MuxxRepairLocations {
    param([hashtable]$Tool)
    $command = Resolve-MuxxToolCommand $Tool
    if ($command) {
        if (-not $command.OnPath) { $command.Source }
        return
    }
    if ($Tool.Id -ne "msbuild") {
        (Find-MuxxToolLocations $Tool).Found | ForEach-Object { $_.Path }
    }
}

function Invoke-MuxxPathUndo {
    param([string]$BackupDirectory)
    $file = Get-ChildItem -LiteralPath $BackupDirectory -File -Filter "path-*.json" -ErrorAction SilentlyContinue |
        Where-Object Name -NotLike "*.undone.json" | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $file) { throw "No PATH repair backup found." }
    $backup = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
    $current = Get-MuxxUserPathState
    if ($current.Value -cne $backup.After -or $current.Kind -ne $backup.AfterKind) {
        throw "User PATH changed since the last repair. Review the backup before restoring: $($file.FullName)"
    }

    $protected = @(([Environment]::GetEnvironmentVariable("Path","Machine") + ";" + $backup.Before) -split ";" |
        ForEach-Object { Get-MuxxPathKey $_ }) + @($backup.KeepInSession)
    $removed = @($backup.Added | ForEach-Object { Get-MuxxPathKey $_ })
    $session = @($env:Path -split ";" | Where-Object {
        $key = Get-MuxxPathKey $_
        $key -notin $removed -or $key -in $protected
    }) -join ";"

    Set-MuxxUserPathValue $backup.Before $backup.BeforeKind
    [Environment]::SetEnvironmentVariable("Path", $session, "Process")
    $archiveName = $file.BaseName + ".undone.json"
    Rename-Item -LiteralPath $file.FullName -NewName $archiveName
    Write-Host "User PATH restored. Backup retained at $(Join-Path $BackupDirectory $archiveName)"
}

function Invoke-MuxxPathRepair {
    param([string[]]$Arguments, [string]$BackupDirectory = (Join-Path $HOME ".muxx\backups"))
    $modes = @($Arguments | Where-Object { $_ -in "--dry-run","--yes","--undo" })
    if ($Arguments -notcontains "--path" -or $Arguments.Count -ne 2 -or $modes.Count -ne 1) {
        throw "Usage: muxx repair --path --dry-run | --yes | --undo"
    }
    $mode = $modes[0]
    Write-MuxxHeader "PATH Repair"

    $lock = $null
    $ownsLock = $false
    try {
        if ($mode -ne "--dry-run") {
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $lock = New-Object System.Threading.Mutex($false, "Global\MuxxPathRepair-$sid")
            try { $ownsLock = $lock.WaitOne(0) }
            catch [System.Threading.AbandonedMutexException] { $ownsLock = $true }
            if (-not $ownsLock) { throw "Another PATH repair is already running." }
        }
        if ($mode -eq "--undo") {
            Invoke-MuxxPathUndo $backupDirectory
            return
        }

        $before = Get-MuxxUserPathState
        $machine = [Environment]::GetEnvironmentVariable("Path","Machine")
        $persistentKeys = @(("$machine;" + $before.Value) -split ";" | ForEach-Object { Get-MuxxPathKey $_ })
        $sessionKeys = @($env:Path -split ";" | ForEach-Object { Get-MuxxPathKey $_ })
        $userAdds = @()
        $sessionAdds = @()
        $planned = @()
        $skipped = 0

        foreach ($tool in Get-MuxxToolRegistry) {
            $names = @($tool.Command)
            if (-not [IO.Path]::GetExtension($tool.Command)) { $names += "$($tool.Command).exe", "$($tool.Command).cmd", "$($tool.Command).bat" }
            $directories = @(Get-MuxxRepairLocations $tool | ForEach-Object {
                if ($_ -and [IO.Path]::GetFileName($_) -in $names -and (Test-Path -LiteralPath $_ -PathType Leaf)) {
                    $directory = Split-Path -LiteralPath $_
                    if ($directory -notmatch '[;%]' -and (Get-MuxxPathKey $directory)) { $directory }
                }
            } | Sort-Object -Unique)
            if (-not $directories.Count) { continue }
            if ($tool.Id -eq "msbuild" -or $directories.Count -gt 1) {
                Write-Host ("[!] {0,-14} Manual review required" -f $tool.Name)
                $skipped++
                continue
            }

            $directory = $directories[0]
            $key = Get-MuxxPathKey $directory
            $addToUser = $key -notin $persistentKeys
            $addToSession = $key -notin $sessionKeys
            if (-not ($addToUser -or $addToSession)) { continue }
            if ($addToUser -and $key -notin @($userAdds | ForEach-Object { Get-MuxxPathKey $_ })) { $userAdds += $directory }
            if ($addToSession -and $key -notin @($sessionAdds | ForEach-Object { Get-MuxxPathKey $_ })) { $sessionAdds += $directory }
            $planned += [pscustomobject]@{Name=$tool.Name; Directory=$directory; Persist=$addToUser}
        }

        $backupPath = $null
        if ($mode -eq "--yes") {
            if ($userAdds.Count) {
                $current = Get-MuxxUserPathState
                if ($current.Value -cne $before.Value -or $current.Kind -ne $before.Kind) { throw "User PATH changed during discovery. Run the repair again." }
                $after = Add-MuxxPathDirectories $before.Value $userAdds
                $afterKind = if ($before.Kind -eq "ExpandString") { "ExpandString" } else { "String" }
                New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
                $stamp = [DateTime]::UtcNow.ToString("yyyyMMdd-HHmmss-fffffff")
                $backupPath = Join-Path $backupDirectory ("path-$stamp-$([guid]::NewGuid().ToString('N')).json")
                [ordered]@{
                    Before=$before.Value; BeforeKind=$before.Kind; After=$after; AfterKind=$afterKind
                    Added=$userAdds; KeepInSession=@($sessionKeys | Where-Object { $_ -in @($userAdds | ForEach-Object { Get-MuxxPathKey $_ }) })
                } | ConvertTo-Json | Set-Content -LiteralPath $backupPath -Encoding UTF8
                Set-MuxxUserPathValue $after $afterKind
            }
            if ($sessionAdds.Count) {
                $session = Add-MuxxPathDirectories $env:Path $sessionAdds
                [Environment]::SetEnvironmentVariable("Path", $session, "Process")
            }
        }

        foreach ($item in $planned) {
            $status = if ($mode -eq "--dry-run") {
                $scope = if ($item.Persist) { "User PATH" } else { "session PATH only" }
                "Would add to $($scope): $($item.Directory)"
            } elseif ($item.Persist) { "PATH repaired" } else { "Session PATH repaired" }
            Write-Host ("[+] {0,-14} {1}" -f $item.Name, $status)
        }
        Write-Host ""
        Write-Host "SUMMARY"
        Write-MuxxRule
        $label = if ($mode -eq "--dry-run") { "Would repair" } else { "Repaired" }
        Write-Host ("{0,-18}{1}" -f $label, $planned.Count)
        Write-Host ("{0,-18}{1}" -f "Skipped", $skipped)
        if ($backupPath) { Write-Host ("{0,-18}{1}" -f "Backup", $backupPath) }
    } finally {
        if ($ownsLock) { $lock.ReleaseMutex() }
        if ($lock) { $lock.Dispose() }
    }
}

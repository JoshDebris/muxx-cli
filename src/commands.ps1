function Open-MuxxEnvironmentKey {
    param([ValidateSet("User","Machine")][string]$Scope, [switch]$Writable)
    $hive = if ($Scope -eq "User") { [Microsoft.Win32.Registry]::CurrentUser } else { [Microsoft.Win32.Registry]::LocalMachine }
    $subkey = if ($Scope -eq "User") { "Environment" } else { "SYSTEM\CurrentControlSet\Control\Session Manager\Environment" }
    $hive.OpenSubKey($subkey, [bool]$Writable)
}

function Get-MuxxStoredPathState {
    param([ValidateSet("User","Machine")][string]$Scope)
    $key = Open-MuxxEnvironmentKey $Scope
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

function Get-MuxxUserPathState { Get-MuxxStoredPathState "User" }

function Set-MuxxStoredPathValue {
    param([ValidateSet("User","Machine")][string]$Scope, [AllowNull()]$Value, [string]$Kind)
    [Environment]::SetEnvironmentVariable("Path", $Value, $Scope)
    if ($Kind -eq "ExpandString" -or ($Kind -eq "String" -and $Value -eq "")) {
        # Windows PowerShell's .NET API writes a plain string and treats empty as deletion.
        $key = Open-MuxxEnvironmentKey $Scope -Writable
        try { $key.SetValue("Path", $Value, [Microsoft.Win32.RegistryValueKind]$Kind) }
        finally { $key.Dispose() }
    }
}

function Set-MuxxUserPathValue {
    param([AllowNull()]$Value, [string]$Kind)
    Set-MuxxStoredPathValue "User" $Value $Kind
}

function Get-MuxxPathKey {
    param([string]$Entry)
    $expanded = [Environment]::ExpandEnvironmentVariables($Entry.Trim().Trim('"'))
    if ($expanded -notmatch '^(?:[A-Za-z]:[\\/]|\\\\)') { return }
    try {
        $full = [IO.Path]::GetFullPath($expanded)
        if ($full -eq [IO.Path]::GetPathRoot($full)) { return $full }
        $full.TrimEnd('\','/')
    }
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
    param([hashtable]$Tool, [string[]]$PersistentKeys)
    $locations = @(Resolve-MuxxToolCommand $Tool -All)
    if (-not $locations.Count -or -not $locations[0].OnPath) { return $locations }

    $source = $locations[0].Source
    $directory = Get-MuxxPathKey (Split-Path -Parent $source)
    if ($Tool.Id -eq "msbuild" -or $directory -in $PersistentKeys) { return }
    $names = @(Get-MuxxToolFileNames $Tool.Command)
    foreach ($pathDirectory in $PersistentKeys) {
        foreach ($name in $names) {
            if (Test-Path -LiteralPath ([IO.Path]::Combine($pathDirectory, $name)) -PathType Leaf -ErrorAction SilentlyContinue) {
                return
            }
        }
    }
    (Find-MuxxToolLocations $Tool -SkipSessionPath).Found
}

function Get-MuxxDirectoryCommandNames {
    param([string]$Directory)
    $extensions = @(".exe", ".com", ".bat", ".cmd", ".ps1") + @($env:PATHEXT -split ';')
    Get-ChildItem -LiteralPath $Directory -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -and $_.Extension -in $extensions } |
        Select-Object -ExpandProperty BaseName -Unique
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
        $commandIndex = $null
        $plannedUserKeys = @()
        $plannedSessionKeys = @()

        foreach ($tool in Get-MuxxToolRegistry) {
            $locations = @(Get-MuxxRepairLocations $tool $persistentKeys)
            if (-not $locations.Count) { continue }
            $directories = @($locations | ForEach-Object { Split-Path -LiteralPath $_.Source } | Sort-Object -Unique)
            if ($directories.Count -ne 1 -or $directories[0] -match '[;%]' -or
                @($locations | Where-Object { -not $_.Repairable }).Count) {
                Write-Host ("[!] {0,-14} Manual review required" -f $tool.Name)
                $skipped++
                continue
            }

            $directory = $directories[0]
            $key = Get-MuxxPathKey $directory
            $addToUser = $key -notin $persistentKeys
            $addToSession = $key -notin $sessionKeys
            if (-not ($addToUser -or $addToSession)) { continue }

            if ($null -eq $commandIndex) {
                $commandIndex = @{}
                foreach ($existing in ($persistentKeys + $sessionKeys | Sort-Object -Unique)) {
                    $commandIndex[$existing] = @(Get-MuxxDirectoryCommandNames $existing)
                }
            }
            $names = @(Get-MuxxDirectoryCommandNames $directory)
            $userConflicts = @()
            $sessionConflicts = @()
            foreach ($existing in $commandIndex.Keys) {
                if ($existing -eq $key) { continue }
                $affectsUser = $addToUser -and $existing -in ($persistentKeys + $plannedUserKeys)
                $affectsSession = $addToSession -and $existing -in ($sessionKeys + $plannedSessionKeys)
                if (-not ($affectsUser -or $affectsSession)) { continue }
                $overlap = @($names | Where-Object { $_ -in $commandIndex[$existing] })
                if ($overlap.Count) {
                    $conflict = "$($overlap -join ', ') in $existing"
                    if ($affectsUser) { $userConflicts += $conflict }
                    if ($affectsSession) { $sessionConflicts += $conflict }
                }
            }
            if ($userConflicts.Count -or ($sessionConflicts.Count -and -not $addToUser)) {
                $conflicts = @($userConflicts + $sessionConflicts | Sort-Object -Unique)
                Write-Host ("[!] {0,-14} Possible command conflict; skipped {1} ({2})" -f $tool.Name, $directory, ($conflicts -join "; "))
                $skipped++
                continue
            }
            if ($sessionConflicts.Count) {
                Write-Host ("[!] {0,-14} Possible command conflict; User PATH only ({1})" -f $tool.Name, ($sessionConflicts -join "; "))
                $addToSession = $false
            }
            $commandIndex[$key] = $names
            if ($addToUser -and $key -notin $plannedUserKeys) {
                $userAdds += $directory
                $plannedUserKeys += $key
            }
            if ($addToSession -and $key -notin $plannedSessionKeys) {
                $sessionAdds += $directory
                $plannedSessionKeys += $key
            }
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
                    Added=$userAdds; KeepInSession=@($sessionKeys | Where-Object { $_ -in $plannedUserKeys })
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

function Get-MuxxPathVariables {
    param([ValidateSet("Machine","User","Process")][string]$Scope)
    $variables = @{}
    $scopes = switch ($Scope) {
        "Machine" { "Machine" }
        "User" { "Machine"; "User" }
        "Process" { "Process" }
    }
    foreach ($name in "SystemRoot","SystemDrive","windir","ProgramFiles","ProgramFiles(x86)","ProgramData","CommonProgramFiles","CommonProgramFiles(x86)") {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($value) { $variables[$name] = $value }
    }
    if ($Scope -eq "User") {
        $variables["USERPROFILE"] = [Environment]::GetFolderPath("UserProfile")
        $variables["LOCALAPPDATA"] = [Environment]::GetFolderPath("LocalApplicationData")
        $variables["APPDATA"] = [Environment]::GetFolderPath("ApplicationData")
    }
    foreach ($layer in $scopes) {
        if ($layer -eq "Process") {
            foreach ($item in [Environment]::GetEnvironmentVariables().GetEnumerator()) {
                if ($item.Key -ne "Path") { $variables[$item.Key] = $item.Value }
            }
            continue
        }
        $key = Open-MuxxEnvironmentKey $layer
        if (-not $key) { continue }
        try {
            foreach ($name in $key.GetValueNames()) {
                if ($name -eq "Path") { continue }
                $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if ($value -is [string]) { $variables[$name] = $value }
            }
        } finally {
            $key.Dispose()
        }
    }
    $variables
}

function ConvertTo-MuxxComparablePath {
    param([string]$Entry, [hashtable]$Variables)
    $expanded = $Entry.Trim()
    if ($expanded.StartsWith('"') -and $expanded.EndsWith('"') -and $expanded.Length -ge 2) {
        $expanded = $expanded.Substring(1, $expanded.Length - 2)
    }
    for ($i = 0; $i -lt 8 -and $expanded -match '%[^%]+%'; $i++) {
        $next = [regex]::Replace($expanded, '%([^%]+)%', {
            param($match)
            $name = $match.Groups[1].Value
            if ($Variables.ContainsKey($name)) { return [string]$Variables[$name] }
            $match.Value
        })
        if ($next -ceq $expanded) { break }
        $expanded = $next
    }
    if ($expanded -match '[%";]' -or $expanded -match '^\\\\[?.]\\') { return }
    Get-MuxxPathKey $expanded
}

function Get-MuxxPathAvailability {
    param([string]$Directory)
    if ($Directory -notmatch '^[a-z]:\\') { return "Unverified" }
    try {
        $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Directory))
        if ($drive.DriveType -ne [IO.DriveType]::Fixed -or -not $drive.IsReady) { return "Unverified" }

        try {
            $attributes = [IO.File]::GetAttributes($Directory)
            if ($attributes -band [IO.FileAttributes]::Directory) { return "Available" }
            if ($attributes -band [IO.FileAttributes]::ReparsePoint) { return "Unverified" }
        } catch [IO.FileNotFoundException] {
        } catch [IO.DirectoryNotFoundException] {
        }

        # A missing child of a junction or mount may only be temporarily inaccessible.
        $parent = [IO.Directory]::GetParent($Directory)
        $reachableParent = $false
        while ($parent) {
            try {
                $attributes = [IO.File]::GetAttributes($parent.FullName)
                if ($attributes -band [IO.FileAttributes]::ReparsePoint) { return "Unverified" }
                if ($attributes -band [IO.FileAttributes]::Directory) { $reachableParent = $true }
            } catch [IO.FileNotFoundException] {
            } catch [IO.DirectoryNotFoundException] {
            }
            $parent = $parent.Parent
        }
        if ($reachableParent) { return "Invalid" }
        return "Unverified"
    } catch {
        return "Unverified"
    }
}

function Get-MuxxPathRows {
    param([AllowNull()]$Value, [hashtable]$Variables, [hashtable]$Availability)
    if ([string]::IsNullOrEmpty($Value)) { return }
    $seen = @{}
    $position = 0
    foreach ($entry in ([string]$Value).Split(';')) {
        $position++
        $key = ConvertTo-MuxxComparablePath $entry $Variables
        $status = "Unverified"
        $duplicate = $false
        if ($key) {
            $duplicate = $seen.ContainsKey($key)
            $seen[$key] = $true
            if (-not $Availability.ContainsKey($key)) { $Availability[$key] = Get-MuxxPathAvailability $key }
            $status = $Availability[$key]
        }
        [pscustomobject]@{Position=$position; Original=$entry; Key=$key; Status=$status; Duplicate=$duplicate}
    }
}

function Get-MuxxPathAnalysis {
    param($Machine, $User, [switch]$IncludeProcess)
    $availability = @{}
    $machineRows = @(Get-MuxxPathRows $Machine.Value (Get-MuxxPathVariables "Machine") $availability)
    $userRows = @(Get-MuxxPathRows $User.Value (Get-MuxxPathVariables "User") $availability)
    $processRows = @()
    if ($IncludeProcess) {
        $processRows = @(Get-MuxxPathRows $env:Path (Get-MuxxPathVariables "Process") $availability)
    }
    [pscustomobject]@{Machine=$machineRows; User=$userRows; Process=$processRows}
}

function Show-MuxxPathAnalysis {
    param($Analysis)
    $machineKeys = @($Analysis.Machine | Where-Object Key | ForEach-Object { $_.Key })
    $userKeys = @($Analysis.User | Where-Object Key | ForEach-Object { $_.Key })
    foreach ($scope in "Machine","User","Process") {
        Write-MuxxSection "$scope PATH"
        $rows = $Analysis.$scope
        $overlap = 0
        foreach ($row in $rows) {
            $flags = @($row.Status)
            if ($row.Duplicate) { $flags += "duplicate" }
            $inMachine = $scope -ne "Machine" -and $row.Key -and $row.Key -in $machineKeys
            $inUser = $scope -eq "Process" -and $row.Key -and $row.Key -in $userKeys
            if ($inMachine) { $flags += "also in Machine" }
            if ($inUser) { $flags += "also in User" }
            if ($inMachine -or $inUser) { $overlap++ }
            $display = if ($row.Original -eq "") { "<empty>" } else { $row.Original }
            Write-Host ("{0,3}. {1} [{2}]" -f $row.Position, $display, ($flags -join ", "))
        }
        Write-Host ("{0} entries, {1} invalid, {2} unverified, {3} duplicate within scope, {4} shared with earlier scopes" -f
            $rows.Count, @($rows | Where-Object Status -EQ "Invalid").Count,
            @($rows | Where-Object Status -EQ "Unverified").Count, @($rows | Where-Object Duplicate).Count, $overlap)
    }
}

function Get-MuxxPathCleanupPlan {
    param($Analysis, [string]$Scope)
    $machineKeys = @($Analysis.Machine | Where-Object Status -EQ "Available" | ForEach-Object { $_.Key })
    foreach ($row in $Analysis.$Scope) {
        $reason = if ($row.Status -eq "Invalid") { "invalid local directory" }
            elseif ($row.Status -eq "Available" -and $Scope -eq "User" -and $row.Key -in $machineKeys) { "already in Machine PATH" }
            elseif ($row.Status -eq "Available" -and $row.Duplicate) { "duplicate in $Scope PATH" }
        [pscustomobject]@{Row=$row; Reason=$reason}
    }
}

function Invoke-MuxxPathCommand {
    param([string[]]$Arguments, [string]$BackupDirectory = (Join-Path $HOME ".muxx\backups"))
    $options = @($Arguments | Where-Object { $_ })
    $machineScope = $options -contains "--machine"
    $scope = if ($machineScope) { "Machine" } else { "User" }
    $flags = @($options | Where-Object { $_ -ne "--machine" })
    $mode = if (-not $options.Count -or ($options.Count -eq 1 -and $options[0] -eq "--check")) { "check" }
        elseif ($flags.Count -eq 2 -and "--clean" -in $flags -and "--dry-run" -in $flags) { "dry-run" }
        elseif ($flags.Count -eq 2 -and "--clean" -in $flags -and "--yes" -in $flags) { "yes" }
        elseif ($flags.Count -eq 1 -and $flags[0] -eq "--undo") { "undo" }
    if (-not $mode -or @($options | Where-Object { $_ -eq "--machine" }).Count -gt 1) {
        throw "Usage: muxx path [--check] | muxx path --clean (--dry-run | --yes) [--machine] | muxx path --undo [--machine]"
    }

    Write-MuxxHeader "PATH Analysis and Cleanup"
    $mutating = $mode -in "yes","undo"
    $lock = $null
    $ownsLock = $false
    try {
        if ($mutating) {
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            try {
                if ($machineScope) {
                    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
                    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
                        throw "Machine PATH changes require an elevated terminal."
                    }
                }
                $lockName = if ($machineScope) { "Global\MuxxPathCleanup-Machine" } else { "Global\MuxxPathRepair-$($identity.User.Value)" }
            } finally { $identity.Dispose() }
            $lock = [Threading.Mutex]::new($false, $lockName)
            try { $ownsLock = $lock.WaitOne(0) }
            catch [Threading.AbandonedMutexException] { $ownsLock = $true }
            if (-not $ownsLock) { throw "Another PATH change is already running." }
        }

        if ($mode -eq "undo") {
            $file = Get-ChildItem -LiteralPath $BackupDirectory -File -Filter "clean-path-$scope-*.json" -ErrorAction SilentlyContinue |
                Where-Object Name -NotLike "*.undone.json" | Sort-Object Name -Descending | Select-Object -First 1
            if (-not $file) { throw "No $scope PATH cleanup backup found." }
            $backup = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            $current = Get-MuxxStoredPathState $scope
            if ($backup.Scope -ne $scope -or $current.Value -cne $backup.After -or $current.Kind -ne $backup.Kind) {
                throw "$scope PATH changed since cleanup. Review the backup: $($file.FullName)"
            }
            Set-MuxxStoredPathValue $scope $backup.Before $backup.Kind
            Rename-Item -LiteralPath $file.FullName -NewName ($file.BaseName + ".undone.json")
            Write-Host "$scope PATH restored. Open a new terminal to refresh its PATH."
            return
        }

        $machine = Get-MuxxStoredPathState "Machine"
        $user = Get-MuxxStoredPathState "User"
        $analysis = Get-MuxxPathAnalysis $machine $user -IncludeProcess:($mode -eq "check")
        if ($mode -eq "check") {
            Show-MuxxPathAnalysis $analysis
            return
        }

        $plan = @(Get-MuxxPathCleanupPlan $analysis $scope)
        $removed = @($plan | Where-Object Reason)
        $unverified = @($plan | Where-Object { $_.Row.Status -eq "Unverified" }).Count
        foreach ($item in $removed) {
            Write-Host ("[{0} #{1}] {2} ({3})" -f $scope, $item.Row.Position, $item.Row.Original, $item.Reason)
        }
        if ($unverified) { Write-Host "$unverified unverified $scope PATH entries kept for manual review." }
        if ($mode -eq "dry-run") {
            Write-Host "Would remove $($removed.Count) entries from $scope PATH."
            return
        }
        if (-not $removed.Count) {
            Write-Host "No $scope PATH changes needed."
            return
        }

        $before = if ($machineScope) { $machine } else { $user }
        if ($before.Kind -notin "String","ExpandString") { throw "Unsupported $scope PATH registry value type." }
        foreach ($layer in "Machine","User") {
            $expected = if ($layer -eq "Machine") { $machine } else { $user }
            $current = Get-MuxxStoredPathState $layer
            if ($current.Value -cne $expected.Value -or $current.Kind -ne $expected.Kind) {
                throw "$layer PATH changed during analysis. Run the preview again."
            }
        }
        foreach ($item in $removed) {
            if ((Get-MuxxPathAvailability $item.Row.Key) -ne $item.Row.Status) {
                throw "A directory changed availability during cleanup. Run the preview again."
            }
        }
        $after = @($plan | Where-Object { -not $_.Reason } | ForEach-Object { $_.Row.Original }) -join ";"
        New-Item -ItemType Directory -Path $BackupDirectory -Force | Out-Null
        $stamp = [DateTime]::UtcNow.ToString("yyyyMMdd-HHmmss-fffffff")
        $backupPath = Join-Path $BackupDirectory ("clean-path-$scope-$stamp-$([guid]::NewGuid().ToString('N')).json")
        [ordered]@{Scope=$scope; Before=$before.Value; After=$after; Kind=$before.Kind} |
            ConvertTo-Json | Set-Content -LiteralPath $backupPath -Encoding UTF8
        Set-MuxxStoredPathValue $scope $after $before.Kind
        Write-Host "Removed $($removed.Count) entries from $scope PATH."
        Write-Host "Backup: $backupPath"
        Write-Host "Open a new terminal to refresh its PATH."
    } finally {
        if ($ownsLock) { $lock.ReleaseMutex() }
        if ($lock) { $lock.Dispose() }
    }
}

function Show-MuxxSystem {
    Write-MuxxSection "System"
    try {
        $s = Get-MuxxSystemSummary
    } catch {
        Write-Host "System information unavailable: $($_.Exception.Message)" -ForegroundColor Yellow
        return
    }
    foreach($row in @(
        @("Windows",$s.Windows),@("CPU",$s.CPU),@("Memory",$s.Memory),
        @("Uptime",$s.Uptime),@("Host",$s.Host),@("User",$s.User),@("PowerShell",$s.PowerShell)
    )){
        Write-Host ($row[0].PadRight(18)) -ForegroundColor DarkGray -NoNewline
        Write-Host $row[1]
    }
    Write-Host ""
}
function Show-MuxxHelp {
    $f=Join-Path $script:MuxxRoot "help.txt"
    if (Test-Path -LiteralPath $f) {
        Write-Host "MUXX-CLI v$script:MuxxVersion"
        Write-Host ""
        Get-Content -LiteralPath $f | ForEach-Object { Write-Host $_ }
    } else {
        Write-MuxxError "help.txt is missing."
    }
}
function Show-MuxxInfo {
    Write-MuxxHeader "Debug Info"
    Write-MuxxSection "MUXX Installation"
    Write-Host ("Version".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host "v$script:MuxxVersion"
    Write-Host ("Root".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host $script:MuxxRoot
    Write-Host ""
    Write-MuxxSection "Source Files"
    foreach($f in @("src\output.ps1","src\utils.ps1","src\registry.ps1","src\checker.ps1","src\installer.ps1","src\updater.ps1","src\doc.ps1","src\doctor.ps1","src\commands.ps1","help.txt")){
        $path=Join-Path $script:MuxxRoot $f
        $exists=Test-Path -LiteralPath $path
        Write-Host ($f.PadRight(28)) -ForegroundColor DarkGray -NoNewline
        if($exists){Write-Host "OK" -ForegroundColor Green}else{Write-Host "MISSING" -ForegroundColor Red}
    }
    Write-Host ""
    Write-MuxxSection "PowerShell Environment"
    Write-Host ("PS Version".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host $PSVersionTable.PSVersion.ToString()
    Write-Host ("PS Edition".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host $PSVersionTable.PSEdition
    try{
        $policy=Get-ExecutionPolicy
        Write-Host ("Exec Policy".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host $policy
    }catch{
        Write-Host ("Exec Policy".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host "unknown" -ForegroundColor Yellow
    }
    Write-Host ("Interactive".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host (Test-MuxxInteractive)
    Write-Host ""
    Write-MuxxSection "PATH"
    $pathEntries=@($env:Path -split ";" | Where-Object{$_})
    $muxxInPath=$pathEntries -contains $script:MuxxRoot
    Write-Host ("MUXX in PATH".PadRight(18)) -ForegroundColor DarkGray -NoNewline
    if($muxxInPath){Write-Host "Yes" -ForegroundColor Green}else{Write-Host "No" -ForegroundColor Yellow}
    Write-Host ("PATH entries".PadRight(18)) -ForegroundColor DarkGray -NoNewline; Write-Host $pathEntries.Count
}
function Invoke-MuxxInstallCommand {
    param([string[]]$Arguments)
    $ids=@($Arguments|Where-Object{$_ -and -not $_.StartsWith("-")})
    if(-not $ids.Count){throw "No tool specified. Example: muxx install php"}
    $completed=$true
    foreach($id in $ids){
        $tool=Find-MuxxTool $id
        if(-not $tool){
            Write-Host "!  Unknown tool: $id" -ForegroundColor Yellow
            $completed=$false
            continue
        }
        $current=Test-MuxxTool -Tool $tool -ResolveVersion -TimeoutSeconds 3
        if($current.Installed){
            if($current.Status -eq "Warning"){
                if(-not(Confirm-MuxxToolInstallation -Tool $tool)){$completed=$false}
                continue
            }
            Write-MuxxToolResult $current
            continue
        }
        if(-not(Install-MuxxTool -Tool $tool -AssumeYes)){
            $completed=$false
        }
    }
    if(-not $completed){throw "Installation was not completed."}
}
function Invoke-MuxxQuickCheck {
    $sw=[Diagnostics.Stopwatch]::StartNew()
    Write-MuxxHeader;Write-MuxxChecking;Show-MuxxSystem
    Write-MuxxSection "Core Tools"
    $tools=@(Get-MuxxToolRegistry|Where-Object Quick)
    $results=Invoke-MuxxToolCheck -Tools $tools -ResolveVersion -TimeoutSeconds 2
    $sw.Stop();Write-MuxxSummary $results $sw
}
function Invoke-MuxxCheckCommand {
    param([string[]]$Arguments)
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $all=$Arguments -contains "--all"
    Write-MuxxHeader $(if($all){"Full Environment Check"}else{"Environment Check"})
    Write-MuxxChecking $(if($all){"everything"}else{""})
    if($all){
        Show-MuxxSystem
        $tools=@(Get-MuxxToolRegistry)
        $results=Invoke-MuxxToolCheck -Tools $tools -ResolveVersion -ShowProgress -TimeoutSeconds 4
    }else{
        $ids=@($Arguments|Where-Object{$_ -and -not $_.StartsWith("-")})
        if(-not $ids.Count){
            throw "No tools specified.`n  muxx check php node   Check specific tools`n  muxx check --all      Check all tools"
        }
        $tools=@()
        foreach($id in $ids){
            $t=Find-MuxxTool $id
            if($t){$tools+=$t}else{Write-Host "!  Unknown tool: $id" -ForegroundColor Yellow}
        }
        if(-not $tools.Count){throw "No known tools were selected."}
        $results=Invoke-MuxxToolCheck -Tools $tools -ResolveVersion -ShowNext:(-not(Test-MuxxInteractive)) -TimeoutSeconds 3
    }
    $sw.Stop();Write-MuxxSummary $results $sw
    if(-not $all){Invoke-MuxxInstallOffer $results}
}
function Invoke-MuxxWhereCommand {
    param([string[]]$Arguments)
    $id=$Arguments|Where-Object{$_ -and -not $_.StartsWith("-")}|Select-Object -First 1
    if(-not $id){throw "No tool specified. Example: muxx where php"}
    $tool=Find-MuxxTool $id
    if(-not $tool){throw "Unknown tool: $id"}
    Write-MuxxHeader "Tool Location"
    $locations=Find-MuxxToolLocations -Tool $tool
    $r=Test-MuxxTool -Tool $tool -ResolveVersion -Locations $locations
    if($r.Installed){
        Write-MuxxToolResult $r
        Write-Host "";Write-MuxxSection "Location"
        Write-Host ("Executable".PadRight(18)) -ForegroundColor DarkGray -NoNewline;Write-Host $r.Path
        Write-Host ("PATH entry".PadRight(18)) -ForegroundColor DarkGray -NoNewline;Write-Host (Split-Path -Parent $r.Path)
        Write-Host ("Discovery".PadRight(18)) -ForegroundColor DarkGray -NoNewline;Write-Host $r.Discovery
        if(-not $r.OnPath){
            Write-Host ""
            $dirs = @($locations.Found | ForEach-Object { Split-Path -Parent $_.Source } | Select-Object -Unique)
            if ($dirs.Count -gt 1) {
                Write-Host "Other discovered locations:" -ForegroundColor DarkGray
                $locations.Found | Select-Object -Skip 1 | ForEach-Object { Write-Host "- $($_.Source)" }
            }
            if ($r.Repairable -and $dirs.Count -eq 1) { Write-Host "Next: muxx repair --path --dry-run" -ForegroundColor DarkGray }
            else { Write-Host "PATH changes require manual review for this tool." -ForegroundColor DarkGray }
        }
    }else{
        Write-Host $tool.Name
        Write-Host ""
        Write-Host "$([char]0x2717) Not installed" -ForegroundColor Red
        Write-Host ""
        Write-Host "Search paths checked:" -ForegroundColor DarkGray
        foreach($source in $locations.Checked){
            Write-Host "- $source"
        }
        Write-Host ""
        Write-Host "Next: muxx install $($tool.Id)" -ForegroundColor DarkGray
    }
}
function Invoke-MuxxCommand {
    param([string]$Command,[string[]]$Arguments)
    $c=if($Command){$Command.ToLowerInvariant()}else{""}
    switch($c){
        ""{Invoke-MuxxQuickCheck}
        "check"{Invoke-MuxxCheckCommand $Arguments}
        "install"{Invoke-MuxxInstallCommand $Arguments}
        "update"{Invoke-MuxxUpdate}
        "doc"{Invoke-MuxxDoc}
        "doctor"{Invoke-MuxxDoctor}
        "repair"{Invoke-MuxxPathRepair $Arguments}
        "path"{Invoke-MuxxPathCommand $Arguments}
        "where"{Invoke-MuxxWhereCommand $Arguments}
        "help"{Show-MuxxHelp}
        "--help"{Show-MuxxHelp}
        "-h"{Show-MuxxHelp}
        "version"{Write-Host "MUXX-CLI v$script:MuxxVersion"}
        "--version"{Write-Host "MUXX-CLI v$script:MuxxVersion"}
        "-v"{Write-Host "MUXX-CLI v$script:MuxxVersion"}
        "info"{Show-MuxxInfo}
        "--info"{Show-MuxxInfo}
        default{throw "Unknown command: $Command. Run 'muxx help'."}
    }
}

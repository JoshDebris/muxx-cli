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

function Show-MuxxSystem {
    $s=Get-MuxxSystemSummary
    Write-MuxxSection "System"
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
    $r=Test-MuxxTool -Tool $tool -ResolveVersion
    if($r.Installed){
        Write-MuxxToolResult $r
        Write-Host "";Write-MuxxSection "Location"
        Write-Host ("Executable".PadRight(18)) -ForegroundColor DarkGray -NoNewline;Write-Host $r.Path
        Write-Host ("PATH entry".PadRight(18)) -ForegroundColor DarkGray -NoNewline;Write-Host (Split-Path -Parent $r.Path)
        if($r.Status -eq "Warning"){
            Write-Host ""
            Write-Host "Next: Add this directory to PATH, then open a new terminal." -ForegroundColor DarkGray
        }
    }else{
        $locations=Find-MuxxToolLocations -Tool $tool
        Write-Host $tool.Name
        Write-Host ""
        if($locations.Found.Count){
            Write-Host "!  Found outside PATH" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "Locations:" -ForegroundColor DarkGray
            foreach($found in $locations.Found){
                Write-Host "- $($found.Path)"
            }
            Write-Host ""
            Write-Host "Next: Add the directory to PATH, then open a new terminal." -ForegroundColor DarkGray
        }else{
            Write-Host "✗ Not installed" -ForegroundColor Red
            Write-Host ""
            Write-Host "Search paths checked:" -ForegroundColor DarkGray
            foreach($source in $locations.Checked){
                Write-Host "- $source"
            }
            Write-Host ""
            Write-Host "Next: muxx install $($tool.Id)" -ForegroundColor DarkGray
        }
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

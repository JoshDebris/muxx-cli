function Get-MuxxVersion {
    param([string]$Output,[string]$Pattern)
    $raw = if($Pattern -and $Output -match $Pattern){ $Matches[1] } else { Get-MuxxFirstLine $Output }
    if(-not $raw){ return "" }
    return ($raw -replace '[\x00-\x1F\x7F]', '').Trim()
}
function Resolve-MuxxMSBuild {
    # Visual Studio does not add MSBuild to the global PATH. Ask its installer
    # instead of guessing year/edition paths or trusting stale uninstall entries.
    $programFilesX86=${env:ProgramFiles(x86)}
    if(-not $programFilesX86){return $null}
    $vswhere=Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"
    if(-not(Test-Path -LiteralPath $vswhere -PathType Leaf)){return $null}
    $result=Invoke-MuxxProcess -FilePath $vswhere -Arguments @(
        "-products","*","-requires","Microsoft.Component.MSBuild",
        "-sort","-find","MSBuild\**\Bin\MSBuild.exe"
    ) -TimeoutSeconds 3
    if(-not $result.Success -or $result.TimedOut){return $null}
    foreach($line in ($result.Output -split "`r?`n")){
        $candidate=$line.Trim()
        if($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)){
            return [pscustomobject]@{Source=$candidate;OnPath=$false;Discovery="Visual Studio Installer (vswhere)";Repairable=$false}
        }
    }
    return $null
}
function Get-MuxxToolFileNames {
    param([string]$Command)
    if ([IO.Path]::GetExtension($Command)) { return $Command }
    "$Command.exe", "$Command.cmd", "$Command.bat", "$Command.com"
}

$script:MuxxInstallEntries = $null
function Get-MuxxInstallEntries {
    if ($null -eq $script:MuxxInstallEntries) {
        $script:MuxxInstallEntries = @(Get-ItemProperty -Path @(
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
        ) -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties["DisplayName"] })
    }
    $script:MuxxInstallEntries
}

function Get-MuxxCommonInstallRoots {
    if ($env:SystemDrive) {
        foreach ($name in "tools", "xampp", "laragon", "scoop") { "$($env:SystemDrive)\$name" }
    }
}

function Get-MuxxRegistryInstallPaths {
    param($Entry)
    foreach ($name in "InstallLocation", "DisplayIcon") {
        $property = $Entry.PSObject.Properties[$name]
        if ($property -and $property.Value -is [string] -and $property.Value.Trim()) {
            $value = ($property.Value.Trim() -replace '^"([^"]+)".*','$1' -replace ',\s*-?\d+$','')
            [Environment]::ExpandEnvironmentVariables($value)
        }
    }
}

$script:MuxxCmderRoots = $null
function Get-MuxxCmderRoots {
    if ($null -ne $script:MuxxCmderRoots) { return $script:MuxxCmderRoots }

    $candidates = @(
        foreach ($scope in "Process", "User", "Machine") {
            [Environment]::GetEnvironmentVariable("CMDER_ROOT", $scope)
        }
        if ($env:ConEmuDir) { Join-Path $env:ConEmuDir "..\.." -ErrorAction SilentlyContinue }
        Get-Command Cmder.exe -CommandType Application -All -ErrorAction SilentlyContinue |
            ForEach-Object { Split-Path -Parent $_.Source }
        Get-MuxxInstallEntries | Where-Object DisplayName -Like "*Cmder*" | ForEach-Object {
            Get-MuxxRegistryInstallPaths $_ | ForEach-Object {
                if (Test-Path -LiteralPath $_ -PathType Leaf) { Split-Path -Parent $_ } else { $_ }
            }
        }
    )
    $volumes = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq "Fixed" -and $_.IsReady })
    foreach ($volume in $volumes) {
        $candidates += @(Get-ChildItem -LiteralPath $volume.RootDirectory.FullName -Directory -Filter "*Cmder*" -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty FullName)
    }
    $parents = @(Get-MuxxCommonInstallRoots) + @(
        foreach ($volume in $volumes) {
            Join-Path $volume.RootDirectory.FullName "tools"
            Join-Path $volume.RootDirectory.FullName "Apps"
        }
        $env:ProgramFiles
        [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
        $env:LOCALAPPDATA
        $env:USERPROFILE
        if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA "Programs" }
        if ($env:USERPROFILE) { Join-Path $env:USERPROFILE "scoop\apps" }
    )
    foreach ($parent in ($parents | Where-Object { $_ } | Select-Object -Unique)) {
        $candidates += @(Get-ChildItem -LiteralPath $parent -Directory -ErrorAction SilentlyContinue |
            ForEach-Object {
                $_.FullName
                if ($_.Name -like "*cmder*") { Join-Path $_.FullName "current" }
            })
    }
    $script:MuxxCmderRoots = @($candidates | Where-Object { $_ } | ForEach-Object {
        $root = [Environment]::ExpandEnvironmentVariables($_.Trim().Trim('"'))
        if ($root -match '^(?:[a-z]:[\\/]|\\\\)' -and
            (Test-Path -LiteralPath ([IO.Path]::Combine($root, "Cmder.exe")) -PathType Leaf -ErrorAction SilentlyContinue) -and
            (Test-Path -LiteralPath ([IO.Path]::Combine($root, "vendor\init.bat")) -PathType Leaf -ErrorAction SilentlyContinue)) {
            (Get-Item -LiteralPath $root).FullName.TrimEnd('\')
        }
    } | Sort-Object -Unique)
    $script:MuxxCmderRoots
}

function Find-MuxxBundledTool {
    param([hashtable]$Tool, [string[]]$Names, [string[]]$CmderRoots)
    foreach ($root in $CmderRoots) {
        if ($Tool.Id -ne "git") {
            $bin = Join-Path $root "bin"
            $base = [IO.Path]::GetFileNameWithoutExtension($Tool.Command)
            $matches = @(Get-ChildItem -LiteralPath $bin -File -Filter "$base.*" -Recurse -Depth 2 -ErrorAction SilentlyContinue |
                Where-Object Name -In $Names)
            $direct = @($matches | Where-Object DirectoryName -EQ $bin)
            if ($direct.Count) { $matches = $direct }
            foreach ($match in $matches) {
                [pscustomobject]@{Source=$match.FullName; OnPath=$false; Discovery="Cmder"; Repairable=$true}
            }
            continue
        }
        $bins = "vendor\git-for-windows\cmd", "bin", "vendor\git-for-windows\mingw64\bin", "vendor\git-for-windows\mingw32\bin"
        foreach ($bin in $bins) {
            $dir = Join-Path $root $bin
            $match = $Names | ForEach-Object { Join-Path $dir $_ } |
                Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
            if ($match) {
                [pscustomobject]@{Source=$match; OnPath=$false; Discovery="Cmder"; Repairable=($bin -notlike '*\mingw*\bin')}
                break
            }
        }
    }
}

function Resolve-MuxxToolCommand {
    param([hashtable]$Tool, [switch]$All)
    $locations = Find-MuxxToolLocations $Tool
    if ($All) { return $locations.Found }
    $locations.Found | Select-Object -First 1
}

function Test-MuxxTool {
    param([hashtable]$Tool,[switch]$ResolveVersion,[int]$TimeoutSeconds=3,$Locations)
    $cmd=if($Locations){$Locations.Found | Select-Object -First 1}else{Resolve-MuxxToolCommand -Tool $Tool}
    if(-not $cmd){
        return [pscustomobject]@{Id=$Tool.Id;Name=$Tool.Name;Category=$Tool.Category;Status="NotInstalled";Installed=$false;Version="";Path="";Message="";Tool=$Tool;OnPath=$false;Discovery="";Repairable=$false}
    }
    $status=if($cmd.OnPath){"Installed"}else{"Warning"}
    $version=""
    $message=if($cmd.OnPath){""}else{"Installed, but not on PATH"}
    $versionMessage=""
    if($ResolveVersion){
        $effectiveTimeout=if($Tool.ContainsKey("TimeoutSeconds")){$Tool.TimeoutSeconds}else{$TimeoutSeconds}
        $r=Invoke-MuxxProcess -FilePath $cmd.Source -Arguments $Tool.Args -TimeoutSeconds $effectiveTimeout
        if($r.TimedOut){$status="Warning";$versionMessage="Version check timed out"}
        elseif(-not $r.Success -and -not $r.Output){$status="Warning";$versionMessage="Version could not be read"}
        else{$version=Get-MuxxVersion $r.Output $Tool.Pattern}
    }
    $message=(@($message,$versionMessage)|Where-Object { $_ }) -join " | "
    [pscustomobject]@{Id=$Tool.Id;Name=$Tool.Name;Category=$Tool.Category;Status=$status;Installed=$true;Version=$version;Path=$cmd.Source;Message=$message;Tool=$Tool;OnPath=$cmd.OnPath;Discovery=$cmd.Discovery;Repairable=$cmd.Repairable}
}
function Find-MuxxToolLocations {
    param([hashtable]$Tool, [switch]$SkipSessionPath)
    $checked = @()
    if (-not $SkipSessionPath) {
        $checked += "PATH"
        $cmd = Get-Command $Tool.Command -CommandType Application,ExternalScript -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($cmd) {
            return [pscustomobject]@{Checked=$checked; Found=@(
                [pscustomobject]@{Source=$cmd.Source; OnPath=$true; Discovery="PATH"; Repairable=$false}
            )}
        }
    }

    if ($Tool.Id -eq "msbuild") {
        $checked += "Visual Studio Installer (vswhere)"
        return [pscustomobject]@{Checked=$checked; Found=@(
            Resolve-MuxxMSBuild | Where-Object { $_ }
        )}
    }

    $names = @(Get-MuxxToolFileNames $Tool.Command)
    $filter = if ($names.Count -gt 1) { "$($Tool.Command).*" } else { $Tool.Command }
    $checked += "Winget links", "Winget package directories"
    if ($env:LOCALAPPDATA) {
        $links = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"
        $linked = $names | ForEach-Object { Join-Path $links $_ } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
        if ($linked) {
            return [pscustomobject]@{Checked=$checked; Found=@(
                [pscustomobject]@{Source=$linked; OnPath=$false; Discovery="Winget links"; Repairable=$true}
            )}
        }

        if ($Tool["WingetId"]) {
            $packages = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
            $matches = @(Get-ChildItem -LiteralPath $packages -Directory -Filter "$($Tool.WingetId)_*" -ErrorAction SilentlyContinue |
                ForEach-Object {
                    Get-ChildItem -LiteralPath $_.FullName -File -Filter $filter -Recurse -ErrorAction SilentlyContinue |
                        Where-Object Name -In $names | Select-Object -First 1
                } | ForEach-Object {
                    [pscustomobject]@{Source=$_.FullName; OnPath=$false; Discovery="Winget package directories"; Repairable=$true}
                })
            if ($matches.Count) { return [pscustomobject]@{Checked=$checked; Found=$matches} }
        }
    }

    $checked += "Cmder"
    $cmderRoots = @(Get-MuxxCmderRoots)
    $bundled = @(Find-MuxxBundledTool $Tool $names $cmderRoots)
    if ($bundled.Count) { return [pscustomobject]@{Checked=$checked; Found=$bundled} }

    $checked += "Registry", "Common install locations"
    $searches = @(
        Get-MuxxInstallEntries | Where-Object {
            $displayName = $_.DisplayName
            $tokens = @($Tool.Name, $Tool.Id) | ForEach-Object { [regex]::Escape($_) }
            $displayName -match "(?<![a-z0-9])(?:$($tokens -join '|'))(?![a-z0-9])"
        } | ForEach-Object {
            Get-MuxxRegistryInstallPaths $_ | ForEach-Object { [pscustomobject]@{Path=$_; Discovery="Registry"} }
        }
        Get-MuxxCommonInstallRoots | ForEach-Object { [pscustomobject]@{Path=$_; Discovery="Common install locations"} }
        foreach ($parent in @($env:ProgramFiles, [Environment]::GetEnvironmentVariable("ProgramFiles(x86)"), $env:LOCALAPPDATA)) {
            if ($parent) {
                Get-ChildItem -LiteralPath $parent -Directory -ErrorAction SilentlyContinue | Where-Object {
                    $_.Name -like "*$($Tool.Name)*" -or $_.Name -like "*$($Tool.Id)*"
                } | ForEach-Object { [pscustomobject]@{Path=$_.FullName; Discovery="Common install locations"} }
            }
        }
    )
    $seen = @{}
    $found = @(foreach ($search in ($searches | Sort-Object Path -Unique)) {
        $path = $search.Path
        if ($path -notmatch '^(?:[a-z]:[\\/]|\\\\)' -or $path -eq [IO.Path]::GetPathRoot($path)) { continue }
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        $candidates = if ($item.PSIsContainer) {
            Get-ChildItem -LiteralPath $item.FullName -File -Filter $filter -Recurse -Depth 5 -ErrorAction SilentlyContinue
        } else { $item }
        foreach ($file in $candidates) {
            if ($file.Name -notin $names -or $seen.ContainsKey($file.FullName)) { continue }
            # Cmder's internal executables are not independent PATH candidates.
            if ($cmderRoots | Where-Object { $file.FullName.StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) }) { continue }
            $seen[$file.FullName] = $true
            [pscustomobject]@{Source=$file.FullName; OnPath=$false; Discovery=$search.Discovery; Repairable=$true}
        }
    })
    [pscustomobject]@{Checked=$checked; Found=$found}
}

function Write-MuxxToolResult {
    param([object]$Result,[bool]$ShowNext=$true)
    $detail=if($Result.Version -and $Result.Message){"$($Result.Version) | $($Result.Message)"}elseif($Result.Version){$Result.Version}else{$Result.Message}
    if($ShowNext -and $Result.Status -eq "NotInstalled"){
        $detail = "muxx install $($Result.Id)"
    }
    Write-MuxxStatus -Status $Result.Status -Name $Result.Name -Detail $detail
}
function Invoke-MuxxToolCheck {
    param([hashtable[]]$Tools,[switch]$ResolveVersion,[switch]$ShowProgress,[bool]$ShowNext=$true,[int]$TimeoutSeconds=3)
    $results=@();$i=0
    try {
        foreach($tool in $Tools){
            $i++
            if($ShowProgress){Write-MuxxProgress $i $Tools.Count "Checking $($tool.Name)"}
            $r=Test-MuxxTool -Tool $tool -ResolveVersion:$ResolveVersion -TimeoutSeconds $TimeoutSeconds
            $results+=$r
            if(-not $ShowProgress -and -not (Get-MuxxOutput).Json){Write-MuxxToolResult -Result $r -ShowNext:$ShowNext}
        }
    } finally {
        if ($ShowProgress) { Clear-MuxxProgress }
    }
    if($ShowProgress -and -not (Get-MuxxOutput).Json){
        foreach($cat in ($Tools.Category|Select-Object -Unique)){
            Write-MuxxSection $cat
            foreach($r in ($results|Where-Object Category -eq $cat)){Write-MuxxToolResult -Result $r -ShowNext:$ShowNext}
        }
    }
    return $results
}

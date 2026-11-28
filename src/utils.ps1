function Get-MuxxFirstLine {
    param([string]$Text)
    if([string]::IsNullOrWhiteSpace($Text)){return ""}
    return (($Text -split "`r?`n")|Where-Object{$_.Trim()}|Select-Object -First 1).Trim()
}
function ConvertTo-MuxxArguments {
    param([string[]]$Arguments)
    return (($Arguments|ForEach-Object{
        if($_ -match '[\s"]'){ '"' + ($_ -replace '"','\"') + '"' } else { $_ }
    }) -join " ")
}
function Invoke-MuxxProcess {
    param([string]$FilePath,[string[]]$Arguments=@(),[int]$TimeoutSeconds=3)
    $p=New-Object System.Diagnostics.Process
    $p.StartInfo=New-Object System.Diagnostics.ProcessStartInfo
    $p.StartInfo.FileName=$FilePath
    $p.StartInfo.Arguments=ConvertTo-MuxxArguments $Arguments
    $p.StartInfo.UseShellExecute=$false
    $p.StartInfo.RedirectStandardOutput=$true
    $p.StartInfo.RedirectStandardError=$true
    $p.StartInfo.CreateNoWindow=$true
    try{
        [void]$p.Start()
        # Read async BEFORE WaitForExit to prevent pipe-buffer deadlock
        $stdoutTask=$p.StandardOutput.ReadToEndAsync()
        $stderrTask=$p.StandardError.ReadToEndAsync()
        if(-not $p.WaitForExit($TimeoutSeconds*1000)){
            try{$p.Kill()}catch{}
            return [pscustomobject]@{Success=$false;TimedOut=$true;ExitCode=$null;Output="";Error="Timeout"}
        }
        $stdout=$stdoutTask.Result
        $stderr=$stderrTask.Result
        $out=($stdout+"`n"+$stderr).Trim()
        return [pscustomobject]@{Success=($p.ExitCode -eq 0);TimedOut=$false;ExitCode=$p.ExitCode;Output=$out;Error=$stderr.Trim()}
    }catch{
        return [pscustomobject]@{Success=$false;TimedOut=$false;ExitCode=$null;Output="";Error=$_.Exception.Message}
    }finally{$p.Dispose()}
}
function Invoke-MuxxInteractiveProcess {
    param([string]$FilePath,[string[]]$Arguments=@())
    $prevEncoding=[Console]::OutputEncoding
    try{
        [Console]::OutputEncoding=[System.Text.Encoding]::UTF8
        & $FilePath @Arguments|ForEach-Object{Write-MuxxLine $_}
        $exitCode=$LASTEXITCODE
        Write-Output -NoEnumerate ([pscustomobject]@{Success=($exitCode -eq 0);ExitCode=$exitCode;Error=""})
    }catch{
        Write-Output -NoEnumerate ([pscustomobject]@{Success=$false;ExitCode=$null;Error=$_.Exception.Message})
    }finally{
        [Console]::OutputEncoding=$prevEncoding
    }
}
function Test-MuxxInteractive {
    try { return [Environment]::UserInteractive -and -not [Console]::IsInputRedirected } catch { return $false }
}
function Update-MuxxSessionPath {
    $machinePath=[Environment]::GetEnvironmentVariable("Path","Machine")
    $userPath=[Environment]::GetEnvironmentVariable("Path","User")
    $env:Path=(@($machinePath,$userPath)|Where-Object{$_}|ForEach-Object{$_.TrimEnd(';')}) -join ";"
}
function Add-MuxxUserPathEntry {
    param([string]$Path)
    if(-not $Path -or -not(Test-Path -LiteralPath $Path)){return $false}
    $userPath=[Environment]::GetEnvironmentVariable("Path","User")
    $parts=@($userPath -split ";"|Where-Object{$_})
    if($parts -notcontains $Path){
        [Environment]::SetEnvironmentVariable("Path",(($parts+$Path)|Select-Object -Unique)-join ";","User")
    }
    Update-MuxxSessionPath
    return $true
}
function Read-MuxxYesNo {
    param([string]$Prompt,[bool]$DefaultYes=$true)
    if(-not(Test-MuxxInteractive)){return $false}
    $suffix=if($DefaultYes){"[Y/n]"}else{"[y/N]"}
    $a=Read-Host "$Prompt $suffix"
    if([string]::IsNullOrWhiteSpace($a)){return $DefaultYes}
    return $a.Trim().ToLowerInvariant() -in @("y","yes")
}
function Read-MuxxVersionChoice {
    param([string]$ToolName,[array]$Versions)
    if(-not(Test-MuxxInteractive)){return $Versions[0]}
    Write-MuxxLine ""
    Write-MuxxLine "Which version of $ToolName do you want to install?" -ForegroundColor Cyan
    Write-MuxxLine ""
    for($i=0;$i -lt $Versions.Count;$i++){
        $label=$Versions[$i].Label
        $suffix=if($i -eq 0){"  (recommended)"}else{""}
        Write-MuxxLine ("  [{0}] {1}{2}" -f ($i+1),$label,$suffix)
    }
    Write-MuxxLine ""
    $choice=Read-Host "Enter number [1]"
    if([string]::IsNullOrWhiteSpace($choice)){return $Versions[0]}
    $n=0
    if([int]::TryParse($choice.Trim(),[ref]$n) -and $n -ge 1 -and $n -le $Versions.Count){
        return $Versions[$n-1]
    }
    Write-MuxxLine "Invalid choice, using recommended version." -ForegroundColor Yellow
    return $Versions[0]
}
function Get-MuxxPowerShellSummary {
    $runtime = $PSVersionTable.PSVersion.ToString()
    $windowsVersion = $null
    if ($PSVersionTable.PSEdition -eq "Desktop") {
        $windowsVersion = $runtime
    } elseif ($env:SystemRoot -and
        (Test-Path -LiteralPath (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe") -PathType Leaf)) {
        $engine = Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\PowerShell\3\PowerShellEngine" -ErrorAction SilentlyContinue
        if ($engine -and $engine.PSObject.Properties["PowerShellVersion"]) {
            $windowsVersion = [string]$engine.PowerShellVersion
            # The registry can retain the base revision after Windows services the engine DLL.
            $registered = $null
            $assembly = Join-Path $env:SystemRoot "Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation\v4.0_3.0.0.0__31bf3856ad364e35\System.Management.Automation.dll"
            if ([version]::TryParse($windowsVersion, [ref]$registered) -and
                $registered.Major -eq 5 -and $registered.Minor -eq 1 -and
                (Test-Path -LiteralPath $assembly -PathType Leaf -ErrorAction SilentlyContinue)) {
                try {
                    $file = [Diagnostics.FileVersionInfo]::GetVersionInfo($assembly)
                    if ($file.FileBuildPart -eq $registered.Build -and $file.FilePrivatePart -ge $registered.Revision) {
                        $windowsVersion = "5.1.$($file.FileBuildPart).$($file.FilePrivatePart)"
                    }
                } catch {}
            }
        }
    }

    $versions = @(
        if ($PSVersionTable.PSVersion.Major -eq 7) { $runtime }
        $candidates = @(
            Get-Command pwsh.exe -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }
            foreach ($parent in $env:ProgramW6432, $env:ProgramFiles, [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")) {
                if ($parent) { Join-Path $parent "PowerShell\7\pwsh.exe" }
            }
            Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\PowerShellCore\InstalledVersions\*" -ErrorAction SilentlyContinue |
                ForEach-Object {
                    $location = $_.PSObject.Properties["InstallLocation"]
                    if ($location -and $location.Value) { Join-Path $location.Value "pwsh.exe" }
                }
        )
        foreach ($candidate in ($candidates | Sort-Object -Unique)) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf -ErrorAction SilentlyContinue) {
                try { $file = [Diagnostics.FileVersionInfo]::GetVersionInfo($candidate) } catch { continue }
                if ($file.ProductVersion -match '^7\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?=\s|\+|$)') { $Matches[0] }
            }
        }
    ) | Select-Object -Unique
    [pscustomobject]@{Runtime=$runtime; Windows=$windowsVersion; Core7=@($versions | Where-Object { $_ })}
}

function Get-MuxxSystemSummary {
    $os=Get-CimInstance Win32_OperatingSystem
    $cpu=Get-CimInstance Win32_Processor|Select-Object -First 1
    $cs=Get-CimInstance Win32_ComputerSystem
    $up=(Get-Date)-$os.LastBootUpTime
    [pscustomobject]@{
        Windows="$($os.Caption) | Build $($os.BuildNumber)"
        CPU=$cpu.Name.Trim()
        Memory="$([math]::Round($cs.TotalPhysicalMemory/1GB,1)) GB total | $([math]::Round($os.FreePhysicalMemory/1MB,1)) GB free"
        Uptime="{0}d {1}h {2}m" -f $up.Days,$up.Hours,$up.Minutes
        Host=$env:COMPUTERNAME
        User=$env:USERNAME
    }
}

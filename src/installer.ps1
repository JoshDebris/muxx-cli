function Test-MuxxWinget { return $null -ne (Get-Command winget.exe -ErrorAction SilentlyContinue|Select-Object -First 1) }
function Confirm-MuxxToolInstallation {
    param([hashtable]$Tool)
    $installed=Test-MuxxTool -Tool $Tool -ResolveVersion -TimeoutSeconds 5
    if(-not $installed.Installed){return $false}
    if($installed.Status -eq "Warning" -and $installed.Path){
        $toolDir=Split-Path -Parent $installed.Path
        if(Add-MuxxUserPathEntry -Path $toolDir){
            $installed=Test-MuxxTool -Tool $Tool -ResolveVersion -TimeoutSeconds 5
            Write-MuxxLine "Added tool directory to your user PATH. Open a new terminal to use it." -ForegroundColor Green
        }
    }
    Write-MuxxToolResult $installed
    return $true
}
function Install-MuxxWinget {
    param([switch]$AssumeYes)
    Write-MuxxLine ""
    Write-MuxxLine "MUXX can download the latest official Winget MSIX bundle from GitHub."
    if(-not $AssumeYes -and -not(Read-MuxxYesNo "Install Winget now?")){return $false}
    $tmp=Join-Path $env:TEMP "muxx-winget.msixbundle"
    $previousProgressPreference=$ProgressPreference
    $ProgressPreference="SilentlyContinue"
    try{
        Write-MuxxLine "Downloading Winget..." -ForegroundColor DarkCyan
        $release=Invoke-RestMethod -Uri "https://api.github.com/repos/microsoft/winget-cli/releases/latest" -UseBasicParsing
        $asset=$release.assets|Where-Object browser_download_url -match '\.msixbundle$'|Select-Object -First 1
        if(-not $asset){throw "No MSIX bundle found."}
        Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tmp -UseBasicParsing
        Write-MuxxLine "Installing Winget..." -ForegroundColor DarkCyan
        Add-AppxPackage -Path $tmp
        return Test-MuxxWinget
    }catch{
        Write-MuxxLine "Winget installation failed." -ForegroundColor Red
        Write-MuxxLine ""
        Write-MuxxLine "Reason:" -ForegroundColor DarkGray
        Write-MuxxLine $($_.Exception.Message)
        Write-MuxxLine ""
        Write-MuxxLine "You can download Winget manually:" -ForegroundColor DarkGray
        Write-MuxxLine "https://github.com/microsoft/winget-cli/releases" -ForegroundColor DarkGray
        return $false
    }finally{
        $ProgressPreference=$previousProgressPreference
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }
}
function Install-MuxxTool {
    param([hashtable]$Tool,[switch]$AssumeYes)
    if(-not $Tool.WingetId){
        switch($Tool.Id){
            "npm" {
                Write-MuxxLine "npm is bundled with Node.js." -ForegroundColor DarkGray
                Write-MuxxLine "Install Node.js instead:  muxx install node" -ForegroundColor DarkGray
                return $false
            }
            "curl" {
                Write-MuxxLine "curl is built into Windows 10 and newer." -ForegroundColor DarkGray
                Write-MuxxLine "If it is missing, update Windows or download from:" -ForegroundColor DarkGray
                Write-MuxxLine $Tool.Website -ForegroundColor DarkGray
                return $false
            }
            "composer" {
                Write-MuxxLine "Composer is not available via Winget." -ForegroundColor Yellow
                Write-MuxxLine "MUXX can download the official Composer-Setup.exe from getcomposer.org."
                if(-not $AssumeYes -and -not(Read-MuxxYesNo "Install Composer now?")){return $false}
                $setup=Join-Path $env:TEMP "Composer-Setup.exe"
                try{
                    Write-MuxxLine "Downloading Composer-Setup.exe..." -ForegroundColor DarkCyan
                    Invoke-WebRequest -Uri "https://getcomposer.org/Composer-Setup.exe" -OutFile $setup -UseBasicParsing
                    Write-MuxxLine "Running Composer-Setup.exe..." -ForegroundColor DarkCyan
                    $proc = Start-Process -FilePath $setup -Wait -PassThru
                    if($proc.ExitCode -ne 0){ return $false }
                    # Refresh session PATH from User & Machine environment to catch new PATH additions
                    Update-MuxxSessionPath
                    if(Confirm-MuxxToolInstallation -Tool $Tool){return $true}
                    Write-MuxxLine "Installed, but not visible in this terminal yet. Open a new terminal." -ForegroundColor Yellow
                    return $true
                }catch{
                    Write-MuxxLine "Composer installation failed: $($_.Exception.Message)" -ForegroundColor Red
                    Write-MuxxLine "Please download manually: https://getcomposer.org/download/" -ForegroundColor DarkGray
                    return $false
                }finally{
                    Remove-Item $setup -Force -ErrorAction SilentlyContinue
                }
            }
            default {
                Write-MuxxLine "Please install $($Tool.Name) manually:" -ForegroundColor DarkGray
                Write-MuxxLine $Tool.Website -ForegroundColor DarkGray
                return $false
            }
        }
    }
    if(-not(Test-MuxxWinget)){
        Write-MuxxLine "$(Get-MuxxGlyph Missing) Winget is not available." -ForegroundColor DarkGray
        if(-not(Install-MuxxWinget -AssumeYes:$AssumeYes)){
            Write-MuxxLine "Please install $($Tool.Name) manually:" -ForegroundColor DarkGray
            Write-MuxxLine $Tool.Website -ForegroundColor DarkGray
            return $false
        }
    }
    $wingetId=$Tool.WingetId
    if($Tool.ContainsKey("WingetVersions") -and $Tool.WingetVersions.Count -gt 0){
        $chosen=Read-MuxxVersionChoice -ToolName $Tool.Name -Versions $Tool.WingetVersions
        $wingetId=$chosen.WingetId
    }
    $wingetArgs=@("install","--id",$wingetId,"--exact","--source","winget","--accept-package-agreements","--accept-source-agreements")
    $display="winget $((ConvertTo-MuxxArguments $wingetArgs))"
    Write-MuxxLine "Recommended command:" -ForegroundColor DarkGray
    Write-MuxxLine $display -ForegroundColor DarkGray
    if(-not $AssumeYes -and -not(Read-MuxxYesNo "Install $($Tool.Name) now?")){return $false}
    Write-MuxxLine "Installing $($Tool.Name)..." -ForegroundColor DarkCyan
    $r=Invoke-MuxxInteractiveProcess -FilePath "winget.exe" -Arguments $wingetArgs
    if(-not $r.Success -and $r.ExitCode -eq -1978335189){
        # 0x8A15002B: package is already installed and no upgrade is available.
        Update-MuxxSessionPath
        if(Confirm-MuxxToolInstallation -Tool $Tool){return $true}
        Write-MuxxLine "Winget has a stale registration for $($Tool.Name). Repairing..." -ForegroundColor Yellow
        $repairArgs=$wingetArgs+@("--force")
        Write-MuxxLine "Repair command:" -ForegroundColor DarkGray
        Write-MuxxLine "winget $((ConvertTo-MuxxArguments $repairArgs))" -ForegroundColor DarkGray
        $r=Invoke-MuxxInteractiveProcess -FilePath "winget.exe" -Arguments $repairArgs
    }
    if(-not $r.Success){
        Write-MuxxLine "Retrying Winget search..." -ForegroundColor DarkGray
        $fallbackArgs=@("install","--id",$wingetId,"--accept-package-agreements","--accept-source-agreements")
        $r=Invoke-MuxxInteractiveProcess -FilePath "winget.exe" -Arguments $fallbackArgs
    }
    if(-not $r.Success){
        Write-MuxxLine "Installation failed." -ForegroundColor Red
        Write-MuxxLine ""
        Write-MuxxLine "$($Tool.Name) installation via Winget did not complete."
        if($null -ne $r.ExitCode){Write-MuxxLine "Winget exited with code $($r.ExitCode)." -ForegroundColor DarkGray}
        if($r.Error){Write-MuxxLine $r.Error -ForegroundColor DarkGray}
        Write-MuxxLine ""
        Write-MuxxLine "Recommended:" -ForegroundColor DarkGray
        Write-MuxxLine "Download $($Tool.Name) manually from the official website:"
        Write-MuxxLine $Tool.Website -ForegroundColor DarkGray
        return $false
    }
    Write-MuxxLine "Verifying installation..." -ForegroundColor DarkGray
    if(Confirm-MuxxToolInstallation -Tool $Tool){return $true}
    Write-MuxxLine "Installed, but not visible in this terminal yet. Open a new terminal." -ForegroundColor Yellow
    return $false
}
function Invoke-MuxxInstallOffer {
    param([object[]]$Results)
    if(-not(Test-MuxxInteractive)){return}
    foreach($r in ($Results|Where-Object Status -eq "NotInstalled")){
        Write-MuxxLine ""
        if(Read-MuxxYesNo "Do you want to install $($r.Name) now?"){[void](Install-MuxxTool -Tool $r.Tool -AssumeYes)}
    }
}

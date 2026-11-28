@echo off
setlocal DisableDelayedExpansion
set "ERRORLEVEL="
set "MUXX_RUNTIME="
for %%I in (pwsh.exe) do set "MUXX_RUNTIME=%%~$PATH:I"
if not defined MUXX_RUNTIME if not "%ProgramW6432%"=="" if exist "%ProgramW6432%\PowerShell\7\pwsh.exe" set "MUXX_RUNTIME=%ProgramW6432%\PowerShell\7\pwsh.exe"
if not defined MUXX_RUNTIME if not "%ProgramFiles%"=="" if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "MUXX_RUNTIME=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not defined MUXX_RUNTIME if not "%ProgramFiles(x86)%"=="" if exist "%ProgramFiles(x86)%\PowerShell\7\pwsh.exe" set "MUXX_RUNTIME=%ProgramFiles(x86)%\PowerShell\7\pwsh.exe"
if not defined MUXX_RUNTIME set "MUXX_RUNTIME=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%MUXX_RUNTIME%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0muxx.ps1" %*
endlocal & exit /b %ERRORLEVEL%

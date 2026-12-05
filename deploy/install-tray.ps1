# Publishes the tray app to %LOCALAPPDATA%\Programs\VolvoSoc.Tray, registers it to start at login
# (HKCU Run, same value the app's "Start med Windows" menu uses) and starts it.
# Settings in %APPDATA%\VolvoApp\tray.json are reused as-is.
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\VolvoSoc.Tray'),
    [switch]$NoAutostart,
    [switch]$NoStart
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$project = Join-Path $repo 'src\VolvoSoc.Tray\VolvoSoc.Tray.csproj'
$exe = Join-Path $InstallDir 'VolvoSocTray.exe'

# Stop running instances (dev build or a previous install) so files can be replaced.
Get-Process -Name 'VolvoSocTray' -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Host "Stopping VolvoSocTray (PID $($_.Id)) at $($_.Path)"
    Stop-Process -Id $_.Id
    $_.WaitForExit(5000) | Out-Null
}

dotnet publish $project -c Release -r win-x64 --self-contained false `
    -p:PublishSingleFile=true -p:DebugType=None -o $InstallDir --nologo -v q
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed ($LASTEXITCODE)" }

$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
if ($NoAutostart) {
    Remove-ItemProperty -Path $runKey -Name 'VolvoSocTray' -ErrorAction SilentlyContinue
} else {
    Set-ItemProperty -Path $runKey -Name 'VolvoSocTray' -Value "`"$exe`""
    Write-Host "Autostart registered: $exe"
}

if (-not $NoStart) { Start-Process $exe; Write-Host "Started $exe" }
Write-Host "Installed to $InstallDir"

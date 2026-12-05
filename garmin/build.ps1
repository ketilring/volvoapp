# Builds the Garmin widget for the Fenix 7X Pro.
#   .\build.ps1            generate secrets + compile bin\VolvoSoc.prg
#   .\build.ps1 -Sim       ... and run it in the Connect IQ simulator
#   .\build.ps1 -Deploy    ... and copy it to the watch (USB/MTP) under GARMIN\Apps
# The proxy URL, API key and command key are baked in as property defaults via resources\secrets\properties.xml (git-ignored).
param(
    [switch]$Sim,
    [switch]$Deploy,
    [string]$Device = 'fenix7xpro',
    [string]$ProxyUrl,
    [string]$ApiKey,
    [string]$CommandKey,
    [string]$KeyFile = (Join-Path $env:USERPROFILE '.garmin\developer_key.der')
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

# --- SDK + Java ---------------------------------------------------------------
$ciq = Join-Path $env:APPDATA 'Garmin\ConnectIQ'
$cfg = Join-Path $ciq 'current-sdk.cfg'
if (-not (Test-Path $cfg)) { throw "Connect IQ SDK not found ($cfg). Install it with the SDK Manager and select 'Use as active SDK'." }
$sdk = (Get-Content $cfg -Raw).Trim()
$bin = Join-Path $sdk 'bin'
if (-not (Get-Command java -ErrorAction SilentlyContinue)) {
    $jdk = Get-ChildItem 'C:\Program Files\Microsoft' -Directory -Filter 'jdk-*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $jdk) { throw 'Java not found. Install it: winget install Microsoft.OpenJDK.17' }
    $env:Path = "$($jdk.FullName)\bin;$env:Path"
}
if (-not (Test-Path $KeyFile)) { throw "Developer key not found: $KeyFile" }

# --- Secrets -> property defaults ----------------------------------------------
if (-not $ProxyUrl) {
    $tray = Join-Path $env:APPDATA 'VolvoApp\tray.json'
    if (Test-Path $tray) { $ProxyUrl = (Get-Content $tray -Raw | ConvertFrom-Json).ProxyUrl }
}
if (-not $ApiKey -or -not $CommandKey) {
    $secrets = Join-Path $env:APPDATA 'Microsoft\UserSecrets\bb7af28b-d65b-4d6f-b442-10fd490d8479\secrets.json'
    if (Test-Path $secrets) {
        $s = Get-Content $secrets -Raw | ConvertFrom-Json
        if (-not $ApiKey) { $ApiKey = $s.'Proxy:ApiKey' }
        if (-not $CommandKey) { $CommandKey = $s.'Proxy:CommandKey' }
    }
}
if (-not $ProxyUrl -or -not $ApiKey) { throw 'Proxy URL or API key missing; pass -ProxyUrl/-ApiKey.' }
if (-not $CommandKey) { Write-Warning 'Proxy:CommandKey not found; climate start/stop will be rejected (403).'; $CommandKey = '' }
$esc = { param($s) [Security.SecurityElement]::Escape($s) }
$secretsDir = Join-Path $root 'resources\secrets'
New-Item -ItemType Directory $secretsDir -Force | Out-Null
@"
<resources>
    <properties>
        <property id="ProxyUrl" type="string">$(& $esc $ProxyUrl.TrimEnd('/'))</property>
        <property id="ApiKey" type="string">$(& $esc $ApiKey)</property>
        <property id="CommandKey" type="string">$(& $esc $CommandKey)</property>
    </properties>
</resources>
"@ | Set-Content (Join-Path $secretsDir 'properties.xml') -Encoding UTF8

# --- Compile -------------------------------------------------------------------
$out = Join-Path $root 'bin'
New-Item -ItemType Directory $out -Force | Out-Null
$prg = Join-Path $out 'VolvoSoc.prg'
& (Join-Path $bin 'monkeyc.bat') -d $Device -f (Join-Path $root 'monkey.jungle') -o $prg -y $KeyFile -w
if ($LASTEXITCODE -ne 0) { throw "monkeyc failed ($LASTEXITCODE)" }
Write-Host "Built $prg"

# --- Simulator -------------------------------------------------------------------
if ($Sim) {
    if (-not (Get-Process simulator -ErrorAction SilentlyContinue)) {
        Start-Process (Join-Path $bin 'connectiq.bat') -WindowStyle Hidden
        Start-Sleep 6
    }
    & (Join-Path $bin 'monkeydo.bat') $prg $Device
}

# --- Copy to watch over MTP ----------------------------------------------------------
if ($Deploy) {
    $shell = New-Object -ComObject Shell.Application
    $pc = $shell.NameSpace(17)  # This PC
    $watch = $pc.Items() | Where-Object { $_.Name -match 'f.nix|Garmin' } | Select-Object -First 1
    if (-not $watch) { throw 'Watch not found. Connect it with USB and unlock it.' }
    $storage = $watch.GetFolder.Items() | Select-Object -First 1
    $garmin = $storage.GetFolder.Items() | Where-Object { $_.Name -eq 'GARMIN' } | Select-Object -First 1
    $apps = $garmin.GetFolder.Items() | Where-Object { $_.Name -ieq 'Apps' } | Select-Object -First 1
    if (-not $apps) { throw 'GARMIN\Apps not found on the watch.' }
    $apps.GetFolder.CopyHere($prg, 16)
    Start-Sleep 3
    Write-Host "Copied to $($watch.Name)\$($storage.Name)\GARMIN\Apps. Disconnect the watch; the widget appears in the glance list."
}

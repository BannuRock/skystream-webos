<#
.SYNOPSIS
    Installs a verified SkyStream IPK onto the LG webOS TV with explicit confirmation.
.DESCRIPTION
    Checks file existence, prints SHA-256 and size, displays current TV version,
    requires typing YES before replacing the installed app, and never wipes appdata.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$IpkPath,
    [string]$Device = "ua82",
    [string]$AppId = "org.skystream.webos",
    [string]$LogDir = "D:\Dev\webOS\Logs",
    [string]$CliDir = "D:\Dev\Packages\npm-global",
    [switch]$LaunchAfterInstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ((Test-Path $CliDir) -and ($env:PATH -notlike "*$CliDir*")) {
    $env:PATH = "$CliDir;$env:PATH"
}

if (-not (Test-Path $IpkPath)) {
    throw "IPK file not found: $IpkPath"
}

$resolved = (Resolve-Path $IpkPath).Path
$item = Get-Item $resolved
$hash = (Get-FileHash -Path $resolved -Algorithm SHA256).Hash.ToLower()

Write-Host "===== DEPLOYMENT SUMMARY ====="
Write-Host "Device   : $Device"
Write-Host "App ID   : $AppId"
Write-Host "IPK Path : $resolved"
Write-Host ("IPK Size : {0:N2} MiB ({1} bytes)" -f ($item.Length / 1MB), $item.Length)
Write-Host "SHA-256  : $hash"

$appRoot = "/media/developer/apps/usr/palm/applications/$AppId"
Write-Host "`n===== CURRENT TV APP VERSION ====="
ares-novacom.cmd -d $Device --run "cat $appRoot/appinfo.json" 2>&1 |
    Select-String -Pattern '"id"|"version"'

Write-Host "`n===== AVAILABLE TV STORAGE ====="
ares-novacom.cmd -d $Device --run "df -h /media/developer"

$confirm = Read-Host "`nType YES to install this IPK onto '$Device' (existing appdata is preserved)"
if ($confirm -cne "YES") {
    Write-Host "Aborted. TV was not modified."
    exit 0
}

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$timestamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$logFile = Join-Path $LogDir "Deploy_$timestamp.txt"

Start-Transcript -Path $logFile | Out-Null
try {
    Write-Host "Installing $resolved onto $Device..."
    ares-install.cmd -d $Device $resolved
    if ($LASTEXITCODE -ne 0) {
        throw "ares-install.cmd failed with exit code $LASTEXITCODE"
    }

    Write-Host "`n===== VERIFY INSTALLED VERSION ====="
    ares-novacom.cmd -d $Device --run "cat $appRoot/appinfo.json" |
        Select-String -Pattern '"id"|"version"'

    if ($LaunchAfterInstall) {
        Write-Host "`nLaunching $AppId..."
        ares-launch.cmd -d $Device $AppId
    }
}
finally {
    Stop-Transcript | Out-Null
}

Write-Host "`nDeployment log saved to: $logFile"

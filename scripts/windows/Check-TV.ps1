<#
.SYNOPSIS
    Read-only LG webOS TV connection, installed version, hash, storage, memory, and process check.
.DESCRIPTION
    Does not modify the TV or request/print SSH keys or Developer Mode passphrases.
#>
[CmdletBinding()]
param(
    [string]$Device = "ua82",
    [string]$AppId = "org.skystream.webos",
    [string]$LogDir = "D:\Dev\webOS\Logs",
    [string]$CliDir = "D:\Dev\Packages\npm-global"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$timestamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$report = Join-Path $LogDir "TV_Check_$timestamp.txt"
$appRoot = "/media/developer/apps/usr/palm/applications/$AppId"

if ((Test-Path $CliDir) -and ($env:PATH -notlike "*$CliDir*")) {
    $env:PATH = "$CliDir;$env:PATH"
}

Start-Transcript -Path $report | Out-Null
try {
    Write-Host "===== 1. TV SYSTEM INFO ====="
    ares-device.cmd --system-info --device $Device

    Write-Host "`n===== 2. INSTALLED APPINFO ====="
    ares-novacom.cmd -d $Device --run "cat $appRoot/appinfo.json"

    Write-Host "`n===== 3. KERNEL & USERSPACE ARCH ====="
    ares-novacom.cmd -d $Device --run "uname -a"
    ares-novacom.cmd -d $Device --run "getconf LONG_BIT"
    ares-novacom.cmd -d $Device --run "node -v"

    Write-Host "`n===== 4. BINARY HASHES ====="
    ares-novacom.cmd -d $Device --run "sha256sum $appRoot/skystream $appRoot/lib/libapp.so"

    Write-Host "`n===== 5. APP DIRECTORY SIZES ====="
    ares-novacom.cmd -d $Device --run "du -sh $appRoot/appdata $appRoot/runtime $appRoot/lib $appRoot/data $appRoot/bin"

    Write-Host "`n===== 6. STORAGE & MEMORY ====="
    ares-novacom.cmd -d $Device --run "df -h /media/developer"
    ares-novacom.cmd -d $Device --run "free -m"

    Write-Host "`n===== 7. RUNNING PROCESSES (LOCAL FILTER) ====="
    ares-novacom.cmd -d $Device --run "ps aux" |
        Select-String -Pattern "skystream|dalvikvm|TorrServer|org.csweb"

    Write-Host "`n===== 8. MOUNT SUMMARY (LOCAL FILTER) ====="
    ares-novacom.cmd -d $Device --run "mount" |
        Select-String -Pattern "/tmp|mmcblk0p60|developer|skystream"
}
finally {
    Stop-Transcript | Out-Null
}

Write-Host "`nTV check saved to: $report"

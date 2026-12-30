<#
.SYNOPSIS
    Read-only diagnostic collector for SkyStream on LG webOS TV.
.DESCRIPTION
    Collects appinfo, binary hashes, appdata/runtime sizes, shared_prefs timestamps,
    any persistent *.log files under appdata, memory/process snapshots, and journalctl
    entries (if readable by prisoner). Note: /tmp/org.skystream.webos/art is inside the
    jailer mount namespace and is generally not visible from the prisoner SSH shell.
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
$report = Join-Path $LogDir "SkyStream_Diagnostics_$timestamp.txt"
$appRoot = "/media/developer/apps/usr/palm/applications/$AppId"
$engineData = "$appRoot/appdata/.data/$AppId/extensions/cloudstream/engine"

if ((Test-Path $CliDir) -and ($env:PATH -notlike "*$CliDir*")) {
    $env:PATH = "$CliDir;$env:PATH"
}

Start-Transcript -Path $report | Out-Null
try {
    Write-Host "===== 1. SYSTEM & APP VERSION ====="
    ares-device.cmd --system-info --device $Device
    ares-novacom.cmd -d $Device --run "cat $appRoot/appinfo.json"

    Write-Host "`n===== 2. BINARIES & HASHES ====="
    ares-novacom.cmd -d $Device --run "ls -lh $appRoot/bin $appRoot/lib"
    ares-novacom.cmd -d $Device --run "sha256sum $appRoot/skystream $appRoot/lib/libapp.so"

    Write-Host "`n===== 3. STORAGE USAGE ====="
    ares-novacom.cmd -d $Device --run "df -h /media/developer"
    ares-novacom.cmd -d $Device --run "du -sh $appRoot/appdata $appRoot/runtime $appRoot/lib $appRoot/data $appRoot/bin"

    Write-Host "`n===== 4. APPDATA SUBDIRECTORIES ====="
    ares-novacom.cmd -d $Device --run "du -sh $appRoot/appdata/.data/$AppId/* $appRoot/appdata/.cache/$AppId/*"
    ares-novacom.cmd -d $Device --run "ls -la $engineData/shared_prefs"

    Write-Host "`n===== 5. PERSISTENT LOG FILES IN APPDATA ====="
    ares-novacom.cmd -d $Device --run "find $appRoot/appdata -type f -name '*.log' 2>/dev/null"
    ares-novacom.cmd -d $Device --run "tail -n 120 $appRoot/appdata/.data/$AppId/logs/skystream_diagnostics.log 2>/dev/null"

    Write-Host "`n===== 6. PROCESSES & MEMORY ====="
    ares-novacom.cmd -d $Device --run "ps aux" |
        Select-String -Pattern "skystream|dalvikvm|TorrServer|org.csweb"
    ares-novacom.cmd -d $Device --run "free -m"
    ares-novacom.cmd -d $Device --run "cat /proc/meminfo" | Select-Object -First 20

    Write-Host "`n===== 7. JOURNALCTL (IF PERMITTED FOR prisoner) ====="
    ares-novacom.cmd -d $Device --run "journalctl -n 60 --no-pager" |
        Select-String -Pattern "skystream|dalvikvm|jailer|oom|killed"
}
finally {
    Stop-Transcript | Out-Null
}

Write-Host "`nDiagnostic report saved to: $report"

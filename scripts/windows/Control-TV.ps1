<#
.SYNOPSIS
    Launches, closes, or checks status of SkyStream on the LG webOS TV.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("launch", "close", "status")]
    [string]$Action,
    [string]$Device = "ua82",
    [string]$AppId = "org.skystream.webos",
    [string]$CliDir = "D:\Dev\Packages\npm-global"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ((Test-Path $CliDir) -and ($env:PATH -notlike "*$CliDir*")) {
    $env:PATH = "$CliDir;$env:PATH"
}

switch ($Action) {
    "launch" {
        ares-launch.cmd -d $Device $AppId
    }
    "close" {
        ares-launch.cmd -c -d $Device $AppId
    }
    "status" {
        Write-Host "===== RUNNING PROCESSES ====="
        ares-novacom.cmd -d $Device --run "ps aux" |
            Select-String -Pattern "skystream|dalvikvm|TorrServer|org.csweb"
        Write-Host "`n===== MEMORY ====="
        ares-novacom.cmd -d $Device --run "free -m"
    }
}

<#
.SYNOPSIS
    Rolls back SkyStream on the LG webOS TV to a known-good IPK (e.g. v0.1.6).
.DESCRIPTION
    Delegates to Deploy-IPK.ps1 so SHA-256 verification and explicit YES confirmation apply.
    Does not remove existing appdata unless you explicitly clear it separately.
#>
[CmdletBinding()]
param(
    [string]$IpkPath = "D:\Dev\webOS\IPK\org.skystream.webos_0.1.6_arm.ipk",
    [string]$Device = "ua82",
    [string]$AppId = "org.skystream.webos",
    [string]$LogDir = "D:\Dev\webOS\Logs",
    [string]$CliDir = "D:\Dev\Packages\npm-global",
    [switch]$LaunchAfterInstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$deployScript = Join-Path $PSScriptRoot "Deploy-IPK.ps1"
Write-Host "Rolling back '$AppId' on '$Device' using: $IpkPath"
& $deployScript -IpkPath $IpkPath -Device $Device -AppId $AppId -LogDir $LogDir -CliDir $CliDir -LaunchAfterInstall:$LaunchAfterInstall

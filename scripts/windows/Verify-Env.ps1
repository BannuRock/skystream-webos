<#
.SYNOPSIS
    Read-only Windows development environment & WSL2 readiness check for SkyStream webOS.
.DESCRIPTION
    Verifies existing tools without installing or modifying anything. Saves report to D:\Dev\webOS\Logs.
#>
[CmdletBinding()]
param(
    [string]$ProjectPath = "D:\Rock\Project\skystream-webos",
    [string]$LogDir = "D:\Dev\webOS\Logs",
    [string]$IpkDir = "D:\Dev\webOS\IPK",
    [string]$CliDir = "D:\Dev\Packages\npm-global"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$timestamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$report = Join-Path $LogDir "Env_Check_$timestamp.txt"

if ((Test-Path $CliDir) -and ($env:PATH -notlike "*$CliDir*")) {
    $env:PATH = "$CliDir;$env:PATH"
}

Start-Transcript -Path $report | Out-Null
try {
    Write-Host "===== WINDOWS OS & VIRTUALIZATION ====="
    Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, BuildNumber, OSArchitecture
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1 Name, NumberOfCores, NumberOfLogicalProcessors, VirtualizationFirmwareEnabled
    $cpu | Format-List
    $cs = Get-CimInstance Win32_ComputerSystem | Select-Object TotalPhysicalMemory
    Write-Host ("Total RAM (GiB): {0:N2}" -f ($cs.TotalPhysicalMemory / 1GB))

    Write-Host "`n===== DRIVES (C: vs D:) ====="
    Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Name -in @("C", "D") } |
        Select-Object Name, Root, @{Name="UsedGB";Expression={[math]::Round($_.Used/1GB,2)}}, @{Name="FreeGB";Expression={[math]::Round($_.Free/1GB,2)}} |
        Format-Table -AutoSize

    Write-Host "`n===== INSTALLED TOOLS ====="
    foreach ($cmd in @("git", "node", "npm", "python", "uv", "java", "flutter", "dart", "ares-install.cmd", "ares-novacom.cmd", "ares-launch.cmd", "wsl")) {
        $found = Get-Command $cmd -ErrorAction SilentlyContinue
        if ($found) {
            Write-Host "$cmd -> $($found.Source)"
        } else {
            Write-Host "$cmd -> NOT FOUND"
        }
    }

    Write-Host "`n===== TOOL VERSIONS ====="
    git --version
    node --version
    npm --version
    if (Get-Command uv -ErrorAction SilentlyContinue) { uv --version }
    if (Get-Command java -ErrorAction SilentlyContinue) { java -version 2>&1 }
    if (Get-Command flutter -ErrorAction SilentlyContinue) { flutter --version }
    if (Get-Command ares-novacom.cmd -ErrorAction SilentlyContinue) { ares-novacom.cmd --version }

    Write-Host "`n===== WSL2 STATUS ====="
    if (Get-Command wsl -ErrorAction SilentlyContinue) {
        wsl --status 2>&1
        wsl --list --verbose 2>&1
    } else {
        Write-Host "wsl.exe not found."
    }

    Write-Host "`n===== PROJECT & STORAGE DIRECTORIES ====="
    foreach ($dir in @($ProjectPath, $IpkDir, $LogDir, $CliDir)) {
        if (Test-Path $dir) {
            Write-Host "EXISTS: $dir"
        } else {
            Write-Host "MISSING: $dir"
        }
    }
    if (Test-Path (Join-Path $ProjectPath ".git")) {
        Write-Host "`n===== PROJECT GIT STATUS ====="
        git -C $ProjectPath remote -v
        git -C $ProjectPath branch -vv
        git -C $ProjectPath log -3 --oneline
        git -C $ProjectPath status --short
    }

    Write-Host "`n===== SAVED IPKs IN $IpkDir ====="
    if (Test-Path $IpkDir) {
        Get-ChildItem $IpkDir -Filter "*.ipk" -ErrorAction SilentlyContinue |
            Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
    }
}
finally {
    Stop-Transcript | Out-Null
}

Write-Host "`nEnvironment report saved to: $report"

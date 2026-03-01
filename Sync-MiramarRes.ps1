[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$LocalPath = 'C:\inetpub\website\MiramarRes',

    [Parameter(Mandatory = $true)]
    [string]$NasRoot,

    [Parameter(Mandatory = $false)]
    [string]$VmName = $env:COMPUTERNAME,

    [Parameter(Mandatory = $false)]
    [string]$LogPath = 'C:\Logs\MiramarResSync.log'
)

$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message)
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$timestamp] $Message"
    Write-Output $line
    Add-Content -Path $LogPath -Value $line
}

function Invoke-Robocopy {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $false)][string[]]$Options = @('/E', '/FFT', '/R:2', '/W:5', '/NP')
    )

    if (-not (Test-Path -LiteralPath $Source)) {
        throw "Source path not found: $Source"
    }

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    }

    $args = @($Source, $Destination) + $Options
    & robocopy @args | Out-Null
    $rc = $LASTEXITCODE

    if ($rc -gt 7) {
        throw "Robocopy failed with exit code $rc. Source: $Source Destination: $Destination"
    }

    Write-Log "Robocopy OK (code $rc): $Source -> $Destination"
}

if (-not (Test-Path -LiteralPath $LocalPath)) {
    throw "Local path not found: $LocalPath"
}

$logDirectory = Split-Path -Path $LogPath -Parent
if (-not [string]::IsNullOrWhiteSpace($logDirectory) -and -not (Test-Path -LiteralPath $logDirectory)) {
    New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
}

if (-not (Test-Path -LiteralPath $NasRoot)) {
    throw "NAS root path not found or inaccessible: $NasRoot"
}

$incomingRoot = Join-Path $NasRoot 'Incoming'
$masterRoot = Join-Path $NasRoot 'Master'
$vmIncoming = Join-Path $incomingRoot $VmName
$lockFile = Join-Path $NasRoot 'sync.lock'
$lockHandle = $null
$lockAcquired = $false

try {
    try {
        $lockHandle = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $lockAcquired = $true
    }
    catch [System.IO.IOException] {
        Write-Log "Skipped sync because lock is in use: $($_.Exception.Message)"
        exit 0
    }

    if (-not (Test-Path -LiteralPath $incomingRoot)) {
        New-Item -Path $incomingRoot -ItemType Directory -Force | Out-Null
    }

    if (-not (Test-Path -LiteralPath $masterRoot)) {
        New-Item -Path $masterRoot -ItemType Directory -Force | Out-Null
    }

    Write-Log "Sync start. VM=$VmName LocalPath=$LocalPath NasRoot=$NasRoot"

    # 1) Push this VM's local files to its own incoming folder.
    Invoke-Robocopy -Source $LocalPath -Destination $vmIncoming

    # 2) Merge all VM incoming folders into Master (newest file wins based on timestamp/size).
    Get-ChildItem -Path $incomingRoot -Directory | ForEach-Object {
        Invoke-Robocopy -Source $_.FullName -Destination $masterRoot -Options @('/E', '/FFT', '/R:2', '/W:5', '/NP', '/XO')
    }

    # 3) Pull Master back to this VM.
    Invoke-Robocopy -Source $masterRoot -Destination $LocalPath

    Write-Log 'Sync completed successfully.'
}
catch {
    Write-Log "Sync failed: $($_.Exception.Message)"
    exit 1
}
finally {
    if ($lockHandle) {
        $lockHandle.Close()
    }

    if ($lockAcquired -and (Test-Path -LiteralPath $lockFile)) {
        Remove-Item -LiteralPath $lockFile -Force -ErrorAction SilentlyContinue
    }
}

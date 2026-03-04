[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$LocalPath = 'C:\inetpub\website\MiramarRes',

    [Parameter(Mandatory = $true)]
    [string]$ContainerUrl,

    [Parameter(Mandatory = $false)]
    [string]$VmName = $env:COMPUTERNAME,

    [Parameter(Mandatory = $false)]
    [string]$LogPath = 'C:\Logs\MiramarResSync-Blob.log',

    [Parameter(Mandatory = $false)]
    [string]$AzCopyPath = 'azcopy.exe'
)

$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message)
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$timestamp] $Message"
    Write-Output $line
    Add-Content -Path $LogPath -Value $line
}

function Invoke-AzCopy {
    param(
        [Parameter(Mandatory = $true)][string[]]$Args,
        [Parameter(Mandatory = $true)][string]$Description
    )

    & $AzCopyPath @Args | Out-Null
    $rc = $LASTEXITCODE
    if ($rc -ne 0) {
        throw "AzCopy failed ($Description) with exit code $rc"
    }

    Write-Log "AzCopy OK: $Description"
}

function Get-ContainerRootAndSas {
    param([string]$Url)

    $q = $Url.IndexOf('?')
    if ($q -lt 0) {
        throw 'ContainerUrl must include SAS query string.'
    }

    $root = $Url.Substring(0, $q)
    $sas = $Url.Substring($q + 1)

    if ([string]::IsNullOrWhiteSpace($root) -or [string]::IsNullOrWhiteSpace($sas)) {
        throw 'ContainerUrl is invalid or missing SAS token.'
    }

    return @($root, $sas)
}

function Acquire-Lock {
    param(
        [Parameter(Mandatory = $true)][string]$BlobBase,
        [Parameter(Mandatory = $true)][string]$Sas,
        [Parameter(Mandatory = $true)][string]$LockBlobPath
    )

    $lockUrl = "$BlobBase/$LockBlobPath`?$Sas"
    $body = [System.Text.Encoding]::UTF8.GetBytes("lock owner: $VmName`ncreated: $(Get-Date -Format o)")
    $headers = @{
        'x-ms-version' = '2021-12-02'
        'x-ms-date' = (Get-Date).ToUniversalTime().ToString('R')
        'x-ms-blob-type' = 'BlockBlob'
        'If-None-Match' = '*'
    }

    try {
        Invoke-RestMethod -Method Put -Uri $lockUrl -Headers $headers -Body $body -ContentType 'application/octet-stream' | Out-Null
        Write-Log "Lock acquired: $LockBlobPath"
        return $true
    }
    catch {
        if ($_.Exception.Response -and ($_.Exception.Response.StatusCode.value__ -eq 412)) {
            Write-Log 'Skipped sync because lock is in use by another VM.'
            return $false
        }

        throw
    }
}

function Release-Lock {
    param(
        [Parameter(Mandatory = $true)][string]$BlobBase,
        [Parameter(Mandatory = $true)][string]$Sas,
        [Parameter(Mandatory = $true)][string]$LockBlobPath
    )

    $lockUrl = "$BlobBase/$LockBlobPath`?$Sas"
    try {
        Invoke-RestMethod -Method Delete -Uri $lockUrl | Out-Null
        Write-Log "Lock released: $LockBlobPath"
    }
    catch {
        Write-Log "Warning: failed to release lock blob: $($_.Exception.Message)"
    }
}

if (-not (Test-Path -LiteralPath $LocalPath)) {
    throw "Local path not found: $LocalPath"
}

$logDirectory = Split-Path -Path $LogPath -Parent
if (-not [string]::IsNullOrWhiteSpace($logDirectory) -and -not (Test-Path -LiteralPath $logDirectory)) {
    New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
}

if (-not (Get-Command $AzCopyPath -ErrorAction SilentlyContinue)) {
    throw "AzCopy not found: $AzCopyPath"
}

$parsed = Get-ContainerRootAndSas -Url $ContainerUrl
$blobBase = $parsed[0]
$sas = $parsed[1]

$incomingPrefix = 'incoming'
$masterPrefix = 'master'
$vmIncomingPrefix = "$incomingPrefix/$VmName"
$lockBlobPath = 'locks/sync.lock'
$tempRoot = Join-Path $env:TEMP ("MiramarResSyncBlob_{0}" -f [Guid]::NewGuid().ToString('N'))
$masterLocal = Join-Path $tempRoot 'master'
$incomingLocal = Join-Path $tempRoot 'incoming'
$lockAcquired = $false

try {
    $lockAcquired = Acquire-Lock -BlobBase $blobBase -Sas $sas -LockBlobPath $lockBlobPath
    if (-not $lockAcquired) {
        exit 0
    }

    New-Item -Path $masterLocal -ItemType Directory -Force | Out-Null
    New-Item -Path $incomingLocal -ItemType Directory -Force | Out-Null

    Write-Log "Blob sync start. VM=$VmName LocalPath=$LocalPath Container=$blobBase"

    # 1) Upload this VM's local files to incoming/<VMNAME>
    Invoke-AzCopy -Description 'Upload local -> incoming/<VM>' -Args @(
        'sync',
        $LocalPath,
        "$blobBase/$vmIncomingPrefix`?$sas",
        '--recursive=true',
        '--delete-destination=false'
    )

    # 2) Download all incoming to temp, merge into temp master using robocopy, upload master
    Invoke-AzCopy -Description 'Download incoming/* -> temp incoming' -Args @(
        'sync',
        "$blobBase/$incomingPrefix`?$sas",
        $incomingLocal,
        '--recursive=true',
        '--delete-destination=false'
    )

    Get-ChildItem -Path $incomingLocal -Directory | ForEach-Object {
        & robocopy $_.FullName $masterLocal /E /FFT /R:2 /W:5 /NP /XO | Out-Null
        $rc = $LASTEXITCODE
        if ($rc -gt 7) {
            throw "Robocopy merge failed with exit code $rc for incoming folder $($_.FullName)"
        }
    }

    Invoke-AzCopy -Description 'Upload merged master -> blob master/' -Args @(
        'sync',
        $masterLocal,
        "$blobBase/$masterPrefix`?$sas",
        '--recursive=true',
        '--delete-destination=false'
    )

    # 3) Pull master back to this VM
    Invoke-AzCopy -Description 'Download blob master/ -> local' -Args @(
        'sync',
        "$blobBase/$masterPrefix`?$sas",
        $LocalPath,
        '--recursive=true',
        '--delete-destination=false'
    )

    Write-Log 'Blob sync completed successfully.'
}
catch {
    Write-Log "Blob sync failed: $($_.Exception.Message)"
    exit 1
}
finally {
    if ($lockAcquired) {
        Release-Lock -BlobBase $blobBase -Sas $sas -LockBlobPath $lockBlobPath
    }

    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

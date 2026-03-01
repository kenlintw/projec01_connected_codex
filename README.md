# MiramarRes VM-to-VM Image Synchronization

This repository contains a PowerShell script that synchronizes image files for `C:\inetpub\website\MiramarRes` across multiple Azure VMs by using a shared SMB storage path as a central exchange point.

> Option A implementation: this can be an on-prem NAS share **or Azure Files SMB**.

## Script

- `Sync-MiramarRes.ps1`

## How it works

1. Each VM pushes its local `MiramarRes` content to `Share\Incoming\<VMNAME>`.
2. The script merges all VM folders from `Share\Incoming\*` into `Share\Master`.
3. Each VM pulls `Share\Master` back to its local `MiramarRes` folder.
4. A lock file (`Share\sync.lock`) prevents concurrent merge operations.

## Shared storage layout (NAS or Azure Files)

```text
\\<share-host>\<share-name>\
  Incoming\
    VM-A\
    VM-B\
  Master\
  sync.lock
```

## Option A: Use Azure Files SMB as the shared path

### Prerequisites

- Azure Storage account with a File Share (for example `websync`).
- Network path from each VM to the storage account (public endpoint or private endpoint).
- SMB 445 connectivity allowed from each VM.

### Example UNC path

```text
\\<storage-account>.file.core.windows.net\websync
```

### Mount example on each VM (PowerShell)

```powershell
$storageAccount = '<storage-account>'
$shareName = 'websync'
$key = '<storage-account-key>'

cmd.exe /C "cmdkey /add:$storageAccount.file.core.windows.net /user:Azure\\$storageAccount /pass:$key"
New-PSDrive -Name Z -PSProvider FileSystem -Root "\\$storageAccount.file.core.windows.net\$shareName" -Persist
```

Then run sync with either UNC directly or mapped drive:

```powershell
# UNC path
powershell.exe -ExecutionPolicy Bypass -File "C:\Scripts\Sync-MiramarRes.ps1" -NasRoot "\\<storage-account>.file.core.windows.net\websync"

# Mapped drive
powershell.exe -ExecutionPolicy Bypass -File "C:\Scripts\Sync-MiramarRes.ps1" -NasRoot "Z:\"
```

## Usage

Run manually:

```powershell
powershell.exe -ExecutionPolicy Bypass -File "C:\Scripts\Sync-MiramarRes.ps1" -NasRoot "\\nas-server\websync"
```

Optional parameters:

- `-LocalPath` (default: `C:\inetpub\website\MiramarRes`)
- `-VmName` (default: machine name)
- `-LogPath` (default: `C:\Logs\MiramarResSync.log`)

## Schedule with Windows Task Scheduler

Example to run every 5 minutes:

```powershell
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-ExecutionPolicy Bypass -File "C:\Scripts\Sync-MiramarRes.ps1" -NasRoot "\\<storage-account>.file.core.windows.net\websync"'
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName 'MiramarResSync' -Action $action -Trigger $trigger -Description 'Sync MiramarRes images through shared SMB storage (NAS/Azure Files)' -User 'SYSTEM' -RunLevel Highest
```

## Notes

- This process synchronizes new and updated files.
- If two VMs change the same file at nearly the same time, the newest timestamp normally wins.
- Keep all VM clocks synchronized (NTP) for reliable conflict resolution.
- For Azure Files production use, prefer private endpoint + least-privilege access control.

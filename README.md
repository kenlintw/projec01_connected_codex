# MiramarRes VM-to-VM Image Synchronization

This repository contains a PowerShell script that synchronizes image files for `C:\inetpub\website\MiramarRes` across multiple Azure VMs by using NAS storage as a central exchange point.

## Script

- `Sync-MiramarRes.ps1`

## How it works

1. Each VM pushes its local `MiramarRes` content to `NAS\Incoming\<VMNAME>`.
2. The script merges all VM folders from `NAS\Incoming\*` into `NAS\Master`.
3. Each VM pulls `NAS\Master` back to its local `MiramarRes` folder.
4. A lock file (`NAS\sync.lock`) prevents concurrent merge operations.

## Example NAS layout

```text
\\nas-server\websync\
  Incoming\
    VM-A\
    VM-B\
  Master\
  sync.lock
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
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-ExecutionPolicy Bypass -File "C:\Scripts\Sync-MiramarRes.ps1" -NasRoot "\\nas-server\websync"'
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName 'MiramarResSync' -Action $action -Trigger $trigger -Description 'Sync MiramarRes images through NAS' -User 'SYSTEM' -RunLevel Highest
```

## Notes

- This process synchronizes new and updated files.
- If two VMs change the same file at nearly the same time, the newest timestamp normally wins.
- Keep all VM clocks synchronized (NTP) for reliable conflict resolution.

# Leftover Windows cleanup

A script that removes what a failed or accidental Windows install leaves on a data drive: the system folders Windows won't let you delete, and the dead entries in the boot menu.

> [!WARNING]
> Deleted items do not go to the Recycle Bin. Back up anything you care about first, and read the list on screen before you type `YES`.

## Before you run it

The script finds leftovers **by name**, so it can't tell an old Windows folder from one you use. Check these on the target drive:

- **`Program Files`, `Program Files (x86)` and `ProgramData`** may hold programs or games you still use. The script shows what is inside and asks about each one.
- **`Users` and `Windows.old`** may hold personal files. The script asks about these the same way.
- **`$Recycle.Bin`** is deleted without a separate question, so restore anything you still want from that drive.

You can't untick single items in the main list. If something there should stay, cancel.

## How to use it

1. Download [`clean_leftover_windows.bat`](clean_leftover_windows.bat).
2. Double-click it and accept the administrator prompt. It checks drive `D:`.
3. Read the list, answer the questions, then type `YES` to start. Any other answer cancels.

For another drive, run it from a terminal with the drive letter:

```bat
clean_leftover_windows.bat E:
```

Up to the final `YES`, it only looks. After that it runs on its own, which can take several minutes. If something fails because it is in use, restart the PC and run it again.

## What it removes

| Group | Items |
|---|---|
| Windows folders | `Windows`, `PerfLogs`, `Recovery`, `Documents and Settings`, `Config.Msi`, `inetpub`, `OneDriveTemp`, `$Recycle.Bin` |
| Setup and upgrade folders | `ESD`, `Windows10Upgrade`, `$WINDOWS.~BT`, `$Windows.~WS`, `$WINDOWS.~LS`, `$Windows.~Q`, `$WinREAgent`, `$SysReset`, `$GetCurrent` |
| System files | `pagefile.sys`, `swapfile.sys`, `hiberfil.sys`, `DumpStack.log`, `DumpStack.log.tmp`, `$WINRE_BACKUP_PARTITION.MARKER` |
| Boot files, unless the drive is a boot partition | `Boot`, `EFI`, `bootmgr`, `BOOTNXT`, `BOOTSECT.BAK` |
| Only if you answer `Y` | `Program Files`, `Program Files (x86)`, `ProgramData`, `Windows.old`, `Users`, dead boot menu entries |

Everything else on the drive is listed on screen and left alone.

## Safety checks

- It refuses the drive Windows is running from, and network or optical drives.
- It keeps any folder the running Windows uses.
- It removes links and junctions before deleting a folder, so files they point to on other drives are not touched. If it can't remove a link or read a folder, it skips that item.
- It keeps boot files if the drive is a boot partition, or if it can't tell.
- It backs up the boot menu before changing it, and changes nothing if the backup fails.

**Boot entries:** if you have more than one Windows, read this list closely. It includes entries that point to the target drive and entries whose drive Windows can't find, such as a disk that is unplugged. Answer anything but `Y` to keep them.

## Log and undo

Each run saves a log to a `WindowsCleanup_<date>_<time>` folder on your Desktop.

If boot entries were removed, the same folder has a `BCD_backup` file. To restore the boot menu, run this in a Command Prompt opened as administrator:

```bat
bcdedit /import "C:\path\to\WindowsCleanup_folder\BCD_backup"
```

Deleted files can't be restored this way.

## License

[MIT](LICENSE)

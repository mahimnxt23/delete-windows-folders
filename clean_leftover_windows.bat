<# : ===== batch launcher: PowerShell treats this whole block as a comment =====
@echo off
setlocal
title Leftover Windows cleanup
set "SELF=%~f0"
set "TARGET_DRIVE=%~1"
if not defined TARGET_DRIVE set "TARGET_DRIVE=D:"

rem ---- 1. Get administrator rights BEFORE doing anything else ----
fltmc >nul 2>&1
if not errorlevel 1 goto :run
if /i "%~2"=="ELEVATED" goto :noadmin

echo Asking for administrator rights...
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath $env:SELF -ArgumentList ($env:TARGET_DRIVE + ' ELEVATED') -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
if errorlevel 1 goto :refused
exit /b 0

:refused
echo.
echo Administrator rights were not granted. Nothing was changed.
echo.
pause
exit /b 1

:noadmin
echo.
echo Could not get administrator rights. Nothing was changed.
echo.
pause
exit /b 1

:run
rem ---- 2. Run the PowerShell part below (the same file) ----
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([ScriptBlock]::Create([System.IO.File]::ReadAllText($env:SELF)))"
echo.
pause
exit /b
#>

# =====================================================================
#  Leftover Windows cleanup
#
#  Removes every Windows system folder/file left on a DATA drive
#  (default D:) by an accidental or aborted Windows install, and the
#  dead boot-menu entries that point to it.
#
#  Usage : double-click (it asks for admin rights by itself)
#          other drive:  clean_leftover_windows.bat E:
#
#  Safety :
#   - refuses the drive Windows is running from
#   - never touches a folder the running Windows uses
#   - removes links/junctions FIRST, so nothing outside the target
#     folders (e.g. on C:) can be touched by the recursive steps
#   - asks before Windows.old and Users (they may hold personal files)
#   - asks before Program Files, Program Files (x86) and ProgramData
#     (they may hold programs or games that are still in use)
#   - leaves boot files alone if the drive is a boot/system partition
#   - backs up the boot menu before changing it
#   - writes a full log to a folder on the Desktop
# =====================================================================

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

$Admins  = '*S-1-5-32-544'      # Administrators group, works in every Windows language
$Stamp   = Get-Date -Format 'yyyyMMdd_HHmmss'
$Results = New-Object System.Collections.Generic.List[object]

# ---------------------------------------------------------------- log
$Desktop = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrEmpty($Desktop) -or -not (Test-Path -LiteralPath $Desktop)) { $Desktop = $env:SystemDrive + '\' }
$LogDir = Join-Path $Desktop "WindowsCleanup_$Stamp"
try { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null } catch { $LogDir = $env:TEMP }
$LogFile = Join-Path $LogDir 'cleanup.log'

$EmptyDir = Join-Path $env:TEMP "cleanup_empty_$Stamp"
try { New-Item -ItemType Directory -Path $EmptyDir -Force -ErrorAction Stop | Out-Null } catch { }

function Write-Log {
    param([string]$Message = '', [string]$Level = 'INFO')
    $color = switch ($Level) {
        'STEP'  { 'Cyan' }
        'OK'    { 'Green' }
        'WARN'  { 'Yellow' }
        'ERROR' { 'Red' }
        'ASK'   { 'Magenta' }
        default { 'Gray' }
    }
    $line = '[{0}] [{1,-5}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Write-Host $line -ForegroundColor $color
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch { }
}

function Add-Result([string]$Item, [string]$Status, [string]$Note = '') {
    $Results.Add([pscustomobject]@{ Item = $Item; Result = $Status; Note = $Note })
}

# ---------------------------------------------------------------- helpers
function Get-LongPath([string]$p)  { if ($p.StartsWith('\\?\')) { return $p }; return '\\?\' + $p }
function Get-ShortPath([string]$p) {
    if ($p.StartsWith('\\?\')) { $s = $p.Substring(4); if ($s.Length -lt 248) { return $s } }
    return $p
}

function Test-PathExists([string]$p) {
    try { [void][System.IO.File]::GetAttributes((Get-LongPath $p)); return $true }
    catch [System.IO.FileNotFoundException]      { return $false }
    catch [System.IO.DirectoryNotFoundException] { return $false }
    catch { return $true }   # e.g. access denied: it exists
}

function Get-ItemInfo([string]$p) {
    try { $a = [System.IO.File]::GetAttributes((Get-LongPath $p)) } catch { return $null }
    [pscustomobject]@{
        IsDir  = [bool]($a -band [System.IO.FileAttributes]::Directory)
        IsLink = [bool]($a -band [System.IO.FileAttributes]::ReparsePoint)
    }
}

function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments, [switch]$Progress, [string]$Label = 'items')
    $ErrorActionPreference = 'Continue'
    $out = New-Object System.Collections.Generic.List[string]
    $count = 0
    & $Exe @Arguments 2>&1 | ForEach-Object {
        $out.Add([string]$_)
        $count++
        if ($Progress -and ($count % 2000 -eq 0)) {
            Write-Host ('                   ... {0}: {1:N0} done' -f $Label, $count) -ForegroundColor DarkGray
        }
    }
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
}

# Take ownership + full control of ONE item (not recursive)
function Grant-Access([string]$p) {
    $s = Get-ShortPath $p
    $null = Invoke-Native 'takeown.exe' @('/F', $s, '/A')
    $null = Invoke-Native 'icacls.exe'  @($s, '/grant', "${Admins}:F", '/C', '/Q')
}

# Remove a link/junction itself. Its target is never touched.
function Remove-Link([string]$p, [bool]$IsDir) {
    $lp = Get-LongPath $p
    $s  = Get-ShortPath $lp
    for ($try = 1; $try -le 2; $try++) {
        try {
            if ($IsDir) { [System.IO.Directory]::Delete($lp, $false) } else { [System.IO.File]::Delete($lp) }
        } catch {
            if ($IsDir) { $null = Invoke-Native 'cmd.exe' @('/c', 'rmdir', $s) }
            else        { $null = Invoke-Native 'cmd.exe' @('/c', 'del', '/f', '/a', '/q', $s) }
        }
        if (-not (Test-PathExists $lp)) { return $true }
        # /L = change permissions of the link itself, not its target
        $null = Invoke-Native 'icacls.exe' @($s, '/L', '/grant', "${Admins}:F", '/C', '/Q')
    }
    return $false
}

# Step 1: walk the folder WITHOUT following links, remove every link found
function Remove-AllLinks([string]$Root) {
    $st = [pscustomobject]@{
        Removed    = 0
        DirList    = New-Object System.Collections.Generic.List[string]
        Failed     = New-Object System.Collections.Generic.List[string]
        Unlistable = New-Object System.Collections.Generic.List[string]
    }
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push((Get-LongPath $Root))
    while ($stack.Count -gt 0) {
        $d = $stack.Pop()
        $st.DirList.Add($d)
        if ($st.DirList.Count % 2000 -eq 0) {
            Write-Host ('                   ... scanned {0:N0} folders' -f $st.DirList.Count) -ForegroundColor DarkGray
        }
        $entries = $null
        try { $entries = [System.IO.Directory]::GetFileSystemEntries($d) }
        catch {
            Grant-Access $d
            try { $entries = [System.IO.Directory]::GetFileSystemEntries($d) }
            catch { $st.Unlistable.Add((Get-ShortPath $d)); continue }
        }
        foreach ($e in $entries) {
            try { $a = [System.IO.File]::GetAttributes($e) }
            catch { $st.Unlistable.Add((Get-ShortPath $e)); continue }
            $isDir = [bool]($a -band [System.IO.FileAttributes]::Directory)
            if ($a -band [System.IO.FileAttributes]::ReparsePoint) {
                if (Remove-Link $e $isDir) {
                    $st.Removed++
                    if ($st.Removed -le 100) { Write-Log ('      unlinked: {0}' -f (Get-ShortPath $e)) }
                    elseif ($st.Removed -eq 101) { Write-Log '      (more links being removed, not listing each one)' }
                } else {
                    $st.Failed.Add((Get-ShortPath $e))
                    Write-Log ('      could NOT unlink: {0}' -f (Get-ShortPath $e)) 'WARN'
                }
            } elseif ($isDir) {
                $stack.Push($e)
            }
        }
    }
    return $st
}

# Step 2: ownership + full control for the whole (now link-free) tree
function Grant-TreeAccess([string]$Path, $DirList) {
    Write-Log '  Step 2/3: taking ownership of every file (can take several minutes)...'
    $r = Invoke-Native 'takeown.exe' @('/F', $Path, '/R', '/A', '/D', 'Y') -Progress -Label 'ownership'
    if ($r.ExitCode -ne 0 -and $r.Output.Count -lt 5) {
        # "/D Y" is language dependent; fall back to folder-by-folder mode
        Write-Log ("  takeown /R did not run ({0}). Switching to folder-by-folder mode (slower)..." -f (($r.Output -join ' ').Trim())) 'WARN'
        $i = 0
        foreach ($d in $DirList) {
            $i++
            $s = Get-ShortPath $d
            $null = Invoke-Native 'takeown.exe' @('/F', $s, '/A')
            $null = Invoke-Native 'takeown.exe' @('/F', "$s\*", '/A')
            if ($i % 250 -eq 0) {
                Write-Host ('                   ... ownership: {0:N0} of {1:N0} folders' -f $i, $DirList.Count) -ForegroundColor DarkGray
            }
        }
    } else {
        Write-Log ('  Ownership pass finished ({0:N0} items reported).' -f $r.Output.Count)
    }

    Write-Log '  Giving Administrators full control (can take several minutes)...'
    $r = Invoke-Native 'icacls.exe' @($Path, '/grant', "${Admins}:F", '/T', '/C', '/Q')
    if ($r.Output.Count -gt 0) {
        Write-Log ('  icacls: {0}' -f $r.Output[$r.Output.Count - 1])
        $errs = @($r.Output | Select-Object -First ([Math]::Max(0, $r.Output.Count - 1)) | Select-Object -First 20)
        foreach ($e in $errs) { if ($e.Trim()) { Write-Log "      $e" 'WARN' } }
    }
}

# Step 3: delete, with retries and a long-path-safe fallback
function Remove-Tree([string]$Path) {
    Write-Log '  Step 3/3: deleting...'
    $null = Invoke-Native 'cmd.exe' @('/c', 'attrib', '-r', '-s', '-h', "$Path\*", '/s', '/d')
    for ($i = 1; $i -le 3; $i++) {
        $null = Invoke-Native 'cmd.exe' @('/c', 'rd', '/s', '/q', $Path)
        if (-not (Test-PathExists $Path)) { return $true }

        Write-Log "  Attempt $i left some items behind. Trying robocopy purge (handles very long paths)..." 'WARN'
        $r = Invoke-Native 'robocopy.exe' @($EmptyDir, $Path, '/MIR', '/B', '/R:1', '/W:1', '/XJ', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
        if ($r.ExitCode -ge 16) {
            $null = Invoke-Native 'robocopy.exe' @($EmptyDir, $Path, '/MIR', '/R:1', '/W:1', '/XJ', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
        }
        $null = Invoke-Native 'cmd.exe' @('/c', 'rd', '/s', '/q', $Path)
        if (-not (Test-PathExists $Path)) { return $true }
        Start-Sleep -Seconds 3
    }
    $left = @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 15)
    if ($left.Count -gt 0) {
        Write-Log '  Still present (first 15) - probably in use:' 'WARN'
        foreach ($l in $left) { Write-Log "      $($l.FullName)" 'WARN' }
    }
    return $false
}

function Remove-WindowsFolder([string]$Path) {
    Write-Log ''
    Write-Log "=== $Path ===" 'STEP'
    $info = Get-ItemInfo $Path
    if (-not $info) { Write-Log '  Already gone.' 'OK'; Add-Result $Path 'NOT FOUND'; return }

    if ($info.IsLink) {
        if (Remove-Link $Path $info.IsDir) {
            Write-Log '  This was a link/junction. The link was removed; whatever it pointed to was not touched.' 'OK'
            Add-Result $Path 'DELETED' 'link removed'
        } else {
            Write-Log '  Could not remove this link.' 'ERROR'
            Add-Result $Path 'FAILED' 'link could not be removed'
        }
        return
    }

    Write-Log '  Step 1/3: finding and removing links/junctions first (protects C: and other drives)...'
    Grant-Access $Path
    $scan = Remove-AllLinks $Path
    Write-Log ('  Scanned {0:N0} folders, removed {1:N0} links.' -f $scan.DirList.Count, $scan.Removed)

    if ($scan.Failed.Count -gt 0 -or $scan.Unlistable.Count -gt 0) {
        Write-Log '  For safety this folder is being SKIPPED: some links could not be removed or some folders could not be read,' 'ERROR'
        Write-Log '  and the next steps must never run on a folder that may still contain links.' 'ERROR'
        foreach ($x in ((@($scan.Failed) + @($scan.Unlistable)) | Select-Object -First 20)) { Write-Log "      $x" 'ERROR' }
        Add-Result $Path 'FAILED' 'unremovable links/unreadable folders - restart PC and run again'
        return
    }

    Grant-TreeAccess $Path $scan.DirList

    if (Remove-Tree $Path) {
        Write-Log "  $Path deleted." 'OK'
        Add-Result $Path 'DELETED'
    } else {
        Write-Log "  $Path could not be fully deleted." 'ERROR'
        Add-Result $Path 'FAILED' 'files in use - restart PC and run again'
    }
}

function Remove-RootFile([string]$Path) {
    Write-Log ''
    Write-Log "=== $Path ===" 'STEP'
    $info = Get-ItemInfo $Path
    if (-not $info) { Write-Log '  Already gone.' 'OK'; Add-Result $Path 'NOT FOUND'; return }

    if ($PageFilesInUse -contains $Path.ToLower()) {
        Write-Log '  The running Windows is using this file as virtual memory, so it cannot be deleted now.' 'WARN'
        Write-Log '  Fix: System Properties > Advanced > Performance Settings > Advanced > Virtual memory > Change:' 'WARN'
        Write-Log "  select $Drive, choose 'No paging file', Set, OK, restart, then run this script again." 'WARN'
        Add-Result $Path 'SKIPPED' 'in use as virtual memory (see log)'
        return
    }

    if ($info.IsLink) {
        if (Remove-Link $Path $info.IsDir) { Write-Log '  Link removed.' 'OK'; Add-Result $Path 'DELETED' 'link removed' }
        else { Write-Log '  Could not remove link.' 'ERROR'; Add-Result $Path 'FAILED' }
        return
    }

    Grant-Access $Path
    $null = Invoke-Native 'cmd.exe' @('/c', 'attrib', '-r', '-s', '-h', $Path)
    for ($i = 1; $i -le 3; $i++) {
        try { [System.IO.File]::Delete((Get-LongPath $Path)) } catch { $null = Invoke-Native 'cmd.exe' @('/c', 'del', '/f', '/a', '/q', $Path) }
        if (-not (Test-PathExists $Path)) { Write-Log "  $Path deleted." 'OK'; Add-Result $Path 'DELETED'; return }
        Start-Sleep -Seconds 2
    }
    Write-Log "  $Path could not be deleted (probably in use)." 'ERROR'
    Add-Result $Path 'FAILED' 'in use - restart PC and run again'
}

function Get-DeadBootEntries {
    $list = New-Object System.Collections.Generic.List[object]
    $cur = Invoke-Native 'bcdedit.exe' @('/enum', '{current}', '/v')
    if ($cur.ExitCode -ne 0) { Write-Log '  Could not read the boot menu (bcdedit failed). Skipping this part.' 'WARN'; return ,$list }
    $curId = [regex]::Match(($cur.Output -join "`n"), '\{[0-9a-fA-F\-]{36}\}').Value
    if (-not $curId) { Write-Log '  Could not identify the current boot entry. Skipping this part for safety.' 'WARN'; return ,$list }

    $all = Invoke-Native 'bcdedit.exe' @('/enum', 'osloader', '/v')
    if ($all.ExitCode -ne 0) { Write-Log '  Could not list boot entries. Skipping this part.' 'WARN'; return ,$list }
    $text = $all.Output -join "`n"
    foreach ($block in ($text -split "`n\s*`n")) {
        $id = [regex]::Match($block, '(?m)^identifier\s+(\{[0-9a-fA-F\-]{36}\})').Groups[1].Value
        if (-not $id -or $id -eq $curId) { continue }
        $dev  = [regex]::Match($block, '(?m)^device\s+(.+?)\s*$').Groups[1].Value
        $desc = [regex]::Match($block, '(?m)^description\s+(.+?)\s*$').Groups[1].Value
        if ($dev -match ('partition=' + [regex]::Escape($Drive) + '(\s|$)') -or $dev -eq 'unknown') {
            $list.Add([pscustomobject]@{ Id = $id; Device = $dev; Description = $desc })
        }
    }
    return ,$list
}

function Remove-DeadBootEntries($Entries) {
    Write-Log ''
    Write-Log '=== Boot menu ===' 'STEP'
    $backup = Join-Path $LogDir 'BCD_backup'
    $r = Invoke-Native 'bcdedit.exe' @('/export', $backup)
    if ($r.ExitCode -ne 0) {
        Write-Log "  Could not back up the boot menu ($($r.Output -join ' ')). Leaving it unchanged." 'ERROR'
        Add-Result 'Boot menu' 'SKIPPED' 'backup failed, nothing changed'
        return
    }
    Write-Log "  Boot menu backed up to: $backup"
    Write-Log "  (to undo: bcdedit /import `"$backup`")"
    foreach ($e in $Entries) {
        $r = Invoke-Native 'bcdedit.exe' @('/delete', $e.Id)
        if ($r.ExitCode -eq 0) {
            Write-Log "  Removed boot entry '$($e.Description)' ($($e.Device))" 'OK'
            Add-Result "Boot entry '$($e.Description)'" 'DELETED' $e.Device
        } else {
            Write-Log "  Could not remove boot entry '$($e.Description)': $($r.Output -join ' ')" 'ERROR'
            Add-Result "Boot entry '$($e.Description)'" 'FAILED'
        }
    }
}

# =====================================================================
#  MAIN
# =====================================================================
try {
    Write-Log '============================================================' 'STEP'
    Write-Log ' Leftover Windows cleanup' 'STEP'
    Write-Log '============================================================' 'STEP'
    Write-Log "Log folder : $LogDir"
    Write-Log ("Computer   : {0}, PowerShell {1}" -f $env:COMPUTERNAME, $PSVersionTable.PSVersion)

    # ---- admin check (the launcher already elevated; double-check) ----
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { Write-Log 'Not running as administrator. Nothing was changed.' 'ERROR'; return }
    Write-Log 'Running as administrator.' 'OK'

    # ---- which drive ----
    $letter = ("$env:TARGET_DRIVE").Trim() -replace '[:\\\s]', ''
    if ($letter -notmatch '^[A-Za-z]$') { Write-Log "'$env:TARGET_DRIVE' is not a valid drive letter. Nothing was changed." 'ERROR'; return }
    $Drive = $letter.ToUpper() + ':'
    $Root  = $Drive + '\'

    if ($Drive -eq $env:SystemDrive.ToUpper()) {
        Write-Log "$Drive is the drive Windows is running from. Refusing. Nothing was changed." 'ERROR'; return
    }
    $di = New-Object System.IO.DriveInfo $letter
    if (-not $di.IsReady) { Write-Log "Drive $Drive was not found or is not ready. Nothing was changed." 'ERROR'; return }
    if (@('Fixed', 'Removable') -notcontains [string]$di.DriveType) {
        Write-Log "$Drive is a $($di.DriveType) drive. Refusing. Nothing was changed." 'ERROR'; return
    }
    $freeBefore = $di.AvailableFreeSpace
    Write-Log ("Target     : {0}  label '{1}'  {2}  size {3:N1} GB  free {4:N1} GB" -f $Drive, $di.VolumeLabel, $di.DriveFormat, ($di.TotalSize / 1GB), ($freeBefore / 1GB))

    if (Test-Path -LiteralPath ($Root + 'Windows\System32\config')) { Write-Log "A Windows installation was found on $Drive." 'WARN' }

    # ---- is this drive a boot/system partition? ----
    $bootCritical = $true
    try {
        $part = Get-Partition -DriveLetter $letter -ErrorAction Stop
        $bootCritical = [bool]($part.IsSystem -or $part.IsBoot -or $part.IsActive)
        Write-Log ("Partition  : disk {0}, partition {1}, system={2}, boot={3}, active={4}" -f $part.DiskNumber, $part.PartitionNumber, $part.IsSystem, $part.IsBoot, $part.IsActive)
    } catch {
        Write-Log 'Could not read partition details. Boot files on this drive (if any) will be left alone to be safe.' 'WARN'
    }

    # ---- folders the RUNNING Windows uses must never be touched ----
    $profilesDir = $null
    try { $profilesDir = [Environment]::ExpandEnvironmentVariables((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction Stop).ProfilesDirectory) } catch { }
    $Protected = @($env:windir, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData,
                   $profilesDir, $env:USERPROFILE, $env:PUBLIC, $env:TEMP) |
                 Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToUpper() }
    function Test-Protected([string]$p) {
        $u = $p.TrimEnd('\').ToUpper()
        foreach ($c in $Protected) { if ($c -eq $u -or $c.StartsWith($u + '\')) { return $c } }
        return $null
    }

    $PageFilesInUse = @()
    try { $PageFilesInUse = @(Get-CimInstance Win32_PageFileUsage -ErrorAction Stop | ForEach-Object { $_.Name.ToLower() }) } catch { }

    # ---- what counts as Windows leftovers ----
    $AutoItems = @(
        'Windows', 'PerfLogs', 'Recovery',
        'Documents and Settings', 'Config.Msi', 'ESD', 'Windows10Upgrade', 'OneDriveTemp', 'inetpub',
        '$WINDOWS.~BT', '$Windows.~WS', '$WINDOWS.~LS', '$Windows.~Q', '$WinREAgent', '$SysReset',
        '$GetCurrent', '$Recycle.Bin',
        'pagefile.sys', 'swapfile.sys', 'hiberfil.sys', 'DumpStack.log', 'DumpStack.log.tmp',
        '$WINRE_BACKUP_PARTITION.MARKER'
    )
    $BootItems = @('Boot', 'EFI', 'bootmgr', 'BOOTNXT', 'BOOTSECT.BAK')
    $ProgramItems = @('Program Files', 'Program Files (x86)', 'ProgramData')
    $AskItems  = $ProgramItems + @('Windows.old', 'Users')

    $Plan = New-Object System.Collections.Generic.List[string]
    $Handled = New-Object System.Collections.Generic.List[string]

    Write-Log ''
    Write-Log "Scanning $Drive for Windows leftovers..." 'STEP'
    foreach ($n in $AutoItems + $BootItems + $AskItems) {
        $p = $Root + $n
        if (-not (Test-PathExists $p)) { continue }
        $Handled.Add($p)
        $c = Test-Protected $p
        if ($c) {
            Write-Log "  KEEPING $p - the running Windows uses $c" 'WARN'
            Add-Result $p 'KEPT' "used by running Windows ($c)"
            continue
        }
        if ($BootItems -contains $n -and $bootCritical) {
            Write-Log "  KEEPING $p - this drive holds boot files, deleting them could stop the PC from starting" 'WARN'
            Add-Result $p 'KEPT' 'boot partition'
            continue
        }
        if ($AskItems -contains $n) { continue }   # asked about below
        $Plan.Add($p)
    }

    if ($Plan.Count -gt 0) {
        Write-Log 'These Windows leftovers will be deleted:' 'STEP'
        foreach ($p in $Plan) { Write-Log "    $p" }
    } else {
        Write-Log 'Found nothing that can be deleted without asking about it first.' 'OK'
    }

    # ---- ask about folders that may contain personal files or programs ----
    foreach ($n in $AskItems) {
        $p = $Root + $n
        if (-not (Test-PathExists $p) -or (Test-Protected $p)) { continue }
        Write-Log ''
        $what = if ($ProgramItems -contains $n) { 'programs or games you still use' } else { 'personal files' }
        Write-Log "$p exists. It MAY contain $what. Its contents:" 'ASK'
        $kids = @(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue)
        foreach ($k in ($kids | Select-Object -First 30)) { Write-Log ('    {0}{1}' -f $k.Name, $(if ($k.PSIsContainer) { '\' } else { '' })) }
        if ($kids.Count -gt 30) { Write-Log "    ...and $($kids.Count - 30) more" }
        if ($n -eq 'Windows.old' -and (Test-Path -LiteralPath "$p\Users")) {
            Write-Log '  User folders inside Windows.old\Users:' 'ASK'
            Get-ChildItem -LiteralPath "$p\Users" -Force -Directory -ErrorAction SilentlyContinue | ForEach-Object { Write-Log "    $($_.Name)" }
        }
        if ($ProgramItems -contains $n) {
            Write-Log '  Answer Y only if you no longer use anything in this folder.' 'ASK'
        } else {
            Write-Log '  Open this folder in File Explorer and copy out anything you need BEFORE answering Y.' 'ASK'
        }
        $ans = Read-Host "  Delete $p ? (Y = delete, anything else = keep)"
        if ($ans -match '^\s*(y|yes)\s*$') {
            Write-Log "  You chose: DELETE $p"
            $Plan.Add($p)
        } else {
            Write-Log "  You chose: KEEP $p"
            Add-Result $p 'KEPT' 'you chose to keep it'
        }
    }

    # ---- everything else on the drive is left alone ----
    $others = @(Get-ChildItem -LiteralPath $Root -Force -ErrorAction SilentlyContinue | Where-Object { $Handled -notcontains $_.FullName })
    Write-Log ''
    Write-Log "Everything else on $Drive will NOT be touched:" 'STEP'
    foreach ($o in $others) { Write-Log ('    {0}{1}' -f $o.Name, $(if ($o.PSIsContainer) { '\' } else { '' })) }
    Write-Log '    (System Volume Information is managed by Windows on every drive and is always left alone)'

    # ---- dead boot menu entries ----
    Write-Log ''
    Write-Log 'Checking the boot menu for dead entries...' 'STEP'
    $DeadBoot = Get-DeadBootEntries
    $removeBoot = $false
    if ($DeadBoot.Count -gt 0) {
        Write-Log 'These boot menu entries point to a missing Windows or to this drive:' 'ASK'
        foreach ($e in $DeadBoot) { Write-Log "    '$($e.Description)'   device: $($e.Device)   id: $($e.Id)" }
        $ans = Read-Host '  Remove these entries from the boot menu? (Y = remove, anything else = keep)'
        $removeBoot = $ans -match '^\s*(y|yes)\s*$'
        Write-Log ("  You chose: {0}" -f $(if ($removeBoot) { 'REMOVE them' } else { 'KEEP them' }))
    } else {
        Write-Log '  No dead entries found (or none that can be identified safely).' 'OK'
    }

    if ($Plan.Count -eq 0 -and -not $removeBoot) {
        Write-Log ''
        Write-Log 'Nothing to do. Nothing was changed.' 'OK'
        return
    }

    # ---- running programs from this drive ----
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.ToUpper().StartsWith($Root.ToUpper()) })
    if ($procs.Count -gt 0) {
        Write-Log ''
        Write-Log "Programs are running from $Drive. Close them first, or their files may not delete:" 'WARN'
        foreach ($pr in $procs) { Write-Log "    $($pr.ProcessName)  ($($pr.Path))" 'WARN' }
    }

    # ---- final confirmation ----
    Write-Log ''
    Write-Log '------------------------------------------------------------' 'ASK'
    Write-Log (' Ready: {0} item(s) on {1} will be PERMANENTLY deleted{2}.' -f $Plan.Count, $Drive, $(if ($removeBoot) { ' and dead boot entries removed' } else { '' })) 'ASK'
    Write-Log ' After this point the script runs on its own until it finishes.' 'ASK'
    Write-Log '------------------------------------------------------------' 'ASK'
    $ans = Read-Host '  Type YES to start'
    if ($ans.Trim() -ne 'YES') { Write-Log 'Cancelled. Nothing was changed.' 'WARN'; return }
    Write-Log 'Confirmed. Starting...'
    $started = Get-Date

    # ---- do the work ----
    foreach ($p in $Plan) {
        try {
            $info = Get-ItemInfo $p
            if ($info -and $info.IsDir -and -not $info.IsLink) { Remove-WindowsFolder $p } else { Remove-RootFile $p }
        } catch {
            Write-Log "  Unexpected error on ${p}: $($_.Exception.Message)" 'ERROR'
            Add-Result $p 'FAILED' $_.Exception.Message
        }
    }
    if ($removeBoot) {
        try { Remove-DeadBootEntries $DeadBoot } catch { Write-Log "  Unexpected error on boot menu: $($_.Exception.Message)" 'ERROR' }
    }

    # ---- summary ----
    $di2 = New-Object System.IO.DriveInfo $letter
    Write-Log ''
    Write-Log '============================================================' 'STEP'
    Write-Log ' SUMMARY' 'STEP'
    Write-Log '============================================================' 'STEP'
    ($Results | Format-Table -AutoSize -Wrap | Out-String -Width 220).Split("`n") |
        ForEach-Object { if ($_.Trim()) { Write-Log $_.TrimEnd() } }
    Write-Log ('Space freed on {0}: {1:N2} GB   (time taken: {2:mm\:ss})' -f $Drive, (($di2.AvailableFreeSpace - $freeBefore) / 1GB), ((Get-Date) - $started))

    $failed = @($Results | Where-Object { $_.Result -eq 'FAILED' }).Count
    if ($failed -gt 0) {
        Write-Log "$failed item(s) could not be removed. Restart the PC and run this script again - it is safe to re-run." 'WARN'
        Write-Log 'If it still fails, check the log above for the exact files and reason.' 'WARN'
    } else {
        Write-Log 'All done. Everything selected was removed.' 'OK'
    }
}
catch {
    Write-Log "UNEXPECTED ERROR: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" 'ERROR'
    Write-Log 'Stopped. Anything already listed as DELETED is gone; everything else is unchanged. It is safe to re-run.' 'ERROR'
}
finally {
    try { Remove-Item -LiteralPath $EmptyDir -Force -Recurse -ErrorAction SilentlyContinue } catch { }
    Write-Log ''
    Write-Log "Full log saved to: $LogFile"
}

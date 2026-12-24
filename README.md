# WindowsHelperPro

A free Windows cleanup and tune-up tool: junk cleaning, registry cleanup, startup control, uninstaller,
software and driver updates, disk analysis, duplicate finding, app sleeping, cookie control, drive wiping,
restore points, scheduled cleaning and a background monitor. Version 1.1.2.

It is written in PowerShell with a WPF window, so it runs on Windows 10 and 11 with nothing extra installed.

## Install and run

- **Install:** run `WindowsHelperPro-Setup.exe`. It installs for your Windows account only (no administrator
  prompt), into `%LOCALAPPDATA%\Programs\WindowsHelperPro`, and adds Start menu and desktop shortcuts.
- **Run without installing:** double-click `WindowsHelperPro.exe` (or `WindowsHelperPro.cmd`) in this folder.
  `WindowsHelperPro.ps1`, `Engine.psm1` and `Extras.psm1` must sit next to it.
- **Uninstall:** Settings > Apps > WindowsHelperPro. Registry backups and logs in your profile are kept.

The Setup exe is not code-signed, so Windows SmartScreen shows an "unknown publisher" warning the first
time it runs on another PC.

### Administrator rights

The app starts with standard rights. Use **Restart as administrator** (bottom-left) for system-wide items:
Windows temp and update caches, all-users registry and startup entries, firewall-rule cleanup, driver install
and backup, restore points, cleaning other user accounts, and whole-drive erase.

## The tools

| Page | What it does |
|---|---|
| Health Check | Summary of space, memory, uptime, junk, startup load and registry leftovers. **Fix safe issues** cleans the default junk items and removes registry leftovers (backed up first). |
| Cleaner | Temp files and caches from Windows, browsers (Chrome, Edge, Brave, Vivaldi, Chromium, Opera, Firefox) and installed apps. Privacy items, developer caches and the Recycle Bin are never ticked for you. |
| Registry | Finds 10 kinds of entries that point at programs or files that no longer exist. Each fix is exported to a `.reg` backup first. |
| Startup | Four views: startup programs, scheduled tasks, browser extensions, right-click menu entries. Items are switched off, not deleted. |
| Uninstaller | Desktop programs and Store apps. **Find leftovers** looks for folders and registry keys a desktop uninstaller left behind. Ones that other versions may share are listed but not ticked. |
| Software Updater | Finds and installs program updates through winget. |
| Driver Updater | Lists third-party drivers, backs them up, and installs newer signed versions from Windows Update. |
| Disk Analyzer | Largest subfolders, a breakdown by file type, and the biggest files in any folder. |
| Duplicate Finder | Duplicates by content, by name and size, or by name. Removed copies go to the Recycle Bin; one copy per group is always kept. |
| Performance | Puts apps to sleep (frozen in place, not closed) and third-party services to sleep (stopped, start on demand). |
| Cookies | Tick the sites to stay signed in to, save the keep list, then delete every other cookie. |
| Drive Wiper | Overwrites free space, or erases an entire non-Windows drive. |
| Restore Points | List, create and delete system restore points. |
| Scheduled Cleaning | Cleans the default items daily, weekly or at sign-in using a Windows scheduled task. |
| Monitor & Options | Settings, and start/stop for the background monitor. |

## Background monitor

The monitor is a small tray icon that keeps working after you close the main window. It is **off** until you
start it from **Monitor & Options** (tick "Start the background monitor when I sign in" to have it start with
Windows).

What it does:

- **Watches junk.** One minute after starting, and every 15 minutes after that, it measures the default
  Cleaner items. When the total passes your threshold (500 MB, 1 GB, 2 GB or 5 GB; default 1 GB) it either
  shows a notification (at most once every 6 hours) or, with "Clean automatically" ticked, cleans and tells
  you how much was freed.
- **Cleans a browser when it closes.** With that option ticked, it clears the cache of Chrome, Edge, Brave,
  Firefox, Vivaldi or Opera once the browser's last process exits. A second option also deletes that
  browser's cookies, except the sites on your keep list.
- **Wakes sleeping apps.** Every 3 seconds it checks which window you switched to; if that app was put to
  sleep on the Performance page, it is woken.
- **Tray menu:** Open WindowsHelperPro, Clean now, Wake sleeping apps, Exit monitor. Double-click opens the app.

When the monitor exits it wakes every sleeping app. If the monitor is not running, closing the main window
wakes them instead, so nothing is left frozen.

Note: some browsers (Edge in particular) keep background processes alive after the window closes. The
"browser closed" clean only runs once all of that browser's processes are gone.

## Options

| Option | Effect |
|---|---|
| Start the background monitor when I sign in | Adds a sign-in entry for the monitor. |
| Clean automatically when junk passes the threshold | Monitor cleans instead of only notifying. |
| Clean a browser's cache when it closes | Needs the monitor running. |
| Also delete that browser's cookies when it closes | Keep-list sites stay signed in. |
| Overwrite files before deleting them | Slower. On SSDs, overwriting cannot guarantee the data is gone. |
| Clean every user account on this PC | Needs administrator. Other accounts' Recycle Bins are not emptied. |

## Safety design

- Every scan is read-only. Nothing is changed until you press an action button, and anything that deletes,
  uninstalls, installs or puts something to sleep asks you to confirm first. Reversible switches (startup
  items, options, the cleaning schedule, waking apps) and creating a restore point or driver backup act at once.
- Automatic cleaning, by schedule or by the monitor, only runs if you turn it on.
- Temp folders: only files both created and last changed more than 24 hours ago are removed. Files in use are
  skipped.
- Folder links (junctions, symlinks) and cloud placeholders found inside a folder are never followed.
- Registry fixes and leftover registry keys are exported to `.reg` files before removal. Double-click a
  backup to restore it.
- Duplicate files and leftover folders go to the Recycle Bin.
- Startup items, extensions and right-click entries are disabled reversibly, never deleted.
- Entries under the Windows folder and Store app folders are never reported as registry problems.
- Whole-drive erase refuses the Windows drive, asks twice, and then needs the drive label typed in.

## Where data is kept

`%LOCALAPPDATA%\WindowsHelperPro` (open it with **Cleaner > Open data folder**):

| File / folder | Contents |
|---|---|
| `settings.json` | Options, junk threshold, cookie keep list, `UpdateUrl`. |
| `clean.log` | One line per automatic or scheduled clean. |
| `RegBackups\` | `.reg` backups, one dated folder per fix. |
| `DriverBackups\` | Exported driver packages. |
| `winapp2.ini` | Optional. Put a community winapp2.ini here for hundreds more app cleaning rules. |

winapp2.ini rules appear in Cleaner under the category `winapp2` and are never ticked by default. Only
`FileKey` rules are used; rules with `ExcludeKey` are skipped, and rules that target a drive root or a
personal or system folder are ignored.

## Known limits

- **Driver updates** come from Windows Update only, not a vendor driver catalogue.
- **Software updates** cover what winget knows about.
- **App self-update** needs a version file you host. Put its https address in `UpdateUrl` in
  `settings.json`; the file is JSON like `{ "version": "1.2.0", "url": "https://..." }`.
- **Browser extensions:** Chrome, Edge and Brave extensions are disabled through the browser's policy
  blocklist, so the browser shows "managed by your organization" while any are blocked. Firefox extensions
  are listed only.
- **Cookies** can only be read or cleaned while the browser is fully closed.
- **Right-click menu changes** take effect after Explorer restarts or you sign in again.
- **OneDrive** placeholders and linked folders are skipped by Disk Analyzer and Duplicate Finder.

## License and warranty

WindowsHelperPro is released under the MIT License; the full text is in `LICENSE.txt`. `NOTICE.txt` holds the
warning below and the trademark note. The installer shows both and asks you to accept them. A silent install (`/S`) counts as accepting them.

The software is provided "as is", without warranty of any kind. It deletes files, edits the registry and can
erase drives, so review what is ticked before confirming and keep backups. You use it at your own risk.

WindowsHelperPro is an independent project and is not affiliated with, endorsed by, or sponsored by
Microsoft. "Windows" is a trademark of the Microsoft group of companies.

## Command-line switches

| Command | Effect |
|---|---|
| `WindowsHelperPro.exe -Monitor` | Start the background monitor only. |
| `WindowsHelperPro.exe -AutoClean` | Clean the default items once, with no window. |
| `WindowsHelperPro-Setup.exe /S` | Silent install (accepts the license). Add `/dir=<folder>` and `/nodesktop` as needed. |
| `Uninstall.exe /uninstall /S` | Silent uninstall. |

## Files in this folder

| File | Purpose |
|---|---|
| `WindowsHelperPro-Setup.exe` | Single-file installer (contains everything below). |
| `WindowsHelperPro.exe` | Launcher: starts the app with no console window. |
| `WindowsHelperPro.ps1` | The window and its buttons. |
| `Engine.psm1` | Core scanning and cleaning logic. |
| `Extras.psm1` | Startup views, Store apps, leftovers, cookies, restore points, options, monitor. |
| `WindowsHelperPro.ico` | The app icon, used by the window, taskbar button and tray monitor. |
| `WindowsHelperPro.cmd` | Alternative launcher. |
| `LICENSE.txt` | The MIT License. |
| `NOTICE.txt` | The warning about what the tool changes, and the trademark note. |
| `installer\` | Sources for the launcher and installer, plus `build.ps1`. |

## Rebuilding the installer

After changing any app file, rebuild both executables with the C# compiler that ships with Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File installer\build.ps1
```

When you change the version, update it in two places: `$AppVersion` in `WindowsHelperPro.ps1` and
`Version` in `installer\Setup.cs`.

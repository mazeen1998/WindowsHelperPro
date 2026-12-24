# WindowsHelperPro handoff

Written 2026-12-24. This is for whoever picks the project up next. `README.md` is the user guide (every
page, option and switch); this file covers how the project is put together, what state it is in, and what
has and has not been checked.

## Where things stand

- **Version 1.1.1**, feature-complete for what was asked. No work is in progress.
- **Source:** this folder. It is its own git repository, branch `main`, clean and level with the remote.
- **Published:** https://github.com/mazeen1998/WindowsHelperPro (public, MIT). The last commit that
  changed the app is `02a93c6`. The built `WindowsHelperPro.exe` and `WindowsHelperPro-Setup.exe` are committed alongside the
  source, so the repo itself is the download. There is no GitHub release and no `.gitignore`.
- **Installed on this PC:** the same 1.1.1 build, at `%LOCALAPPDATA%\Programs\WindowsHelperPro`, updated on
  2026-12-24. All seven installed files match this folder byte for byte.

## What the app is

A free Windows cleanup and tune-up tool with fifteen pages: Health Check, Cleaner, Registry, Startup,
Uninstaller, Software Updater, Driver Updater, Disk Analyzer, Duplicate Finder, Performance, Cookies, Drive
Wiper, Restore Points, Scheduled Cleaning, and Monitor & Options. A tray monitor can keep running after the
window closes. It is an original app, not a copy of any existing cleaner.

## How it is built

Everything uses what ships with Windows 10 and 11. Nothing is downloaded or installed to build or run it.

| Part | Language | Notes |
|---|---|---|
| Window and pages | Windows PowerShell 5.1 + WPF | XAML is held in strings inside the script. |
| Fast file and native work | C# 5, compiled at start-up by `Add-Type` | Namespace `Whp`, inside `Engine.psm1`. |
| Launcher and installer | C# WinForms | Compiled by the .NET Framework 4 `csc.exe` in the Windows folder. |

### Files

| File | Lines | Role |
|---|---|---|
| `WindowsHelperPro.ps1` | 718 | The window. Reads its switches, loads both modules, builds the pages, runs actions. |
| `Engine.psm1` | 1420 | Core logic: junk, registry, startup, apps, updates, drivers, disk, duplicates, sleep, schedule, health. Also the embedded C#. |
| `Extras.psm1` | 542 | Scheduled tasks, browser extensions, right-click menu, Store apps, leftovers, cookies, restore points, options, the monitor. |
| `installer\Launcher.cs` | 41 | `WindowsHelperPro.exe`. Starts PowerShell on the script with no console window. Passes through only `-Monitor` and `-AutoClean`. |
| `installer\Setup.cs` | 310 | `WindowsHelperPro-Setup.exe`, which is also copied in as `Uninstall.exe`. |
| `installer\build.ps1` | 93 | Draws the icon, then compiles the launcher and the installer. |
| `LICENSE.txt`, `NOTICE.txt` | | Plain MIT text, and the warning plus trademark note. |

### How the window works (`WindowsHelperPro.ps1`)

- `$Specs` (line 37) is an ordered table with one entry per page: its columns, input boxes and buttons.
  `New-PageXaml` turns an entry into a page. A new page starts as a new `$Specs` entry.
- Grids are bound to `DataTable`s (`ConvertTo-Table`, `Set-PageData`); `Get-Ticked` returns the ticked rows.
- Slow work runs off the UI thread in a runspace that has both modules imported (`Start-Work`,
  `Start-Fill`). Progress text comes back through the synchronized hashtable `$Sync`.
- `Invoke-Action` is the single switch that handles every button, keyed by names like `sel.all`.
- All engine functions are named `Verb-Whp...`.

### Embedded C# (`Engine.psm1`)

- `Whp.Fs` (line 31): `Walk`, `Measure`, `Sweep`, `Purge`, `DeleteFile`, `Usage` (Disk Analyzer),
  `Duplicates`, and `RecycleInfo` / `RecycleEmpty`. It never follows junctions or symlinks and skips cloud
  placeholders.
- `Whp.Native` (line 376): `Freeze` (suspend and resume a process), `ForegroundPid`, and `SetAppId`, which
  gives the window its own taskbar identity so it does not show the PowerShell icon.
- `Whp.Sql` (line 419): `Run`, a small SQLite caller used for the browsers' cookie files.

### Installer (`installer\Setup.cs`)

- The app files are embedded resources. The `Payload` array lists what gets written out: the launcher, the
  script, both modules, the icon, `LICENSE.txt` and `NOTICE.txt`.
- Per-user install to `%LOCALAPPDATA%\Programs\WindowsHelperPro`, no administrator prompt. Adds Start menu
  and desktop shortcuts and an uninstall entry under `HKCU`.
- The setup window shows `NOTICE.txt` followed by `LICENSE.txt` and keeps Install disabled until the accept
  box is ticked.
- Switches: `/S` (silent, counts as accepting), `/dir=<folder>`, `/nodesktop`, `/uninstall`, and
  `/snapshot=<png>` (testing: draws the setup window to a picture and exits).
- Uninstall signals the monitor to stop and removes its sign-in entry. Data in
  `%LOCALAPPDATA%\WindowsHelperPro` is kept.

### Background monitor (`Start-WhpMonitor` in `Extras.psm1`)

- Started by `WindowsHelperPro.exe -Monitor`. Only one runs at a time (mutex
  `Local\WindowsHelperProMonitor`); it stops when the event `Local\WindowsHelperProMonitorStop` is set.
- Start-with-Windows is the value `WindowsHelperPro Monitor` under `HKCU\...\CurrentVersion\Run`.
- Timings: junk check one minute after start, then every 15 minutes; a notification at most every 6 hours;
  the wake-sleeping-apps check every 3 seconds.

## Rules that are easy to break

1. **Keep `.ps1` and `.psm1` files pure ASCII.** Windows PowerShell 5.1 reads a file without a byte-order
   mark in the system code page, so one curly quote or long dash can break parsing on another PC. All three
   files currently have zero non-ASCII bytes.
2. **The embedded C# must stay C# 5.** `Add-Type` on 5.1 uses the old compiler: no `?.`, no `$"..."`
   strings, no expression-bodied members, no `out var`.
3. **The version lives in two places:** `$AppVersion` in `WindowsHelperPro.ps1` and `Version` in
   `installer\Setup.cs`.
4. **A new shipped file needs three edits:** the `Payload` array in `Setup.cs`, a `/resource:` line in
   `build.ps1`, and the file table in `README.md`.
5. **Rebuild after any change to an app file.** The installer embeds copies, so an edit to a `.ps1` or
   `.psm1` does not reach the installer until `build.ps1` runs. Commit the rebuilt exes with the source.
6. **`LICENSE.txt` must stay the unmodified MIT text.** GitHub stopped recognising the license when the
   warning sat above it. Extra wording goes in `NOTICE.txt`.
7. **`ConvertFrom-Json` hands back a JSON array as a single object** in 5.1. Unroll it with
   `ForEach-Object` before wrapping in `@()`; see `Read-WhpJsonList`.
8. **`Test-WhpFreezable` guards app sleeping.** It refuses a block list of system processes, anything under
   the Windows folder, and any process whose path cannot be read. Do not loosen it without retesting.
9. **Scans stay read-only.** Every change needs a button press and a confirmation. `README.md` lists the
   rest of the safety design (24-hour rule for temp files, `.reg` backups, Recycle Bin for duplicates).

## Build and run

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File installer\build.ps1
```

This regenerates `installer\app.ico`, copies it to `WindowsHelperPro.ico`, and rebuilds both exes. Current
sizes are 26,624 bytes for the launcher and 245,248 bytes for the installer.

To try a change without installing, run `WindowsHelperPro.exe` from this folder.

## How it was tested

There is no test suite in the repository. Checks were run with throwaway scripts that were not kept in the
project. The approach, for anyone repeating it:

- **Render a page without clicking:** run `WindowsHelperPro.ps1 -Snapshot <png> -Page <name>`. It opens the
  named page, saves a picture and exits. The installer has `/snapshot=<png>` for the same purpose.
- **Engine functions:** import both modules into a script and call them against a sandbox folder of made-up
  files, never against real user data.
- **Installer:** `/S /dir=<temp folder> /nodesktop`, check the files and the uninstall entry, then
  `Uninstall.exe /uninstall /S` and check that everything is gone.

### Checked and passed

- Secure delete, the pattern sweep, and winapp2.ini parsing, including refusing rules that target a drive
  root or a personal or system folder.
- Cookie cleaning with a keep list, on a made-up cookie database.
- Sleep and wake on test processes; `explorer.exe` was correctly refused.
- Leftover detection for a fake uninstalled app.
- Monitor start and stop through the launcher.
- Read-only scans on the real PC (the registry scan reported 102 issues; none were fixed).
- Pictures of the Health, Disk, Options, Apps, Performance and Registry pages, and of the setup window.
- The window, taskbar button and tray icon show the app icon.
- Silent install, launch and silent uninstall in a temp folder (run on 1.1.0). The 1.1.1 installer was run
  silently on this PC and its files verified; its uninstall was not rerun.

### Not tested

- **Any action that changes the real PC:** cleaning real junk, fixing real registry entries, disabling real
  startup items, uninstalling a real program, wiping free space or a drive.
- **Everything that needs administrator rights:** system-wide cleaning, driver install and backup, restore
  points, cleaning other user accounts, whole-drive erase.
- Software Updater and Driver Updater installs (only the lookups were run).
- The tray menu items, the clean-when-a-browser-closes option, and waking an app by switching to its window.
- Scheduled Cleaning creating and running its Windows task.
- A second PC, and Windows 10. Everything ran on one Windows 11 machine.

## Open points

1. **The installer is not code-signed.** SmartScreen shows "unknown publisher" on other PCs. Fixing that
   needs a paid code-signing certificate.
2. **App self-update is wired but has nowhere to point.** `Test-WhpAppUpdate` reads `UpdateUrl` from
   `settings.json` and expects JSON like `{ "version": "1.2.0", "url": "https://..." }`. No such file is
   hosted, so the check does nothing.
3. **No GitHub release.** The installer is only reachable as a file in the repo. A release would give a
   stable download link and keep old versions.
4. **Built exes are in git history.** Each rebuild adds about 270 KB. Moving them to releases and adding a
   `.gitignore` would stop that.
5. **No automated tests.** The untested list above is the place to start, on a virtual machine and not on a
   PC that matters.
6. **Known limits by design** are in `README.md`: drivers come from Windows Update only, software updates
   cover what winget knows, Firefox extensions are listed but not disabled, cookies need the browser closed.

## Publishing

- Commits are authored as `mazeen1998` with GitHub's no-reply address, set in this repository's own git
  config. There is no global git identity on this PC.
- **No co-author or tool-attribution line goes in any commit message.** This is the owner's standing rule.
- The copyright line everywhere is `Copyright (c) 2026 Sheik Mohamed aka Mazeen`.
- Git and GitHub CLI are installed in `C:\Program Files\Git\cmd` and `C:\Program Files\GitHub CLI`. A shell
  opened before they were installed needs those two folders added to `PATH`.

## Left on this PC by testing

- Two test items in the Recycle Bin: `d2.bin` and `WhpFakeLeftoverApp`.
- One `.reg` backup, `%LOCALAPPDATA%\WindowsHelperPro\RegBackups\20261222-233443\backup-001.reg`. It holds
  only the made-up key `HKCU\Software\WhpFakeLeftoverApp` and is safe to delete.

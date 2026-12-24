# WindowsHelperPro handoff

Written 2026-12-24 and checked line by line against the 1.1.2 code the same day. This is for whoever picks the project up next. `README.md` is the user guide (every
page, option and switch); this file covers how the project is put together, what state it is in, and what
has and has not been checked.

## Where things stand

- **Version 1.1.2**, feature-complete for what was asked. No work is in progress.
- **Source:** this folder. It is its own git repository, branch `main`.
- **Published:** https://github.com/mazeen1998/WindowsHelperPro (public, MIT). The built
  `WindowsHelperPro.exe` and `WindowsHelperPro-Setup.exe` are committed alongside the source, so the repo
  itself is the download. There is no GitHub release and no `.gitignore`.
- **Installed on the development PC:** at `%LOCALAPPDATA%\Programs\WindowsHelperPro`. Settings > Apps shows
  which version.

### What 1.1.2 fixed

- **Ticking two or more rows** broke seven buttons: Fix selected (Registry), Uninstall selected, Remove
  selected leftovers, Update selected, Install selected updates, Delete selected (restore points) and Save
  options, which saved everything as off. `Get-Ticked` handed the rows over as one object.
- The 24-hour temp rule looked only at the modified date, so freshly unpacked old files were deleted.
- Find leftovers ticked folders shared with other versions of a program, such as `Java`.
- Files that exist but cannot be read were reported as missing by the registry scan.
- The folder guard for `winapp2.ini` rules did not know about personal folders moved to OneDrive or elsewhere.
- Every sleeping app woke whenever no window had the focus.
- The Cookies page missed Chromium and newer Opera profiles.
- Updating while the app was open failed on the locked icon file, and could leave a mix of old and new files.
- Leaving the uninstaller's last message open left `Uninstall.exe` and its folder behind.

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
| `WindowsHelperPro.ps1` | 769 | The window. Reads its switches, loads both modules, builds the pages, runs actions. |
| `Engine.psm1` | 1560 | Core logic: junk, registry, startup, apps, updates, drivers, disk, duplicates, sleep, schedule, health. Also the embedded C#. |
| `Extras.psm1` | 592 | Scheduled tasks, browser extensions, right-click menu, Store apps, leftovers, cookies, restore points, options, the monitor. |
| `installer\Launcher.cs` | 42 | `WindowsHelperPro.exe`. Starts PowerShell on the script with no console window. Passes through only `-Monitor` and `-AutoClean`. |
| `installer\Setup.cs` | 374 | `WindowsHelperPro-Setup.exe`, which is also copied in as `Uninstall.exe`. |
| `installer\build.ps1` | 100 | Draws the icon, then compiles the launcher and the installer. |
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
  `Duplicates`, and `RecycleInfo` / `RecycleEmpty`. Junctions, symlinks and cloud placeholders found during
  a walk are skipped. The starting folder itself is not checked, so a cache folder that someone has moved
  with a junction is still cleaned.
- `Whp.Native` (line 377): `Freeze` (suspend and resume a process), `ForegroundPid`, `SRRemoveRestorePoint`,
  and `SetAppId`, which gives the window its own taskbar identity so it does not show the PowerShell icon.
- `Whp.Sql` (line 420): `Run`, a small SQLite caller used for the browsers' cookie files.

### Installer (`installer\Setup.cs`)

- The app files are embedded resources. The `Payload` array lists what gets written out: the launcher, the
  script, both modules, the icon, `LICENSE.txt` and `NOTICE.txt`.
- Per-user install to `%LOCALAPPDATA%\Programs\WindowsHelperPro`, no administrator prompt. Adds Start menu
  and desktop shortcuts and an uninstall entry under `HKCU`.
- The setup window shows `NOTICE.txt` followed by `LICENSE.txt` and keeps Install disabled until the accept
  box is ticked.
- Switches: `/S` (silent, counts as accepting), `/dir=<folder>`, `/nodesktop`, `/uninstall`, and
  `/snapshot=<png>` (testing: draws the setup window to a picture and exits).
- An update first checks that every file it has to change is writable, and skips files that are already the
  same. If one is locked it stops before changing anything. It does not restart a running tray monitor, which
  keeps the old code until it is restarted.
- Uninstall signals the monitor to stop, removes its sign-in entry, and deletes the scheduled cleaning task,
  both shortcuts and the uninstall entry. Data in `%LOCALAPPDATA%\WindowsHelperPro` is kept.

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
9. **Scans stay read-only.** Every change needs a button press, and anything that deletes, uninstalls,
   installs or puts something to sleep also needs a confirmation. These act at once: enabling or disabling
   startup items, Save options, turning the schedule on or off, Wake everything, starting or stopping the
   monitor, saving the keep list, and creating a restore point or driver backup. `README.md` lists the rest
   of the safety design.
10. **Always call `@(Get-Ticked 'Page')`, with the `@()`.** It emits one hashtable per ticked row. Without
    the `@()`, a single row is a bare hashtable whose `Count` is its number of fields. Test every button with
    one row and with several.
11. **Load the window icon from memory, not by path.** WPF keeps a file it opens by path locked, which
    blocks updates while the app is open.

## Build and run

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File installer\build.ps1
```

This regenerates `installer\app.ico`, copies it to `WindowsHelperPro.ico`, and rebuilds both exes. Current
sizes are 26,624 bytes for the launcher and 248,832 bytes for the installer.

To try a change without installing, run `WindowsHelperPro.exe` from this folder.

## How it was tested

There is no test suite in the repository. Checks were run with throwaway scripts that were not kept in the
project. The approach, for anyone repeating it:

- **Render a page without clicking:** run `WindowsHelperPro.ps1 -Snapshot <png> -Page <name>`. It opens the
  named page, saves a picture and exits. The installer has `/snapshot=<png>` for the same purpose.
- **Engine functions:** import both modules into a script and call them against a sandbox folder of made-up
  files, never against real user data.
- **Buttons:** in a copy of `WindowsHelperPro.ps1`, replace the last line (`ShowDialog`) with code that fills
  a page with `Set-PageData`, stubs `Confirm-Action` and `Start-Fill`, calls `Invoke-Action`, and looks at
  what would have been passed on.
- **Installer:** **do not run the test on a PC where the app is installed**, not even with `/dir=`. The
  shortcuts, uninstall entry, sign-in entry and scheduled task have one fixed name each, so a test install
  redirects the real ones and a test uninstall deletes them. Use a virtual machine, or build a copy of
  `Setup.cs` with those names changed. Then run `/S /dir=<temp folder> /nodesktop`, check the files, run
  `Uninstall.exe /uninstall /S`, and check that everything is gone.

### Checked and passed

- Secure delete, the pattern sweep, and winapp2.ini parsing, including refusing rules that target a drive
  root or a personal or system folder.
- Cookie cleaning with a keep list, on a made-up cookie database.
- Sleep and wake on test processes; `explorer.exe` was correctly refused.
- Leftover detection for a fake uninstalled app.
- Monitor start and stop through the launcher.
- Every button that acts on ticked rows, with one row and with three (1.1.2). The action behind it was
  captured, not run, except Fix selected, which ran for real on a throwaway registry key.
- The 1.1.2 fixes listed above, each in a sandbox.
- Read-only scans on the real PC (the registry scan reported 116 issues; none were fixed).
- Pictures of the Health, Disk, Options, Apps, Performance and Registry pages, and of the setup window.
- The window, taskbar button and tray icon show the app icon.
- Installer, using a renamed copy of the 1.1.2 `Setup.cs`: install, update with the icon file held open,
  update with a needed file locked (stops, nothing changed), silent uninstall, and interactive uninstall with
  the last message left open.

### Not tested

- **Any action that changes the real PC:** cleaning real junk, fixing real registry entries, disabling real
  startup items, uninstalling a real program, wiping free space or a drive.
- **Everything that needs administrator rights:** system-wide cleaning, driver install and backup, restore
  points, cleaning other user accounts, whole-drive erase.
- Software Updater and Driver Updater installs (only the lookups were run).
- The tray menu items, the clean-when-a-browser-closes option, and waking an app by switching to its window.
- Scheduled Cleaning creating and running its Windows task.
- A second PC, and Windows 10. Everything ran on one Windows 11 machine.

### Suspected from reading the code, not confirmed

- **Sleeping Store apps** may not wake when you switch to them: their window can belong to
  `ApplicationFrameHost`, not to the frozen process. Wake everything still works.
- **After a crash or power cut**, `sleeping.json` can list apps that are no longer frozen, and Performance
  shows them as sleeping until the app window or the monitor is closed.
- **Wake everything** sets services back to Automatic, so one that was "Automatic (Delayed Start)" loses the
  delay.
- **Restart as administrator with a different account's password** runs the app as that account, so it cleans
  that account's profile.

## Open points

1. **The installer is not code-signed.** SmartScreen shows "unknown publisher" on other PCs. Fixing that
   needs a paid code-signing certificate.
2. **App self-update is wired but has nowhere to point.** `Test-WhpAppUpdate` reads `UpdateUrl` from
   `settings.json` and expects JSON like `{ "version": "1.2.0", "url": "https://..." }`. No such file is
   hosted, so the button only reports that no address is set.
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

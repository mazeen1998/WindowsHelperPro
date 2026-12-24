# WindowsHelperPro engine: core scanning / cleaning logic. No UI code in here.
# Keep this file pure ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

Set-StrictMode -Off
$script:DataDir = Join-Path $env:LOCALAPPDATA 'WindowsHelperPro'
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null }
$script:TaskName = 'WindowsHelperPro AutoClean'

if (-not ('Whp.Fs' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace Whp
{
    public class Entry
    {
        public string Path;
        public string Kind;
        public long Size;
        public long Files;
        public DateTime Modified;
        public string Group;
    }

    public static class Fs
    {
        // When true, files are overwritten with zeros before they are deleted.
        public static bool Secure;

        static bool IsLink(FileSystemInfo i)
        {
            return (i.Attributes & FileAttributes.ReparsePoint) != 0;
        }

        // Iterative walk. Never follows junctions / symlinks / cloud placeholders.
        public static void Walk(string root, Action<FileInfo> onFile, List<string> dirs)
        {
            Stack<string> stack = new Stack<string>();
            stack.Push(root);
            while (stack.Count > 0)
            {
                string d = stack.Pop();
                FileSystemInfo[] items;
                try { items = new DirectoryInfo(d).GetFileSystemInfos(); }
                catch { continue; }
                foreach (FileSystemInfo i in items)
                {
                    try
                    {
                        if (IsLink(i)) continue;
                        DirectoryInfo sub = i as DirectoryInfo;
                        if (sub != null)
                        {
                            stack.Push(sub.FullName);
                            if (dirs != null) dirs.Add(sub.FullName);
                        }
                        else onFile((FileInfo)i);
                    }
                    catch { }
                }
            }
        }

        static void Shred(FileInfo f)
        {
            if ((f.Attributes & FileAttributes.ReadOnly) != 0) f.Attributes = FileAttributes.Normal;
            if (Secure && f.Length > 0)
            {
                using (FileStream s = new FileStream(f.FullName, FileMode.Open, FileAccess.Write, FileShare.None))
                {
                    byte[] buf = new byte[1 << 20];
                    long left = s.Length;
                    while (left > 0)
                    {
                        int n = (int)Math.Min(left, (long)buf.Length);
                        s.Write(buf, 0, n);
                        left -= n;
                    }
                    s.Flush(true);
                }
            }
            f.Delete();
        }

        public static void DeleteFile(string path)
        {
            Shred(new FileInfo(path));
        }

        static Regex[] Compile(string[] patterns)
        {
            if (patterns == null || patterns.Length == 0) return null;
            List<Regex> list = new List<Regex>();
            foreach (string raw in patterns)
            {
                string p = raw == null ? "" : raw.Trim();
                if (p.Length == 0) continue;
                if (p == "*" || p == "*.*") return null;
                list.Add(new Regex("^" + Regex.Escape(p).Replace("\\*", ".*").Replace("\\?", ".") + "$", RegexOptions.IgnoreCase));
            }
            return list.Count == 0 ? null : list.ToArray();
        }

        static bool Match(Regex[] rx, string name)
        {
            if (rx == null) return true;
            foreach (Regex r in rx) if (r.IsMatch(name)) return true;
            return false;
        }

        // mode 0 = measure, 1 = delete. Never deletes dir itself. Returns { files, bytes, failed }.
        public static long[] Sweep(string dir, string[] patterns, bool recurse, double minAgeHours, int mode)
        {
            long[] r = new long[3];
            if (!Directory.Exists(dir)) return r;
            Regex[] rx = Compile(patterns);
            DateTime cutoff = DateTime.UtcNow.AddHours(-minAgeHours);
            Action<FileInfo> act = delegate(FileInfo f)
            {
                if (!Match(rx, f.Name)) return;
                // Both dates count: an unpacked file can be minutes old and still carry an old modified date.
                if (minAgeHours > 0 && (f.LastWriteTimeUtc >= cutoff || f.CreationTimeUtc >= cutoff)) return;
                long len = f.Length;
                if (mode == 0) { r[0]++; r[1] += len; return; }
                try { Shred(f); r[0]++; r[1] += len; }
                catch { r[2]++; }
            };
            if (!recurse)
            {
                FileInfo[] files;
                try { files = new DirectoryInfo(dir).GetFiles(); }
                catch { return r; }
                foreach (FileInfo f in files)
                {
                    try { if (!IsLink(f)) act(f); } catch { }
                }
                return r;
            }
            List<string> dirs = new List<string>();
            Walk(dir, act, dirs);
            if (mode == 1 && rx == null)
            {
                for (int n = dirs.Count - 1; n >= 0; n--)
                {
                    try
                    {
                        if (minAgeHours > 0 && Directory.GetCreationTimeUtc(dirs[n]) >= cutoff) continue;
                        Directory.Delete(dirs[n], false);
                    }
                    catch { }
                }
            }
            return r;
        }

        public static long[] Measure(string dir, double minAgeHours) { return Sweep(dir, null, true, minAgeHours, 0); }
        public static long[] Purge(string dir, double minAgeHours) { return Sweep(dir, null, true, minAgeHours, 1); }

        static int BySizeDesc(Entry a, Entry b) { return b.Size.CompareTo(a.Size); }

        static void Consider(List<Entry> big, FileInfo f, int top)
        {
            if (f.Length < 10485760) return;
            Entry e = new Entry();
            e.Path = f.FullName; e.Kind = "Large file"; e.Size = f.Length; e.Files = 1; e.Modified = f.LastWriteTime;
            big.Add(e);
            if (big.Count > top * 8)
            {
                big.Sort(BySizeDesc);
                big.RemoveRange(top, big.Count - top);
            }
        }

        static string Category(string ext)
        {
            switch (ext.ToLowerInvariant())
            {
                case ".jpg": case ".jpeg": case ".png": case ".gif": case ".bmp": case ".tif": case ".tiff":
                case ".webp": case ".heic": case ".raw": case ".svg": case ".psd": case ".ico":
                    return "Pictures";
                case ".mp4": case ".mkv": case ".avi": case ".mov": case ".wmv": case ".flv": case ".webm":
                case ".m4v": case ".mpg": case ".mpeg": case ".ts":
                    return "Video";
                case ".mp3": case ".wav": case ".flac": case ".aac": case ".ogg": case ".wma": case ".m4a":
                    return "Music";
                case ".doc": case ".docx": case ".pdf": case ".txt": case ".xls": case ".xlsx": case ".ppt":
                case ".pptx": case ".odt": case ".csv": case ".rtf": case ".epub": case ".md":
                    return "Documents";
                case ".zip": case ".rar": case ".7z": case ".tar": case ".gz": case ".iso": case ".cab":
                case ".bz2": case ".xz":
                    return "Archives";
                case ".exe": case ".dll": case ".msi": case ".sys": case ".msix": case ".appx":
                    return "Programs";
                default:
                    return "Everything else";
            }
        }

        static void Tally(Dictionary<string, Entry> types, FileInfo f)
        {
            string c = Category(f.Extension);
            Entry e;
            if (!types.TryGetValue(c, out e))
            {
                e = new Entry(); e.Path = c; e.Kind = "File type";
                types[c] = e;
            }
            e.Size += f.Length; e.Files++;
        }

        // Immediate children of root with recursive sizes, then a file-type breakdown, then the largest files.
        public static List<Entry> Usage(string root, int top, Hashtable sync)
        {
            List<Entry> result = new List<Entry>();
            List<Entry> big = new List<Entry>();
            Dictionary<string, Entry> types = new Dictionary<string, Entry>();
            FileSystemInfo[] items;
            try { items = new DirectoryInfo(root).GetFileSystemInfos(); }
            catch { return result; }
            foreach (FileSystemInfo i in items)
            {
                try
                {
                    if (IsLink(i)) continue;
                    Entry e = new Entry();
                    e.Path = i.FullName; e.Modified = i.LastWriteTime;
                    FileInfo fi = i as FileInfo;
                    if (fi != null)
                    {
                        e.Kind = "File"; e.Size = fi.Length; e.Files = 1;
                        Consider(big, fi, top); Tally(types, fi);
                    }
                    else
                    {
                        e.Kind = "Folder";
                        if (sync != null) sync["Status"] = "Scanning " + i.FullName;
                        Walk(i.FullName, delegate(FileInfo f) { e.Size += f.Length; e.Files++; Consider(big, f, top); Tally(types, f); }, null);
                    }
                    result.Add(e);
                }
                catch { }
            }
            result.Sort(BySizeDesc);
            List<Entry> typeList = new List<Entry>(types.Values);
            typeList.Sort(BySizeDesc);
            result.AddRange(typeList);
            big.Sort(BySizeDesc);
            if (big.Count > top) big.RemoveRange(top, big.Count - top);
            result.AddRange(big);
            return result;
        }

        static string Hash(string path, int limit)
        {
            try
            {
                using (FileStream s = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 65536))
                using (SHA256 sha = SHA256.Create())
                {
                    if (limit > 0)
                    {
                        byte[] buf = new byte[limit];
                        int total = 0;
                        while (total < limit)
                        {
                            int n = s.Read(buf, total, limit - total);
                            if (n <= 0) break;
                            total += n;
                        }
                        return Convert.ToBase64String(sha.ComputeHash(buf, 0, total));
                    }
                    return Convert.ToBase64String(sha.ComputeHash(s));
                }
            }
            catch { return null; }
        }

        static Dictionary<string, List<FileInfo>> Bucket(List<FileInfo> files, int limit, Hashtable sync)
        {
            Dictionary<string, List<FileInfo>> map = new Dictionary<string, List<FileInfo>>();
            foreach (FileInfo f in files)
            {
                if (sync != null) sync["Status"] = "Comparing " + f.FullName;
                string h = Hash(f.FullName, limit);
                if (h == null) continue;
                List<FileInfo> l;
                if (!map.TryGetValue(h, out l)) { l = new List<FileInfo>(); map[h] = l; }
                l.Add(f);
            }
            return map;
        }

        // mode 0 = identical content (size + SHA-256), 1 = same name and size, 2 = same name.
        // Newest file first in each group.
        public static List<Entry> Duplicates(string root, long minSize, int mode, Hashtable sync)
        {
            Dictionary<string, List<FileInfo>> byKey = new Dictionary<string, List<FileInfo>>();
            if (sync != null) sync["Status"] = "Listing files in " + root;
            Walk(root, delegate(FileInfo f)
            {
                long len = f.Length;
                if (len < minSize) return;
                string key = mode == 0 ? len.ToString() : (mode == 1 ? f.Name.ToLowerInvariant() + "|" + len : f.Name.ToLowerInvariant());
                List<FileInfo> l;
                if (!byKey.TryGetValue(key, out l)) { l = new List<FileInfo>(); byKey[key] = l; }
                l.Add(f);
            }, null);

            List<List<FileInfo>> groups = new List<List<FileInfo>>();
            foreach (List<FileInfo> same in byKey.Values)
            {
                if (same.Count < 2) continue;
                if (mode != 0) { groups.Add(same); continue; }
                foreach (List<FileInfo> cand in Bucket(same, 65536, sync).Values)
                {
                    if (cand.Count < 2) continue;
                    if (cand[0].Length <= 65536) { groups.Add(cand); continue; }
                    foreach (List<FileInfo> g in Bucket(cand, 0, sync).Values)
                        if (g.Count >= 2) groups.Add(g);
                }
            }
            groups.Sort(delegate(List<FileInfo> a, List<FileInfo> b)
            {
                long wa = a[0].Length * (a.Count - 1), wb = b[0].Length * (b.Count - 1);
                return wb.CompareTo(wa);
            });
            List<Entry> result = new List<Entry>();
            int n = 0;
            foreach (List<FileInfo> g in groups)
            {
                n++;
                g.Sort(delegate(FileInfo a, FileInfo b) { return b.LastWriteTimeUtc.CompareTo(a.LastWriteTimeUtc); });
                foreach (FileInfo f in g)
                {
                    Entry e = new Entry();
                    e.Path = f.FullName; e.Kind = "Duplicate"; e.Size = f.Length; e.Files = 1;
                    e.Modified = f.LastWriteTime; e.Group = n.ToString("0000");
                    result.Add(e);
                }
            }
            return result;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct RBINFO { public int cbSize; public long size; public long items; }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHQueryRecycleBin(string root, ref RBINFO info);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHEmptyRecycleBin(IntPtr hwnd, string root, uint flags);

        public static long[] RecycleInfo()
        {
            try
            {
                RBINFO i = new RBINFO();
                i.cbSize = Marshal.SizeOf(typeof(RBINFO));
                if (SHQueryRecycleBin(null, ref i) != 0) return new long[2];
                return new long[] { i.items, i.size };
            }
            catch { return new long[2]; }
        }

        public static int RecycleEmpty()
        {
            return SHEmptyRecycleBin(IntPtr.Zero, null, 7);
        }
    }

    public static class Native
    {
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll")]
        static extern bool CloseHandle(IntPtr h);
        [DllImport("ntdll.dll")]
        static extern int NtSuspendProcess(IntPtr h);
        [DllImport("ntdll.dll")]
        static extern int NtResumeProcess(IntPtr h);
        [DllImport("user32.dll")]
        static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("srclient.dll")]
        public static extern int SRRemoveRestorePoint(int index);
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SetCurrentProcessExplicitAppUserModelID(string id);

        // Gives this process its own taskbar identity, so its windows are not grouped under PowerShell.
        public static void SetAppId(string id)
        {
            SetCurrentProcessExplicitAppUserModelID(id);
        }

        // Freezes (or thaws) every thread of a process. Returns false when access is denied or it is gone.
        public static bool Freeze(int pid, bool thaw)
        {
            IntPtr h = OpenProcess(0x0800, false, pid);
            if (h == IntPtr.Zero) return false;
            try { return (thaw ? NtResumeProcess(h) : NtSuspendProcess(h)) == 0; }
            finally { CloseHandle(h); }
        }

        public static int ForegroundPid()
        {
            uint pid;
            GetWindowThreadProcessId(GetForegroundWindow(), out pid);
            return (int)pid;
        }
    }

    // Minimal SQLite access through winsqlite3.dll, which ships with Windows 10 and later.
    public static class Sql
    {
        [DllImport("winsqlite3.dll", CharSet = CharSet.Unicode)]
        static extern int sqlite3_open16(string file, out IntPtr db);
        [DllImport("winsqlite3.dll")]
        static extern int sqlite3_close(IntPtr db);
        [DllImport("winsqlite3.dll", CharSet = CharSet.Unicode)]
        static extern int sqlite3_prepare16_v2(IntPtr db, string sql, int bytes, out IntPtr stmt, IntPtr tail);
        [DllImport("winsqlite3.dll")]
        static extern int sqlite3_step(IntPtr stmt);
        [DllImport("winsqlite3.dll")]
        static extern IntPtr sqlite3_column_text16(IntPtr stmt, int col);
        [DllImport("winsqlite3.dll")]
        static extern int sqlite3_column_count(IntPtr stmt);
        [DllImport("winsqlite3.dll")]
        static extern int sqlite3_finalize(IntPtr stmt);
        [DllImport("winsqlite3.dll")]
        static extern int sqlite3_changes(IntPtr db);
        [DllImport("winsqlite3.dll")]
        static extern int sqlite3_busy_timeout(IntPtr db, int ms);
        [DllImport("winsqlite3.dll")]
        static extern IntPtr sqlite3_errmsg16(IntPtr db);

        // Runs one statement. Queries return their rows; other statements return one row holding the change count.
        public static List<string[]> Run(string file, string sql)
        {
            IntPtr db;
            int rc = sqlite3_open16(file, out db);
            if (rc != 0) { sqlite3_close(db); throw new Exception("Cannot open the database (code " + rc + ")."); }
            try
            {
                sqlite3_busy_timeout(db, 1500);
                IntPtr st;
                rc = sqlite3_prepare16_v2(db, sql, -1, out st, IntPtr.Zero);
                if (rc != 0) throw new Exception(Marshal.PtrToStringUni(sqlite3_errmsg16(db)));
                List<string[]> rows = new List<string[]>();
                try
                {
                    int cols = sqlite3_column_count(st);
                    while ((rc = sqlite3_step(st)) == 100)
                    {
                        string[] r = new string[cols];
                        for (int i = 0; i < cols; i++)
                        {
                            IntPtr p = sqlite3_column_text16(st, i);
                            r[i] = p == IntPtr.Zero ? null : Marshal.PtrToStringUni(p);
                        }
                        rows.Add(r);
                    }
                    if (rc != 101) throw new Exception(Marshal.PtrToStringUni(sqlite3_errmsg16(db)));
                    if (cols == 0) rows.Add(new string[] { sqlite3_changes(db).ToString() });
                }
                finally { sqlite3_finalize(st); }
                return rows;
            }
            finally { sqlite3_close(db); }
        }
    }
}
'@
}

# ---------------------------------------------------------------- helpers

function Set-WhpStatus([string]$Text) {
    if ($global:Sync) { $global:Sync.Status = $Text }
}

function Format-WhpSize([double]$Bytes) {
    if ($Bytes -ge 1GB) { '{0:N2} GB' -f ($Bytes / 1GB) }
    elseif ($Bytes -ge 1MB) { '{0:N1} MB' -f ($Bytes / 1MB) }
    elseif ($Bytes -ge 1KB) { '{0:N0} KB' -f ($Bytes / 1KB) }
    else { '{0:N0} B' -f $Bytes }
}

function Test-WhpAdmin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-WhpDataDir { $script:DataDir }

function Get-WhpSettings {
    $s = @{ SecureDelete = $false; AllUsers = $false; MonitorAtLogin = $false; AutoClean = $false; BrowserClose = $false
        BrowserCloseCookies = $false; ThresholdMB = 1024; UpdateUrl = ''; KeepCookies = @() }
    $file = Join-Path $script:DataDir 'settings.json'
    if (Test-Path -LiteralPath $file) {
        try {
            $j = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            foreach ($k in @($s.Keys)) { if ($null -ne $j.$k) { $s[$k] = $j.$k } }
        } catch { }
    }
    $s.KeepCookies = @($s.KeepCookies | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $s
}

function Save-WhpSettings($Settings) {
    ConvertTo-Json -InputObject $Settings | Set-Content -LiteralPath (Join-Path $script:DataDir 'settings.json') -Encoding UTF8
}

function Resolve-WhpPath($Patterns) {
    foreach ($p in $Patterns) {
        if (-not $p) { continue }
        if ($p -match '[\*\?]') { Get-Item -Path $p -Force -ErrorAction SilentlyContinue }
        else { Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
    }
}

# Extracts the executable path from a command line. Returns $null when it cannot be determined.
function Get-WhpExePath([string]$Command) {
    if (-not $Command) { return $null }
    $c = [Environment]::ExpandEnvironmentVariables($Command).Trim()
    $p = $null
    if ($c.StartsWith('"')) {
        $end = $c.IndexOf('"', 1)
        if ($end -gt 1) { $p = $c.Substring(1, $end - 1) }
    }
    elseif ($c -match '^(.+?\.(exe|dll|bat|cmd|com|scr))(\s|,|$)') { $p = $Matches[1] }
    if (-not $p) { return $null }
    try { if (-not [IO.Path]::IsPathRooted($p)) { return $null } } catch { return $null }
    if ($p.Length -lt 3 -or $p[1] -ne ':') { return $null }
    $p
}

# True only when the path is on an available local drive and the file is really gone.
function Test-WhpMissing([string]$Path) {
    if (-not $Path) { return $false }
    # Windows' own folders are left alone: entries there belong to the OS and are often access-restricted.
    if ($Path -like "$env:WINDIR\*") { return $false }
    # Store app folders deny access to normal users, so "not found" there cannot be trusted.
    if ($Path -like '*\WindowsApps\*') { return $false }
    try {
        $root = [IO.Path]::GetPathRoot($Path)
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { return $false }
        # Only a definite "not found" counts. Test-Path also says False when access is denied.
        [void][IO.File]::GetAttributes($Path)
        return $false
    }
    catch [IO.FileNotFoundException] { return $true }
    catch [IO.DirectoryNotFoundException] { return $true }
    catch { return $false }
}

# Exports a registry key to a .reg file in the backup folder. Returns $true when the backup exists.
function Backup-WhpRegKey([string]$Key, [string]$Dir, [int]$Number) {
    if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Force -Path $Dir | Out-Null }
    $file = Join-Path $Dir ('backup-{0:000}.reg' -f $Number)
    & reg.exe export $Key $file /y 2>$null | Out-Null
    ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $file))
}

# ---------------------------------------------------------------- cleaner

# The user profiles to clean: just this one, or every account when that option is on (needs administrator).
function Get-WhpProfiles {
    $list = @(@{ U = $env:USERPROFILE; L = $env:LOCALAPPDATA; A = $env:APPDATA; T = $env:TEMP })
    if ((Get-WhpSettings).AllUsers -and (Test-WhpAdmin)) {
        foreach ($k in (Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue)) {
            $p = [Environment]::ExpandEnvironmentVariables([string]$k.GetValue('ProfileImagePath'))
            if (-not $p -or $p -like "$env:WINDIR\*" -or $p -eq $env:USERPROFILE) { continue }
            if (-not (Test-Path -LiteralPath "$p\AppData\Local")) { continue }
            $list += @{ U = $p; L = "$p\AppData\Local"; A = "$p\AppData\Roaming"; T = "$p\AppData\Local\Temp" }
        }
    }
    $list
}

# <L> local app data, <A> roaming app data, <T> temp, <U> profile root - one path per profile.
function Expand-WhpTokens($Patterns, $Profiles) {
    foreach ($p in $Patterns) {
        if (-not $p) { continue }
        if ($p -match '<[LATU]>') {
            foreach ($pr in $Profiles) { $p.Replace('<L>', $pr.L).Replace('<A>', $pr.A).Replace('<T>', $pr.T).Replace('<U>', $pr.U) }
        } else { $p }
    }
}

# Where Windows says the personal folders are now. They are often moved to OneDrive or another drive.
function Get-WhpPersonalDirs {
    foreach ($n in 'Desktop', 'DesktopDirectory', 'MyDocuments', 'MyPictures', 'MyMusic', 'MyVideos') { [Environment]::GetFolderPath($n) }
    $k = Get-Item -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction SilentlyContinue
    if ($k) { [string]$k.GetValue('{374DE290-123F-4565-9164-39C4925E467B}') }    # Downloads
    $env:OneDrive; $env:OneDriveConsumer; $env:OneDriveCommercial; $env:PUBLIC
}

# Guards rules that come from outside (winapp2.ini): never sweep a drive root, a personal / system folder,
# or a folder that contains one.
function Test-WhpSafeSweepDir([string]$Path) {
    $p = $Path.TrimEnd('\')
    if (@($p -split '\\' | Where-Object { $_ }).Count -lt 3) { return $false }
    $u = $env:USERPROFILE
    $blocked = @($u, "$u\Desktop", "$u\Documents", "$u\Downloads", "$u\Pictures", "$u\Music", "$u\Videos", "$u\OneDrive",
        $env:WINDIR, "$env:WINDIR\System32", "$env:WINDIR\SysWOW64", $env:ProgramFiles, ${env:ProgramFiles(x86)},
        $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA, "$u\AppData") + @(Get-WhpPersonalDirs)
    foreach ($b in $blocked) {
        if (-not $b) { continue }
        $b = $b.TrimEnd('\')
        if ($p -ieq $b -or $b.StartsWith("$p\", [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    $true
}

# Optional community rules: drop a winapp2.ini into the data folder (or next to the app) to add
# cleaning rules for hundreds more programs. Only FileKey rules are used; rules with ExcludeKey are skipped.
function Get-WhpWinapp2Defs {
    param([string]$File)
    if (-not $File) {
        $File = @((Join-Path $script:DataDir 'winapp2.ini'), (Join-Path $PSScriptRoot 'winapp2.ini')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    }
    if (-not $File -or -not (Test-Path -LiteralPath $File)) { return }
    $u = $env:USERPROFILE
    $vars = @{ appdata = $env:APPDATA; localappdata = $env:LOCALAPPDATA; locallowappdata = "$u\AppData\LocalLow"
        commonappdata = $env:ProgramData; programdata = $env:ProgramData; userprofile = $u; windir = $env:WINDIR
        systemdrive = $env:SystemDrive; systemroot = $env:WINDIR; temp = $env:TEMP; public = $env:PUBLIC
        commonprogramfiles = $env:CommonProgramFiles; documents = [Environment]::GetFolderPath('MyDocuments')
        pictures = [Environment]::GetFolderPath('MyPictures'); music = [Environment]::GetFolderPath('MyMusic')
        video = [Environment]::GetFolderPath('MyVideos') }
    $expand = {
        param([string]$s)
        $variants = @($s)
        if ($s -match '%ProgramFiles%') {
            $variants = @($s -ireplace '%ProgramFiles%', $env:ProgramFiles)
            if (${env:ProgramFiles(x86)}) { $variants += ($s -ireplace '%ProgramFiles%', ${env:ProgramFiles(x86)}) }
        }
        foreach ($v in $variants) {
            $script:W2Bad = $false
            $r = [regex]::Replace($v, '%([^%\\]+)%', {
                param($m)
                $k = $m.Groups[1].Value.ToLower()
                if ($vars.ContainsKey($k)) { $vars[$k] } else { $script:W2Bad = $true; '' }
            })
            if (-not $script:W2Bad -and $r) { $r }
        }
    }
    $sections = New-Object System.Collections.ArrayList
    $cur = $null
    foreach ($line in [IO.File]::ReadAllLines($File)) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith(';')) { continue }
        if ($t -match '^\[(.+)\]$') {
            $cur = @{ Name = $Matches[1]; Entries = (New-Object System.Collections.ArrayList) }
            [void]$sections.Add($cur)
            continue
        }
        if ($cur -and $t -match '^([^=]+)=(.*)$') { [void]$cur.Entries.Add(@{ K = $Matches[1].Trim(); V = $Matches[2].Trim() }) }
    }
    foreach ($s in $sections) {
        if (@($s.Entries | Where-Object { $_.K -match '^ExcludeKey' }).Count) { continue }
        $detects = @($s.Entries | Where-Object { $_.K -match '^Detect(File)?\d*$' })
        $ok = ($detects.Count -eq 0)
        foreach ($d in $detects) {
            if ($ok) { break }
            if ($d.K -like 'DetectFile*') {
                foreach ($p in (& $expand $d.V)) { if (@(Resolve-WhpPath $p).Count) { $ok = $true } }
            } else {
                $rp = $d.V -replace '^HKCU', 'HKEY_CURRENT_USER' -replace '^HKLM', 'HKEY_LOCAL_MACHINE' -replace '^HKCR', 'HKEY_CLASSES_ROOT' -replace '^HKU\\', 'HKEY_USERS\'
                if (Test-Path -LiteralPath "Registry::$rp") { $ok = $true }
            }
        }
        if (-not $ok) { continue }
        $sweeps = @()
        foreach ($k in @($s.Entries | Where-Object { $_.K -match '^FileKey\d+$' })) {
            $parts = $k.V -split '\|'
            if ($parts.Count -lt 2) { continue }
            $rec = ($parts.Count -gt 2 -and $parts[2] -match 'RECURSE|REMOVESELF')
            foreach ($dir in (& $expand $parts[0])) { $sweeps += @{ Dir = $dir; Pat = @($parts[1] -split ';'); Rec = $rec } }
        }
        if ($sweeps.Count -eq 0) { continue }
        $name = ($s.Name -replace '\s*\*$', '')
        @{ Id = 'w2-' + $name; Category = 'winapp2'; Name = $name; On = $false; Note = 'Community rule from winapp2.ini'
            Dirs = @(); Files = @(); Age = 0.0; Admin = $false; Special = $null; Sweeps = $sweeps; Kind = $null }
    }
}

function Get-WhpJunkDefs {
    $profiles = @(Get-WhpProfiles)
    $W = $env:WINDIR; $P = $env:ProgramData; $X86 = ${env:ProgramFiles(x86)}
    $defs = New-Object System.Collections.ArrayList
    $add = {
        param($Id, $Cat, $Name, $On, $Note, $Opt)
        if (-not $Opt) { $Opt = @{} }
        if ($Opt.Detect -and @(Resolve-WhpPath (Expand-WhpTokens $Opt.Detect $profiles)).Count -eq 0) { return }
        [void]$defs.Add(@{ Id = $Id; Category = $Cat; Name = $Name; On = $On; Note = $Note
            Dirs = @(Expand-WhpTokens $Opt.Dirs $profiles); Files = @(Expand-WhpTokens $Opt.Files $profiles)
            Age = [double]$Opt.Age; Admin = [bool]$Opt.Admin; Special = $Opt.Special; Sweeps = $null; Kind = $Opt.Kind })
    }
    $inUse = 'Files in use are skipped'

    # --- Windows
    & $add 'temp-user' 'System' 'User temporary files' $true 'Files older than 24 hours' @{ Dirs = '<T>'; Age = 24 }
    & $add 'temp-win' 'System' 'Windows temporary files' $true 'Files older than 24 hours' @{ Dirs = "$W\Temp"; Age = 24; Admin = $true }
    & $add 'wu-cache' 'System' 'Windows Update download cache' $true 'Already-installed update packages' @{ Dirs = "$W\SoftwareDistribution\Download"; Admin = $true }
    & $add 'do-cache' 'System' 'Delivery Optimization cache' $true '' @{ Dirs = "$W\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"; Admin = $true }
    & $add 'wer' 'System' 'Windows error reports' $true '' @{ Dirs = "$P\Microsoft\Windows\WER\ReportArchive", "$P\Microsoft\Windows\WER\ReportQueue", '<L>\Microsoft\Windows\WER\ReportArchive', '<L>\Microsoft\Windows\WER\ReportQueue' }
    & $add 'dumps' 'System' 'Crash dumps' $true '' @{ Dirs = '<L>\CrashDumps', "$W\Minidump"; Files = "$W\MEMORY.DMP" }
    & $add 'thumbs' 'System' 'Thumbnail and icon cache' $true 'Rebuilt automatically; files in use are skipped' @{ Files = '<L>\Microsoft\Windows\Explorer\thumbcache_*.db', '<L>\Microsoft\Windows\Explorer\iconcache_*.db' }
    & $add 'shader' 'System' 'DirectX shader cache' $true 'Rebuilt automatically' @{ Dirs = '<L>\D3DSCache' }
    & $add 'inet' 'System' 'Windows web cache' $true $inUse @{ Dirs = '<L>\Microsoft\Windows\INetCache' }
    & $add 'store-temp' 'System' 'Store app temporary files' $true $inUse @{ Dirs = '<L>\Packages\*\AC\Temp', '<L>\Packages\*\TempState' }
    & $add 'logs' 'System' 'Old servicing logs' $true '' @{ Files = "$W\Logs\CBS\CbsPersist_*.log", "$W\Logs\CBS\CbsPersist_*.cab"; Admin = $true }
    & $add 'dns' 'System' 'DNS resolver cache' $true 'Flushes cached DNS lookups' @{ Special = 'dns' }
    & $add 'recycle' 'System' 'Recycle Bin' $false 'Permanently removes deleted files' @{ Special = 'recycle' }
    & $add 'recent' 'Privacy' 'Recent documents shortcuts' $false 'Clears the recent files list' @{ Files = '<A>\Microsoft\Windows\Recent\*.lnk' }
    & $add 'jumplists' 'Privacy' 'Taskbar jump lists' $false 'Also clears items you pinned inside jump lists' @{ Dirs = '<A>\Microsoft\Windows\Recent\AutomaticDestinations', '<A>\Microsoft\Windows\Recent\CustomDestinations' }
    & $add 'mru' 'Privacy' 'Run box and address bar history' $false 'What you typed into Run and the Explorer address bar' @{ Special = 'mru' }

    # --- Chromium-family browsers
    $browsers = [ordered]@{
        'Chrome' = '<L>\Google\Chrome\User Data'; 'Edge' = '<L>\Microsoft\Edge\User Data'
        'Brave' = '<L>\BraveSoftware\Brave-Browser\User Data'; 'Vivaldi' = '<L>\Vivaldi\User Data'; 'Chromium' = '<L>\Chromium\User Data'
    }
    foreach ($b in $browsers.Keys) {
        $r = $browsers[$b]; $id = $b.ToLower()
        & $add "$id-cache" 'Browser' "$b cache" $true $inUse @{ Detect = $r; Dirs = "$r\*\Cache", "$r\*\Code Cache", "$r\*\GPUCache", "$r\*\Service Worker\CacheStorage" }
        & $add "$id-history" 'Privacy' "$b browsing history" $false "Close $b first" @{ Detect = $r; Files = "$r\*\History", "$r\*\History-journal", "$r\*\Top Sites", "$r\*\Visited Links" }
        & $add "$id-cookies" 'Privacy' "$b cookies" $false "Signs you out of websites; close $b first" @{ Detect = $r; Files = "$r\*\Network\Cookies", "$r\*\Network\Cookies-journal"; Kind = 'cookies' }
    }
    $o = '<A>\Opera Software\Opera*'
    & $add 'opera-cache' 'Browser' 'Opera cache' $true $inUse @{ Detect = $o; Dirs = '<L>\Opera Software\Opera*\Cache', '<L>\Opera Software\Opera*\*\Cache', "$o\Code Cache", "$o\GPUCache", "$o\*\Code Cache", "$o\*\GPUCache" }
    & $add 'opera-history' 'Privacy' 'Opera browsing history' $false 'Close Opera first' @{ Detect = $o; Files = "$o\History", "$o\History-journal", "$o\*\History", "$o\*\History-journal" }
    & $add 'opera-cookies' 'Privacy' 'Opera cookies' $false 'Signs you out of websites; close Opera first' @{ Detect = $o; Files = "$o\Network\Cookies", "$o\*\Network\Cookies"; Kind = 'cookies' }
    $f = '<L>\Mozilla\Firefox\Profiles'
    & $add 'firefox-cache' 'Browser' 'Firefox cache' $true $inUse @{ Detect = $f; Dirs = "$f\*\cache2", "$f\*\startupCache" }
    & $add 'firefox-cookies' 'Privacy' 'Firefox cookies' $false 'Signs you out of websites; close Firefox first' @{ Detect = $f; Files = '<A>\Mozilla\Firefox\Profiles\*\cookies.sqlite'; Kind = 'cookies' }

    # --- Other applications (each appears only when the program is installed)
    $electron = [ordered]@{ 'Discord' = 'discord'; 'Slack' = 'Slack'; 'Visual Studio Code' = 'Code'; 'Claude' = 'Claude'; 'Notion' = 'Notion'
        'Postman' = 'Postman'; 'GitHub Desktop' = 'GitHub Desktop'; 'Signal' = 'Signal'; 'Obsidian' = 'obsidian'
        'Microsoft Teams (classic)' = 'Microsoft\Teams'; 'Figma' = 'Figma'; 'WhatsApp' = 'WhatsApp' }
    foreach ($n in $electron.Keys) {
        $r = '<A>\' + $electron[$n]
        $id = 'app-' + ($n.ToLower() -replace '[^a-z0-9]', '')
        & $add $id 'Apps' "$n cache" $true $inUse @{ Detect = $r; Dirs = "$r\Cache", "$r\Code Cache", "$r\GPUCache", "$r\DawnCache", "$r\DawnGraphiteCache", "$r\DawnWebGPUCache" }
    }
    $t = '<L>\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView'
    & $add 'app-teams' 'Apps' 'Microsoft Teams cache' $true $inUse @{ Detect = $t; Dirs = "$t\*\Cache", "$t\*\Code Cache", "$t\*\GPUCache" }
    & $add 'app-spotify' 'Apps' 'Spotify cache' $true 'Does not remove downloaded music' @{ Detect = '<L>\Spotify'; Dirs = '<L>\Spotify\Data', '<L>\Spotify\Browser\Cache' }
    & $add 'app-zoom' 'Apps' 'Zoom logs' $true '' @{ Detect = '<A>\Zoom\logs'; Dirs = '<A>\Zoom\logs' }
    & $add 'app-steam' 'Apps' 'Steam web cache and logs' $true 'Does not touch games' @{ Detect = "$X86\Steam"; Dirs = "$X86\Steam\appcache\httpcache", "$X86\Steam\logs", '<L>\Steam\htmlcache' }
    & $add 'app-acrobat' 'Apps' 'Adobe Acrobat cache' $true '' @{ Detect = '<L>\Adobe\Acrobat'; Dirs = '<L>\Adobe\Acrobat\*\Cache' }
    & $add 'app-java' 'Apps' 'Java deployment cache' $true '' @{ Detect = '<U>\AppData\LocalLow\Sun\Java\Deployment\cache'; Dirs = '<U>\AppData\LocalLow\Sun\Java\Deployment\cache' }
    & $add 'dev-npm' 'Developer' 'npm download cache' $false 'Packages are downloaded again when needed' @{ Detect = '<L>\npm-cache\_cacache'; Dirs = '<L>\npm-cache\_cacache' }
    & $add 'dev-pip' 'Developer' 'pip download cache' $false 'Packages are downloaded again when needed' @{ Detect = '<L>\pip\Cache'; Dirs = '<L>\pip\Cache' }
    & $add 'dev-nuget' 'Developer' 'NuGet HTTP cache' $false 'Does not remove installed packages' @{ Detect = '<L>\NuGet\v3-cache'; Dirs = '<L>\NuGet\v3-cache' }
    & $add 'dev-yarn' 'Developer' 'Yarn download cache' $false 'Packages are downloaded again when needed' @{ Detect = '<L>\Yarn\Cache'; Dirs = '<L>\Yarn\Cache' }

    foreach ($d in (Get-WhpWinapp2Defs)) { [void]$defs.Add($d) }
    $defs
}

$script:MruKeys = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\TypedPaths'

function Measure-WhpDef($Def) {
    $files = 0L; $bytes = 0L
    if ($Def.Special -eq 'recycle') {
        $r = [Whp.Fs]::RecycleInfo(); return @($r[0], $r[1])
    }
    if ($Def.Special -eq 'mru') {
        foreach ($k in $script:MruKeys) {
            $key = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
            if ($key) { $files += @($key.GetValueNames() | Where-Object { $_ }).Count }
        }
        return @($files, 0L)
    }
    foreach ($d in (Resolve-WhpPath $Def.Dirs)) {
        if ($d.PSIsContainer) { $r = [Whp.Fs]::Sweep($d.FullName, $null, $true, $Def.Age, 0); $files += $r[0]; $bytes += $r[1] }
    }
    foreach ($f in (Resolve-WhpPath $Def.Files)) {
        if (-not $f.PSIsContainer) { $files++; $bytes += $f.Length }
    }
    foreach ($s in $Def.Sweeps) {
        foreach ($d in (Resolve-WhpPath $s.Dir)) {
            if ($d.PSIsContainer -and (Test-WhpSafeSweepDir $d.FullName)) {
                $r = [Whp.Fs]::Sweep($d.FullName, [string[]]$s.Pat, [bool]$s.Rec, 0, 0); $files += $r[0]; $bytes += $r[1]
            }
        }
    }
    @($files, $bytes)
}

function Get-WhpJunk {
    $admin = Test-WhpAdmin
    $keep = @((Get-WhpSettings).KeepCookies).Count
    foreach ($d in (Get-WhpJunkDefs)) {
        Set-WhpStatus "Analyzing $($d.Name)"
        $m = Measure-WhpDef $d
        $note = [string]$d.Note
        if ($d.Kind -eq 'cookies' -and $keep -gt 0) { $note = "Keeps the $keep site(s) on your keep list. $note" }
        if ($d.Admin -and -not $admin) { $note = ('Needs administrator to clean fully. ' + $note).Trim() }
        [pscustomobject]@{
            Id = $d.Id; Category = $d.Category; Item = $d.Name; Files = [long]$m[0]
            SizeBytes = [long]$m[1]; Size = $(if ($d.Special -in 'dns', 'mru') { '-' } else { Format-WhpSize $m[1] })
            Note = $note; Selected = [bool]$d.On
        }
    }
}

function Clear-WhpJunk {
    param([string[]]$Ids)
    $set = Get-WhpSettings
    [Whp.Fs]::Secure = [bool]$set.SecureDelete
    $keep = @($set.KeepCookies)
    foreach ($d in (Get-WhpJunkDefs)) {
        if ($Ids -notcontains $d.Id) { continue }
        Set-WhpStatus "Cleaning $($d.Name)"
        $deleted = 0L; $bytes = 0L; $failed = 0L
        if ($d.Special -eq 'dns') {
            & ipconfig.exe /flushdns | Out-Null
        }
        elseif ($d.Special -eq 'recycle') {
            $r = [Whp.Fs]::RecycleInfo()
            if ($r[0] -gt 0) { [void][Whp.Fs]::RecycleEmpty(); $deleted = $r[0]; $bytes = $r[1] }
        }
        elseif ($d.Special -eq 'mru') {
            foreach ($k in $script:MruKeys) {
                $key = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
                if (-not $key) { continue }
                foreach ($n in @($key.GetValueNames() | Where-Object { $_ })) {
                    try { Remove-ItemProperty -LiteralPath $k -Name $n -Force -ErrorAction Stop; $deleted++ } catch { $failed++ }
                }
            }
        }
        elseif ($d.Kind -eq 'cookies' -and $keep.Count -gt 0 -and (Get-Command Remove-WhpCookiesExcept -ErrorAction SilentlyContinue)) {
            # Keep-list in force: delete rows inside the cookie database instead of deleting the file.
            foreach ($f in (Resolve-WhpPath $d.Files)) {
                if ($f.PSIsContainer -or $f.Name -like '*-journal') { continue }
                try { $deleted += (Remove-WhpCookiesExcept -Db $f.FullName -Keep $keep) } catch { $failed++ }
            }
        }
        else {
            foreach ($dir in (Resolve-WhpPath $d.Dirs)) {
                if (-not $dir.PSIsContainer) { continue }
                $r = [Whp.Fs]::Sweep($dir.FullName, $null, $true, $d.Age, 1)
                $deleted += $r[0]; $bytes += $r[1]; $failed += $r[2]
            }
            foreach ($f in (Resolve-WhpPath $d.Files)) {
                if ($f.PSIsContainer) { continue }
                $len = $f.Length
                try { [Whp.Fs]::DeleteFile($f.FullName); $deleted++; $bytes += $len } catch { $failed++ }
            }
            foreach ($s in $d.Sweeps) {
                foreach ($dir in (Resolve-WhpPath $s.Dir)) {
                    if (-not $dir.PSIsContainer -or -not (Test-WhpSafeSweepDir $dir.FullName)) { continue }
                    $r = [Whp.Fs]::Sweep($dir.FullName, [string[]]$s.Pat, [bool]$s.Rec, 0, 1)
                    $deleted += $r[0]; $bytes += $r[1]; $failed += $r[2]
                }
            }
        }
        $note = 'Cleaned'
        if ($failed -gt 0) { $note = "Cleaned; $failed item(s) in use or protected were skipped" }
        [pscustomobject]@{
            Id = $d.Id; Category = $d.Category; Item = $d.Name; Files = [long]$deleted
            SizeBytes = [long]$bytes; Size = $(if ($d.Special -in 'dns', 'mru') { '-' } else { Format-WhpSize $bytes })
            Note = $note; Selected = $false
        }
    }
    [Whp.Fs]::Secure = $false
}

function Invoke-WhpAutoClean {
    $ids = @(Get-WhpJunkDefs | Where-Object { $_.On } | ForEach-Object { $_.Id })
    $res = @(Clear-WhpJunk -Ids $ids)
    $bytes = ($res | Measure-Object SizeBytes -Sum).Sum
    $files = ($res | Measure-Object Files -Sum).Sum
    $line = '{0}  Automatic clean removed {1} file(s), freed {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $files, (Format-WhpSize $bytes)
    Add-Content -LiteralPath (Join-Path $script:DataDir 'clean.log') -Value $line -Encoding UTF8
    $line
}

# ---------------------------------------------------------------- registry

function Get-WhpRegistryIssues {
    $new = {
        param($Type, $Kind, $Key, $ValueName, $Detail)
        [pscustomobject]@{ Type = $Type; Key = $Key; Detail = $Detail; Kind = $Kind; ValueName = $ValueName; Selected = $true }
    }
    $cv = 'Microsoft\Windows\CurrentVersion'
    $runKeys = @(
        @{ Run = "HKCU:\Software\$cv\Run"; Approved = "HKCU:\Software\$cv\Explorer\StartupApproved\Run" },
        @{ Run = "HKLM:\SOFTWARE\$cv\Run"; Approved = "HKLM:\SOFTWARE\$cv\Explorer\StartupApproved\Run" },
        @{ Run = "HKLM:\SOFTWARE\WOW6432Node\$cv\Run"; Approved = "HKLM:\SOFTWARE\$cv\Explorer\StartupApproved\Run32" })

    Set-WhpStatus 'Checking application paths'
    foreach ($hive in "HKLM:\SOFTWARE\$cv\App Paths", "HKCU:\Software\$cv\App Paths") {
        foreach ($k in (Get-ChildItem -LiteralPath $hive -ErrorAction SilentlyContinue)) {
            $exe = Get-WhpExePath ([string]$k.GetValue(''))
            if ($exe -and (Test-WhpMissing $exe)) { & $new 'Missing application path' 'Key' $k.Name '' "Program not found: $exe" }
        }
    }

    Set-WhpStatus 'Checking startup entries'
    foreach ($r in $runKeys) {
        $k = Get-Item -LiteralPath $r.Run -ErrorAction SilentlyContinue
        if (-not $k) { continue }
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            $exe = Get-WhpExePath ([string]$k.GetValue($n))
            if ($exe -and (Test-WhpMissing $exe)) { & $new 'Startup entry for missing program' 'Value' $k.Name $n "$n -> $exe" }
        }
    }

    Set-WhpStatus 'Checking shared DLLs'
    $k = Get-Item -LiteralPath "HKLM:\SOFTWARE\$cv\SharedDLLs" -ErrorAction SilentlyContinue
    if ($k) {
        foreach ($n in $k.GetValueNames()) {
            if ($n -and $n.Length -gt 3 -and $n[1] -eq ':' -and (Test-WhpMissing $n)) { & $new 'Missing shared DLL' 'Value' $k.Name $n $n }
        }
    }

    Set-WhpStatus 'Checking MUI cache'
    $k = Get-Item -LiteralPath 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache' -ErrorAction SilentlyContinue
    if ($k) {
        foreach ($n in $k.GetValueNames()) {
            if ($n -match '^([A-Za-z]:\\.*)\.(FriendlyAppName|ApplicationCompany)$') {
                $file = $Matches[1]
                if (Test-WhpMissing $file) { & $new 'Obsolete MUI cache entry' 'Value' $k.Name $n $file }
            }
        }
    }

    Set-WhpStatus 'Checking uninstall entries'
    foreach ($hive in "HKLM:\SOFTWARE\$cv\Uninstall", "HKLM:\SOFTWARE\WOW6432Node\$cv\Uninstall", "HKCU:\Software\$cv\Uninstall") {
        foreach ($k in (Get-ChildItem -LiteralPath $hive -ErrorAction SilentlyContinue)) {
            $name = [string]$k.GetValue('DisplayName')
            if (-not $name) { continue }
            $exe = Get-WhpExePath ([string]$k.GetValue('UninstallString'))
            if (-not $exe -or -not (Test-WhpMissing $exe)) { continue }
            $loc = ([string]$k.GetValue('InstallLocation')).Trim('"', ' ')
            if ($loc -and (Test-Path -LiteralPath $loc -ErrorAction SilentlyContinue)) { continue }
            & $new 'Orphaned uninstall entry' 'Key' $k.Name '' "$name (uninstaller not found: $exe)"
        }
    }

    Set-WhpStatus 'Checking installer folders'
    $k = Get-Item -LiteralPath "HKLM:\SOFTWARE\$cv\Installer\Folders" -ErrorAction SilentlyContinue
    if ($k) {
        foreach ($n in $k.GetValueNames()) {
            if ($n -and $n.Length -gt 3 -and $n[1] -eq ':' -and (Test-WhpMissing $n.TrimEnd('\'))) { & $new 'Missing installer folder' 'Value' $k.Name $n $n }
        }
    }

    Set-WhpStatus 'Checking fonts'
    foreach ($path in 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts', 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts') {
        $k = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if (-not $k) { continue }
        foreach ($n in $k.GetValueNames()) {
            $file = [string]$k.GetValue($n)
            if ($file.Length -gt 3 -and $file[1] -eq ':' -and (Test-WhpMissing $file)) { & $new 'Font with missing file' 'Value' $k.Name $n "$n -> $file" }
        }
    }

    Set-WhpStatus 'Checking help files'
    foreach ($path in 'HKLM:\SOFTWARE\Microsoft\Windows\Help', 'HKLM:\SOFTWARE\Microsoft\Windows\HTML Help') {
        $k = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if (-not $k) { continue }
        foreach ($n in $k.GetValueNames()) {
            $dir = [Environment]::ExpandEnvironmentVariables([string]$k.GetValue($n))
            if (-not $n -or $dir.Length -lt 3 -or $dir[1] -ne ':') { continue }
            $file = Join-Path $dir $n
            if (Test-WhpMissing $file) { & $new 'Missing help file' 'Value' $k.Name $n $file }
        }
    }

    Set-WhpStatus 'Checking firewall rules'
    $k = Get-Item -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules' -ErrorAction SilentlyContinue
    if ($k) {
        foreach ($n in $k.GetValueNames()) {
            $rule = [string]$k.GetValue($n)
            if ($rule -notmatch '\|App=([^|]+)\|') { continue }
            $exe = [Environment]::ExpandEnvironmentVariables($Matches[1])
            if ($exe.Length -lt 4 -or $exe[1] -ne ':' -or -not (Test-WhpMissing $exe)) { continue }
            $label = $n
            if ($rule -match '\|Name=([^|@][^|]*)\|') { $label = $Matches[1] }
            & $new 'Firewall rule for missing program' 'Value' $k.Name $n "$label -> $exe"
        }
    }

    Set-WhpStatus 'Checking COM components'
    foreach ($root in 'HKEY_CURRENT_USER\Software\Classes\CLSID', 'HKEY_LOCAL_MACHINE\SOFTWARE\Classes\CLSID') {
        $base = Get-Item -LiteralPath "Registry::$root" -ErrorAction SilentlyContinue
        if (-not $base) { continue }
        foreach ($sub in $base.GetSubKeyNames()) {
            foreach ($srv in 'InprocServer32', 'LocalServer32') {
                $exe = $null
                try {
                    $sk = $base.OpenSubKey("$sub\$srv")
                    if ($sk) { $exe = Get-WhpExePath ([string]$sk.GetValue('')); $sk.Close() }
                } catch { }
                if ($exe -and (Test-WhpMissing $exe)) { & $new 'COM component with missing file' 'Key' "$root\$sub" '' $exe; break }
            }
        }
    }
}

function Repair-WhpRegistry {
    param($Issues)
    $dir = Join-Path $script:DataDir ('RegBackups\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $n = 0; $backedUp = @{}
    foreach ($i in $Issues) {
        $key = [string]$i.Key
        if (-not $backedUp.ContainsKey($key)) { $n++; $backedUp[$key] = (Backup-WhpRegKey $key $dir $n) }
        $result = 'Skipped: could not back up the key'
        if ($backedUp[$key]) {
            try {
                if ($i.Kind -eq 'Key') { Remove-Item -LiteralPath "Registry::$key" -Recurse -Force -ErrorAction Stop }
                else { Remove-ItemProperty -LiteralPath "Registry::$key" -Name ([string]$i.ValueName) -Force -ErrorAction Stop }
                $result = 'Fixed (backup saved)'
            } catch {
                $result = 'Failed: ' + $_.Exception.Message
            }
        }
        [pscustomobject]@{ Type = [string]$i.Type; Key = $key; Detail = $result; Kind = [string]$i.Kind; ValueName = [string]$i.ValueName; Selected = $false }
    }
}

function New-WhpRestorePoint {
    if (-not (Test-WhpAdmin)) { return 'Creating a restore point needs administrator rights. Use "Restart as administrator".' }
    try {
        Checkpoint-Computer -Description 'WindowsHelperPro' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningVariable w -WarningAction SilentlyContinue
        if ($w) { return [string]$w[0] }
        'Restore point created.'
    } catch { 'Could not create a restore point: ' + $_.Exception.Message }
}

# ---------------------------------------------------------------- startup

function Get-WhpApprovedState([string]$ApprovedKey, [string]$Name) {
    $k = Get-Item -LiteralPath $ApprovedKey -ErrorAction SilentlyContinue
    if (-not $k) { return 'Enabled' }
    $v = $k.GetValue($Name)
    if ($v -is [byte[]] -and $v.Length -gt 0 -and ($v[0] % 2) -eq 1) { 'Disabled' } else { 'Enabled' }
}

function Get-WhpStartup {
    $cv = 'Microsoft\Windows\CurrentVersion'
    $regs = @(
        @{ Key = "HKCU:\Software\$cv\Run"; Approved = "HKCU:\Software\$cv\Explorer\StartupApproved\Run"; Loc = 'Registry (this user)' },
        @{ Key = "HKLM:\SOFTWARE\$cv\Run"; Approved = "HKLM:\SOFTWARE\$cv\Explorer\StartupApproved\Run"; Loc = 'Registry (all users)' },
        @{ Key = "HKLM:\SOFTWARE\WOW6432Node\$cv\Run"; Approved = "HKLM:\SOFTWARE\$cv\Explorer\StartupApproved\Run32"; Loc = 'Registry (all users, 32-bit)' }
    )
    foreach ($s in $regs) {
        $k = Get-Item -LiteralPath $s.Key -ErrorAction SilentlyContinue
        if (-not $k) { continue }
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            [pscustomobject]@{
                Name = $n; Status = (Get-WhpApprovedState $s.Approved $n); Location = $s.Loc
                Command = [string]$k.GetValue($n); Kind = 'Startup'; ApprovedKey = $s.Approved; ValueName = $n; Selected = $false
            }
        }
    }
    $folders = @(
        @{ Dir = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"; Approved = "HKCU:\Software\$cv\Explorer\StartupApproved\StartupFolder"; Loc = 'Startup folder (this user)' },
        @{ Dir = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup"; Approved = "HKLM:\SOFTWARE\$cv\Explorer\StartupApproved\StartupFolder"; Loc = 'Startup folder (all users)' }
    )
    foreach ($s in $folders) {
        foreach ($f in (Get-ChildItem -LiteralPath $s.Dir -File -ErrorAction SilentlyContinue)) {
            if ($f.Name -eq 'desktop.ini') { continue }
            [pscustomobject]@{
                Name = $f.BaseName; Status = (Get-WhpApprovedState $s.Approved $f.Name); Location = $s.Loc
                Command = $f.FullName; Kind = 'Startup'; ApprovedKey = $s.Approved; ValueName = $f.Name; Selected = $false
            }
        }
    }
}

# Uses the same StartupApproved mechanism as Task Manager, so changes are fully reversible.
function Set-WhpStartup {
    param($Items, [bool]$Enable)
    foreach ($i in $Items) {
        $key = [string]$i.ApprovedKey
        try {
            if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force -ErrorAction Stop | Out-Null }
            $bytes = New-Object byte[] 12
            if ($Enable) { $bytes[0] = 2 }
            else {
                $bytes[0] = 3
                [BitConverter]::GetBytes([DateTime]::UtcNow.ToFileTimeUtc()).CopyTo($bytes, 4)
            }
            Set-ItemProperty -LiteralPath $key -Name ([string]$i.ValueName) -Value $bytes -Type Binary -ErrorAction Stop
        } catch {
            Write-Error ("{0}: {1}" -f $i.Name, $_.Exception.Message)
        }
    }
}

# ---------------------------------------------------------------- installed apps

function Get-WhpApps {
    $cv = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
    $seen = @{}
    $rows = foreach ($a in (Get-ItemProperty -Path "HKLM:\SOFTWARE\$cv", "HKLM:\SOFTWARE\WOW6432Node\$cv", "HKCU:\Software\$cv" -ErrorAction SilentlyContinue)) {
        if (-not $a.DisplayName -or $a.SystemComponent -eq 1 -or $a.ParentKeyName -or -not $a.UninstallString) { continue }
        $id = "$($a.DisplayName)|$($a.DisplayVersion)"
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = 1
        $bytes = 0.0
        try { $bytes = [double]$a.EstimatedSize * 1024 } catch { }
        $date = ''
        if ("$($a.InstallDate)" -match '^(\d{4})(\d{2})(\d{2})$') { $date = "$($Matches[1])-$($Matches[2])-$($Matches[3])" }
        [pscustomobject]@{
            Type = 'Desktop app'; Name = [string]$a.DisplayName; Version = [string]$a.DisplayVersion; Publisher = [string]$a.Publisher
            SizeBytes = $bytes; Size = $(if ($bytes -gt 0) { Format-WhpSize $bytes } else { '' })
            Installed = $date; Uninstall = [string]$a.UninstallString
            InstallLocation = ([string]$a.InstallLocation).Trim('"', ' '); KeyPath = ([string]$a.PSPath -replace '^.*?::', ''); Selected = $false
        }
    }
    $rows | Sort-Object Name
}

# ---------------------------------------------------------------- software updates (winget)

function ConvertFrom-WhpWinget([string[]]$Lines) {
    $starts = $null
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $line = @(($Lines[$i] -split "`r") | Where-Object { $_.Trim() }) | Select-Object -Last 1
        if ($null -eq $line) { $line = '' }
        $next = ''
        if ($i + 1 -lt $Lines.Count) { $next = $Lines[$i + 1].Trim() }
        if ($next -match '^-{10,}$') {
            $starts = @([regex]::Matches($line, '\S+') | ForEach-Object { $_.Index })
            $i++
            continue
        }
        if (-not $starts -or $starts.Count -lt 4) { continue }
        if ($line.Length -le $starts[2]) { $starts = $null; continue }
        $cells = @()
        for ($c = 0; $c -lt $starts.Count; $c++) {
            $from = $starts[$c]
            $to = $line.Length
            if ($c + 1 -lt $starts.Count) { $to = [math]::Min($starts[$c + 1], $line.Length) }
            if ($from -ge $line.Length) { $cells += '' } else { $cells += $line.Substring($from, $to - $from).Trim() }
        }
        [pscustomobject]@{ Name = $cells[0]; Id = $cells[1]; Version = $cells[2]; Available = $cells[3]; Status = 'Update available'; Selected = $false }
    }
}

function Get-WhpUpdates {
    $msg = { param($t) [pscustomobject]@{ Name = $t; Id = ''; Version = ''; Available = ''; Status = ''; Selected = $false } }
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        return (& $msg 'winget (App Installer) is not installed. Get it from the Microsoft Store to enable software updates.')
    }
    Set-WhpStatus 'Asking winget for available updates'
    try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
    $lines = @(& winget.exe upgrade --include-unknown --disable-interactivity 2>$null | ForEach-Object { [string]$_ })
    $rows = @(ConvertFrom-WhpWinget $lines)
    if ($rows.Count -eq 0) {
        $text = (@($lines | Where-Object { $_.Trim() -and $_ -notmatch '^[\s\-\\\|/]+$' }) | Select-Object -Last 1)
        if (-not $text) { $text = 'All software is up to date.' }
        return (& $msg ([string]$text).Trim())
    }
    $rows
}

function Install-WhpUpdates {
    param($Items)
    foreach ($i in $Items) {
        if (-not $i.Id) { continue }
        Set-WhpStatus "Updating $($i.Name)"
        & winget.exe upgrade --id ([string]$i.Id) --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>$null | Out-Null
        $status = 'Updated'
        if ($LASTEXITCODE -ne 0) { $status = 'Failed (winget code {0})' -f $LASTEXITCODE }
        [pscustomobject]@{ Name = [string]$i.Name; Id = [string]$i.Id; Version = [string]$i.Version; Available = [string]$i.Available; Status = $status; Selected = $false }
    }
}

# ---------------------------------------------------------------- drivers

function Get-WhpDrivers {
    Set-WhpStatus 'Listing installed drivers'
    $seen = @{}
    $rows = foreach ($d in (Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue)) {
        if (-not $d.DeviceName -or -not $d.DriverVersion -or $d.DriverProviderName -eq 'Microsoft') { continue }
        $id = "$($d.DeviceName)|$($d.DriverVersion)"
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = 1
        $date = ''; $status = 'Installed'
        if ($d.DriverDate) {
            $date = $d.DriverDate.ToString('yyyy-MM-dd')
            if ($d.DriverDate -lt (Get-Date).AddYears(-3)) { $status = 'Over 3 years old' }
        }
        [pscustomobject]@{ Name = [string]$d.DeviceName; Provider = [string]$d.DriverProviderName; Version = [string]$d.DriverVersion; Date = $date; Status = $status; Id = ''; Selected = $false }
    }
    $rows | Sort-Object Date
}

function Get-WhpDriverUpdates {
    Set-WhpStatus 'Searching Windows Update for newer drivers (this can take a minute)'
    try {
        $session = New-Object -ComObject Microsoft.Update.Session
        $result = $session.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Driver'")
    } catch {
        return [pscustomobject]@{ Name = 'Windows Update search failed: ' + $_.Exception.Message; Provider = ''; Version = ''; Date = ''; Status = ''; Id = ''; Selected = $false }
    }
    if ($result.Updates.Count -eq 0) {
        return [pscustomobject]@{ Name = 'Windows Update has no newer drivers for this PC.'; Provider = ''; Version = ''; Date = ''; Status = 'Up to date'; Id = ''; Selected = $false }
    }
    foreach ($u in $result.Updates) {
        $date = ''
        try { $date = ([datetime]$u.DriverVerDate).ToString('yyyy-MM-dd') } catch { }
        [pscustomobject]@{ Name = [string]$u.Title; Provider = [string]$u.DriverProvider; Version = [string]$u.DriverModel; Date = $date; Status = 'Update available'; Id = [string]$u.Identity.UpdateID; Selected = $true }
    }
}

function Install-WhpDriverUpdates {
    param([string[]]$Ids)
    $row = { param($n, $s) [pscustomobject]@{ Name = $n; Provider = ''; Version = ''; Date = ''; Status = $s; Id = ''; Selected = $false } }
    if (-not (Test-WhpAdmin)) { return (& $row 'Installing drivers needs administrator rights. Use "Restart as administrator".' 'Not installed') }
    try {
        $session = New-Object -ComObject Microsoft.Update.Session
        $found = $session.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Driver'")
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in $found.Updates) {
            if ($Ids -contains [string]$u.Identity.UpdateID) {
                if (-not $u.EulaAccepted) { $u.AcceptEula() }
                [void]$coll.Add($u)
            }
        }
        if ($coll.Count -eq 0) { return (& $row 'The selected updates are no longer offered.' '') }
        Set-WhpStatus "Downloading $($coll.Count) driver update(s)"
        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
        Set-WhpStatus "Installing $($coll.Count) driver update(s)"
        $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
        $res = $inst.Install()
        for ($n = 0; $n -lt $coll.Count; $n++) {
            $code = $res.GetUpdateResult($n).ResultCode
            $s = 'Failed'
            if ($code -eq 2) { $s = 'Installed' } elseif ($code -eq 3) { $s = 'Installed with warnings' }
            & $row ([string]$coll.Item($n).Title) $s
        }
        if ($res.RebootRequired) { & $row 'Restart Windows to finish installing the drivers.' 'Restart needed' }
    } catch {
        & $row ('Driver installation failed: ' + $_.Exception.Message) 'Failed'
    }
}

# ---------------------------------------------------------------- disk analyzer / duplicates

function Get-WhpDiskUsage {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { Write-Error "Folder not found: $Path"; return }
    $entries = [Whp.Fs]::Usage($Path, 25, $global:Sync)
    $total = 0.0
    foreach ($e in $entries) { if ($e.Kind -eq 'Folder' -or $e.Kind -eq 'File') { $total += $e.Size } }
    foreach ($e in $entries) {
        $pct = 0.0
        if ($total -gt 0) { $pct = [math]::Round(100 * $e.Size / $total, 1) }
        $isType = ($e.Kind -eq 'File type')
        [pscustomobject]@{
            Kind = $e.Kind; Name = $(if ($isType) { $e.Path } else { [IO.Path]::GetFileName($e.Path) })
            SizeBytes = [double]$e.Size; Size = (Format-WhpSize $e.Size)
            SharePct = $pct; Share = "$pct %"; Files = [double]$e.Files; Path = $(if ($isType) { '' } else { $e.Path }); Selected = $false
        }
    }
}

function Get-WhpDuplicates {
    param([string]$Path, [string]$Mode = 'Same content', [long]$MinSize = 262144)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { Write-Error "Folder not found: $Path"; return }
    $m = 0
    if ($Mode -eq 'Same name and size') { $m = 1 } elseif ($Mode -eq 'Same name') { $m = 2 }
    foreach ($e in [Whp.Fs]::Duplicates($Path, $MinSize, $m, $global:Sync)) {
        [pscustomobject]@{
            Group = $e.Group; Name = [IO.Path]::GetFileName($e.Path); SizeBytes = [double]$e.Size; Size = (Format-WhpSize $e.Size)
            Modified = $e.Modified.ToString('yyyy-MM-dd HH:mm'); Path = $e.Path; Selected = $false
        }
    }
}

# Sends files to the Recycle Bin (recoverable). Returns the paths that were removed.
function Remove-WhpToRecycle {
    param([string[]]$Paths)
    Add-Type -AssemblyName Microsoft.VisualBasic
    foreach ($p in $Paths) {
        Set-WhpStatus "Recycling $p"
        try {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p, 'OnlyErrorDialogs', 'SendToRecycleBin')
            $p
        } catch { Write-Error ("{0}: {1}" -f $p, $_.Exception.Message) }
    }
}

# ---------------------------------------------------------------- performance

function Read-WhpJsonList([string]$Name) {
    $file = Join-Path $script:DataDir $Name
    if (Test-Path -LiteralPath $file) {
        # ConvertFrom-Json hands back a JSON array as one object; assign it first so it is unrolled properly.
        try {
            $data = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            return @($data | ForEach-Object { $_ })
        } catch { }
    }
    @()
}

function Write-WhpJsonList([string]$Name, $List) {
    $file = Join-Path $script:DataDir $Name
    $list = @($List | Where-Object { $_ })
    if ($list.Count -eq 0) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    else { ConvertTo-Json -InputObject $list -Depth 4 | Set-Content -LiteralPath $file -Encoding UTF8 }
}

function Get-WhpSlept { @(Read-WhpJsonList 'slept.json' | ForEach-Object { [string]$_ }) }
function Set-WhpSlept($Names) { Write-WhpJsonList 'slept.json' @($Names | Select-Object -Unique) }

# Frozen apps: [{ Name, Pids }]. They are thawed when brought to the foreground, on "wake", and on exit.
function Get-WhpSleeping { @(Read-WhpJsonList 'sleeping.json') }

$script:NeverFreeze = 'explorer', 'dwm', 'csrss', 'winlogon', 'sihost', 'ctfmon', 'fontdrvhost', 'taskhostw', 'svchost', 'System', 'Idle',
    'conhost', 'ShellExperienceHost', 'StartMenuExperienceHost', 'SearchHost', 'RuntimeBroker', 'TextInputHost', 'LockApp', 'smartscreen',
    'SecurityHealthSystray', 'powershell', 'WindowsHelperPro', 'ApplicationFrameHost', 'lsass', 'services', 'wininit', 'smss', 'audiodg'

# Only ordinary programs can be frozen: nothing on the block list, nothing that lives in the Windows folder,
# and nothing whose location cannot be read (protected system processes).
function Test-WhpFreezable($Process) {
    if ($script:NeverFreeze -contains $Process.Name) { return $false }
    $path = $null
    try { $path = $Process.Path } catch { }
    if (-not $path -or $path -like "$env:WINDIR\*") { return $false }
    $true
}

function Suspend-WhpApps {
    param([string[]]$Names)
    $list = @(Get-WhpSleeping)
    $session = (Get-Process -Id $PID).SessionId
    foreach ($n in $Names) {
        if ($script:NeverFreeze -contains $n) { Write-Error "$n is part of Windows and cannot be put to sleep."; continue }
        if (@($list | Where-Object { $_.Name -eq $n }).Count) { continue }
        $pids = @()
        foreach ($p in (Get-Process -Name $n -ErrorAction SilentlyContinue)) {
            if ($p.SessionId -ne $session -or $p.Id -eq $PID -or -not (Test-WhpFreezable $p)) { continue }
            if ([Whp.Native]::Freeze($p.Id, $false)) { $pids += [int]$p.Id }
        }
        if ($pids.Count -eq 0) { Write-Error "$n could not be put to sleep (access denied or not running)."; continue }
        $list += [pscustomobject]@{ Name = $n; Pids = $pids }
    }
    Write-WhpJsonList 'sleeping.json' $list
}

# Thaws everything, one app by name, or the app that owns the given process id.
function Resume-WhpApps {
    param([string]$Name, [int]$ProcId)
    # Windows reports process 0 when no window has the focus. That must not be read as "wake everything".
    if ($PSBoundParameters.ContainsKey('ProcId') -and $ProcId -le 0) { return }
    $file = Join-Path $script:DataDir 'sleeping.json'
    if (-not (Test-Path -LiteralPath $file)) { return }
    $left = @()
    foreach ($s in (Get-WhpSleeping)) {
        $match = (-not $Name -and -not $ProcId) -or ($Name -and $s.Name -eq $Name) -or ($ProcId -and @($s.Pids) -contains $ProcId)
        if (-not $match) { $left += $s; continue }
        foreach ($id in @($s.Pids)) { [void][Whp.Native]::Freeze([int]$id, $true) }
    }
    Write-WhpJsonList 'sleeping.json' $left
}

function Get-WhpPerformance {
    Set-WhpStatus 'Looking at background services and apps'
    $mem = @{}
    $procs = @(Get-Process -ErrorAction SilentlyContinue)
    foreach ($p in $procs) { $mem[[int]$p.Id] = $p.WorkingSet64 }
    $slept = @(Get-WhpSlept)
    $frozen = @{}
    foreach ($s in (Get-WhpSleeping)) { $frozen[[string]$s.Name] = 1 }

    foreach ($s in (Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State='Running'" -ErrorAction SilentlyContinue)) {
        $exe = Get-WhpExePath $s.PathName
        if (-not $exe -or $exe -like "$env:WINDIR\*") { continue }
        $company = ''
        try { $company = [string](Get-Item -LiteralPath $exe -ErrorAction Stop).VersionInfo.CompanyName } catch { }
        if ($company -match 'Microsoft') { continue }
        $mb = 0.0
        if ($mem.ContainsKey([int]$s.ProcessId)) { $mb = [math]::Round($mem[[int]$s.ProcessId] / 1MB, 1) }
        [pscustomobject]@{ Kind = 'Service'; Name = [string]$s.DisplayName; Detail = $company; MemoryMB = $mb; Memory = "$mb MB"; Status = 'Always running'; Id = [string]$s.Name; Selected = $false }
    }
    foreach ($n in $slept) {
        $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
        if ($svc) {
            [pscustomobject]@{ Kind = 'Service'; Name = [string]$svc.DisplayName; Detail = 'Stopped; starts only when needed'; MemoryMB = 0.0; Memory = ''; Status = 'Sleeping'; Id = [string]$n; Selected = $false }
        }
    }
    $groups = $procs | Where-Object { $_.SessionId -ne 0 -and $_.Id -ne $PID -and (Test-WhpFreezable $_) } | Group-Object Name
    $apps = foreach ($g in $groups) {
        $bytes = ($g.Group | Measure-Object WorkingSet64 -Sum).Sum
        $desc = ''
        try { $desc = [string]$g.Group[0].Description } catch { }
        $mb = [math]::Round($bytes / 1MB, 1)
        $state = 'Running'
        if ($frozen.ContainsKey($g.Name)) { $state = 'Sleeping' }
        [pscustomobject]@{ Kind = 'App'; Name = [string]$g.Name; Detail = ("{0} ({1} process{2})" -f $desc, $g.Count, $(if ($g.Count -eq 1) { '' } else { 'es' })).Trim()
            MemoryMB = $mb; Memory = "$mb MB"; Status = $state; Id = [string]$g.Name; Selected = $false }
    }
    $sorted = @($apps | Sort-Object MemoryMB -Descending)
    $sorted | Where-Object { $_.Status -eq 'Sleeping' }
    $sorted | Where-Object { $_.Status -ne 'Sleeping' } | Select-Object -First 20
}

# Services are stopped and set to start on demand. Apps are frozen in place (nothing is closed).
function Invoke-WhpSleep {
    param($Items)
    $slept = @(Get-WhpSlept)
    $apps = @()
    foreach ($i in $Items) {
        if ($i.Status -eq 'Sleeping') { continue }
        if ($i.Kind -eq 'Service') {
            try {
                Stop-Service -Name ([string]$i.Id) -Force -ErrorAction Stop
                Set-Service -Name ([string]$i.Id) -StartupType Manual -ErrorAction Stop
                $slept += [string]$i.Id
            } catch { Write-Error ("{0}: {1}" -f $i.Name, $_.Exception.Message) }
        } else { $apps += [string]$i.Id }
    }
    Set-WhpSlept $slept
    if ($apps.Count) { Suspend-WhpApps -Names $apps }
}

function Resume-WhpServices {
    $left = @()
    foreach ($n in (Get-WhpSlept)) {
        try {
            Set-Service -Name $n -StartupType Automatic -ErrorAction Stop
            Start-Service -Name $n -ErrorAction Stop
        } catch { $left += $n; Write-Error ("{0}: {1}" -f $n, $_.Exception.Message) }
    }
    Set-WhpSlept $left
}

# ---------------------------------------------------------------- drives / schedule / health

function Get-WhpDrives {
    foreach ($d in (Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue)) {
        $pct = 0.0
        if ($d.Size -gt 0) { $pct = [math]::Round(100 * $d.FreeSpace / $d.Size, 1) }
        $role = ''
        if ($d.DeviceID -ieq $env:SystemDrive) { $role = 'Windows drive' }
        [pscustomobject]@{ Drive = [string]$d.DeviceID; Label = [string]$d.VolumeName; FileSystem = [string]$d.FileSystem; Size = (Format-WhpSize $d.Size); Free = (Format-WhpSize $d.FreeSpace); FreePct = "$pct %"; Role = $role; FreeValue = $pct; Selected = $false }
    }
}

function Get-WhpSchedule {
    $row = { param($s, $v) [pscustomobject]@{ Setting = $s; Value = [string]$v; Selected = $false } }
    $t = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
    if (-not $t) {
        & $row 'Scheduled cleaning' 'Off'
    } else {
        $info = $t | Get-ScheduledTaskInfo -ErrorAction SilentlyContinue
        $trigger = ($t.Triggers | ForEach-Object { $_.CimClass.CimClassName -replace '^MSFT_Task', '' -replace 'Trigger$', '' }) -join ', '
        & $row 'Scheduled cleaning' "On ($($t.State))"
        & $row 'Runs' $trigger
        if ($info) {
            if ($info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { & $row 'Last run' $info.LastRunTime.ToString('yyyy-MM-dd HH:mm') }
            if ($info.NextRunTime) { & $row 'Next run' $info.NextRunTime.ToString('yyyy-MM-dd HH:mm') }
        }
    }
    & $row 'What it cleans' 'The items ticked by default in Cleaner (temp files, caches, error reports). Never history, cookies or the Recycle Bin.'
    $log = Join-Path $script:DataDir 'clean.log'
    if (Test-Path -LiteralPath $log) {
        foreach ($l in (Get-Content -LiteralPath $log -Tail 10)) { & $row 'Log' $l }
    }
}

function Set-WhpSchedule {
    param([string]$Frequency, [string]$ScriptPath)
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -AutoClean' -f $ScriptPath)
    switch ($Frequency) {
        'Weekly' { $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '12:00' }
        'At sign-in' { $trigger = New-ScheduledTaskTrigger -AtLogOn -User ([Security.Principal.WindowsIdentity]::GetCurrent().Name) }
        default { $trigger = New-ScheduledTaskTrigger -Daily -At '12:00' }
    }
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    try {
        Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger -Settings $settings -Description 'WindowsHelperPro scheduled junk cleaning' -Force -ErrorAction Stop | Out-Null
    } catch { Write-Error ('Could not create the schedule: ' + $_.Exception.Message) }
}

function Remove-WhpSchedule {
    if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
        try { Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop }
        catch { Write-Error ('Could not remove the schedule: ' + $_.Exception.Message) }
    }
}

# Total size of the default-on cleaner items (what an automatic clean would remove).
function Measure-WhpDefaultJunk {
    $junk = 0.0
    foreach ($d in (Get-WhpJunkDefs)) {
        if (-not $d.On) { continue }
        Set-WhpStatus "Analyzing $($d.Name)"
        $junk += (Measure-WhpDef $d)[1]
    }
    $junk
}

function Get-WhpHealth {
    $row = { param($a, $s, $f, $v) [pscustomobject]@{ Area = $a; Status = $s; Finding = [string]$f; Advice = [string]$v; Selected = $false } }

    Set-WhpStatus 'Reading system information'
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    & $row 'System' 'Info' ("{0} (build {1}), {2}" -f $os.Caption, $os.BuildNumber, ([string]$cpu.Name).Trim()) ''

    $usedPct = [math]::Round(100 * (1 - ($os.FreePhysicalMemory / $os.TotalVisibleMemorySize)))
    $ramGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    if ($usedPct -ge 85) { & $row 'Memory' 'Attention' "$usedPct % of $ramGb GB in use" 'Open Performance and put heavy apps to sleep.' }
    else { & $row 'Memory' 'Good' "$usedPct % of $ramGb GB in use" '' }

    $days = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
    if ($days -ge 7) { & $row 'Uptime' 'Attention' "Running for $days days" 'Restart Windows to apply updates and clear memory.' }
    else { & $row 'Uptime' 'Good' "Running for $days days" '' }

    foreach ($d in (Get-WhpDrives)) {
        $f = "{0} free of {1} ({2})" -f $d.Free, $d.Size, $d.FreePct
        if ($d.FreeValue -lt 15) { & $row "Drive $($d.Drive)" 'Attention' $f 'Low space. Run Cleaner, then Disk Analyzer to find what is large.' }
        else { & $row "Drive $($d.Drive)" 'Good' $f '' }
    }

    $junk = Measure-WhpDefaultJunk
    if ($junk -ge 1GB) { & $row 'Junk files' 'Attention' ("{0} can be removed safely" -f (Format-WhpSize $junk)) '"Fix safe issues" cleans this.' }
    else { & $row 'Junk files' 'Good' ("{0} can be removed safely" -f (Format-WhpSize $junk)) '' }

    Set-WhpStatus 'Checking startup programs'
    $on = @(Get-WhpStartup | Where-Object { $_.Status -eq 'Enabled' }).Count
    if ($on -gt 8) { & $row 'Startup' 'Attention' "$on programs start with Windows" 'Open Startup and disable the ones you do not need.' }
    else { & $row 'Startup' 'Good' "$on programs start with Windows" '' }

    $issues = @(Get-WhpRegistryIssues).Count
    if ($issues -gt 0) { & $row 'Registry' 'Info' "$issues leftover entries found" '"Fix safe issues" removes them (with a backup).' }
    else { & $row 'Registry' 'Good' 'No leftover entries found' '' }

    if (Test-WhpAdmin) { & $row 'Access' 'Good' 'Running as administrator' '' }
    else { & $row 'Access' 'Info' 'Running without administrator rights' 'System-wide items need "Restart as administrator".' }
}

# One-click fix: default junk clean plus registry leftovers (backed up). Returns a fresh health report.
function Invoke-WhpHealthFix {
    [void](Invoke-WhpAutoClean)
    $issues = @(Get-WhpRegistryIssues)
    if ($issues.Count) { Repair-WhpRegistry -Issues $issues | Out-Null }
    Get-WhpHealth
}

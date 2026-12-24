// WindowsHelperPro-Setup.exe - single-file, per-user installer (no administrator rights needed).
// The app files are embedded as resources. A copy of this exe is installed as Uninstall.exe.
//
//   WindowsHelperPro-Setup.exe                    interactive install
//   WindowsHelperPro-Setup.exe /S [/dir=<folder>] [/nodesktop]   silent install (accepts the license)
//   Uninstall.exe /uninstall [/S]                 uninstall
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

static class Setup
{
    public const string App = "WindowsHelperPro";
    public const string Version = "1.1.2";
    const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\WindowsHelperPro";
    static readonly string[] Payload = { "WindowsHelperPro.exe", "WindowsHelperPro.ps1", "Engine.psm1", "Extras.psm1", "WindowsHelperPro.ico", "LICENSE.txt", "NOTICE.txt" };

    // The setup window shows the same embedded files that get installed: the warning first, then the license.
    public static string LicenseText()
    {
        return ReadEmbedded("NOTICE.txt") + "\r\n\r\n" + ReadEmbedded("LICENSE.txt");
    }

    static string ReadEmbedded(string name)
    {
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (s == null) return name + " is missing from this installer.";
            using (StreamReader r = new StreamReader(s))
                return r.ReadToEnd().Replace("\r\n", "\n").TrimEnd('\n').Replace("\n", "\r\n");
        }
    }

    [DllImport("user32.dll")]
    static extern bool SetProcessDPIAware();

    [STAThread]
    static int Main(string[] args)
    {
        bool silent = false, uninstall = false, desktop = true;
        string dir = null, snapshot = null;
        foreach (string a in args)
        {
            string l = a.ToLowerInvariant();
            if (l == "/s" || l == "/silent") silent = true;
            else if (l == "/uninstall") uninstall = true;
            else if (l == "/nodesktop") desktop = false;
            else if (l.StartsWith("/dir=")) dir = a.Substring(5).Trim('"');
            else if (l.StartsWith("/snapshot=")) snapshot = a.Substring(10).Trim('"');
        }
        try { SetProcessDPIAware(); } catch { }
        Application.EnableVisualStyles();
        try
        {
            if (uninstall) return Uninstall(silent);
            if (silent) { Install(NormalizeDir(dir ?? DefaultDir()), desktop); return 0; }
            Application.Run(new SetupForm(snapshot));
            return 0;
        }
        catch (Exception ex)
        {
            if (!silent) MessageBox.Show(ex.Message, App + " Setup", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    public static string DefaultDir()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Programs\" + App);
    }

    // The app always lives in its own folder named WindowsHelperPro, so uninstall can never touch anything else.
    public static string NormalizeDir(string dir)
    {
        string full = Path.GetFullPath(dir.Trim()).TrimEnd('\\');
        if (!string.Equals(Path.GetFileName(full), App, StringComparison.OrdinalIgnoreCase)) full = Path.Combine(full, App);
        return full;
    }

    static string StartMenuLink()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), App + ".lnk");
    }

    static string DesktopLink()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), App + ".lnk");
    }

    static void Shortcut(string link, string target, string workDir)
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic s = shell.CreateShortcut(link);
        s.TargetPath = target;
        s.WorkingDirectory = workDir;
        s.Description = "Free PC cleanup and tune-up";
        s.IconLocation = target + ",0";
        s.Save();
    }

    static byte[] Embedded(string name)
    {
        using (Stream src = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (src == null) throw new InvalidOperationException("Setup is damaged: missing " + name);
            using (MemoryStream m = new MemoryStream()) { src.CopyTo(m); return m.ToArray(); }
        }
    }

    static bool SameContent(string path, byte[] data)
    {
        if (!File.Exists(path) || new FileInfo(path).Length != data.Length) return false;
        byte[] old;
        using (FileStream s = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (MemoryStream m = new MemoryStream()) { s.CopyTo(m); old = m.ToArray(); }
        if (old.Length != data.Length) return false;
        for (int i = 0; i < old.Length; i++) if (old[i] != data[i]) return false;
        return true;
    }

    public static string Install(string dir, bool desktop)
    {
        Directory.CreateDirectory(dir);
        Assembly asm = Assembly.GetExecutingAssembly();
        long bytes = 0;

        // Find out what has to change, and that it can be changed, before touching anything:
        // an update must never stop halfway and leave a mix of old and new files.
        Dictionary<string, byte[]> write = new Dictionary<string, byte[]>();
        foreach (string name in Payload)
        {
            byte[] data = Embedded(name);
            bytes += data.Length;
            string target = Path.Combine(dir, name);
            if (SameContent(target, data)) continue;
            if (File.Exists(target))
            {
                try { using (new FileStream(target, FileMode.Open, FileAccess.Write, FileShare.None)) { } }
                catch (IOException) { throw new IOException(name + " is in use. Close " + App + ", then run Setup again. Nothing was changed."); }
            }
            write[target] = data;
        }
        foreach (KeyValuePair<string, byte[]> f in write) File.WriteAllBytes(f.Key, f.Value);

        string self = asm.Location;
        string uninstaller = Path.Combine(dir, "Uninstall.exe");
        if (!string.Equals(self, uninstaller, StringComparison.OrdinalIgnoreCase)) File.Copy(self, uninstaller, true);
        bytes += new FileInfo(uninstaller).Length;

        string exe = Path.Combine(dir, "WindowsHelperPro.exe");
        Shortcut(StartMenuLink(), exe, dir);
        if (desktop) Shortcut(DesktopLink(), exe, dir);

        using (RegistryKey k = Registry.CurrentUser.CreateSubKey(UninstallKey))
        {
            k.SetValue("DisplayName", App);
            k.SetValue("DisplayVersion", Version);
            k.SetValue("Publisher", App);
            k.SetValue("InstallLocation", dir);
            k.SetValue("DisplayIcon", exe);
            k.SetValue("UninstallString", "\"" + uninstaller + "\" /uninstall");
            k.SetValue("QuietUninstallString", "\"" + uninstaller + "\" /uninstall /S");
            k.SetValue("EstimatedSize", (int)(bytes / 1024), RegistryValueKind.DWord);
            k.SetValue("NoModify", 1, RegistryValueKind.DWord);
            k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
        }
        return exe;
    }

    static int Uninstall(bool silent)
    {
        string self = Assembly.GetExecutingAssembly().Location;
        string dir = Path.GetDirectoryName(self);
        if (!File.Exists(Path.Combine(dir, "WindowsHelperPro.ps1")))
        {
            dir = null;
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(UninstallKey))
                if (k != null) dir = k.GetValue("InstallLocation") as string;
        }
        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir))
        {
            if (!silent) MessageBox.Show(App + " is not installed.", App, MessageBoxButtons.OK, MessageBoxIcon.Information);
            return 1;
        }
        if (!silent && MessageBox.Show("Remove " + App + " from this PC?\n\nRegistry backups and logs in your profile are kept.",
                "Uninstall " + App, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return 2;

        // Tray monitor: ask it to stop (it wakes any sleeping apps on the way out) and remove its sign-in entry.
        try
        {
            using (System.Threading.EventWaitHandle stop = System.Threading.EventWaitHandle.OpenExisting(@"Local\WindowsHelperProMonitorStop"))
                stop.Set();
            System.Threading.Thread.Sleep(2500);
        }
        catch { }
        try
        {
            using (RegistryKey run = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", true))
                if (run != null) run.DeleteValue("WindowsHelperPro Monitor", false);
        }
        catch { }

        // Scheduled cleaning task, if the user turned it on.
        try
        {
            ProcessStartInfo t = new ProcessStartInfo("schtasks.exe", "/delete /tn \"WindowsHelperPro AutoClean\" /f");
            t.UseShellExecute = false; t.CreateNoWindow = true;
            using (Process p = Process.Start(t)) p.WaitForExit(15000);
        }
        catch { }

        foreach (string link in new string[] { StartMenuLink(), DesktopLink() })
            try { File.Delete(link); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree(UninstallKey, false); } catch { }

        // Only the files Setup put there are deleted; the folder goes only if it ends up empty.
        foreach (string name in Payload)
            try { File.Delete(Path.Combine(dir, name)); } catch { }

        // Shown before the clean-up below is started: this exe cannot be deleted while its message is still open.
        if (!silent) MessageBox.Show(App + " was removed.", App, MessageBoxButtons.OK, MessageBoxIcon.Information);

        string uninstaller = Path.Combine(dir, "Uninstall.exe");
        string cmd ="/c ping 127.0.0.1 -n 3 >nul & del /q \"" + uninstaller + "\" & rmdir \"" + dir + "\"";
        ProcessStartInfo c = new ProcessStartInfo("cmd.exe", cmd);
        c.UseShellExecute = false; c.CreateNoWindow = true; c.WorkingDirectory = Path.GetTempPath();
        Process.Start(c);
        return 0;
    }
}

class SetupForm : Form
{
    TextBox path;
    CheckBox desktop, launch, accept;
    Button install;
    string snapshot;

    public SetupForm(string snapshotPath)
    {
        snapshot = snapshotPath;
        SuspendLayout();
        Text = Setup.App + " Setup";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false; MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(540, 500);
        BackColor = Color.White;
        Font = new Font("Segoe UI", 9f);
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        Panel head = new Panel();
        head.BackColor = Color.FromArgb(21, 34, 56);
        head.SetBounds(0, 0, 540, 84);
        Label title = new Label();
        title.Text = Setup.App;
        title.ForeColor = Color.White;
        title.Font = new Font("Segoe UI Semibold", 16f);
        title.SetBounds(22, 14, 480, 34);
        Label sub = new Label();
        sub.Text = "Free PC cleanup and tune-up  -  version " + Setup.Version;
        sub.ForeColor = Color.FromArgb(143, 160, 188);
        sub.SetBounds(24, 50, 480, 20);
        head.Controls.Add(title); head.Controls.Add(sub);

        Label info = new Label();
        info.Text = "Setup installs " + Setup.App + " for your Windows account only. Administrator rights are not needed, and it can be removed any time from Settings > Apps.";
        info.SetBounds(24, 98, 492, 38);

        Label licLabel = new Label();
        licLabel.Text = "License and warranty - this tool deletes files and changes Windows settings:";
        licLabel.SetBounds(24, 142, 492, 18);
        TextBox licBox = new TextBox();
        licBox.Multiline = true; licBox.ReadOnly = true; licBox.ScrollBars = ScrollBars.Vertical;
        licBox.BackColor = Color.FromArgb(247, 249, 251);
        licBox.Font = new Font("Consolas", 8.25f);
        licBox.Text = Setup.LicenseText();
        licBox.SetBounds(24, 163, 492, 132);
        licBox.TabStop = false;
        accept = new CheckBox();
        accept.Text = "I accept the license and understand the software comes with no warranty";
        accept.SetBounds(26, 302, 490, 22);
        accept.CheckedChanged += delegate { install.Enabled = accept.Checked; };

        Label where = new Label();
        where.Text = "Install in:";
        where.SetBounds(24, 336, 200, 18);
        path = new TextBox();
        path.Text = Setup.DefaultDir();
        path.SetBounds(24, 357, 400, 24);
        Button browse = new Button();
        browse.Text = "Browse...";
        browse.SetBounds(432, 355, 84, 27);
        browse.Click += delegate
        {
            using (FolderBrowserDialog d = new FolderBrowserDialog())
            {
                d.Description = "Choose where to install. A WindowsHelperPro folder is created inside it.";
                if (d.ShowDialog(this) == DialogResult.OK) path.Text = Setup.NormalizeDir(d.SelectedPath);
            }
        };

        desktop = new CheckBox();
        desktop.Text = "Create a desktop shortcut";
        desktop.Checked = true;
        desktop.SetBounds(26, 394, 300, 22);
        launch = new CheckBox();
        launch.Text = "Start " + Setup.App + " when setup finishes";
        launch.Checked = true;
        launch.SetBounds(26, 418, 340, 22);

        install = new Button();
        install.Text = "Install";
        install.SetBounds(322, 456, 94, 30);
        install.Enabled = false;
        install.Click += OnInstall;
        Button cancel = new Button();
        cancel.Text = "Cancel";
        cancel.SetBounds(422, 456, 94, 30);
        cancel.Click += delegate { Close(); };
        AcceptButton = install; CancelButton = cancel;

        Controls.AddRange(new Control[] { head, info, licLabel, licBox, accept, where, path, browse, desktop, launch, install, cancel });
        AutoScaleDimensions = new SizeF(96f, 96f);
        AutoScaleMode = AutoScaleMode.Dpi;
        ResumeLayout(false);
        PerformLayout();

        if (snapshot != null) Shown += OnSnapshot;
    }

    void OnSnapshot(object sender, EventArgs e)
    {
        using (Bitmap b = new Bitmap(Width, Height))
        {
            DrawToBitmap(b, new Rectangle(0, 0, Width, Height));
            b.Save(snapshot, System.Drawing.Imaging.ImageFormat.Png);
        }
        Close();
    }

    void OnInstall(object sender, EventArgs e)
    {
        string dir;
        try { dir = Setup.NormalizeDir(path.Text); }
        catch
        {
            MessageBox.Show(this, "That folder name is not valid.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        install.Enabled = false;
        Cursor = Cursors.WaitCursor;
        try
        {
            string exe = Setup.Install(dir, desktop.Checked);
            Cursor = Cursors.Default;
            if (launch.Checked) Process.Start(exe);
            else MessageBox.Show(this, Setup.App + " was installed in:\n\n" + dir + "\n\nStart it from the Start menu.", Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
            Close();
        }
        catch (Exception ex)
        {
            Cursor = Cursors.Default;
            install.Enabled = accept.Checked;
            MessageBox.Show(this, "Setup could not finish:\n\n" + ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}

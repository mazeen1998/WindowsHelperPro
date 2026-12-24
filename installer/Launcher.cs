// WindowsHelperPro.exe - starts the app without showing a console window.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

static class Launcher
{
    [STAThread]
    static void Main(string[] args)
    {
        // Only the app's own switches are passed through (-Monitor starts the tray monitor).
        string extra = "";
        foreach (string a in args)
            if (string.Equals(a, "-Monitor", StringComparison.OrdinalIgnoreCase) || string.Equals(a, "-AutoClean", StringComparison.OrdinalIgnoreCase))
                extra += " " + a;
        string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string script = Path.Combine(dir, "WindowsHelperPro.ps1");
        if (!File.Exists(script) || !File.Exists(Path.Combine(dir, "Engine.psm1")) || !File.Exists(Path.Combine(dir, "Extras.psm1")))
        {
            MessageBox.Show("WindowsHelperPro.ps1, Engine.psm1 and Extras.psm1 must be in the same folder as this program:\n\n" + dir,
                "WindowsHelperPro", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\"" + extra;
            psi.WorkingDirectory = dir;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            Process.Start(psi);
        }
        catch (Exception ex)
        {
            MessageBox.Show("Could not start WindowsHelperPro:\n\n" + ex.Message,
                "WindowsHelperPro", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}

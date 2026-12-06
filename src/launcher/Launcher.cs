// "Portable Game Hub.exe": starts "Portable Game Hub.ps1" from the folder the EXE is in, with no console window.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Portable Game Hub launcher")]
[assembly: AssemblyDescription("Starts Portable Game Hub.ps1 from the folder this program is in")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

internal static class Launcher
{
    [STAThread]
    private static int Main()
    {
        string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string script = Path.Combine(dir, "Portable Game Hub.ps1");
        if (!File.Exists(script))
        {
            Show("Portable Game Hub.ps1 was not found next to this program.\r\n\r\nExpected here:\r\n" + script +
                 "\r\n\r\nKeep \"Portable Game Hub.exe\" in the same folder as \"Portable Game Hub.ps1\".");
            return 2;
        }

        string windir = Environment.GetEnvironmentVariable("WINDIR") ?? @"C:\Windows";
        string powershell = Path.Combine(windir, @"System32\WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(powershell)) powershell = "powershell.exe";

        ProcessStartInfo info = new ProcessStartInfo();
        info.FileName = powershell;
        info.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File \"" + script + "\"";
        info.WorkingDirectory = dir;
        info.UseShellExecute = false;
        info.CreateNoWindow = true;
        info.WindowStyle = ProcessWindowStyle.Hidden;

        try
        {
            using (Process p = Process.Start(info))
            {
                // Report a failure only if PowerShell dies straight away.
                if (p != null && p.WaitForExit(4000) && p.ExitCode != 0)
                {
                    Show("PowerShell stopped right after starting (exit code " + p.ExitCode +
                         ").\r\n\r\nTry starting \"Start Portable Game Hub.vbs\" instead, or run:\r\npowershell.exe -ExecutionPolicy Bypass -STA -File \"" +
                         script + "\"\r\nto see the error.");
                    return 3;
                }
            }
        }
        catch (Exception ex)
        {
            Show("PowerShell could not be started.\r\n\r\n" + ex.Message +
                 "\r\n\r\nWindows PowerShell 5.1 is part of Windows 10 and 11; it may be blocked on this PC.");
            return 1;
        }
        return 0;
    }

    private static void Show(string text)
    {
        MessageBox.Show(text, "Portable Game Hub", MessageBoxButtons.OK, MessageBoxIcon.Exclamation);
    }
}

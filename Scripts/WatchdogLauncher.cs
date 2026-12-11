using System;
using System.Diagnostics;
using System.IO;

internal static class WatchdogLauncher
{
    private static int Main(string[] args)
    {
        try
        {
            string directory = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(directory, "CMCC-Watchdog.ps1");
            bool logon = args.Length == 2 && args[1] == "-AtLogon";
            if ((args.Length != 1 && !logon) || !String.Equals(Path.GetFullPath(args[0]), script, StringComparison.OrdinalIgnoreCase)
                || !File.Exists(script)) return 2;

            var launch = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File \"" + script + "\"" + (logon ? " -AtLogon" : ""),
                WorkingDirectory = directory,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using (var watchdog = Process.Start(launch))
            {
                if (watchdog == null) return 1;
                watchdog.WaitForExit();
                return watchdog.ExitCode;
            }
        }
        catch (Exception) { return 1; }
    }
}

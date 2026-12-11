using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Security.Principal;
using System.Security.Cryptography;
using System.Collections.Generic;
using Microsoft.Win32;

namespace CmccConnect
{
    internal sealed class Portable
    {
        internal static readonly string Location = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        internal static readonly string PowerShell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        internal static readonly bool Present = File.Exists(Path.Combine(Location, "portable.mode"));
        internal static readonly string DefaultRoot = Path.Combine(Location, "Data");
        internal readonly string Backend, Id, Root;
        internal string TaskName { get { return "CMCC Connect Portable " + Id; } }
        internal string RunName { get { return "CMCCConnectPortable-" + Id; } }

        internal Portable(string root)
        {
            Root = root;
            Backend = Path.Combine(Location, "Backend");
            Directory.CreateDirectory(Root);
            string probe = Path.Combine(Root, Guid.NewGuid().ToString("N") + ".tmp");
            using (new FileStream(probe, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1, FileOptions.DeleteOnClose)) {}
            string identity = Path.Combine(Root, "portable.instance");
            try
            {
                using (var output = new FileStream(identity, FileMode.CreateNew))
                using (var writer = new StreamWriter(output, Data.Utf8)) writer.Write(Guid.NewGuid().ToString("N"));
            }
            catch (IOException) { if (!File.Exists(identity)) throw; }
            Guid id;
            for (int attempt = 0; attempt < 6; attempt++)
            {
                try
                {
                    if (Guid.TryParseExact(File.ReadAllText(identity).Trim(), "N", out id)) { Id = id.ToString("N"); return; }
                }
                catch (IOException) { }
                System.Threading.Thread.Sleep(30);
            }
            throw new InvalidDataException("便携数据的实例文件无效。请保留数据并检查启动诊断。");
        }

        internal string CheckDependencies()
        {
            int release = Convert.ToInt32(Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full", "Release", 0));
            if (release < 528040) return "此程序需要 Windows 自带的 .NET Framework 4.8 或更新版本。";
            if (!File.Exists(PowerShell)) return "缺少 Windows PowerShell 5.1，后台暂不可用。";
            if (!File.Exists(Path.Combine(Environment.SystemDirectory, "curl.exe"))) return "缺少系统 curl.exe，后台暂不可用。";
            string integrity = Path.Combine(Location, "backend.sha256");
            if (!File.Exists(integrity)) return "发布包缺少后台校验清单，请重新下载并完整解压。";
            var expected = new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            foreach (string entry in File.ReadAllLines(integrity))
            {
                int split = entry.IndexOf("  ", StringComparison.Ordinal);
                if (split != 64) return "后台校验清单无效，请重新下载。";
                expected[entry.Substring(split + 2)] = entry.Substring(0, split);
            }
            foreach (string leaf in new[] {"settings.schema.json","CMCC-Daemon.ps1","CMCC-Watchdog.ps1","Cmcc-Network.ps1",
                "Cmcc-DesktopBackend.ps1","Cmcc-Power.ps1","Open-CmccPortal.ps1"})
            {
                string path = Path.Combine(Backend, leaf), digest;
                if (!File.Exists(path)) return "发布包缺少 " + leaf + "，请重新下载并完整解压。";
                using (var sha = SHA256.Create())
                using (var file = File.OpenRead(path))
                {
                    string actual = BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "");
                    if (!expected.TryGetValue(leaf, out digest) || !String.Equals(actual, digest, StringComparison.OrdinalIgnoreCase))
                        return "后台文件校验失败：" + leaf + "。请重新下载并完整解压。";
                }
            }
            return "";
        }

        internal void Log(string phase, string result, Exception error = null)
        {
            try
            {
                string file = Path.Combine(Root, "startup.log");
                if (File.Exists(file) && new FileInfo(file).Length >= 65536) File.Delete(file);
                string details = error == null ? "" : " " + error.GetType().FullName + " " + error.HResult.ToString("X8");
                if (error != null)
                {
                    var frames = new StackTrace(error, false).GetFrames();
                    if (frames != null)
                    {
                        foreach (var frame in frames)
                        {
                            MethodBase method = frame.GetMethod();
                            if (method != null && method.DeclaringType != null) details += " > " + method.DeclaringType.FullName + "." + method.Name;
                        }
                    }
                }
                File.AppendAllText(file, DateTime.UtcNow.ToString("o") + " " + phase + " " + result + details + Environment.NewLine, Data.Utf8);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        internal void LogEnvironment()
        {
            var identity = WindowsIdentity.GetCurrent();
            bool admin;
            using (identity) admin = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
            var commit = (AssemblyMetadataAttribute)Array.Find(Assembly.GetExecutingAssembly().GetCustomAttributes(typeof(AssemblyMetadataAttribute), false),
                a => ((AssemblyMetadataAttribute)a).Key == "Commit");
            string build = Convert.ToString(Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuildNumber", "unknown"), CultureInfo.InvariantCulture);
            Log("environment", "version=" + Assembly.GetExecutingAssembly().GetName().Version + " commit=" +
                (commit == null ? "local" : commit.Value) + " windows-build=" + build + " clr=" + Environment.Version +
                " architecture=" + (Environment.Is64BitProcess ? "x64" : "x86") + " elevated=" + admin);
        }

        internal void Stop(Local local)
        {
            File.WriteAllText(Path.Combine(local.Runtime, "portable.stop"), "", Data.Utf8);
            local.RemovePortableIntegration();
        }

        internal void StartGuard(Local local, bool resume)
        {
            string stop = Path.Combine(local.Runtime, "portable.stop");
            if (resume && File.Exists(stop))
            {
                File.Delete(Path.Combine(local.Runtime, "watchdog.json"));
                File.Delete(stop);
            }
            if (File.Exists(stop)) return;
            string missing = CheckDependencies();
            if (missing != "") { Log("dependencies", missing); return; }
            using (var tool = local.StartScript("CMCC-Watchdog.ps1", "-OnEnable"))
            {
                if (!tool.WaitForExit(20000)) Log("guardian", "timeout");
                else Log("guardian", "exit=" + tool.ExitCode.ToString(CultureInfo.InvariantCulture));
            }
        }
    }
}

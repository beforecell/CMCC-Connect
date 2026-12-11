using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace CmccConnect
{
    internal static class Data
    {
        internal static readonly UTF8Encoding Utf8 = new UTF8Encoding(false);
        internal static Dictionary<string, object> Object(object value) { return value as Dictionary<string, object> ?? new Dictionary<string, object>(); }
        internal static object Get(this Dictionary<string, object> value, string name) { object item; return value != null && value.TryGetValue(name, out item) ? item : null; }
        internal static Dictionary<string, object> Map(this Dictionary<string, object> value, string name) { return Object(value.Get(name)); }
        internal static string Text(this Dictionary<string, object> value, string name) { return Convert.ToString(value.Get(name), CultureInfo.InvariantCulture) ?? ""; }
        internal static double? Number(this Dictionary<string, object> value, string name)
        {
            double number;
            return double.TryParse(value.Text(name), NumberStyles.Float, CultureInfo.InvariantCulture, out number) &&
                !double.IsNaN(number) && !double.IsInfinity(number) ? (double?)number : null;
        }
        internal static int Int(this Dictionary<string, object> value, string name) { return (int)(value.Number(name) ?? 0); }
        internal static bool Flag(this Dictionary<string, object> value, string name) { return value.Get(name) is bool && (bool)value.Get(name); }
        internal static object[] Items(this Dictionary<string, object> value, string name) { return value.Get(name) as object[] ?? new object[0]; }
        internal static DateTimeOffset Time(this Dictionary<string, object> value, string name)
        {
            DateTimeOffset result;
            return DateTimeOffset.TryParse(value.Text(name), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out result) ? result : DateTimeOffset.MinValue;
        }
        internal static Dictionary<string, object> Parse(string content, JavaScriptSerializer serializer)
        {
            try { return Object(serializer.DeserializeObject(content)); }
            catch (ArgumentException) { return new Dictionary<string, object>(); }
            catch (InvalidOperationException) { return new Dictionary<string, object>(); }
        }
        internal static Dictionary<string, object> Read(string path, int maxBytes = 65536)
        {
            try
            {
                using (var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var reader = new StreamReader(input, Utf8, true))
                    return input.Length <= maxBytes ? Parse(reader.ReadToEnd(), new JavaScriptSerializer()) : Object(null);
            }
            catch (IOException) { return Object(null); }
            catch (UnauthorizedAccessException) { return Object(null); }
        }
        internal static void Write(string path, object value)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllText(temp, new JavaScriptSerializer().Serialize(value), Utf8);
                if (File.Exists(path)) File.Replace(temp, path, null); else File.Move(temp, path);
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }
    }

    internal sealed class Setting
    {
        internal string Key, Label, Unit, Group;
        internal object Default;
        internal int Min, Max, Step;
        internal string[] Choices;
        internal Setting(Dictionary<string, object> row)
        {
            Key = row.Text("Key"); Label = row.Text("Label"); Unit = row.Text("Unit"); Group = row.Text("Group");
            Default = row.Get("Default"); Min = row.Int("Min"); Max = row.Int("Max"); Step = row.Int("Step");
            Choices = row.Items("Choices").Select(x => Convert.ToString(x)).ToArray();
        }
    }

    internal sealed class Local
    {
        internal readonly string Root, Runtime;
        internal readonly bool Fixture;
        internal readonly Setting[] Schema;
        internal readonly int Version;
        internal readonly Guid CampusInterface;
        internal const string TaskName = "CMCCConnect Watchdog";
        internal const string GuiRun = "CMCCConnectDesktop";
        internal Local(string root, bool fixture = false)
        {
            Root = root; Runtime = Path.Combine(root, "runtime"); Fixture = fixture;
            var schema = Data.Read(Path.Combine(root, "settings.schema.json"));
            Version = schema.Int("Version");
            Guid.TryParse(schema.Text("CampusInterface"), out CampusInterface);
            Schema = schema.Items("Fields").Select(row => new Setting(Data.Object(row))).ToArray();
            if (Version != 1 || Schema.Length == 0) throw new InvalidDataException("缺少有效的 CMCC Connect 配置架构。");
        }
        internal Dictionary<string, object> Defaults()
        {
            var values = Schema.ToDictionary(field => field.Key, field => field.Default);
            values["Version"] = Version;
            return values;
        }
        internal string Validate(Dictionary<string, object> values)
        {
            if (!(values.Get("Version") is int) || values.Int("Version") != Version) return "配置版本不受支持。";
            foreach (var setting in Schema)
            {
                object value = values.Get(setting.Key);
                if (setting.Default is bool && !(value is bool)) return setting.Label + " 的值应为开关。";
                if (setting.Default is string)
                {
                    string raw = value as string;
                    DateTimeOffset stamp;
                    if (raw == null || (raw.Length != 0 && (!raw.EndsWith("Z", StringComparison.Ordinal) ||
                        !DateTimeOffset.TryParseExact(raw, new[] {"yyyy-MM-ddTHH:mm:ss'Z'", "yyyy-MM-ddTHH:mm:ss.FFFFFFF'Z'"}, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out stamp))))
                        return "暂停截止时间无效。";
                }
                if (!(setting.Default is int)) continue;
                if (!(value is int) || (int)value < setting.Min || (int)value > setting.Max || ((int)value - setting.Min) % setting.Step != 0)
                    return setting.Label + " 需在 " + setting.Min + "–" + setting.Max + " 范围内，步长 " + setting.Step + "。";
            }
            return null;
        }
        internal Dictionary<string, object> ReadConfig()
        {
            string path = Path.Combine(Root, "config.json");
            var values = Data.Read(path, 16384);
            if (Validate(values) == null) return values;
            values = Data.Read(Path.Combine(Root, "config.good.json"), 16384);
            if (Validate(values) == null) return values;
            values = Defaults();
            if (File.Exists(path)) { values["AutoRecover"] = false; values["MaintainBypass"] = false; }
            return values;
        }
        internal void SaveConfig(Dictionary<string, object> values, bool updateStartup)
        {
            string problem = Validate(values);
            if (problem != null) throw new InvalidDataException(problem);
            string path = Path.Combine(Root, "config.json");
            var safe = Schema.ToDictionary(field => field.Key, field => values.Get(field.Key));
            safe["Version"] = Version;
            using (FileStream guard = LockConfig())
            {
                var old = ReadConfig();
                if (!Fixture && updateStartup && safe.Flag("RayRecover") && !old.Flag("RayRecover") && RayStartAccess()!=0)
                    throw new InvalidDataException("当前 Windows 用户没有 RayLink 服务启动权限。请保持自动启动修复关闭。");
                if (!Fixture && updateStartup && (old.Flag("BackgroundAtLogon") != safe.Flag("BackgroundAtLogon") || old.Int("WatchdogSec") != safe.Int("WatchdogSec")))
                    ChangeTask(safe.Flag("BackgroundAtLogon"), safe.Int("WatchdogSec"));
                try
                {
                    if (!Fixture && updateStartup && old.Flag("GuiAtLogon") != safe.Flag("GuiAtLogon")) SetGuiStartup(safe.Flag("GuiAtLogon"));
                    Data.Write(path, safe);
                }
                catch
                {
                    if (!Fixture && updateStartup)
                    {
                        try { ChangeTask(old.Flag("BackgroundAtLogon"), old.Int("WatchdogSec")); SetGuiStartup(old.Flag("GuiAtLogon")); }
                        catch (Exception ex) { Trace.WriteLine(ex.GetType().Name); }
                    }
                    throw;
                }
            }
        }
        private FileStream LockConfig()
        {
            for (int attempt = 0; attempt < 6; attempt++)
            {
                try { return new FileStream(Path.Combine(Root, "config.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
                catch (IOException) { Thread.Sleep(35); }
            }
            throw new IOException("配置正在更新，请重试。");
        }
        private static dynamic TaskFolder()
        {
            dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
            service.Connect();
            return service.GetFolder(@"\");
        }
        internal static string TaskStatus()
        {
            try
            {
                dynamic task = TaskFolder().GetTask(TaskName);
                if (!task.Enabled) return "已停用";
                int result = task.LastTaskResult;
                return result == 0 || result == 0x41301 ? "已启用" : "任务结果 0x" + result.ToString("X");
            }
            catch (Exception) { return "未找到或不可读取"; }
        }
        private static void ChangeTask(bool enabled, int seconds)
        {
            dynamic folder = TaskFolder();
            dynamic task = folder.GetTask(TaskName);
            dynamic definition = task.Definition;
            definition.Settings.Enabled = enabled;
            bool found = false;
            foreach (dynamic trigger in definition.Triggers)
            {
                if ((int)trigger.Type != 1) continue;
                found = true;
                trigger.Repetition.Interval = "PT" + (seconds / 60).ToString(CultureInfo.InvariantCulture) + "M";
            }
            if (!found) throw new InvalidOperationException("看门狗缺少定时触发器。");
            folder.RegisterTaskDefinition(TaskName, definition, 4, null, null, 3, null);
        }
        private static void SetGuiStartup(bool enabled)
        {
            using (RegistryKey run = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
            {
                if (enabled) run.SetValue(GuiRun, "\"" + System.Reflection.Assembly.GetExecutingAssembly().Location + "\" --tray");
                else run.DeleteValue(GuiRun, false);
            }
        }
        internal void RequestCheck(bool start)
        {
            Data.Write(Path.Combine(Runtime, "check-request.json"), new { Id = Guid.NewGuid().ToString("N"), AtUtc = DateTime.UtcNow.ToString("o") });
            if (start && !Fixture) StartScript("CMCC-Watchdog.ps1", "-OnEnable").Dispose();
        }
        internal Process StartScript(string name, string arguments = "")
        {
            var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"));
            info.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File \"" + Path.Combine(Root, name) + "\" " + arguments;
            info.CreateNoWindow = true; info.UseShellExecute = false; info.WindowStyle = ProcessWindowStyle.Hidden;
            return Process.Start(info);
        }
        internal static bool ProcessAlive(Dictionary<string, object> heartbeat)
        {
            try
            {
                long expected;
                if (!long.TryParse(heartbeat.Text("StartUtcTicks"), out expected)) return false;
                using (var process = Process.GetProcessById(heartbeat.Int("Pid")))
                    return process.StartTime.ToUniversalTime().Ticks == expected && !process.HasExited;
            }
            catch (Exception) { return false; }
        }
        internal static bool SystemDark()
        {
            try { return 0.Equals(Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1)); }
            catch (Exception) { return false; }
        }
        internal static int RayStartAccess()
        {
            IntPtr manager = OpenSCManager(null, null, 1);
            if (manager == IntPtr.Zero) return Marshal.GetLastWin32Error();
            try
            {
                IntPtr service = OpenService(manager, "RayLinkService", 0x10);
                if (service == IntPtr.Zero) return Marshal.GetLastWin32Error();
                CloseServiceHandle(service);
                return 0;
            }
            finally { CloseServiceHandle(manager); }
        }
        [DllImport("advapi32", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern IntPtr OpenSCManager(string machine, string database, uint access);
        [DllImport("advapi32", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern IntPtr OpenService(IntPtr manager, string name, uint access);
        [DllImport("advapi32")]
        private static extern bool CloseServiceHandle(IntPtr service);
    }
}

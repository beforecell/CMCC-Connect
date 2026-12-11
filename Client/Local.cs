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
        internal readonly Portable PortableMode;
        internal readonly Setting[] Schema;
        internal readonly int Version;
        internal Guid CampusInterface
        {
            get
            {
                Guid id;
                if (Guid.TryParse(Data.Read(Path.Combine(Root,"network.local.json")).Text("AdapterGuid"),out id)) return id;
                Guid.TryParse(Data.Read(Path.Combine(Runtime,"current.json")).Map("Wifi").Text("AdapterId"),out id);
                return id;
            }
        }
        private static readonly System.Text.RegularExpressions.Regex PackageId =
            new System.Text.RegularExpressions.Regex(@"^\d+\.\d+\.\d+-[a-f0-9]{12}$");
        internal const string TaskName = "CMCCConnect Watchdog";
        internal const string GuiRun = "CMCCConnectDesktop";
        internal Local(string root, bool fixture = false) : this(root, fixture, null) { }
        internal Local(string root, bool fixture, Portable portable)
        {
            Root = root; Runtime = Path.Combine(root, "runtime"); Fixture = fixture; PortableMode = portable;
            string slot=Data.Read(Path.Combine(root,"active-package.json")).Text("Package");
            string backend=portable!=null?portable.Backend:PackageId.IsMatch(slot)?Path.Combine(root,"Packages",slot,"Backend"):root;
            var schema = Data.Read(Path.Combine(backend, "settings.schema.json"));
            Version = schema.Int("Version");
            Schema = schema.Items("Fields").Select(row => new Setting(Data.Object(row))).ToArray();
            if (Version != 2 || Schema.Length == 0) throw new InvalidDataException("缺少有效的 CMCC Connect 配置架构。");
            if (portable != null)
            {
                Directory.CreateDirectory(Runtime);
                using (LockConfig())
                {
                    string current = Path.Combine(Root, "config.json");
                    string backup = Path.Combine(Root, "config.good.json");
                    bool initial = !File.Exists(current) && !File.Exists(backup);
                    if (initial)
                    {
                        var safe = Defaults();
                        safe["Revision"] = Guid.NewGuid().ToString("N");
                        Data.Write(current, safe);
                        Data.Write(backup, safe);
                    }
                    portable.Log("configuration", initial ? "initialized" : "existing");
                }
            }
        }
        internal Dictionary<string, object> Defaults()
        {
            var values = Schema.ToDictionary(field => field.Key, field => field.Default);
            values["Version"] = Version;
            values["Revision"] = new string('0',32);
            if (PortableMode != null)
            {
                values["AutoRecover"] = false;
                values["BackgroundAtLogon"] = false;
                values["MaintainBypass"] = false;
            }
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
                    if(setting.Key=="Revision")
                    {
                        Guid revision;
                        if(raw==null || !Guid.TryParseExact(raw,"N",out revision)) return "配置修订号无效。";
                        continue;
                    }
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
        internal Dictionary<string, object> SaveConfig(Dictionary<string, object> values, bool updateStartup, string expectedRevision)
        {
            string problem = Validate(values);
            if (problem != null) throw new InvalidDataException(problem);
            string path = Path.Combine(Root, "config.json");
            var safe = Schema.ToDictionary(field => field.Key, field => values.Get(field.Key));
            safe["Version"] = Version;
            using (FileStream guard = LockConfig())
            {
                var old = ReadConfig();
                if(old.Text("Revision")!=expectedRevision) throw new InvalidDataException("配置已被其他入口修改。请重新打开设置再保存。");
                safe["Revision"]=Guid.NewGuid().ToString("N");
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
            return safe;
        }
        internal Dictionary<string,object> TogglePause()
        {
            using(FileStream guard=LockConfig())
            {
                var settings=ReadConfig();
                if(!settings.Flag("Monitoring")) throw new InvalidDataException("监测已停止，请在设置中开启。");
                if(!settings.Flag("AutoRecover")) throw new InvalidDataException("自动恢复已关闭，请在设置中明确开启。");
                settings["PauseUntilUtc"]=settings.Time("PauseUntilUtc")>DateTimeOffset.Now?"":DateTime.UtcNow.AddMinutes(settings.Int("PauseMinutes")).ToString("o");
                settings["Revision"]=Guid.NewGuid().ToString("N");
                Data.Write(Path.Combine(Root,"config.json"),settings);
                return settings;
            }
        }
        internal static bool Fresh(DateTimeOffset at,DateTimeOffset now,double maxSeconds)
        {
            var age=(now-at).TotalSeconds;
            return at!=DateTimeOffset.MinValue && age>=-3 && age<=maxSeconds;
        }
        internal static bool SampleFresh(Dictionary<string,object> snapshot,Dictionary<string,object> heartbeat,bool alive,DateTimeOffset now)
        {
            var sample=snapshot.Map("Sample");
            string state=heartbeat.Text("State");
            return alive && heartbeat.Flag("Monitoring") && state!="ProbeError" && state!="Checking" && state!="Starting" &&
                sample.Text("Source")=="Production" && sample.Int("Pid")==heartbeat.Int("Pid") &&
                sample.Int("Every")>=5 && sample.Time("At")>=heartbeat.Time("InvalidatedAtUtc") &&
                Fresh(sample.Time("At"),now,sample.Int("Every")+30);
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
            var info=ReadTask();
            return info.Describe(null,DateTimeOffset.Now,60);
        }
        internal TaskObservation ReadOwnTask()
        {
            return ObserveTask(PortableMode == null ? TaskName : PortableMode.TaskName);
        }
        internal static TaskObservation ReadTask() { return ObserveTask(TaskName); }
        private static TaskObservation ObserveTask(string name)
        {
            try
            {
                dynamic task=TaskFolder().GetTask(name);
                DateTime when=task.LastRunTime;
                return new TaskObservation {Known=true,Enabled=task.Enabled,Result=task.LastTaskResult,
                    Last=when.Year<2000?DateTimeOffset.MinValue:new DateTimeOffset(when)};
            }
            catch(Exception) { return new TaskObservation(); }
        }
        private void ChangeTask(bool enabled, int seconds)
        {
            if (PortableMode != null) { SetPortableTask(enabled, seconds); return; }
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
        private void SetGuiStartup(bool enabled)
        {
            using (RegistryKey run = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
            {
                string key = PortableMode != null ? PortableMode.RunName : GuiRun;
                if (enabled) run.SetValue(key, "\"" + System.Reflection.Assembly.GetExecutingAssembly().Location + "\" --tray");
                else run.DeleteValue(key, false);
            }
        }
        internal void RemovePortableIntegration()
        {
            using (LockConfig())
            {
                var current = ReadConfig();
                SetPortableTask(false, current.Int("WatchdogSec"));
                SetGuiStartup(false);
                current["BackgroundAtLogon"] = false;
                current["GuiAtLogon"] = false;
                current["Revision"] = Guid.NewGuid().ToString("N");
                Data.Write(Path.Combine(Root, "config.json"), current);
            }
        }

        private void SetPortableTask(bool enabled, int seconds)
        {
            dynamic folder = TaskFolder();
            string name = PortableMode.TaskName;
            if (!enabled)
            {
                if (ObserveTask(name).Known) folder.DeleteTask(name, 0);
                return;
            }
            dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
            service.Connect();
            dynamic task = service.NewTask(0);
            task.RegistrationInfo.Description = "CMCC Connect Portable watchdog";
            using (var identity = System.Security.Principal.WindowsIdentity.GetCurrent())
                task.Principal.UserId = identity.User.Value;
            task.Principal.LogonType = 3;
            task.Principal.RunLevel = 0;
            task.Settings.MultipleInstances = 2;
            task.Settings.DisallowStartIfOnBatteries = false;
            task.Settings.StopIfGoingOnBatteries = false;
            task.Settings.StartWhenAvailable = true;
            task.Settings.ExecutionTimeLimit = "PT30S";
            dynamic logon = task.Triggers.Create(9);
            logon.UserId = task.Principal.UserId;
            dynamic periodic = task.Triggers.Create(1);
            periodic.StartBoundary = DateTime.Now.AddMinutes(1).ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture);
            periodic.Repetition.Interval = "PT" + (seconds / 60).ToString(CultureInfo.InvariantCulture) + "M";
            dynamic program = task.Actions.Create(0);
            program.Path = System.Reflection.Assembly.GetExecutingAssembly().Location;
            program.Arguments = "--portable-guard";
            program.WorkingDirectory = Portable.Location;
            folder.RegisterTaskDefinition(name, task, 6, null, null, 3, null);
        }
        internal void RepairPortableIntegration()
        {
            var current = ReadConfig();
            if (current.Flag("BackgroundAtLogon")) SetPortableTask(true, current.Int("WatchdogSec"));
            if (current.Flag("GuiAtLogon")) SetGuiStartup(true);
        }
        internal void RequestCheck(bool start)
        {
            Data.Write(Path.Combine(Runtime, "check-request.json"), new { Id = Guid.NewGuid().ToString("N"), AtUtc = DateTime.UtcNow.ToString("o") });
            if (start && !Fixture)
            {
                if (PortableMode == null) StartScript("CMCC-Watchdog.ps1", "-OnEnable").Dispose();
                else System.Threading.Tasks.Task.Run(() => PortableMode.StartGuard(this, true));
            }
        }
        internal Process StartScript(string name, string arguments = "")
        {
            var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"));
            info.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File \"" + Path.Combine(PortableMode == null ? Root : PortableMode.Backend, name) + "\" " + arguments;
            if (PortableMode != null) info.Arguments += " -DataRoot \"" + Root + "\"";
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
    internal sealed class TaskObservation
    {
        internal bool Known,Enabled;
        internal int Result;
        internal DateTimeOffset Last;
        internal string Describe(Dictionary<string,object> guardian,DateTimeOffset now,int interval)
        {
            if(!Known)return "未找到或不可读取";
            if(!Enabled)return "已停用";
            if(Result!=0 && Result!=0x41301)return "任务结果 0x"+Result.ToString("X");
            if(guardian==null)return "已启用";
            if(!Local.Fresh(Last,now,interval*2+30) || !Local.Fresh(guardian.Time("AtUtc"),now,interval*2+30))return "已启用，检查超时";
            string state=guardian.Text("State");
            return state=="Healthy"?"运行正常":state=="Grace"?"唤醒或启动宽限":state=="Late"?"监测心跳过期":
                state=="Backoff"?"等待下次启动":"已启用 · "+Strings.State(state);
        }
    }
}

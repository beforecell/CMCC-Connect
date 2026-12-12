using System;
using System.Collections.Generic;
using System.Diagnostics.Eventing.Reader;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using System.Xml;

namespace CmccConnect
{
    internal sealed class Sample
    {
        internal DateTimeOffset At;
        internal string State, Detail;
        internal string Version;
        internal int Pid, Every, Hit, Total;
        internal double? Latency, Jitter, Signal, Up, Down, Cpu, Memory, ClockMs, HttpBytes, Threads;
        internal static Sample Read(Dictionary<string, object> row)
        {
            if (row.Text("Source") != "Production") return null;
            return new Sample {
                At = row.Time("At"), State = row.Text("State"), Detail = row.Text("Detail"), Pid = row.Int("Pid"), Every = row.Int("Every"),
                Hit = row.Int("Hit"), Total = row.Int("Total"), Latency = row.Number("Latency"), Jitter = row.Number("Jitter"),
                Signal = row.Number("Signal"), Up = row.Number("Up"), Down = row.Number("Down"), Cpu = row.Number("Cpu"), Memory = row.Number("Memory"),
                ClockMs=row.Number("ClockMs"), Version=row.Text("Version"), Threads=row.Number("Threads"),
                HttpBytes=row.Items("Http").Select(Data.Object).Sum(p=>p.Number("Bytes"))
            };
        }
        internal string Category { get { return State == "NoIPv4" && Detail != "" ? Detail : State; } }
        internal int Internet
        {
            get
            {
                if (State == "Online") return 1;
                if (State == "Portal" || State == "DnsFailure" || State == "InternetUnavailable" || State == "WifiDisconnected" || State == "NoIPv4") return 0;
                return -1;
            }
        }
    }

    internal sealed class Evidence
    {
        internal DateTimeOffset At;
        internal string Event, Source, Note, State;
        internal int Pid;
    }

    internal sealed class Fault
    {
        internal DateTimeOffset Begin, End;
        internal string Kind, Note;
        internal bool InternetEpisode, Verified, Attempted;
        internal bool ActionCompleted;
        internal readonly List<Evidence> Transitions=new List<Evidence>();
        internal double Seconds;
        internal string Group { get { return Transitions.Select(item=>item.State).Distinct().Skip(1).Any()?"Mixed":Kind; } }
        internal bool Imported { get { return Kind=="NcsiPortal"; } }
        internal bool NeedsAttention { get { return !Verified && (Kind=="Portal" || Kind=="NcsiPortal" || Transitions.Any(x=>x.State=="Portal")); } }
        public string Title { get { return Strings.State(Group); } }
        public string Context { get { return Strings.At(Begin)+" · "+(Imported?"历史导入 · ":"")+
            (Verified?"已恢复":NeedsAttention?"认证待确认":Attempted?"已尝试恢复":"待确认")+
            (Seconds>0?" · "+Strings.Duration(Seconds):""); } }
        public string StatusGlyph { get { return Verified?"\uE73E":NeedsAttention?"\uE7BA":Imported?"\uE81C":"\uE946"; } }
        public string Display { get { return Strings.At(Begin) + "    " + Strings.State(Kind) + (Verified ? "  ·  已复测恢复" : ""); } }
    }

    internal static class Strings
    {
        internal static readonly Dictionary<string, string> Names = new Dictionary<string, string> {
            {"Online","公网可达"},{"Portal","校园网认证门户"},{"WifiDisconnected","Wi-Fi 已断开"},{"NoIPv4","缺少可用 IPv4"},
            {"MissingAddress","缺少有效 IPv4 地址"},{"MissingGateway","缺少 IPv4 默认网关"},{"DhcpFailure","DHCP 续租失败"},
            {"Associated","已连接校园 Wi-Fi"},{"DnsFailure","域名解析失败"},{"InternetUnavailable","公网探测无成功响应"},
            {"OtherWifi","已连接其他 Wi-Fi"},{"Partial","部分探测可达"},{"LinkUnknown","无线状态未知"},{"ProbeError","采集异常"},
            {"NoPortalObserved","未观察到门户"},{"PortalDetected","检测到合法认证门户"},{"InteractiveRequired","需要人工认证"},
            {"Starting","启动中"},{"Stopped","已停止"},{"Running","运行中"},{"Auto","自动"},{"Manual","手动"},{"Disabled","已停用"},
            {"Unknown","未知"},{"Off","系统代理关闭"},{"Pac","已配置自动代理脚本"},{"LocalListening","本机代理正在监听"},
            {"LocalUnavailable","本机代理端口未监听"},{"ExternalOrUnknown","系统代理启用，端点可用性未知"},
            {"WorkerExited","监测进程退出"},{"HeartbeatLate","后台心跳超时"},{"StoppedUnresponsiveWorker","Watchdog 回收无响应后台"},
            {"WorkerPlannedExit","计划内结束监测进程"},
            {"Mixed","异常状态发生变化"},{"MonitoringStopped","监测停止"},{"PortalExhausted","静默认证次数已达上限"},
            {"PortalBrowser","浏览器认证入口"},{"BrowserDispatched","已请求打开页面，等待公网复测"},
            {"BrowserFailed","浏览器启动失败，请手动打开认证入口"},
            {"PortalVerified","独立公网复测通过"},{"PowerRequest","无人值守电源请求"},{"Active","系统保持唤醒请求已生效"},
            {"Reacquiring","唤醒后重新申请"},{"PowerOff","未请求防空闲睡眠"},
            {"Launching","正在启动后台"},{"Backoff","启动退避中"},{"Failed","请求失败"},{"Grace","启动或唤醒宽限"},
            {"WorkerAfterBoot","Windows 重启后恢复后台"},{"WindowsBoot","Windows 启动"},
            {"NcsiPortal","Windows 检测到认证门户"},{"NcsiInternet","Windows 互联网探测通过"},
            {"WorkerLaunch","后台启动"},{"MonitorFailed","监测进程报错"},{"NetworkEvent","Windows 网络事件"},{"ResumeObserved","系统恢复"},
            {"Sleep","系统睡眠"},{"Wake","系统唤醒"},{"NetworkSwitch","无线切换"},{"RayFailure","RayLink 服务异常退出"},
            {"RayStopped","RayLink 服务未运行"},{"RayChanged","RayLink 服务状态变化"},{"RayStarted","RayLink 服务启动记录"},
            {"RayLogin","RayLink 登录响应记录"},{"RayPeerDown","RayLink 对端断开"},{"RayPeerUp","RayLink 对端连入"},
            {"RayOnlineEvent","RayLink 客户端状态通知"},{"RayLinkStart","尝试启动已停止的 RayLink"},
            {"ReconnectAttempt","恢复尝试"},{"ReconnectResult","恢复操作结果"},{"InternetRecovered","公网复测通过"},
            {"SampleWriteFailed","采样记录异常"},{"SampleStorageFailed","历史写入异常"},{"StatusWriteFailed","状态快照写入异常"},
            {"CheckRequested","收到立即检测请求"},{"ConfigLoaded","后台加载配置"},{"ProxyBypassFailed","代理条目维护失败"},
            {"Probe","探测结果"},{"RemoteService","RayLink 服务状态"},{"ProxyState","系统代理状态"},{"Switch","保活开关变化"},
            {"Wifi","重新关联 Wi-Fi"},{"Dhcp","DHCP 续租"},{"TransportFailure","门户请求失败"},{"InteractiveForm","需人工验证"},
            {"PortalResponse","收到门户响应，等待外网验证"},{"HttpFailure","门户 HTTP 响应异常"},{"RedirectStopped","门户跳转已停止"}
        };
        internal static string State(string key) { string result;
            if (key == "OtherNetwork") return "有线或其他网络已连接";
            if (key == "LinkOffline") return "没有可用网络接口";
            if (key == "UnsupportedPortal") return "认证方式未支持 · 请手动认证";
            if (key == "NotInstalled") return "未安装";
            return key != null && Names.TryGetValue(key, out result) ? result : "未知"; }
        internal static string At(DateTimeOffset stamp, string format = "MM-dd HH:mm:ss") { return stamp == DateTimeOffset.MinValue ? "暂无" : stamp.ToLocalTime().ToString(format); }
        internal static string Number(double? value, string unit, string format = "0.0") { return value.HasValue ? value.Value.ToString(format) + unit : "—"; }
        internal static string Duration(double seconds)
        {
            if (seconds <= 0) return "0 秒";
            TimeSpan span = TimeSpan.FromSeconds(seconds);
            if (span.TotalDays >= 1) return (int)span.TotalDays + " 天 " + span.Hours + " 小时";
            if (span.TotalHours >= 1) return (int)span.TotalHours + " 小时 " + span.Minutes + " 分";
            if (span.TotalMinutes >= 1) return (int)span.TotalMinutes + " 分 " + span.Seconds + " 秒";
            return Math.Round(seconds, 1) + " 秒";
        }
        internal static string Traffic(double? bytes, bool rate)
        {
            if (!bytes.HasValue) return "—";
            double value = bytes.Value;
            string[] units = { "B", "KiB", "MiB", "GiB", "TiB" };
            int i = 0;
            while (value >= 1024 && i < units.Length - 1) { value /= 1024; i++; }
            return value.ToString(i == 0 ? "0" : "0.0") + " " + units[i] + (rate ? "/s" : "");
        }
    }

    internal sealed class JsonTail<T> where T : class
    {
        private sealed class Cursor
        {
            internal DateTime Birth;
            internal long Offset;
            internal readonly List<T> Rows = new List<T>();
        }
        private readonly Dictionary<string, Cursor> files = new Dictionary<string, Cursor>(StringComparer.OrdinalIgnoreCase);
        private readonly JavaScriptSerializer serializer = new JavaScriptSerializer { MaxJsonLength = 256 * 1024 };
        private readonly Func<Dictionary<string, object>, T> parse;
        internal JsonTail(Func<Dictionary<string, object>, T> decoder) { parse = decoder; }
        internal IEnumerable<T> Read(FileInfo file)
        {
            Cursor cursor;
            try
            {
                if (!files.TryGetValue(file.FullName, out cursor) || cursor.Birth != file.CreationTimeUtc || file.Length < cursor.Offset)
                {
                    cursor = new Cursor { Birth = file.CreationTimeUtc };
                    files[file.FullName] = cursor;
                }
                using (var stream = file.Open(FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    int size = (int)Math.Min(8 * 1024 * 1024, stream.Length - cursor.Offset);
                    if (size <= 0) return cursor.Rows;
                    stream.Position = cursor.Offset;
                    byte[] bytes = new byte[size];
                    int used = 0, count;
                    while (used < size && (count = stream.Read(bytes, used, size - used)) > 0) used += count;
                    if (used == 0) return cursor.Rows;
                    int tail = Array.LastIndexOf(bytes, (byte)10, used - 1, used);
                    if (tail < 0) return cursor.Rows;
                    string text = Data.Utf8.GetString(bytes, 0, tail + 1).TrimStart('\ufeff');
                    foreach (string line in text.Split('\n'))
                    {
                        if (line.Length < 4 || line.Length > 100000) continue;
                        T row = parse(Data.Parse(line, serializer));
                        if (row != null) cursor.Rows.Add(row);
                    }
                    cursor.Offset += tail + 1;
                    return cursor.Rows;
                }
            }
            catch (IOException) { return Enumerable.Empty<T>(); }
            catch (UnauthorizedAccessException) { return Enumerable.Empty<T>(); }
        }
        internal void ForgetMissing() { foreach (var key in files.Keys.Where(key => !File.Exists(key)).ToArray()) files.Remove(key); }
    }

    internal sealed class BackgroundData
    {
        private readonly Local app;
        private readonly JsonTail<Sample> samples = new JsonTail<Sample>(Sample.Read);
        private readonly JsonTail<Evidence> logs = new JsonTail<Evidence>(Decode);
        private DateTimeOffset remoteCacheAt, remoteFrom, remoteUntil;
        private List<Evidence> remoteCache = new List<Evidence>();
        internal BackgroundData(Local app) { this.app = app; }
        private static readonly Regex FileDay = new Regex(@"-(\d{8})(?:-part-\d+)?\.jsonl$", RegexOptions.Compiled);
        internal static DateTimeOffset HistoryStart(DateTimeOffset now) { return now.ToLocalTime().Date.AddDays(-29); }
        internal Report Read(DateTimeOffset from, DateTimeOffset until, bool remote)
        {
            if (!Directory.Exists(app.Runtime)) return new Report(from, until, new List<Sample>(), new List<Evidence>());
            var rows = new List<Sample>();
            var events = new List<Evidence>();
            DateTime day = from.ToLocalTime().Date.AddDays(-1), end = until.ToLocalTime().Date;
            foreach (var file in new DirectoryInfo(app.Runtime).EnumerateFiles("*.jsonl"))
            {
                DateTime parsed;
                if (!DateTime.TryParseExact(FileDay.Match(file.Name).Groups[1].Value, "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.None, out parsed) || parsed < day || parsed > end) continue;
                if (file.Name.StartsWith("samples-", StringComparison.OrdinalIgnoreCase)) rows.AddRange(samples.Read(file).Where(x => x.At >= from.AddMinutes(-10) && x.At <= until));
                else if (file.Name.StartsWith("monitor-") || file.Name.StartsWith("watchdog-") || file.Name.StartsWith("manual-") || file.Name.StartsWith("switch-"))
                    events.AddRange(logs.Read(file).Where(x => x.At >= from.AddMinutes(-10) && x.At <= until));
            }
            samples.ForgetMissing(); logs.ForgetMissing();
            if (remote && !app.Fixture)
            {
                var now = DateTimeOffset.Now;
                if (now - remoteCacheAt > TimeSpan.FromSeconds(65) || remoteFrom > from.AddMinutes(1) || remoteUntil < until.AddMinutes(-2))
                {
                    remoteCache = ReadRemote(from, until, app.CampusInterface).ToList();
                    remoteCacheAt = now; remoteFrom = from; remoteUntil = until;
                }
                events.AddRange(remoteCache.Where(e => e.At >= from && e.At <= until));
                var boots=events.Where(e=>e.Event=="WindowsBoot").Select(e=>e.At).ToArray();
                for (int i=0; i<events.Count; i++)
                {
                    var e=events[i];
                    if(e.Event=="WorkerExited" && boots.Any(t=>t<=e.At && e.At-t<=TimeSpan.FromMinutes(3)))
                        events[i]=new Evidence {At=e.At, Event="WorkerAfterBoot", Source=e.Source, Note=e.Note+" · 关联同窗口的 Windows 启动", Pid=e.Pid};
                }
            }
            return new Report(from, until, rows.GroupBy(x => x.At.ToString("o") + "/" + x.Pid).Select(g => g.First()).OrderBy(x => x.At).ToList(),
                events.GroupBy(x => x.At.ToString("o") + "/" + x.Source + "/" + x.Event + "/" + x.Note).Select(g => g.First()).OrderBy(x => x.At).ToList());
        }
        internal static Evidence Decode(Dictionary<string, object> row)
        {
            if(row.Text("Dataset")=="Fixture"||row.Text("Dataset")=="Observe")return null;
            var at = row.Time("Time");
            string evt = row.Text("Event");
            if (at == DateTimeOffset.MinValue || evt == "") return null;
            var data = row.Map("Data");
            string state = data.Text("Internet");
            string note = "";
            switch (evt)
            {
                case "Probe":
                    note = Strings.State(state);
                    var probe = data.Items("Probes").Select(Data.Object).Where(p => new[] { "Microsoft", "Huawei", "Google", "PortalFallback" }.Contains(p.Text("Target")));
                    note += "  " + string.Join("  ", probe.Select(p => p.Text("Target") + " HTTP " + p.Int("Http") + " / curl " + p.Int("Curl") +
                        (p.Number("FirstByte").HasValue ? " / " + Strings.Number(p.Number("FirstByte"), " ms") : "")));
                    break;
                case "ReconnectAttempt": case "ReconnectResult":
                    note = Strings.State(data.Text("Action"));
                    if (data.Get("ExitCode") != null) note += "  ·  退出码 " + data.Int("ExitCode");
                    if (data.Text("Result") != "") note += "  ·  " + Strings.State(data.Text("Result"));
                    if (data.Get("Ms") != null) note += "  ·  " + data.Int("Ms") + " ms";
                    if (data.Text("Action") == "Dhcp" && data.Int("ExitCode") != 0) state = "DhcpFailure";
                    if(evt=="ReconnectResult" && ((data.Get("ExitCode")!=null && data.Int("ExitCode")==0) ||
                        data.Text("Result")=="PortalResponse"))state="ActionCompleted";
                    if(data.Get("Attempt")!=null)note += " · 第 "+data.Int("Attempt")+" 次";
                    break;
                case "NetworkEvent":
                    var recorded = data.Time("ObservedAt");
                    if (recorded != DateTimeOffset.MinValue) at = recorded;
                    string channel = data.Text("Source");
                    note = (channel == "CmccWlan" ? "WLAN-AutoConfig" : channel == "CmccNcsi" ? "NCSI" : "System") +
                        " 事件 " + data.Int("Id") + (data.Number("Record").HasValue ? " / 记录 " + data.Number("Record").Value.ToString("0") : "");
                    if (channel == "Sleep" || channel == "Wake") evt = channel;
                    else if (data.Int("Id") == 8001 || data.Int("Id") == 8003) evt = "NetworkSwitch";
                    break;
                case "WorkerExited": case "WorkerPlannedExit": case "WorkerAfterBoot": case "HeartbeatLate": case "StoppedUnresponsiveWorker": case "WorkerLaunch":
                    note = "后台 PID " + data.Int("WorkerPid"); break;
                case "ProxyState":
                    state = data.Text("State"); note = Strings.State(state); break;
                case "RemoteService":
                    state = data.Text("RayLink");
                    if (state == "Stopped") evt = "RayStopped";
                    note = Strings.State(state) + "  ·  " + Strings.State(data.Text("StartMode"));
                    if (data.Get("ServicePid") != null) note += "  ·  服务 PID " + data.Int("ServicePid");
                    break;
                case "RayLinkStart": note = "Windows 服务启动请求退出码 " + data.Int("ExitCode"); break;
                case "ConfigLoaded": note = data.Text("State") == "Recovered" ? "已从最近有效配置恢复" : data.Text("State") == "InvalidSafeDefaults" ? "配置损坏，使用保守值" : "正常检测间隔 " + data.Int("NormalSec") + " 秒"; break;
                case "PortalVerified":
                    note="静默访问 "+data.Int("Attempts")+" 次，浏览器请求 "+data.Int("BrowserAttempts")+" 次，后续公网复测通过";
                    break;
                case "PowerRequest": note=Strings.State(data.Text("State")); break;
            }
            string component = row.Text("Component");
            return new Evidence { At = at, Event = evt, State = state, Pid = row.Int("Pid"), Source = component == "watchdog" ? "Watchdog" : component == "manual" ? "手动连接" : "校园网后台", Note = note.Trim() };
        }
        private static IEnumerable<Evidence> ReadRemote(DateTimeOffset from, DateTimeOffset until, Guid wifi)
        {
            var output = new List<Evidence>();
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "RayLink");
            try
            {
                if (Directory.Exists(folder))
                foreach (var file in new DirectoryInfo(folder).EnumerateFiles("raylink_client_*.log"))
                {
                    DateTime day;
                    string stamp = Path.GetFileNameWithoutExtension(file.Name).Substring("raylink_client_".Length);
                    if (!DateTime.TryParseExact(stamp, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out day) ||
                        day < from.ToLocalTime().Date || day > until.ToLocalTime().Date || file.Length > 8 * 1024 * 1024) continue;
                    using (var reader = new StreamReader(file.Open(FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)))
                    {
                        string line;
                        int n = 0;
                        while ((line = reader.ReadLine()) != null)
                        {
                            n++;
                            string kind = line.IndexOf("on_peer_disconnect", StringComparison.OrdinalIgnoreCase) >= 0 ? "RayPeerDown" :
                                line.IndexOf("on_peer_connected", StringComparison.OrdinalIgnoreCase) >= 0 ? "RayPeerUp" :
                                Regex.IsMatch(line, @"\bon_login\b", RegexOptions.IgnoreCase) ? "RayLogin" :
                                Regex.IsMatch(line, @"\bon_online\b", RegexOptions.IgnoreCase) ? "RayOnlineEvent" : "";
                            if (kind == "") continue;
                            var time = Regex.Match(line, @"\b\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{1,6}");
                            DateTimeOffset when;
                            if (!time.Success || !DateTimeOffset.TryParse(time.Value, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out when) || when < from || when > until) continue;
                            output.Add(new Evidence { At=when, Event=kind, Source="RayLink 客户端日志", Note=file.Name + " 第 " + n + " 行" });
                        }
                    }
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            ReadSystem(output, from, until);
            if (wifi != Guid.Empty) ReadNcsi(output,from,until,wifi);
            return output;
        }
        private static void ReadSystem(List<Evidence> output, DateTimeOffset from, DateTimeOffset until)
        {
            try
            {
                string expression = "*[System[(Provider[@Name='Service Control Manager'] and (EventID=7031 or EventID=7034 or EventID=7036)) or " +
                    "(Provider[@Name='Microsoft-Windows-Kernel-Power'] and (EventID=42 or EventID=107)) or (Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1) or " +
                    "(Provider[@Name='Microsoft-Windows-Kernel-General'] and EventID=12)] " +
                    "and System[TimeCreated[@SystemTime>='" + from.UtcDateTime.ToString("o") + "' and @SystemTime<='" + until.UtcDateTime.ToString("o") + "']]]";
                using (var reader = new EventLogReader(new EventLogQuery("System", PathType.LogName, expression)))
                {
                    EventRecord entry;
                    while ((entry = reader.ReadEvent()) != null)
                    using (entry)
                    {
                        if (!entry.TimeCreated.HasValue) continue;
                        bool service = entry.ProviderName == "Service Control Manager";
                        if (service && !entry.Properties.Any(value => Convert.ToString(value.Value).Equals("RayLink Service", StringComparison.OrdinalIgnoreCase) ||
                            Convert.ToString(value.Value).Equals("RayLinkService", StringComparison.OrdinalIgnoreCase))) continue;
                        string name = service ? (entry.Id == 7036 ? "RayChanged" : "RayFailure") : entry.Id == 42 ? "Sleep" : entry.Id == 12 ? "WindowsBoot" : "Wake";
                        output.Add(new Evidence { At = new DateTimeOffset(entry.TimeCreated.Value), Event = name, Source = "Windows System",
                            Note = "事件 " + entry.Id + " / 记录 " + entry.RecordId });
                    }
                }
            }
            catch (EventLogException) { }
            catch (UnauthorizedAccessException) { }
        }
        private static void ReadNcsi(List<Evidence> output, DateTimeOffset from, DateTimeOffset until, Guid wifi)
        {
            try
            {
                string query = "*[System[EventID=4042 and TimeCreated[@SystemTime>='" + from.UtcDateTime.ToString("o") +
                    "' and @SystemTime<='" + until.UtcDateTime.ToString("o") + "']]]";
                using(var reader = new EventLogReader(new EventLogQuery("Microsoft-Windows-NCSI/Operational", PathType.LogName, query)))
                {
                    EventRecord entry;
                    while((entry = reader.ReadEvent()) != null)
                    using(entry)
                    {
                        if(!entry.TimeCreated.HasValue) continue;
                        var xml = new XmlDocument(); xml.LoadXml(entry.ToXml());
                        var fields = xml.GetElementsByTagName("Data").OfType<XmlElement>().ToDictionary(n=>n.GetAttribute("Name"),n=>n.InnerText);
                        string guid,family,reason,state;
                        Guid adapter;
                        if(!fields.TryGetValue("InterfaceGuid",out guid) || !Guid.TryParse(guid,out adapter) || adapter != wifi ||
                            !fields.TryGetValue("Family",out family) || family!="0" || !fields.TryGetValue("CapabilityChangeReason",out reason) ||
                            !fields.TryGetValue("Capability",out state)) continue;
                        string key = state == "1" && reason == "7" ? "NcsiPortal" : state == "2" && reason == "4" ? "NcsiInternet" : "";
                        if(key!="") output.Add(new Evidence { At=new DateTimeOffset(entry.TimeCreated.Value), Event=key, Source="Windows NCSI",
                            Note="事件 4042 / 记录 " + entry.RecordId });
                    }
                }
            }
            catch (EventLogException) { }
            catch (UnauthorizedAccessException) { }
            catch (XmlException) { }
        }
    }

    internal sealed class Report
    {
        internal readonly List<Sample> Samples;
        internal readonly List<Evidence> Events;
        internal readonly List<Fault> Faults = new List<Fault>();
        internal readonly DateTimeOffset From, Until;
        internal double Online, Offline, Longest, Continuous;
        internal int PortalCount;
        internal double Coverage { get { return Until > From ? (Online + Offline) / (Until - From).TotalSeconds : 0; } }
        internal double? Availability { get { return Online + Offline <= 0 ? (double?)null : Online / (Online + Offline); } }
        internal double Unknown { get { return Math.Max(0, (Until - From).TotalSeconds - Online - Offline); } }
        internal Report(DateTimeOffset from, DateTimeOffset until, List<Sample> rows, List<Evidence> events)
        {
            From = from; Until = until; Samples = rows; Events = events;
            var breaks = events.Where(e => e.Event == "Sleep" || e.Event == "Wake" || e.Event=="WindowsBoot").Select(e => e.At).ToArray();
            DateTimeOffset lastEnd = DateTimeOffset.MinValue;
            Fault fault = null;
            double runningOnline = 0;
            for (int i = 0; i < rows.Count; i++)
            {
                Sample row = rows[i];
                if (row.At >= From && row.State == "Portal" && (i == 0 || rows[i-1].State != "Portal")) PortalCount++;
                Sample next = i + 1 < rows.Count ? rows[i + 1] : null;
                DateTimeOffset end = next == null ? Until : next.At;
                DateTimeOffset begin = row.At < From ? From : row.At;
                double gap = (end - row.At).TotalSeconds;
                bool recent = row.Every >= 5 && gap <= row.Every + 14 && (next == null || next.Pid == row.Pid) &&
                    (next==null || !row.ClockMs.HasValue || !next.ClockMs.HasValue ||
                        Math.Abs(gap-(next.ClockMs.Value-row.ClockMs.Value)/1000d)<=4) &&
                    !breaks.Any(at => at > row.At && at <= end);
                double seconds = recent ? Math.Max(0, (end - begin).TotalSeconds) : 0;
                if (row.Internet == 0 && row.At >= From && (fault == null || lastEnd < row.At))
                {
                    fault = new Fault { Begin=row.At, End=row.At, Kind=row.Category, InternetEpisode=true,
                        Note=row.State == "Portal" ? "识别到运营商门户。会话被要求重新认证的上游原因未知。" :
                            row.State == "InternetUnavailable" ? "多个探测点未能验证公网，运营商或上游故障仍待查证。" : "由后台状态采样确认，触发原因待核查。" };
                    Faults.Add(fault);
                }
                if (row.Internet == 0 && fault != null)
                {
                    if(fault.Transitions.Count==0 || fault.Transitions.Last().State!=row.Category)
                        fault.Transitions.Add(new Evidence {At=row.At,Event=row.Category,State=row.Category,Source="生产采样",Note="该次中断内的状态"});
                    fault.End = recent ? end : row.At;
                    fault.Seconds += seconds;
                    fault.Verified = recent && next != null && next.Internet == 1;
                    Longest = Math.Max(Longest, fault.Seconds);
                }
                if (row.Internet == 0) Offline += seconds;
                if (row.Internet == 1)
                {
                    Online += seconds;
                    runningOnline = lastEnd == row.At ? runningOnline + seconds : seconds;
                } else runningOnline = 0;
                if (row.Internet != 0 || !recent) fault = null;
                lastEnd = recent ? end : row.At;
            }
            Continuous = lastEnd == Until ? runningOnline : 0;
            foreach (var item in Faults)
            {
                item.Attempted = events.Any(e => e.Event == "ReconnectAttempt" && e.At >= item.Begin && e.At <= item.End);
                item.ActionCompleted=events.Any(e=>e.Event=="ReconnectResult" && e.State=="ActionCompleted" && e.At>=item.Begin && e.At<=item.End);
            }
            foreach(var portal in events.Where(e => e.At >= From && e.Event=="NcsiPortal"))
            {
                if (rows.Any(s => s.State == "Portal" && Math.Abs((s.At-portal.At).TotalSeconds)<90)) continue;
                var next = events.FirstOrDefault(e => e.At > portal.At && (e.Event == "NcsiInternet" || e.Event=="Sleep" || e.Event=="WindowsBoot" || e.Event=="NcsiPortal"));
                bool recovered = next != null && next.Event=="NcsiInternet";
                PortalCount++;
                Faults.Add(new Fault { Begin=portal.At, End=recovered?next.At:portal.At, Kind="NcsiPortal", Verified=recovered,
                    Seconds=recovered?(next.At-portal.At).TotalSeconds:0,
                    Note=portal.Note + (recovered ? "，公网恢复对应 " + next.Note + "。Windows 确认两次状态切换，此时段的持续监测覆盖仍未知。" : "，尚未找到连续的恢复证据。") });
            }
            foreach (var e in events.Where(e => e.At >= From && (e.Event == "WorkerExited" || e.Event == "HeartbeatLate" || e.Event == "StoppedUnresponsiveWorker" ||
                e.Event == "RayFailure" || e.Event == "RayStopped" || e.Event == "Sleep" || e.Event == "Wake" || e.Event == "NetworkSwitch" ||
                e.Event == "MonitorFailed" || e.Event == "ProbeError" || (e.Event == "ProxyState" && e.State == "LocalUnavailable") || e.State == "DhcpFailure" ||
                (e.Event == "Probe" && (e.State == "Partial" || e.State == "LinkUnknown" || e.State == "ProbeError")))))
            {
                string kind = e.State == "DhcpFailure" || e.Event == "ProxyState" || e.Event == "Probe" ? e.State : e.Event;
                if (Faults.Any(f => f.Kind == kind && (e.At - f.Begin).TotalSeconds >= 0 && (e.At - f.Begin).TotalSeconds < 60)) continue;
                Faults.Add(new Fault { Begin=e.At, End=e.At, Kind=kind, Note=e.Source + "  ·  " + e.Note });
            }
            Faults.Sort((a,b) => b.Begin.CompareTo(a.Begin));
        }
        internal IEnumerable<Evidence> Timeline(Fault fault)
        {
            var end = fault.End > fault.Begin ? fault.End.AddMinutes(2) : fault.Begin.AddMinutes(2);
            return Events.Where(e => e.At >= fault.Begin.AddMinutes(-2) && e.At <= end).Concat(fault.Transitions);
        }
        internal void Export(string path)
        {
            var rows = Faults.Select(f => new { At = f.Begin.ToString("o"), End = f.End.ToString("o"), Kind = Strings.State(f.Group),
                Seconds = Math.Round(f.Seconds, 1), f.Attempted, f.ActionCompleted, Verified = f.Verified, Basis = f.Note,
                Transitions=f.Transitions.Select(t=>new {At=t.At.ToString("o"),State=Strings.State(t.State)}).ToArray() }).ToArray();
            var events = Events.Where(e => e.At >= From).Select(e => new { At=e.At.ToString("o"), Type=Strings.State(e.Event), e.Source, e.Note }).ToArray();
            string output;
            switch (Path.GetExtension(path).ToLowerInvariant())
            {
                case ".json":
                    output = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Serialize(new {
                        Version=1, Dataset="Production", From=From.ToString("o"), Until=Until.ToString("o"), Online, Offline, Unknown, Coverage, Faults=rows, Events=events
                    });
                    break;
                case ".csv":
                    var csv=new StringBuilder("类别,时间,结束时间,事件,来源,持续秒数,复测恢复,依据\r\n");
                    foreach (var f in rows)
                    {
                        csv.AppendLine(string.Join(",", new[] { "故障", f.At, f.End, f.Kind, "", Value(f.Seconds), f.Verified.ToString(), f.Basis }.Select(Quote)));
                        foreach(var state in f.Transitions) csv.AppendLine(string.Join(",",new[]{"状态",state.At,"",state.State,"生产采样","","",""}.Select(Quote)));
                    }
                    foreach (var e in events) csv.AppendLine(string.Join(",", new[] { "记录", e.At, "", e.Type, e.Source, "", "", e.Note }.Select(Quote)));
                    output=csv.ToString(); break;
                default:
                    var md=new StringBuilder("# CMCC Connect 生产诊断\n\n" + From.ToString("o") + " 至 " + Until.ToString("o") + 
                        "\n\n覆盖率 " + Coverage.ToString("P1") + " · 在线 " + Strings.Duration(Online) + " · 离线 " + Strings.Duration(Offline) +
                        " · 未监测 " + Strings.Duration(Unknown) + "\n\n## 故障\n\n");
                    foreach(var f in rows)
                    {
                        md.AppendLine("- " + f.At + "  " + f.Kind + "  " + f.Basis + (f.Verified ? "。已复测恢复。" : ""));
                        foreach(var state in f.Transitions)md.AppendLine("  - "+state.At+"  "+state.State);
                    }
                    md.AppendLine("\n## 事件\n");
                    foreach(var e in events) md.AppendLine("- " + e.At + "  " + e.Type + "  " + e.Source + "  " + e.Note);
                    output=md.ToString(); break;
            }
            File.WriteAllText(path, output, new UTF8Encoding(true));
        }
        private static string Value(double n) { return n.ToString("0.0", CultureInfo.InvariantCulture); }
        private static string Quote(string value) { return "\"" + value.Replace("\"", "\"\"") + "\""; }
    }
}

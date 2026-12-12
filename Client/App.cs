using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using Forms = System.Windows.Forms;
using Draw = System.Drawing;

[assembly: AssemblyTitle("CMCC Connect")]
[assembly: AssemblyProduct("CMCC Connect")]
[assembly: AssemblyVersion("1.0.5.0")]
[assembly: AssemblyFileVersion("1.0.5.0")]

namespace CmccConnect
{
    internal static class Program
    {
        [STAThread]
        internal static int Main(string[] args)
        {
            string log = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CMCCConnect");
            string root = Option(args, "--root") ?? (Portable.Present ? Portable.DefaultRoot : log);
            bool diagnostic = args.Contains("--diagnose");
            bool guard = args.Contains("--portable-guard");
            bool stop = args.Contains("--portable-stop");
            Portable portable = null;
            string capture = Option(args, "--capture");
            string captureCase = Option(args, "--capture-case");
            string verify = Option(args, "--verify");
            string stability=Option(args,"--stability");
            bool fixture = Option(args, "--root") != null;
            if(captureCase!=null && (!fixture || capture==null))return 2;
            string sid = System.Security.Principal.WindowsIdentity.GetCurrent().User.Value;
            try
            {
                if (Portable.Present && !fixture)
                {
                    portable = new Portable(root);
                    portable.LogEnvironment();
                    if (diagnostic)
                    {
                        string missing = portable.CheckDependencies();
                        portable.Log("diagnostics", missing == "" ? "dependencies-present" : missing);
                        Process.Start(new ProcessStartInfo(Path.Combine(root, "startup.log")) { UseShellExecute = true });
                        return missing == "" ? 0 : 1;
                    }
                }
                var local = new Local(root, fixture, portable);
                if (guard || stop)
                {
                    if (portable == null) return 2;
                    if (stop) portable.Stop(local); else portable.StartGuard(local, false);
                    return 0;
                }
                if (verify != null) return Verification.Run(local, verify);
                if(stability!=null)
                {
                    int hours;
                    string output=Option(args,"--result");
                    if(fixture || output==null || !int.TryParse(stability,out hours) || (hours!=24 && hours!=72))return 2;
                    Verification.Stability(local,hours,output);
                    return 0;
                }
                string instance=sid+(portable!=null?"-Portable-"+portable.Id+"-"+StringComparer.OrdinalIgnoreCase.GetHashCode(Path.GetFullPath(root)):fixture?"-Fixture-"+StringComparer.OrdinalIgnoreCase.GetHashCode(Path.GetFullPath(root)):"");
                using (var mutex = new Mutex(false, @"Local\CMCCConnectDesktop-" + instance))
                using (var show = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\CMCCConnectDesktopShow-" + instance))
                {
                    bool owned = false;
                    if (capture == null)
                    {
                        try { owned = mutex.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
                        if (!owned) { show.Set(); return 0; }
                    }
                    try
                    {
                        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                        var window = new MainWindow(local, capture != null);
                        var registered = capture != null ? null : ThreadPool.RegisterWaitForSingleObject(show, delegate { window.Dispatcher.BeginInvoke(new Action(window.Bring)); }, null, -1, false);
                        window.Loaded += async delegate
                        {
                            if (capture != null)
                            {
                                try { await window.Capture(capture,captureCase); }
                                catch (Exception ex) { Directory.CreateDirectory(capture);File.WriteAllText(Path.Combine(capture,"capture-error.txt"),ex.GetType().Name+" "+ex.Message);app.Shutdown(1);return; }
                                app.Shutdown(0);
                            }
                            else
                            {
                                if (args.Contains("--tray") && local.ReadConfig().Flag("Tray") && !window.ShowWindowAtStartup) window.Hide();
                                if (portable != null)
                                {
                                    try { await window.StartPortable(); }
                                    catch (Exception error) { portable.Log("first-start", "failed", error); }
                                }
                                await window.Refresh(true);
                            }
                        };
                        window.Show();
                        int result = app.Run();
                        if (registered != null) registered.Unregister(null);
                        return result;
                    }
                    finally { if (owned) mutex.ReleaseMutex(); }
                }
            }
            catch (Exception ex)
            {
                if (portable != null) portable.Log("startup", "failed", ex);
                if (capture == null && verify == null && stability == null && !guard && !stop)
                    MessageBox.Show(Portable.Present ?
                        "CMCC Connect 无法启动。请完整解压至可写目录，并检查包内启动诊断。\n" +
                        (ex is InvalidDataException ? ex.Message : ex.GetType().Name) :
                        "CMCC Connect 无法启动（" + ex.GetType().Name + "）。请确认已完成安装，或下载正式便携包。",
                        "CMCC Connect", MessageBoxButton.OK, MessageBoxImage.Error);
                return 1;
            }
        }
        private static string Option(string[] args, string key)
        {
            int index = Array.IndexOf(args, key);
            return index >= 0 && index + 1 < args.Length ? args[index+1] : null;
        }
    }

    internal sealed partial class MainWindow : Window
    {
        private readonly Local local;
        private readonly BackgroundData history;
        private readonly object historyLock = new object();
        private readonly bool captureOnly;
        private readonly DispatcherTimer timer = new DispatcherTimer();
        private readonly Dictionary<string, TextBlock> fields = new Dictionary<string, TextBlock>();
        private readonly Dictionary<string, FrameworkElement> editors = new Dictionary<string, FrameworkElement>();
        private readonly List<Plot> plots = new List<Plot>();
        private Dictionary<string, object> config, status = Data.Object(null), heartbeat = Data.Object(null), watchdog = Data.Object(null);
        private Border canvas;
        private StackPanel page;
        private ScrollViewer scroll;
        private TextBlock notice, sidebarState;
        private ListBox faultList;
        private StackPanel faultDetail;
        private Report recent, report;
        private Forms.NotifyIcon tray;
        private readonly Dictionary<string, Draw.Icon> icons = new Dictionary<string, Draw.Icon>();
        private TextBlock overviewHealth;
        private string taskState = "未知", nav = "总览", observedKey = "", faultSignature = "", remoteSignature = "";
        private string editorRevision="";
        private TaskObservation taskObservation=new TaskObservation();
        private PowerObservation power;
        private int rayStartAccess = -1;
        private bool dark, closing, refreshing, darkForced, updatingList, checkPending;
        private DateTimeOffset reportRefresh, taskRefresh, outageSince, lastNotify, lastCheck, lastPortal;
        private DateTimeOffset customFrom, customUntil;
        private int range = 1;
        private bool backendAlive;
        private long receiveCounter, sendCounter;
        private DateTimeOffset rateAt;
        private double? liveDown, liveUp;
        private string rateAdapter = "";
        private Brush Bg, CardBg, Outline, TextBrush, Muted, Accent, Tint, Secondary, Good, Warn, Bad, Side, SideText;

        internal MainWindow(Local local, bool captureOnly)
        {
            this.local = local; this.captureOnly = captureOnly;
            history = new BackgroundData(local); config = local.ReadConfig();
            Title = "CMCC Connect";
            Width = 1080; Height = 740; MinWidth = 560; MinHeight = 430;
            if (SystemParameters.WorkArea.Width < Width) Width = Math.Max(MinWidth, SystemParameters.WorkArea.Width - 32);
            if (SystemParameters.WorkArea.Height < Height) Height = Math.Max(MinHeight, SystemParameters.WorkArea.Height - 38);
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            FontFamily = new FontFamily("Segoe UI, Microsoft YaHei UI");
            Language = System.Windows.Markup.XmlLanguage.GetLanguage("zh-CN");
            FontSize = 13; UseLayoutRounding = true; SnapsToDevicePixels = true;
            try { Icon = Imaging.CreateBitmapSourceFromHIcon(Draw.Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location).Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions()); }
            catch (Exception ex) { Trace.WriteLine(ex.GetType().Name); }
            InitializeFluent(); SetTheme(); Build();
            if (!captureOnly) CreateTray();
            timer.Interval = TimeSpan.FromSeconds(2);
            timer.Tick += async delegate { await Refresh(false); };
            if (!captureOnly) timer.Start();
            IsVisibleChanged += delegate { UpdateRefreshInterval(); };
            StateChanged += delegate { UpdateRefreshInterval(); };
            Closing += delegate(object sender, System.ComponentModel.CancelEventArgs e)
            {
                if (!closing && !captureOnly && config.Flag("Tray")) { e.Cancel = true; Hide(); return; }
                DisposeTray();
            };
            Closed += delegate { Application.Current.Shutdown(); };
            PreviewKeyDown += delegate(object sender, KeyEventArgs e)
            {
                if (e.Key == Key.F5) { e.Handled = true; CheckNow(); }
                if (e.Key == Key.S && (Keyboard.Modifiers & ModifierKeys.Control) != 0 && nav == "设置") { e.Handled = true; SaveSettings(); }
            };
        }
        private void UpdateRefreshInterval()
        {
            timer.Interval = TimeSpan.FromSeconds(checkPending || IsVisible && WindowState != WindowState.Minimized ? 2 : 15);
        }
        private static Brush Color(string hex)
        {
            var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
            brush.Freeze(); return brush;
        }
        private bool WantsDark() { return config.Int("Theme") == 2 || (config.Int("Theme") == 0 && Local.SystemDark()); }
        private void SetTheme()
        {
            if (!darkForced) dark = WantsDark();
            ApplyFluent();
        }
        private void Build()
        {
            var root = new Grid();
            bool collapsed=narrow || paneHidden || appearance.Int("Pane")==1;
            root.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(collapsed?50:180) });
            root.ColumnDefinitions.Add(new ColumnDefinition());
            root.Children.Add(Navigation());
            canvas = new Border { Background=mica?Brushes.Transparent:Bg };
            Grid.SetColumn(canvas,1);root.Children.Add(canvas);
            var main = new DockPanel();
            notice = Label("", 12, Accent); notice.Margin = new Thickness(20,4,20,9);
            notice.Visibility = Visibility.Collapsed; DockPanel.SetDock(notice, Dock.Bottom); main.Children.Add(notice);
            scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            page = new StackPanel { Margin=new Thickness(Compact?14:22,Compact?13:19,Compact?14:22,14), MaxWidth=1320 };
            scroll.Content = page; main.Children.Add(scroll); canvas.Child = main; Content = root;
            fields.Clear(); editors.Clear(); plots.Clear(); faultList=null; faultDetail=null; overviewHealth=null;detectButton=portalButton=pauseButton=null;
            switch (nav)
            {
                case "网络质量": Quality(); break;
                case "历史统计": Statistics(); break;
                case "故障中心": FaultCenter(); break;
                case "远控可靠性": Remote(); break;
                case "设置": Settings(); break;
                default: Overview(); break;
            }
        }
        internal void Bring()
        {
            if (!IsVisible) Show();
            if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
            Activate(); Focus();
        }
        private void ExitGui()
        {
            closing = true; timer.Stop(); DisposeTray(); Close();
        }
        private void CreateTray()
        {
            foreach (var entry in new[] { "Online","Fault","Recovering","Auth","Paused","Backend" })
            {
                var hue = entry == "Online" ? Draw.Color.Teal : entry == "Recovering" ? Draw.Color.RoyalBlue :
                    entry == "Auth" ? Draw.Color.DarkOrange : entry == "Paused" ? Draw.Color.DimGray : Draw.Color.Firebrick;
                using (var bmp = new Draw.Bitmap(32,32))
                using (var graphics = Draw.Graphics.FromImage(bmp))
                using (var fill = new Draw.SolidBrush(hue))
                using (var stroke = new Draw.Pen(Draw.Color.White, 2.5f))
                {
                    graphics.SmoothingMode = Draw.Drawing2D.SmoothingMode.AntiAlias;
                    graphics.FillEllipse(fill,1,1,30,30);
                    graphics.DrawArc(stroke,7,9,18,12,214,112); graphics.DrawArc(stroke,11,14,10,8,212,116);
                    graphics.FillEllipse(Draw.Brushes.White,14,20,4,4);
                    IntPtr handle = bmp.GetHicon();
                    try { using (var ico=Draw.Icon.FromHandle(handle)) icons[entry]=(Draw.Icon)ico.Clone(); }
                    finally { DestroyIcon(handle); }
                }
            }
            var menu = new Forms.ContextMenuStrip();
            TrayItem(menu, "打开主界面", Bring);
            TrayItem(menu, "立即检测", CheckNow);
            TrayItem(menu, "打开校园网认证", OpenPortal);
            TrayItem(menu, "暂停 / 恢复自动保活", Pause);
            TrayItem(menu, "查看最新故障", OpenFaults);
            TrayItem(menu, "导出诊断报告", async () => { Bring(); await Export(); });
            menu.Items.Add(new Forms.ToolStripSeparator());
            TrayItem(menu, "退出图形界面", ExitGui);
            tray = new Forms.NotifyIcon { Icon=icons["Backend"], Visible=config.Flag("Tray"), Text="CMCC Connect", ContextMenuStrip=menu };
            ThemeTray(menu);
            tray.MouseClick += delegate(object sender, Forms.MouseEventArgs e)
            {
                if (e.Button == Forms.MouseButtons.Left) Dispatcher.BeginInvoke(new Action(Bring));
            };
            tray.BalloonTipClicked += delegate { Dispatcher.BeginInvoke(new Action(OpenFaults)); };
        }
        [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern bool DestroyIcon(IntPtr handle);
        private void TrayItem(Forms.ContextMenuStrip menu, string title, Action action)
        { menu.Items.Add(title, null, delegate { Dispatcher.BeginInvoke(action); }); }
        private void DisposeTray()
        {
            if (tray != null) { tray.Visible = false; tray.Dispose(); tray = null; }
            foreach (var icon in icons.Values) icon.Dispose();
            icons.Clear();
        }
        private bool SettingsApplied { get { return backendAlive && heartbeat.Text("ConfigRevision")==config.Text("Revision"); } }
        private string ModeTitle
        {
            get
            {
                if (!backendAlive) return "后台心跳未知";
                if (!SettingsApplied) return "配置等待后台确认";
                switch(heartbeat.Text("Mode"))
                {
                    case "Automatic": return "自动恢复启用";
                    case "Paused": return "自动恢复暂停至 "+Strings.At(config.Time("PauseUntilUtc"),"HH:mm");
                    case "MonitorOnly": return "仅监测 · 自动恢复关闭";
                    case "Stopped": return "网络监测已停止";
                    default: return "等待后台状态";
                }
            }
        }
        private void Notify(string key, bool important, string message)
        {
            if (tray == null || config.Int("Notify") == 0 || (!important && config.Int("Notify") < 2) ||
                DateTimeOffset.Now - lastNotify < TimeSpan.FromMinutes(3)) return;
            lastNotify = DateTimeOffset.Now;
            tray.Visible = true;
            tray.ShowBalloonTip(4500, "CMCC Connect", message, important ? Forms.ToolTipIcon.Warning : Forms.ToolTipIcon.Info);
        }
        private void UpdateTray()
        {
            if (tray == null) return;
            var network = Local.SampleFresh(status,heartbeat,backendAlive,DateTimeOffset.Now)?status.Map("Sample").Text("State"):"";
            string key = !backendAlive ? "Backend" : SettingsApplied && heartbeat.Text("Mode")!="Automatic" ? "Paused" : status.Text("Auth") == "InteractiveRequired" || network == "Portal" ? "Auth" :
                status.Text("Stage") == "Recovering" || status.Text("Stage") == "Verifying" ? "Recovering" : network == "Online" ? "Online" : "Fault";
            tray.Icon = icons[key];
            tray.Text = "CMCC Connect  ·  " + (key == "Backend" || key == "Paused" ? ModeTitle : key == "Recovering" ? "正在恢复" : Strings.State(network));
            tray.Visible = config.Flag("Tray");
            var now = DateTimeOffset.Now;
            if (network == "Online" && observedKey != "" && observedKey != "Online" && outageSince != DateTimeOffset.MinValue)
                Notify(key, true, "独立外网探测已确认校园网恢复。");
            if (network == "Online") outageSince = DateTimeOffset.MinValue;
            else if (outageSince == DateTimeOffset.MinValue) outageSince = now;
            if (key == "Auth" && observedKey != "Portal") Notify(key, true, "检测到校园网认证门户，可从客户端打开认证。");
            if ((key == "Fault" || key == "Backend") && now - outageSince > TimeSpan.FromSeconds(45))
                Notify(key, key == "Backend", key == "Backend" ? "未收到有效的后台心跳。" : "校园网持续异常，请查看故障中心。");
            observedKey = network;
        }
        private DateTimeOffset RangeStart { get { return range == 4 ? customFrom : DateTimeOffset.Now.AddHours(new[] {-1,-24,-168,-720}[range]); } }
        private DateTimeOffset RangeEnd { get { return range == 4 ? customUntil : DateTimeOffset.Now; } }
        internal async Task Refresh(bool force)
        {
            if (refreshing) return;
            refreshing = true;
            try
            {
                bool visible = IsVisible && WindowState != WindowState.Minimized || captureOnly;
                var now=DateTimeOffset.Now;
                bool loadReport = visible && (force || now - reportRefresh > TimeSpan.FromSeconds(35));
                bool loadTask = force || now - taskRefresh > TimeSpan.FromSeconds(45);
                DateTimeOffset from = RangeStart, until = RangeEnd;
                string section = nav;
                await Task.Run(() =>
                {
                    status=Data.Read(Path.Combine(local.Runtime,"current.json"));
                    heartbeat=Data.Read(Path.Combine(local.Runtime,"heartbeat.json"));
                    watchdog=Data.Read(Path.Combine(local.Runtime,"watchdog-status.json"));
                    config=local.ReadConfig();
                    backendAlive = Local.ProcessAlive(heartbeat) && Local.Fresh(heartbeat.Time("AtUtc"),now,config.Int("HeartbeatSec"));
                    if (visible && (section == "总览" || section == "网络质量")) ReadLiveRates(now);
                    if (loadTask)
                    {
                        taskObservation=local.Fixture?new TaskObservation():local.ReadOwnTask();
                        rayStartAccess = local.Fixture ? -1 : Local.RayStartAccess();
                        if(visible)power=PowerObservation.Read();
                        if(section=="设置")historyBytes=RuntimeBytes();
                        taskRefresh=now;
                    }
                    taskState=local.Fixture?"隔离实例":local.PortableMode != null && !config.Flag("BackgroundAtLogon")
                        ? "便携后台 · 登录自启关闭" : taskObservation.Describe(watchdog,now,config.Int("WatchdogSec"));
                    if (loadReport)
                    {
                        lock (historyLock)
                        {
                            recent=history.Read(now.AddHours(-24), now, section == "远控可靠性" || section == "故障中心");
                            report=section=="历史统计" || section=="故障中心" || section=="远控可靠性" ? history.Read(from,until,true) : recent;
                        }
                        reportRefresh=now;
                    }
                });
                if (local.PortableMode != null && !backendAlive && now - lastPortableGuard > TimeSpan.FromSeconds(45))
                    await RunPortableGuard(false);
                if (checkPending)
                {
                    bool finished = Local.SampleFresh(status,heartbeat,backendAlive,DateTimeOffset.Now)
                        && status.Map("Sample").Time("At") >= lastCheck;
                    if(finished || DateTimeOffset.Now - lastCheck >= TimeSpan.FromSeconds(40))
                    {
                        checkPending=false; UpdateRefreshInterval(); UpdateActionState(false);
                        if (visible) Say(finished ? "后台已返回新的网络检测结果。" : "等待检测结果超时，可稍后再试。");
                    }
                }
                if (visible)
                {
                    if (!darkForced && themeSignature!=ThemeKey() && nav!="设置") { SetTheme(); Build(); }
                    Paint();
                }
                UpdateTray();
            }
            catch (Exception ex) { if (IsVisible) Say("暂时无法刷新（" + ex.GetType().Name + "）。"); }
            finally { refreshing=false; }
        }
        private void ReadLiveRates(DateTimeOffset now)
        {
            liveDown=null; liveUp=null;
            string name=status.Map("Wifi").Text("Name");
            if (name=="" || status.Map("Sample").Text("Link")!="Associated" || !Local.SampleFresh(status,heartbeat,backendAlive,now)) { rateAt=DateTimeOffset.MinValue; return; }
            try
            {
                var card=NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n=>n.Name==name && n.NetworkInterfaceType==NetworkInterfaceType.Wireless80211);
                if(card==null || card.OperationalStatus!=OperationalStatus.Up){rateAt=DateTimeOffset.MinValue;return;}
                var statistics=card.GetIPStatistics();
                var seconds=(now-rateAt).TotalSeconds;
                if(card.Id==rateAdapter && seconds>=.7 && seconds<=9 && statistics.BytesReceived>=receiveCounter && statistics.BytesSent>=sendCounter)
                {
                    liveDown=(statistics.BytesReceived-receiveCounter)/seconds;
                    liveUp=(statistics.BytesSent-sendCounter)/seconds;
                }
                receiveCounter=statistics.BytesReceived;sendCounter=statistics.BytesSent;rateAt=now;rateAdapter=card.Id;
            }
            catch(NetworkInformationException){rateAt=DateTimeOffset.MinValue;}
        }
        private void Say(string message)
        {
            notice.Text = message; notice.Visibility = Visibility.Visible;
        }
        private void CheckNow()
        {
            if (DateTimeOffset.Now - lastCheck < TimeSpan.FromSeconds(5) || checkPending) { if (IsVisible) Say("检测请求已发送，请等待本轮结果。"); return; }
            bool fresh=Local.SampleFresh(status,heartbeat,backendAlive,DateTimeOffset.Now);
            if(RecoveryInProgress(fresh)){if(IsVisible)Say("后台正在恢复或复测网络，请等待本轮结果。");return;}
            try
            {
                if(backendAlive && heartbeat.Text("Mode")=="Stopped"){Say("监测已停止，请先在设置中开启。");return;}
                var requestedAt = DateTimeOffset.Now;
                local.RequestCheck(!backendAlive);
                lastCheck = requestedAt; checkPending = true; UpdateRefreshInterval(); UpdateActionState(false);
                if (IsVisible) Say("已请求后台立即检测。");
            }
            catch (Exception ex) { Say("无法发出检测请求（" + ex.GetType().Name + "）。"); }
        }
        private async void OpenPortal()
        {
            if (portalPending || DateTimeOffset.Now-lastPortal < TimeSpan.FromSeconds(8)) return;
            lastPortal=DateTimeOffset.Now; portalPending=true; Bring(); UpdateActionState(false);
            Say("正在查找运营商认证入口。");
            try
            {
                int result=await Task.Run(() => {
                    using (var process = local.StartScript("Open-CmccPortal.ps1")) return process.WaitForExit(32000) ? process.ExitCode : -1;
                });
                Say(result == 0 ? "已打开运营商认证页，请通过正常流程完成验证。" :
                    result == 2 ? "当前没有可用的 CMCC-EDU Wi-Fi 连接。" :
                    result == 4 ? "已打开 Windows 联网检测页，请按运营商步骤认证。" :
                    result == 3 ? "当前未检测到校园网认证门户。" : "暂时无法确认认证门户。");
            }
            catch (Exception ex) { Say("无法打开认证页（" + ex.GetType().Name + "）。"); }
            finally { portalPending=false; UpdateActionState(false); }
        }
        private async void Pause()
        {
            try
            {
                config=local.TogglePause();
                if (IsVisible) Say("已保存暂停设置，等待后台确认。");
                await Refresh(true);
            }
            catch (InvalidDataException ex) { if (IsVisible) Say(ex.Message); }
            catch (Exception ex) { if (IsVisible) Say("无法修改暂停状态（" + ex.GetType().Name + "）。"); }
        }
        private async void OpenFaults() { Bring(); nav="故障中心"; faultSignature=""; Build(); await Refresh(true); }
        private async Task Export()
        {
            var dialog = new SaveFileDialog { FileName="CMCC-诊断-" + DateTime.Now.ToString("yyyyMMdd-HHmm"), DefaultExt=".md",
                Filter="Markdown 报告 (*.md)|*.md|JSON 数据 (*.json)|*.json|CSV 事件表 (*.csv)|*.csv" };
            if (dialog.ShowDialog(this) != true) return;
            var from=RangeStart; var until=RangeEnd;
            try
            {
                await Task.Run(() => { Report data; lock(historyLock) data=history.Read(from,until,true); data.Export(dialog.FileName); });
                Say("已导出脱敏诊断报告。");
            }
            catch (Exception ex) { Say("无法导出诊断报告（" + ex.GetType().Name + "）。"); }
        }
    }
}

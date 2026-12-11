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
[assembly: AssemblyVersion("1.0.1.0")]
[assembly: AssemblyFileVersion("1.0.1.0")]

namespace CmccConnect
{
    internal static class Program
    {
        [STAThread]
        internal static int Main(string[] args)
        {
            string log = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CMCCConnect");
            string root = Option(args, "--root") ?? log;
            string capture = Option(args, "--capture");
            string verify = Option(args, "--verify");
            string stability=Option(args,"--stability");
            bool fixture = Option(args, "--root") != null;
            string sid = System.Security.Principal.WindowsIdentity.GetCurrent().User.Value;
            try
            {
                var local = new Local(root, fixture);
                if (verify != null) return Verification.Run(local, verify);
                if(stability!=null)
                {
                    int hours;
                    string output=Option(args,"--result");
                    if(fixture || output==null || !int.TryParse(stability,out hours) || (hours!=24 && hours!=72))return 2;
                    Verification.Stability(local,hours,output);
                    return 0;
                }
                using (var mutex = new Mutex(false, @"Local\CMCCConnectDesktop-" + sid))
                using (var show = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\CMCCConnectDesktopShow-" + sid))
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
                                try { await window.Capture(capture); }
                                catch (Exception ex) { Trace.WriteLine(ex.GetType().Name); app.Shutdown(1); return; }
                                app.Shutdown(0);
                            }
                            else
                            {
                                if (args.Contains("--tray") && local.ReadConfig().Flag("Tray")) window.Hide();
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
                if (capture == null && verify == null && stability==null)
                    MessageBox.Show("CMCC Connect 无法启动（" + ex.GetType().Name + "）。后台保活仍由 Windows 任务管理。", "CMCC Connect",
                        MessageBoxButton.OK, MessageBoxImage.Error);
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
        private Border canvas, sideStatus;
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
            Width = 1240; Height = 850; MinWidth = 746; MinHeight = 570;
            if (SystemParameters.WorkArea.Width < Width) Width = Math.Max(MinWidth, SystemParameters.WorkArea.Width - 32);
            if (SystemParameters.WorkArea.Height < Height) Height = Math.Max(MinHeight, SystemParameters.WorkArea.Height - 38);
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            FontFamily = new FontFamily("Microsoft YaHei UI");
            Language = System.Windows.Markup.XmlLanguage.GetLanguage("zh-CN");
            FontSize = 13; UseLayoutRounding = true; SnapsToDevicePixels = true;
            try { Icon = Imaging.CreateBitmapSourceFromHIcon(Draw.Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location).Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions()); }
            catch (Exception ex) { Trace.WriteLine(ex.GetType().Name); }
            SetTheme(); Build();
            if (!captureOnly) CreateTray();
            timer.Interval = TimeSpan.FromSeconds(2);
            timer.Tick += async delegate { await Refresh(false); };
            if (!captureOnly) timer.Start();
            IsVisibleChanged += delegate { timer.Interval = TimeSpan.FromSeconds(IsVisible ? 2 : 15); };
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
        private static Brush Color(string hex)
        {
            var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
            brush.Freeze(); return brush;
        }
        private bool WantsDark() { return config.Int("Theme") == 2 || (config.Int("Theme") == 0 && Local.SystemDark()); }
        private void SetTheme()
        {
            if (!darkForced) dark = WantsDark();
            Bg = Color(dark ? "#101922" : "#F1F5F6");
            CardBg = Color(dark ? "#172430" : "#FFFFFF"); Outline = Color(dark ? "#2D404F" : "#DDE7E9");
            TextBrush = Color(dark ? "#F0F6FA" : "#182D36"); Muted = Color(dark ? "#A4B8C5" : "#506A75");
            Accent = Color(dark ? "#61DECC" : "#087D73"); Tint = Color(dark ? "#1E393B" : "#E1F4F0");
            Secondary = Color(dark ? "#A7BDFF" : "#5A68BC");
            Good = Accent; Warn = Color(dark ? "#FFC474" : "#98540D"); Bad = Color(dark ? "#FFABAA" : "#AF3D45");
            Side = Color(dark ? "#0C141D" : "#122A37"); SideText = Color("#DDEBF0");
            Background = Bg; Foreground = TextBrush;
        }
        private void Build()
        {
            var root = new Grid();
            root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(199) });
            root.ColumnDefinitions.Add(new ColumnDefinition());
            var left = new DockPanel { Background = Side, LastChildFill = true };
            root.Children.Add(left);
            var brand = new Grid { Margin = new Thickness(20,27,10,29) };
            brand.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(31) });
            brand.ColumnDefinitions.Add(new ColumnDefinition());
            var icon = Label("\uE701", 17, Color("#75E5D4"), true);
            icon.FontFamily = new FontFamily("Segoe Fluent Icons"); icon.VerticalAlignment = VerticalAlignment.Center;
            brand.Children.Add(icon);
            var word = Label("CMCC Connect", 18, Color("#FFFFFF"), true);
            Grid.SetColumn(word, 1); brand.Children.Add(word); DockPanel.SetDock(brand, Dock.Top); left.Children.Add(brand);
            sideStatus = new Border { Margin = new Thickness(14,8,14,20), Padding = new Thickness(11,10,10,10), CornerRadius = new CornerRadius(9),
                Background = Color("#223D49") };
            var identity = new StackPanel();
            sidebarState = Label("读取后台状态", 13, SideText, true);
            identity.Children.Add(sidebarState); identity.Children.Add(Label("CMCC-EDU  ·  Windows", 11, Color("#AAC3CC")));
            sideStatus.Child = identity; DockPanel.SetDock(sideStatus, Dock.Bottom); left.Children.Add(sideStatus);
            var sideNav = new StackPanel { Margin = new Thickness(11,0,11,0) };
            string[] pages = {"总览","网络质量","历史统计","故障中心","远控可靠性","设置"};
            string[] glyphs = {"\uE80F","\uE701","\uE9D9","\uE7BA","\uE7F4","\uE713"};
            for (int i = 0; i < pages.Length; i++)
            {
                string name = pages[i];
                var link = Button(name, async () => { nav=name; Build(); Paint(); await Refresh(true); }, false);
                link.HorizontalContentAlignment = HorizontalAlignment.Left;
                link.Padding = new Thickness(12,10,11,10); link.Margin = new Thickness(0,0,0,4);
                link.Foreground = SideText; link.BorderBrush = Brushes.Transparent;
                link.Background = Color(name == nav ? "#29515D" : (dark ? "#0C141D" : "#122A37"));
                var layout = new StackPanel { Orientation = Orientation.Horizontal };
                var mono = Label(glyphs[i], 15, Color(name == nav ? "#76E7D4" : "#9AB9C9"));
                mono.FontFamily = new FontFamily("Segoe Fluent Icons"); mono.Width = 26; mono.VerticalAlignment = VerticalAlignment.Center;
                layout.Children.Add(mono); layout.Children.Add(Label(name, 13, SideText, name == nav));
                link.Content = layout; sideNav.Children.Add(link);
            }
            left.Children.Add(sideNav);

            canvas = new Border { Background = Bg }; Grid.SetColumn(canvas, 1); root.Children.Add(canvas);
            var main = new DockPanel();
            notice = Label("", 12, Accent); notice.Margin = new Thickness(27,4,26,12);
            notice.Visibility = Visibility.Collapsed; DockPanel.SetDock(notice, Dock.Bottom); main.Children.Add(notice);
            scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            page = new StackPanel { Margin = new Thickness(26,24,26,25) };
            scroll.Content = page; main.Children.Add(scroll); canvas.Child = main; Content = root;
            fields.Clear(); editors.Clear(); plots.Clear(); faultList=null; faultDetail=null; overviewHealth=null;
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
            tray.DoubleClick += delegate { Dispatcher.BeginInvoke(new Action(Bring)); };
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
                        taskObservation=local.Fixture?new TaskObservation():Local.ReadTask();
                        rayStartAccess = local.Fixture ? -1 : Local.RayStartAccess();
                        if(visible)power=PowerObservation.Read();
                        taskRefresh=now;
                    }
                    taskState=local.Fixture?"隔离实例":taskObservation.Describe(watchdog,now,config.Int("WatchdogSec"));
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
                if (visible)
                {
                    if (!darkForced && dark != WantsDark() && nav != "设置") { SetTheme(); Build(); }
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
            try
            {
                if(backendAlive && heartbeat.Text("Mode")=="Stopped"){Say("监测已停止，请先在设置中开启。");return;}
                local.RequestCheck(!backendAlive);
                lastCheck = DateTimeOffset.Now; checkPending = true;
                if (IsVisible) Say("已请求后台立即检测。");
                var pending = new DispatcherTimer { Interval = TimeSpan.FromSeconds(10) };
                pending.Tick += async delegate { pending.Stop(); checkPending=false; await Refresh(true); };
                pending.Start();
            }
            catch (Exception ex) { Say("无法发出检测请求（" + ex.GetType().Name + "）。"); }
        }
        private async void OpenPortal()
        {
            if (DateTimeOffset.Now-lastPortal < TimeSpan.FromSeconds(8)) return;
            lastPortal=DateTimeOffset.Now; Bring();
            Say("正在查找运营商认证入口。");
            try
            {
                int result=await Task.Run(() => {
                    using (var process = local.StartScript("Open-CmccPortal.ps1")) return process.WaitForExit(32000) ? process.ExitCode : -1;
                });
                Say(result == 0 ? "已打开运营商认证页，请通过正常流程完成验证。" :
                    result == 2 ? "当前没有可用的 CMCC-EDU Wi-Fi 连接。" :
                    result == 3 ? "当前未检测到校园网认证门户。" : "暂时无法确认认证门户。");
            }
            catch (Exception ex) { Say("无法打开认证页（" + ex.GetType().Name + "）。"); }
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
        internal async Task Capture(string directory)
        {
            Directory.CreateDirectory(directory);
            Width=1240; Height=920;
            var pages = new[] { "总览","网络质量","历史统计","故障中心","远控可靠性","设置" };
            for (int i=0; i<pages.Length; i++)
            {
                nav=pages[i]; darkForced=true; dark=false; SetTheme(); Build(); await Refresh(true);
                await Dispatcher.InvokeAsync(UpdateLayout, DispatcherPriority.ApplicationIdle).Task;
                WriteImage(Path.Combine(directory,(i+1).ToString("00")+"-"+pages[i]+".png"));
            }
            nav="总览"; dark=true; SetTheme(); Build(); await Refresh(true);
            await Dispatcher.InvokeAsync(UpdateLayout, DispatcherPriority.ApplicationIdle).Task;
            WriteImage(Path.Combine(directory,"07-总览-深色.png"));
        }
        private void WriteImage(string path)
        {
            var visual=(FrameworkElement)Content;
            var bitmap=new RenderTargetBitmap((int)Math.Ceiling(visual.ActualWidth),(int)Math.Ceiling(visual.ActualHeight),96,96,PixelFormats.Pbgra32);
            bitmap.Render(visual);
            var encoder=new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using(var stream=File.Create(path)) encoder.Save(stream);
        }
    }
}

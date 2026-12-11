using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using Microsoft.Win32;

namespace CmccConnect
{
    internal sealed partial class MainWindow
    {
        private TextBlock Label(string text, double size, Brush color, bool bold = false)
        {
            return new TextBlock
            {
                Text=text, FontSize=size, Foreground=color, TextWrapping=TextWrapping.Wrap,
                FontWeight=bold ? FontWeights.SemiBold : FontWeights.Normal, LineHeight=Math.Ceiling(size*1.29)
            };
        }
        private Button Button(string text, Action action, bool primary = false)
        {
            var button=new Button { Content=text, Style=(Style)controls["Action"], FontSize=13,
                Foreground=primary?onAccent:TextBrush, Background=primary?Accent:CardBg,
                BorderBrush=primary?Accent:Outline, Margin=new Thickness(0,0,6,5) };
            AutomationProperties.SetName(button,text);
            button.Click+=delegate { action(); };
            return button;
        }
        private void TitleLine(string title, string description)
        {
            page.Children.Add(Label(title,27,TextBrush,true));
            var sub=Label(description,13,Muted);
            sub.Margin=new Thickness(0,3,0,14); page.Children.Add(sub);
        }
        private void Section(string title)
        {
            var text=Label(title,15,TextBrush,true);
            text.Margin=new Thickness(0,7,0,6); page.Children.Add(text);
        }
        private Border Box(UIElement child, double padding = 12, Brush background = null)
        {
            return new Border { Child=child, Background=background ?? CardBg, BorderBrush=Outline, BorderThickness=new Thickness(1),
                CornerRadius=new CornerRadius(7), Padding=new Thickness(padding), Margin=new Thickness(0,0,0,7) };
        }
        private UniformGrid Columns(params UIElement[] children)
        {
            var grid=new UniformGrid { Columns=children.Length==6?3:children.Length, Margin=new Thickness(-3,0,-3,0) };
            foreach(var child in children)
            {
                var wrap=new Border { Child=child, Padding=new Thickness(3,0,3,0) };
                grid.Children.Add(wrap);
            }
            grid.SizeChanged+=delegate
            {
                int maximum=children.Length==6?3:children.Length;
                int count=Math.Max(1,Math.Min(maximum,(int)(grid.ActualWidth/(children.Length==2?248:155))));
                if(grid.Columns!=count)grid.Columns=count;
            };
            return grid;
        }
        private TextBlock Metric(string key, string value = "—", double size = 21)
        {
            var text=Label(value,size,TextBrush,true); fields[key]=text; return text;
        }
        private Border Tile(string key, string title, string hint = null)
        {
            var panel=new StackPanel();
            panel.Children.Add(Label(title,12,Muted));
            var value=Metric(key,"—",20); value.Margin=new Thickness(0,2,0,1); panel.Children.Add(value);
            if (hint != null)
            {
                var supporting=Label(hint,11,Muted);
                panel.Children.Add(supporting);
                if(key=="rate24")fields["overviewCoverage"]=supporting;
            }
            return Box(panel,Compact?8:11);
        }
        private Grid PairRow(string label, UIElement value)
        {
            var row=new Grid { Margin=new Thickness(0,3,0,3) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(0.43,GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(0.57,GridUnitType.Star) });
            row.Children.Add(Label(label,12,Muted)); Grid.SetColumn(value,1); row.Children.Add(value);
            AutomationProperties.SetName(value,label);
            return row;
        }
        private StackPanel FieldList(params string[] pairs)
        {
            var list=new StackPanel();
            for(int i=0;i<pairs.Length;i+=2) list.Children.Add(PairRow(pairs[i+1],Metric(pairs[i],"—",13)));
            return list;
        }
        private WrapPanel Actions(params Button[] entries)
        {
            var wrap=new WrapPanel { Margin=new Thickness(0,2,0,9) };
            foreach(var button in entries) wrap.Children.Add(button);
            return wrap;
        }
        private void Field(string key, string value, Brush color = null)
        {
            TextBlock text;
            if (fields.TryGetValue(key,out text))
            {
                text.Text=string.IsNullOrWhiteSpace(value) ? "未知" : value;
                if(color!=null) text.Foreground=color;
            }
        }
        private void Overview()
        {
            TitleLine("网络总览","校园网、公网和远控的实时状态");
            var hero=new StackPanel();
            var header=new Grid();
            header.ColumnDefinitions.Add(new ColumnDefinition());
            header.ColumnDefinitions.Add(new ColumnDefinition { Width=GridLength.Auto });
            var connection=new StackPanel();
            connection.Children.Add(Metric("network","正在读取 WLAN",13));
            var internet=Metric("internet","正在读取",24);
            internet.Margin=new Thickness(0,3,0,0);connection.Children.Add(internet);
            header.Children.Add(connection);
            overviewHealth=Label("后台读取中",11,Accent,true);
            overviewHealth.MaxWidth=134;
            var badge=new Border { Child=overviewHealth, Background=Tint, CornerRadius=new CornerRadius(5),
                Padding=new Thickness(7,4,7,4),VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(7,0,0,0) };
            Grid.SetColumn(badge,1); header.Children.Add(badge); hero.Children.Add(header);
            var bottom=new WrapPanel { Margin=new Thickness(0,6,0,0) };
            var auth=Metric("auth","认证状态未知",12);auth.FontWeight=FontWeights.Normal;auth.Margin=new Thickness(0,0,14,0);
            var updated=Metric("updated","—",11);updated.Foreground=Muted;updated.FontWeight=FontWeights.Normal;
            bottom.Children.Add(auth);bottom.Children.Add(updated);hero.Children.Add(bottom);
            hero.Children.Add(Metric("operation","未知",12));
            page.Children.Add(Box(hero,Compact?11:14));
            detectButton=Button("立即检测",CheckNow,true);
            portalButton=Button("打开校园网认证",OpenPortal);
            pauseButton=Button("暂停 / 恢复保活",Pause);
            page.Children.Add(Actions(detectButton,portalButton,pauseButton,Button("查看最新故障",OpenFaults)));
            Section("连接指标");
            page.Children.Add(Columns(Tile("signal","Wi-Fi 信号"),Tile("latency","HTTP 探测延迟"),Tile("continuous","本次连续在线"),
                Tile("down","下载速率"),Tile("up","上传速率"),Tile("rate24","近 24 小时在线率","按已判定时段统计")));
            Section("恢复与远控");
            page.Children.Add(Columns(Box(FieldList("faultToday","今日公网异常","recoverToday","今日尝试后恢复","latestFault","最近公网故障","service","RayLink 本机服务")),
                Box(FieldList("cloud","RayLink 云端可达","proxy","系统代理","task","Watchdog","heartbeat","后台最后心跳"))));
        }
        private void Quality()
        {
            TitleLine("网络质量","驱动、网卡流量和公网探测分开记录。");
            detectButton=Button("立即检测",CheckNow,true); page.Children.Add(Actions(detectButton));
            page.Children.Add(Columns(Tile("signal","Wi-Fi 信号"),Tile("down","下载速率"),Tile("up","上传速率")));
            page.Children.Add(Columns(Box(FieldList("wifi","当前 Wi-Fi","adapter","网卡型号","iface","接口","band","频段 / 信道","negotiated","接收 / 发送协商速率")),
                Box(FieldList("ipv4","IPv4","ipv6","IPv6","gateway","默认网关","dns","DNS 服务器","totals","下载 / 上传累计"))));
            Section("公网探测节点");
            var grid=new StackPanel();
            grid.Children.Add(ProbeRow(new[]{"节点","结果","DNS","TCP","首字节","合计"},true));
            foreach(var pair in new[] {"Microsoft","Huawei","Google","PortalFallback"})
            {
                var panel=new Grid { Margin=new Thickness(0,6,0,6) };
                foreach (double amount in new[] {1.2,1.45,1d,1d,1d,1d}) panel.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(amount,GridUnitType.Star) });
                panel.Children.Add(Label(pair == "Microsoft" ? "微软" : pair == "Huawei" ? "华为" : pair == "Google" ? "Google" : "门户后备",12,TextBrush,true));
                string[] measures={"Outcome","Dns","Connect","FirstByte","TotalTime"};
                for(int i=0;i<measures.Length;i++)
                {
                    var value=Metric(pair+measures[i],"—",12); Grid.SetColumn(value,i+1);panel.Children.Add(value);
                }
                grid.Children.Add(panel);
            }
            page.Children.Add(Box(grid,15));
            page.Children.Add(Columns(Tile("jitter","HTTP 抖动","同一节点相邻采样之差"),Tile("traffic","本轮 HTTP 消耗","应用层总字节"),Tile("latency","首字节延迟","无 ICMP 测量")));
        }
        private Grid ProbeRow(string[] cells,bool header)
        {
            var grid=new Grid(); double[] widths={1.2,1.45,1,1,1,1};
            for(int i=0;i<cells.Length;i++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(widths[i],GridUnitType.Star) });
                var text=Label(cells[i],12,header?Muted:TextBrush,header); Grid.SetColumn(text,i); grid.Children.Add(text);
            }
            return grid;
        }
        private void AddRange()
        {
            var row=new WrapPanel { Margin=new Thickness(0,0,0,10) };
            string[] names={"1 小时","24 小时","7 天","30 天"};
            for(int i=0;i<names.Length;i++)
            {
                int index=i;
                row.Children.Add(Button(names[i],async () => { range=index; Build(); await Refresh(true); },range==i));
            }
            var start=new DatePicker { Width=125, Margin=new Thickness(1,2,6,5), SelectedDate=(range==4?customFrom.LocalDateTime:DateTime.Today.AddDays(-1)).Date };
            var end=new DatePicker { Width=125, Margin=new Thickness(1,2,6,5), SelectedDate=(range==4?customUntil.LocalDateTime.AddTicks(-1):DateTime.Today).Date };
            AutomationProperties.SetName(start,"自定义开始日期"); AutomationProperties.SetName(end,"自定义结束日期");
            row.Children.Add(start);row.Children.Add(end);
            row.Children.Add(Button("自定义",async ()=>
            {
                if (!start.SelectedDate.HasValue || !end.SelectedDate.HasValue || end.SelectedDate<start.SelectedDate)
                { Say("请选择有效的起止日期。"); return; }
                var begin=start.SelectedDate.Value;
                var finish=end.SelectedDate.Value.AddDays(1);
                if (begin>DateTime.Now || finish-begin>TimeSpan.FromDays(91)) { Say("自定义时段需已经开始，且最长 91 天。"); return; }
                customFrom=begin; customUntil=finish>DateTime.Now && finish.Date>DateTime.Today ? DateTimeOffset.Now : new DateTimeOffset(finish); range=4;
                await Refresh(true);
            },range==4));
            page.Children.Add(row);
        }
        private void Statistics()
        {
            TitleLine("历史统计","生产采样。离线、在线和未监测时间分别计算。"); AddRange();
            page.Children.Add(Columns(Tile("historyRate","在线率","在线 ÷ 已判定时间"),Tile("coverage","监测覆盖率","已判定时间 ÷ 所选时段"),Tile("downtime","累计断网")));
            Section("在线时间分布");
            var band=new Grid { Height=12, Margin=new Thickness(0,4,0,8) };
            distribution=band;
            var panel=new StackPanel(); panel.Children.Add(band); panel.Children.Add(Metric("distribution","—",12)); page.Children.Add(Box(panel,15));
            page.Children.Add(Columns(Box(FieldList("longest","最长单次断网","count","公网异常次数","authCount","认证异常次数","causes","故障原因分布")),
                Box(FieldList("attemptRate","尝试后恢复比例","averageRecover","平均恢复耗时","maxRecover","最长恢复耗时","workerCount","监测进程退出","takeovers","Watchdog 接管","rayCount","RayLink 异常退出"))));
            Section("连接趋势");
            page.Children.Add(Label("空白代表缺少有效数据。悬停可查看实际采样。",12,Muted));
            page.Children.Add(Columns(Chart("HTTP 首字节"," ms",s=>s.Latency),Chart("HTTP 抖动"," ms",s=>s.Jitter)));
            page.Children.Add(Columns(Chart("探测签名通过率","%",s=>s.Total==0?(double?)null:100d*s.Hit/s.Total,100),
                Chart("Wi-Fi 信号","%",s=>s.Signal,100)));
            int scale=appearance.Int("Traffic");
            double factor=scale==3?8d/1000000d:scale==2?1d/1048576d:1d/1024d;
            string trafficUnit=scale==3?"Mbps":scale==2?"MiB/s":"KiB/s";
            page.Children.Add(Chart("传输速率 · 下载 / 上传"," "+trafficUnit,s=>s.Down*factor,null,s=>s.Up*factor,"强调色为下载，紫色为上传"));
            page.Children.Add(Columns(Chart("后台 CPU","%",s=>s.Cpu),Chart("后台私有内存","",s=>s.Memory,null,null,"MiB")));
        }
        private Grid distribution;
        private Border Chart(string title,string unit,Func<Sample,double?> select,double? max=null,Func<Sample,double?> second=null,string note=null)
        {
            var wrapper=new StackPanel();
            wrapper.Children.Add(Label(title,15,TextBrush,true));
            if(note!=null)wrapper.Children.Add(Label(note,11,Muted));
            var plot=new Plot { Value=select,Second=second,Maximum=max,Unit=unit,Line=Accent,Other=Secondary,Label=Muted,Axis=Outline,Height=138,
                Margin=new Thickness(0,5,0,0) };
            AutomationProperties.SetName(plot,title); plots.Add(plot); wrapper.Children.Add(plot); return Box(wrapper,14);
        }
        private void FaultCenter()
        {
            TitleLine("故障中心","查看生产异常与对应的 Windows、RayLink 记录。"); AddRange();
            var filters=new WrapPanel { Margin=new Thickness(0,0,0,7) };
            var searchLabel=Label("搜索故障",12,Muted); searchLabel.VerticalAlignment=VerticalAlignment.Center;
            searchLabel.Margin=new Thickness(0,0,8,0); filters.Children.Add(searchLabel);
            faultSearch=new TextBox { Width=204, Margin=new Thickness(0,0,7,0),Text=faultFilterText };
            AutomationProperties.SetName(faultSearch,"搜索故障");faultSearch.ToolTip="可搜索状态、日期或说明";
            filters.Children.Add(faultSearch);
            faultFilter=new ComboBox { Width=138,ItemsSource=new[]{"全部状态","已恢复","需要人工处理","未确认恢复","历史导入"},SelectedIndex=faultFilterIndex };
            AutomationProperties.SetName(faultFilter,"筛选故障状态");
            filters.Children.Add(faultFilter);page.Children.Add(filters);
            page.Children.Add(Actions(Button("导出诊断报告",async()=>await Export(),true),
                Button("打开后台日志目录",()=>System.Diagnostics.Process.Start("explorer.exe","\""+local.Runtime+"\""))));
            faultList=new ListBox { Background=CardBg,Foreground=TextBrush,BorderBrush=System.Windows.Media.Brushes.Transparent,
                Height=330, MinWidth=182, Padding=new Thickness(1), ItemTemplate=FaultTemplate() };
            ScrollViewer.SetHorizontalScrollBarVisibility(faultList,ScrollBarVisibility.Disabled);
            AutomationProperties.SetName(faultList,"故障事件");
            faultList.SelectionChanged+=delegate { if(!updatingList) PaintFaultDetail(); };
            var list=new StackPanel();
            list.Children.Add(Metric("faultListCount","正在读取故障",13));list.Children.Add(faultList);
            faultDetail=new StackPanel();
            var detail=new ScrollViewer { Content=faultDetail, Height=350, VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled };
            page.Children.Add(Columns(Box(list,8),Box(detail,12)));
            faultSignature="";
            faultSearch.TextChanged+=delegate { faultFilterText=faultSearch.Text; faultSignature=""; if(report!=null)PaintFaults(); };
            faultFilter.SelectionChanged+=delegate { faultFilterIndex=faultFilter.SelectedIndex; faultSignature=""; if(report!=null)PaintFaults(); };
        }
        private void Remote()
        {
            TitleLine("远控可靠性","本机服务、日志状态和云端连入能力独立显示。");
            page.Children.Add(Columns(Tile("service","RayLink 服务"),Tile("remoteStartup","服务启动类型"),Tile("cloud","云端可达性","需由远端实际连入验证")));
            page.Children.Add(Box(FieldList("remoteProcesses","RayLink 相关进程","remoteLast","最近服务异常","remotePolicy","自动修复","remotePid","服务 PID")));
            Section("无人值守状态");
            page.Children.Add(Columns(Box(FieldList("uptime","系统运行时长","boot","最近启动","sleep","最近睡眠","wake","最近唤醒","unobserved","近 24 小时未监测")),
                Box(FieldList("sleepPolicy","空闲睡眠 AC／DC","hibernatePolicy","空闲休眠 AC／DC","powerRequest","防空闲睡眠请求","remoteRisk","当前远控风险"))));
            Section("近期 RayLink 与公网时间对照");
            remoteTable=new StackPanel();page.Children.Add(Box(remoteTable,16)); remoteSignature="";
            Section("Windows 用户会话");
            page.Children.Add(Box(Label("后台在登录会话中运行，锁屏保留该会话。注销或重启停在登录界面时，当前任务需要登录。RayLink 服务自启状态单独显示。",13,Muted)));
        }
        private StackPanel remoteTable;
        private void Settings()
        {
            SettingsCards();
        }
        private void ShowEditorValues(Dictionary<string,object> values)
        {
            foreach(var entry in editors)
            {
                var check=entry.Value as CheckBox;
                var text=entry.Value as TextBox;
                var combo=entry.Value as ComboBox;
                if(check!=null)check.IsChecked=values.Flag(entry.Key);
                else if(text!=null)text.Text=values.Text(entry.Key);
                else if(combo!=null)combo.SelectedIndex=values.Int(entry.Key);
            }
        }
        private Dictionary<string,object> EditorValues()
        {
            var next=local.ReadConfig();
            foreach(var entry in editors)
            {
                var check=entry.Value as CheckBox;
                var text=entry.Value as TextBox;
                var combo=entry.Value as ComboBox;
                if(check!=null)next[entry.Key]=check.IsChecked==true;
                else if(combo!=null)next[entry.Key]=combo.SelectedIndex;
                else if(text!=null)
                {
                    int value;
                    if(!int.TryParse(text.Text,NumberStyles.Integer,CultureInfo.InvariantCulture,out value))
                        throw new InvalidDataException(local.Schema.First(f=>f.Key==entry.Key).Label+" 需要整数。");
                    next[entry.Key]=value;
                }
            }
            return next;
        }
        private async void SaveSettings()
        {
            try
            {
                var next=EditorValues(); var look=CollectAppearances();
                var before=local.ReadConfig();
                if(local.Schema.Any(field=>!Equals(before.Get(field.Key),next.Get(field.Key))))
                    config=await Task.Run(()=>local.SaveConfig(next,true,editorRevision));
                Data.Write(AppearancePath,look);
                appearance=look;paneHidden=false;
                SetTheme(); Build(); Paint();
                Say("已保存。应用状态由后台心跳确认。"); await Refresh(true);
            }
            catch (InvalidDataException ex) { Say(ex.Message); }
            catch (Exception ex) { Say("设置无法保存（"+ex.GetType().Name+"），请检查计划任务权限。"); }
        }
        private void ImportSettings()
        {
            var dialog=new OpenFileDialog { Filter="CMCC 配置 (*.json)|*.json" };
            if(dialog.ShowDialog(this)!=true)return;
            var values=Data.Read(dialog.FileName,16384);string error=local.Validate(values);
            if(error!=null){Say(error);return;}
            ShowEditorValues(values);if(values.Get("Appearance")!=null)ShowAppearances(values.Map("Appearance"));
            Say("已载入配置，请确认后保存。临时暂停沿用本机状态。");
        }
        private void ExportSettings()
        {
            var dialog=new SaveFileDialog { FileName="CMCC-配置",Filter="CMCC 配置 (*.json)|*.json",DefaultExt=".json" };
            if(dialog.ShowDialog(this)!=true)return;
            try
            {
                var values=EditorValues();string error=local.Validate(values);
                if(error!=null){Say(error);return;}
                values["PauseUntilUtc"]="";values["Appearance"]=CollectAppearances();Data.Write(dialog.FileName,values);Say("已导出配置。");
            }
            catch(Exception ex){Say("导出失败（"+ex.GetType().Name+"）。");}
        }
        private void Paint()
        {
            var now=DateTimeOffset.Now;
            bool fresh=Local.SampleFresh(status,heartbeat,backendAlive,now);
            var sample=fresh?status.Map("Sample"):Data.Object(null);var wifi=fresh?status.Map("Wifi"):Data.Object(null);
            bool sameWorker=status.Map("Sample").Int("Pid")==heartbeat.Int("Pid") && backendAlive;
            var cutoff=heartbeat.Time("InvalidatedAtUtc");
            var ray=sameWorker && heartbeat.Flag("Monitoring") && status.Time("RayAtUtc")>=cutoff &&
                Local.Fresh(status.Time("RayAtUtc"),now,120)?status.Map("Ray"):Data.Object(null);
            string state=sample.Text("State"),auth=status.Text("Auth"),ssid=wifi.Text("Ssid");
            sidebarState.Text=ModeTitle;
            if(overviewHealth!=null)overviewHealth.Text=ModeTitle;
            Field("network", (ssid==""?(wifi.Text("Name")==""?"网络":wifi.Text("Name")):ssid)+"  ·  "+Strings.State(fresh?sample.Text("Link"):""));
            string internet=state==""?(backendAlive && heartbeat.Text("Mode")=="Stopped"?"监测已停止":"公网状态未知"):Strings.State(state);
            Field("internet",internet,state=="Online"?Good:state=="Portal"||state=="UnsupportedPortal"||state=="Partial"?Warn:state==""?Muted:Bad);
            UpdateActionState(fresh);
            Field("auth","校园网认证  ·  "+Strings.State(fresh?auth:""));
            Field("updated","最近采样 "+Strings.At(status.Map("Sample").Time("At"))+"  ·  "+(fresh?"有效":"等待有效采样"));
            Field("signal",Strings.Number(fresh?sample.Number("Signal"):null,"%","0"));
            Field("latency",Strings.Number(fresh?sample.Number("Latency"):null," ms"));
            Field("jitter",Strings.Number(fresh?sample.Number("Jitter"):null," ms"));
            Field("down",TrafficDisplay(fresh?(liveDown??sample.Number("Down")):null)); Field("up",TrafficDisplay(fresh?(liveUp??sample.Number("Up")):null));
            Field("heartbeat",Strings.At(heartbeat.Time("AtUtc"))+(backendAlive?"  ·  正常":"  ·  待确认"));
            Field("task",taskState+"  ·  任务 "+Strings.At(taskObservation.Last,"HH:mm:ss")+"  ·  心跳 "+Strings.At(watchdog.Time("AtUtc"),"HH:mm:ss"));
            Field("recoveryMode",ModeTitle);
            if(nav=="设置")
            {
                Field("clientBuild",ClientVersion);
                Field("backendBuild",backendAlive?heartbeat.Text("Version"):"未知");
                Field("sourceCommit",BuildRevision() ?? "本地构建");
                Field("storage",historyBytes.HasValue?Strings.Traffic(historyBytes,false)+" / 约 160 MiB": "暂无");
            }
            Field("configReceipt",SettingsApplied?"已应用 "+Strings.At(heartbeat.Time("ConfigAppliedAtUtc")):ModeTitle);
            Field("service",Strings.State(ray.Text("State")),ray.Text("State")=="Running"?Good:Warn);
            Field("cloud",ray.Text("State")=="NotInstalled"?"不适用":"未知"); Field("proxy",Strings.State(sameWorker && heartbeat.Flag("Monitoring") && status.Time("ProxyAtUtc")>=cutoff &&
                Local.Fresh(status.Time("ProxyAtUtc"),now,70)?status.Text("Proxy"):""));
            Field("wifi",ssid); Field("adapter",wifi.Text("Model")); Field("iface",wifi.Text("Name"));
            Field("band",(wifi.Text("Band")==""?"未知":wifi.Text("Band"))+" / "+(wifi.Text("Channel")==""?"未知":wifi.Text("Channel")));
            Field("negotiated",Strings.Number(wifi.Number("NegotiatedDown")," Mbps")+" / "+Strings.Number(wifi.Number("NegotiatedUp")," Mbps"));
            Field("ipv4",string.Join("、",wifi.Items("IPv4"))); Field("ipv6",string.Join("、",wifi.Items("IPv6")));
            Field("gateway",string.Join("、",wifi.Items("Gateways"))); Field("dns",string.Join("、",wifi.Items("Dns")));
            Field("totals",Strings.Traffic(sample.Number("Rx"),false)+" / "+Strings.Traffic(sample.Number("Tx"),false));
            var nodes=sample.Items("Http").Select(Data.Object).ToArray();
            foreach(var key in new[]{"Microsoft","Huawei","Google","PortalFallback"})
            {
                var node=fresh?nodes.FirstOrDefault(n=>n.Text("Target")==key):null;
                Field(key+"Outcome",node==null?"未执行":node.Flag("Verified")?"签名通过":"HTTP "+node.Int("Http")+" / "+node.Int("Curl"),
                    node==null?Muted:node.Flag("Verified")?Good:Warn);
                foreach(var metric in new[]{"Dns","Connect","FirstByte","TotalTime"})Field(key+metric,Strings.Number(node.Number(metric)," ms"));
            }
            Field("traffic",fresh && nodes.Any(n=>n.Number("Bytes").HasValue)?Strings.Traffic(nodes.Sum(n=>n.Number("Bytes")??0),false):"—");
            Field("remoteStartup",Strings.State(ray.Text("StartMode")));
            Field("remoteProcesses","客户端 "+(ray.Get("Client")==null?"未知":ray.Flag("Client")?"存在":"未见")+"  ·  看护进程 "+(ray.Get("Watch")==null?"未知":ray.Flag("Watch")?"存在":"未见"));
            Field("remotePid",ray.Text("ServicePid"));
            Field("remotePolicy",rayStartAccess==5?"当前账户无启动权限"+(config.Flag("RayRecover")?" · 已配置":" · 关闭"):
                config.Flag("RayRecover")?"已启用，仅启动已停止的服务":"关闭");
            if(power!=null && Local.Fresh(power.Checked,now,120))
            {
                Field("uptime",Strings.Duration(power.Uptime));
                Field("boot",Strings.At(power.Boot)); Field("sleep",Strings.At(power.Sleep)); Field("wake",Strings.At(power.Wake));
                Field("sleepPolicy",PowerObservation.Timeout(power.AcSleep)+" / "+PowerObservation.Timeout(power.DcSleep));
                Field("hibernatePolicy",PowerObservation.Timeout(power.AcHibernate)+" / "+PowerObservation.Timeout(power.DcHibernate));
            }
            string powerState=heartbeat.Text("PowerRequest");
            Field("powerRequest",backendAlive?Strings.State(powerState=="Off"?"PowerOff":powerState):"未知");
            Field("remoteRisk",ray.Text("State")=="Running" && state=="Online" ? "本机服务和公网正常，云端仍需实际验证" :
                state=="Portal"?"校园网当前要求验证":"公网或本机服务状态未确认");
            if(recent!=null)
            {
                var today=recent.Faults.Where(f=>f.InternetEpisode&&f.Begin.LocalDateTime.Date==DateTime.Today).ToArray();
                Field("continuous",state=="Online" && recent.Continuous>0?Strings.Duration(recent.Continuous):"—");
                Field("unobserved",Strings.Duration(recent.Unknown));
                Field("rate24",recent.Availability.HasValue?recent.Availability.Value.ToString("P1"):"暂无");
                Field("overviewCoverage","覆盖率 "+recent.Coverage.ToString("P1")+(recent.Coverage<.75?" · 在线率仅含已测时段":""),recent.Coverage<.75?Warn:Muted);
                Field("faultToday",today.Length+" 次");Field("recoverToday",today.Count(f=>f.Attempted&&f.Verified)+" 次");
                var newest=recent.Faults.FirstOrDefault(f=>f.InternetEpisode);
                Field("latestFault",newest==null?"暂无":Strings.State(newest.Kind)+" · "+(newest.Verified?Strings.Duration(newest.Seconds):"待确认"));
            }
            if(report==null)return;
            if(nav=="历史统计" && plots.Count>0 && !ReferenceEquals(plots[0].Report,report))PaintStats();
            if(nav=="故障中心")PaintFaults();
            if(nav=="远控可靠性")PaintRemote();
        }
        private void PaintStats()
        {
            var r=report; var issues=r.Faults.Where(f=>f.InternetEpisode).ToArray(); var attempted=issues.Where(f=>f.Attempted).ToArray();
            var successes=attempted.Where(f=>f.Verified).ToArray();
            Field("historyRate",r.Availability.HasValue?r.Availability.Value.ToString("P1"):"暂无");
            Field("coverage",r.Coverage.ToString("P1"));Field("downtime",Strings.Duration(r.Offline));Field("longest",Strings.Duration(r.Longest));
            Field("count",issues.Length+" 次");Field("authCount",r.PortalCount+" 次");
            var kinds=issues.GroupBy(f=>f.Group).OrderByDescending(g=>g.Count());
            Field("causes",issues.Length==0?"暂无":string.Join("、",kinds.Select(g=>Strings.State(g.Key)+" "+(g.Count()/(double)issues.Length).ToString("P0"))));
            Field("attemptRate",attempted.Length==0?"暂无":(successes.Length/(double)attempted.Length).ToString("P1")+" ("+successes.Length+"/"+attempted.Length+")");
            Field("averageRecover",successes.Length==0?"暂无":Strings.Duration(successes.Average(f=>f.Seconds)));
            Field("maxRecover",successes.Length==0?"暂无":Strings.Duration(successes.Max(f=>f.Seconds)));
            Field("workerCount",r.Events.Count(e=>e.At>=r.From&&e.Event=="WorkerExited")+" 次");
            Field("takeovers",r.Events.Count(e=>e.At>=r.From&&(e.Event=="StoppedUnresponsiveWorker"||e.Event=="WorkerExited") &&
                r.Events.Any(x=>x.Event=="WorkerLaunch"&&x.At>=e.At&&(x.At-e.At).TotalSeconds<300))+" 次");
            Field("rayCount",r.Events.Count(e=>e.At>=r.From&&e.Event=="RayFailure")+" 次");
            Field("distribution","在线 "+Strings.Duration(r.Online)+"    离线 "+Strings.Duration(r.Offline)+"    未监测 "+Strings.Duration(r.Unknown));
            distribution.Children.Clear(); distribution.ColumnDefinitions.Clear();
            double[] values={r.Online,r.Offline,r.Unknown}; Brush[] tones={Good,Bad,Outline};
            for(int i=0;i<3;i++)
            {
                distribution.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(values[i],GridUnitType.Star)});
                var color=new Border { Background=tones[i] };Grid.SetColumn(color,i);distribution.Children.Add(color);
            }
            foreach(var plot in plots)plot.UpdateData(r);
        }
        private void PaintFaults()
        {
            var selected=faultList.SelectedItem as Fault;
            var matches=report.Faults.Where(MatchesFault).ToArray();
            string next=string.Join("|",matches.Take(150).Select(f=>f.Begin.ToString("o")+f.Kind+f.Verified+f.End.ToString("o")));
            Field("faultListCount",matches.Length==0?"没有符合筛选的故障":"符合筛选 "+matches.Length+" 条"+ (matches.Length>150?"，显示最近 150 条":""));
            if(next!=faultSignature || faultList.ItemsSource==null)
            {
                faultSignature=next; updatingList=true;
                var shown=matches.Take(150).ToList();faultList.ItemsSource=shown;
                faultList.SelectedItem=selected==null?shown.FirstOrDefault():shown.FirstOrDefault(f=>f.Begin==selected.Begin&&f.Kind==selected.Kind)??shown.FirstOrDefault();
                updatingList=false;PaintFaultDetail();
            }
        }
        private void PaintFaultDetail()
        {
            faultDetail.Children.Clear();var fault=faultList.SelectedItem as Fault;
            if(fault==null){faultDetail.Children.Add(Label("选择一条故障查看时间线。",13,Muted));return;}
            faultDetail.Children.Add(Label(Strings.State(fault.Group),17,TextBrush,true));
            faultDetail.Children.Add(Label(fault.Context+"  ·  "+fault.Note,12,Muted));
            if(fault.InternetEpisode)faultDetail.Children.Add(Label("已观测 "+Strings.Duration(fault.Seconds)+"  ·  "+
                (fault.Verified?"独立外网探测确认恢复":"恢复或后续状态未确认")+"  ·  "+(fault.Attempted?"有恢复尝试":"无恢复尝试记录"),12,Accent));
            if(fault.Attempted)faultDetail.Children.Add(Label(fault.ActionCompleted?"有操作返回成功记录，恢复因果仍待证实":"没有操作返回成功记录",12,Muted));
            if(fault.Kind=="NcsiPortal" && fault.Verified)
                faultDetail.Children.Add(Label("Windows 两次状态切换相隔 "+Strings.Duration(fault.Seconds),12,Accent));
            foreach(var e in report.Timeline(fault).OrderBy(x=>x.At).Take(220))faultDetail.Children.Add(EventRow(e));
        }
        private FrameworkElement EventRow(Evidence e)
        {
            var row=new Grid { Margin=new Thickness(0,6,0,4) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(108) });row.ColumnDefinitions.Add(new ColumnDefinition());
            row.Children.Add(Label(Strings.At(e.At),11,Muted)); 
            var content=Label(Strings.State(e.Event)+"  ·  "+e.Source+(string.IsNullOrWhiteSpace(e.Note)?"":"  ·  "+e.Note),12,TextBrush);
            Grid.SetColumn(content,1);row.Children.Add(content);return row;
        }
        private void PaintRemote()
        {
            var rows=report.Events.Where(e=>e.Event.StartsWith("Ray",StringComparison.Ordinal)||e.Event=="RemoteService"||e.Event=="InternetRecovered"||
                e.Event=="NcsiPortal"||e.Event=="NcsiInternet"||(e.Event=="Probe" && e.State=="Portal")).Reverse().Take(18).ToArray();
            var last=report.Events.LastOrDefault(e=>e.Event=="RayFailure"||e.Event=="RayStopped");
            Field("remoteLast",last==null?"所选时段未见":Strings.At(last.At)+"  ·  "+Strings.State(last.Event));
            string version=string.Join("|",rows.Select(e=>e.At.ToString("o")+e.Event));
            if(version==remoteSignature && remoteTable.Children.Count>0)return;
            remoteSignature=version;remoteTable.Children.Clear();
            foreach(var row in rows)remoteTable.Children.Add(EventRow(row));
            if(rows.Length==0)remoteTable.Children.Add(Label("暂无可用的 RayLink 或相关公网事件。",13,Muted));
        }
    }
}

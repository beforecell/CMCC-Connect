using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace CmccConnect
{
    internal sealed partial class MainWindow
    {
        private readonly Dictionary<string,FrameworkElement> appearanceEditors=new Dictionary<string,FrameworkElement>();
        private static readonly Regex HistoryName=new Regex(@"^(samples|monitor|watchdog|switch|manual)-(\d{8})(?:-part-\d+)?\.jsonl$",RegexOptions.CultureInvariant);
        private long? historyBytes;

        private void SettingsCards()
        {
            appearanceEditors.Clear();
            TitleLine("设置","配置按当前用户保存，后台回执会显示应用时间。");
            page.Children.Add(Actions(Button("保存设置",SaveSettings,true),Button("恢复默认",()=>{
                ShowEditorValues(local.Defaults());ShowAppearances(Data.Object(null));
            }),Button("导入配置",ImportSettings),Button("导出配置",ExportSettings)));
            page.Children.Add(Box(FieldList("configReceipt","后台应用状态"),9));
            AddSettingsGroup("网络检测","检查频率、超时和事件响应",true,
                "Monitoring","NormalSec","FaultSec","TimeoutSec","ConfirmCount","Adaptive","EventTrigger",PortableSettings());
            AddSettingsGroup("自动恢复","认证、暂停和重试边界",false,"AutoRecover","PauseMinutes","MaintainBypass",
                Box(FieldList("recoveryMode","当前自动恢复状态"),8),
                Label("江苏移动门户静默访问后仍未联网时，将通过默认浏览器打开认证入口。每次故障最多请求打开两次，验证码等需手动完成。",12,Muted));
            AddSettingsGroup("后台守护","计划任务、心跳和登录启动",false,"BackgroundAtLogon","WatchdogSec","HeartbeatSec",
                FieldList("task","Watchdog","heartbeat","后台最后心跳"));
            AddSettingsGroup("远程控制","RayLink 服务和无人值守电源请求",false,"RayRecover","Unattended",
                FieldList("service","RayLink 本机监测","remotePolicy","恢复权限","powerRequest","当前电源请求"));
            AddSettingsGroup("数据和存储","采样留存、导出及过期日志",false,"HistoryDays","SummarySec",
                FieldList("storage","当前采样和日志容量"),
                Actions(Button("导出诊断报告",async()=>await Export()),Button("清理过期日志",CleanExpired)));
            AddSettingsGroup("外观与行为","系统主题、强调色、密度和通知",false,
                "Theme","GuiAtLogon","Tray","Notify",
                Look("Accent","自定义强调色","留空使用 Windows 强调色。也可填写 #005FB8 等 RGB 值。",new TextBox{MaxLength=7}),
                Look("Pane","侧栏布局","窄窗口自动缩成图标。",new ComboBox {ItemsSource=new[]{"自动展开","保持折叠"}}),
                Look("Compact","紧凑密度","缩小卡片内边距。",new CheckBox{Style=(Style)controls["Toggle"]}),
                Look("ReduceMotion","减少页面动画","Windows 关闭动画时会优先遵循系统设置。",new CheckBox{Style=(Style)controls["Toggle"]}),
                Look("ShowAtLogon","登录时显示主窗口","需要开启登录启动图形界面。关闭时可直接进入托盘。",new CheckBox{Style=(Style)controls["Toggle"]}),
                Look("Traffic","速率单位","同时应用于流量指标和趋势图。",new ComboBox {ItemsSource=new[]{"自动","KiB/s","MiB/s","Mbps"}}));
            AddSettingsGroup("关于软件","版本、开发仓库及使用说明",false,
                FieldList("clientBuild","客户端","backendBuild","后台","sourceCommit","构建提交"),
                Label("界面使用 Windows 原生 WPF、DWM 和系统图标。运行时无额外第三方 UI 依赖。",12,Muted),
                Actions(Button("GitHub",()=>OpenProject("")),Button("版本发布",()=>OpenProject("/releases")),
                    Button("更新记录",()=>OpenProject("/blob/main/CHANGELOG.md")),
                    Button("使用说明",()=>OpenProject("#安装修复和启动"))));
            ShowEditorValues(config);
            ShowAppearances(appearance);
            editorRevision=config.Text("Revision");
        }

        private void AddSettingsGroup(string name,string description,bool open,params object[] entries)
        {
            var title=new StackPanel();
            title.Children.Add(Label(name,14,TextBrush,true));
            title.Children.Add(Label(description,11,Muted));
            var rows=new StackPanel {Margin=new Thickness(3,6,3,0)};
            foreach(var entry in entries)
            {
                string key=entry as string;
                if(key!=null)rows.Children.Add(SettingEditor(local.Schema.Single(f=>f.Key==key)));
                else rows.Children.Add((UIElement)entry);
            }
            var section=new Expander { Header=title, Content=rows, IsExpanded=open, Foreground=TextBrush,
                HorizontalContentAlignment=HorizontalAlignment.Stretch };
            AutomationProperties.SetName(section,name);
            page.Children.Add(Box(section,Compact?7:10));
        }

        private FrameworkElement SettingEditor(Setting field)
        {
            FrameworkElement editor;
            string detail=ControlHelp(field.Key);
            if(field.Default is bool)
                editor=new CheckBox { Style=(Style)controls["Toggle"] };
            else if(field.Choices.Length>0)
                editor=new ComboBox { ItemsSource=field.Choices };
            else
            {
                var text=new TextBox { MaxLength=5, HorizontalContentAlignment=HorizontalAlignment.Center };
                editors[field.Key]=text;
                AutomationProperties.SetName(text,field.Label);
                var stepper=new DockPanel();
                var decrease=Button("−",()=>Step(text,field,-1));
                var increase=Button("＋",()=>Step(text,field,1));
                foreach(var button in new[]{decrease,increase})
                { button.Margin=new Thickness(2,0,0,0);button.Padding=new Thickness(5,3,5,3);button.MinWidth=28; }
                AutomationProperties.SetName(decrease,field.Label+"减小");AutomationProperties.SetName(increase,field.Label+"增大");
                DockPanel.SetDock(increase,Dock.Right);DockPanel.SetDock(decrease,Dock.Right);
                stepper.Children.Add(increase);stepper.Children.Add(decrease);stepper.Children.Add(text);
                return SettingsRow(field.Label,field.Min+"–"+field.Max+" "+field.Unit+" · "+detail,stepper);
            }
            editors[field.Key]=editor;
            return SettingsRow(field.Label,detail,editor);
        }
        private static void Step(TextBox input,Setting field,int direction)
        {
            int current;
            if(!int.TryParse(input.Text,out current))current=(int)field.Default;
            int bounded=Math.Max(field.Min,Math.Min(field.Max,current));
            int aligned=field.Min+(bounded-field.Min)/field.Step*field.Step;
            input.Text=Math.Max(field.Min,Math.Min(field.Max,aligned+direction*field.Step)).ToString(CultureInfo.InvariantCulture);
        }

        private FrameworkElement SettingsRow(string title,string help,FrameworkElement control)
        {
            var row=new Grid { Margin=new Thickness(2,4,1,4) };
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width=GridLength.Auto });
            var words=new StackPanel{Margin=new Thickness(0,2,14,2)};
            words.Children.Add(Label(title,13,TextBrush,true));words.Children.Add(Label(help,11,Muted));
            row.Children.Add(words);
            control.MinWidth=control is CheckBox?66:118; control.MaxWidth=165;
            control.VerticalAlignment=VerticalAlignment.Center;
            Grid.SetColumn(control,1);row.Children.Add(control);
            AutomationProperties.SetName(control,title);control.ToolTip=help;
            return new Border{ Child=row, BorderBrush=Outline,BorderThickness=new Thickness(0,0,0,1) };
        }
        private FrameworkElement Look(string key,string title,string detail,FrameworkElement control)
        { appearanceEditors[key]=control;return SettingsRow(title,detail,control); }
        private void ShowAppearances(Dictionary<string,object> values)
        {
            foreach(var field in appearanceEditors)
            {
                var toggle=field.Value as CheckBox;var text=field.Value as TextBox;var list=field.Value as ComboBox;
                if(toggle!=null)toggle.IsChecked=values.Flag(field.Key);
                else if(text!=null)text.Text=values.Text(field.Key);
                else if(list!=null)list.SelectedIndex=Math.Min(list.Items.Count-1,Math.Max(0,values.Int(field.Key)));
            }
        }
        private Dictionary<string,object> CollectAppearances()
        {
            var values=new Dictionary<string,object>();
            foreach(var field in appearanceEditors)
            {
                var toggle=field.Value as CheckBox;var text=field.Value as TextBox;var list=field.Value as ComboBox;
                if(toggle!=null)values[field.Key]=toggle.IsChecked==true;
                else if(text!=null)
                {
                    var color=text.Text.Trim();
                    if(color!="" && !Regex.IsMatch(color,@"^#[0-9a-fA-F]{6}$"))throw new InvalidDataException("强调色应填写 #RRGGBB，例如 #005FB8。");
                    values[field.Key]=color;
                }
                else if(list!=null)values[field.Key]=Math.Max(0,list.SelectedIndex);
            }
            return values;
        }
        private static string ControlHelp(string key)
        {
            switch(key)
            {
                case "Monitoring": return "后台继续保留心跳，关闭后停止采集与自动恢复。";
                case "NormalSec": return "网络正常时两次探测之间的间隔。";
                case "FaultSec": return "异常初期用于确认故障的探测间隔。";
                case "TimeoutSec": return "等待单个 HTTP 探测点响应的上限。";
                case "ConfirmCount": return "连续观察到故障后才尝试恢复。";
                case "Adaptive": return "故障初期加密，持续失败后退避。";
                case "EventTrigger": return "无线变化及唤醒时提前检查。";
                case "AutoRecover": return "关闭后继续监测，由用户决定是否恢复。";
                case "PauseMinutes": return "快捷操作的临时暂停时长。";
                case "MaintainBypass": return "维持校园网认证需要的直连条目。";
                case "BackgroundAtLogon": return "登录 Windows 后自动运行监测和守护。";
                case "WatchdogSec": return "等待下一次检查监测进程的间隔。";
                case "HeartbeatSec": return "超过该时限后守护才会进一步确认异常。";
                case "RayRecover": return "需要 Windows 服务启动权限，且须先验证公网。";
                case "Unattended": return "请求阻止空闲睡眠。用户主动睡眠和关机仍可执行。";
                case "HistoryDays": return "超过保留时段的生产采样可按规则清理。";
                case "SummarySec": return "正常运行时合并写入探测摘要。";
                case "Theme": return "同时应用于窗口、导航、图表和托盘菜单。";
                case "GuiAtLogon": return "控制客户端界面启动。";
                case "Tray": return "关闭窗口时收起到通知区域。";
                case "Notify": return "控制关键状态在通知区域的提示。";
                default: return "";
            }
        }
        private void OpenProject(string path)
        { System.Diagnostics.Process.Start("https://github.com/beforecell/CMCC-Connect"+path); }
        private static string BuildRevision()
        {
            var value=System.Reflection.Assembly.GetExecutingAssembly().GetCustomAttributes(typeof(System.Reflection.AssemblyMetadataAttribute),false)
                .OfType<System.Reflection.AssemblyMetadataAttribute>().FirstOrDefault(item=>item.Key=="Commit");
            return value==null?null:value.Value;
        }
        private string TrafficDisplay(double? bytes)
        {
            if(appearance.Int("Traffic")==1)return Strings.Number(bytes/1024d," KiB/s");
            if(appearance.Int("Traffic")==2)return Strings.Number(bytes/1048576d," MiB/s","0.00");
            if(appearance.Int("Traffic")==3)return Strings.Number(bytes*8d/1000000d," Mbps","0.00");
            return Strings.Traffic(bytes,true);
        }
        private void CleanExpired()
        {
            if (local.Fixture) { Say("隔离实例不清理真实历史。");return; }
            int days=local.ReadConfig().Int("HistoryDays");
            if(days<7 || days>90){Say("保留时间未知，清理未执行。");return;}
            var cutoff=DateTime.Today.AddDays(1-days);
            var dialog=new Window {Title="清理过期日志", Owner=this, WindowStartupLocation=WindowStartupLocation.CenterOwner,
                SizeToContent=SizeToContent.Height, Width=Math.Min(440,ActualWidth-24), ResizeMode=ResizeMode.NoResize,
                Background=Bg, Foreground=TextBrush,FontFamily=FontFamily,FontSize=13,ShowInTaskbar=false};
            var panel=new StackPanel{Margin=new Thickness(19)};
            panel.Children.Add(Label("清理 "+cutoff.ToString("yyyy-MM-dd")+" 之前的常规采样与日志？",15,TextBrush,true));
            panel.Children.Add(Label("应急回滚、归档和当前日志均保留。",12,Muted));
            panel.Children.Add(Actions(Button("取消",()=>dialog.DialogResult=false),Button("清理",()=>dialog.DialogResult=true,true)));
            dialog.Content=panel;
            dialog.SourceInitialized+=delegate
            {
                int immersive=dark?1:0;
                DwmSetWindowAttribute(new System.Windows.Interop.WindowInteropHelper(dialog).Handle,20,ref immersive,4);
            };
            if(dialog.ShowDialog()!=true)return;
            int removed=0, skipped=0;
            try
            {
                foreach(var file in new DirectoryInfo(local.Runtime).EnumerateFiles("*.jsonl"))
                {
                    var match=HistoryName.Match(file.Name);
                    DateTime date;
                    if(!match.Success || !DateTime.TryParseExact(match.Groups[2].Value,"yyyyMMdd",CultureInfo.InvariantCulture,DateTimeStyles.None,out date) ||
                        date>=cutoff || (file.Attributes&FileAttributes.ReparsePoint)!=0)continue;
                    try{file.Delete();removed++;}
                    catch(IOException){skipped++;}
                    catch(UnauthorizedAccessException){skipped++;}
                }
                historyBytes=RuntimeBytes();
                Paint();Say("已清理 "+removed+" 个过期文件"+(skipped==0?"。":"，"+skipped+" 个正在使用或无法访问。"));
            }
            catch(IOException){Say("无法访问日志目录。");}
            catch(UnauthorizedAccessException){Say("无法访问日志目录。");}
        }
        private long? RuntimeBytes()
        {
            try{return new DirectoryInfo(local.Runtime).EnumerateFiles("*.jsonl").Where(f=>HistoryName.IsMatch(f.Name)).Sum(f=>f.Length);}
            catch(IOException){return null;}
            catch(UnauthorizedAccessException){return null;}
        }
    }
}

using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using Microsoft.Win32;
using Forms = System.Windows.Forms;
using Draw = System.Drawing;

namespace CmccConnect
{
    internal sealed partial class MainWindow
    {
        private Dictionary<string,object> appearance;
        private ResourceDictionary controls;
        private string themeSignature;
        private bool narrow, paneHidden, mica;
        private Button detectButton, portalButton, pauseButton;
        private bool portalPending;
        private Brush focusBrush, onAccent;
        private string AppearancePath { get { return Path.Combine(local.Root, "appearance.json"); } }
        internal bool ShowWindowAtStartup { get { return appearance.Flag("ShowAtLogon"); } }
        private bool Compact { get { return appearance.Flag("Compact") || narrow; } }
        private string ClientVersion { get { return Assembly.GetExecutingAssembly().GetName().Version.ToString(3); } }

        private void InitializeFluent()
        {
            appearance=Data.Read(AppearancePath);
            using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("CmccConnect.Fluent.xaml"))
                controls=(ResourceDictionary)XamlReader.Load(stream);
            Resources.MergedDictionaries.Add(controls);
            SourceInitialized += delegate { ApplyChrome(); };
            SizeChanged += delegate
            {
                bool next=ActualWidth<770;
                if(next!=narrow)
                {
                    narrow=next;
                    if(nav!="设置") { Build(); Paint(); }
                }
            };
        }

        private static Brush Mix(Brush first,Brush second,double alpha)
        {
            var aa=((SolidColorBrush)first).Color; var bb=((SolidColorBrush)second).Color;
            var brush=new SolidColorBrush(System.Windows.Media.Color.FromRgb((byte)(aa.R+(bb.R-aa.R)*alpha),
                (byte)(aa.G+(bb.G-aa.G)*alpha),(byte)(aa.B+(bb.B-aa.B)*alpha)));
            brush.Freeze(); return brush;
        }
        private static double Luma(Brush brush)
        {
            var rgb=((SolidColorBrush)brush).Color;
            Func<double,double> linear=value=>value<=.04045?value/12.92:Math.Pow((value+.055)/1.055,2.4);
            return .2126*linear(rgb.R/255d)+.7152*linear(rgb.G/255d)+.0722*linear(rgb.B/255d);
        }
        private static bool WindowsTransparency()
        {
            try { return (Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize","EnableTransparency",1) as int? ?? 1)!=0; }
            catch (System.Security.SecurityException) { return false; }
            catch (IOException) { return false; }
        }
        private Brush PreferredAccent(bool themeDark)
        {
            string rgb=appearance.Text("Accent");
            if (System.Text.RegularExpressions.Regex.IsMatch(rgb,@"^#[0-9a-fA-F]{6}$")) return Color(rgb);
            var c=SystemParameters.WindowGlassColor;
            if(c.A==0 || (c.R==0 && c.G==0 && c.B==0))return Color(themeDark?"#60CDFF":"#005FB8");
            return Color("#"+c.R.ToString("X2")+c.G.ToString("X2")+c.B.ToString("X2"));
        }
        private void ApplyFluent()
        {
            bool high=SystemParameters.HighContrast;
            Bg=high?SystemColors.WindowBrush:Color(dark?"#202020":"#F4F4F5");
            Side=high?SystemColors.WindowBrush:Color(dark?"#232323":"#ECECEF");
            CardBg=high?SystemColors.WindowBrush:Color(dark?"#2B2B2D":"#FFFFFF");
            Outline=high?SystemColors.WindowTextBrush:Color(dark?"#3E3E41":"#DDDEE2");
            TextBrush=high?SystemColors.WindowTextBrush:Color(dark?"#F3F3F4":"#1B1C1F");
            Muted=high?SystemColors.WindowTextBrush:Color(dark?"#BDBDC3":"#575963");
            Accent=high?SystemColors.HighlightBrush:PreferredAccent(dark);
            if(!high)
            {
                // Make status text, focus rings and selected indicators readable on the current surfaces.
                for(int i=0;i<6 && (Math.Max(Luma(Accent),Luma(CardBg))+.05)/(Math.Min(Luma(Accent),Luma(CardBg))+.05)<4.5;i++)
                    Accent=Mix(Accent,dark?Brushes.White:Brushes.Black,.21);
            }
            onAccent=high?SystemColors.HighlightTextBrush:Luma(Accent)>.179?Brushes.Black:Brushes.White;
            Tint=high?SystemColors.ControlBrush:Mix(Side,Accent,dark?.16:.10);
            Secondary=high?SystemColors.WindowTextBrush:Color(dark?"#CEACF9":"#684394");
            Good=high?TextBrush:Color(dark?"#82D6A7":"#17673E");
            Warn=high?TextBrush:Color(dark?"#F4C780":"#855419");
            Bad=high?TextBrush:Color(dark?"#F9A7A8":"#A4262C");
            SideText=TextBrush; focusBrush=Accent;
            Resources["Ink"]=TextBrush; Resources["Surface"]=CardBg; Resources["Stroke"]=Outline;
            Resources["Selection"]=Tint; Resources["Accent"]=Accent; Resources["OnAccent"]=onAccent; Resources["Focus"]=focusBrush;
            Resources[SystemColors.WindowBrushKey]=CardBg; Resources[SystemColors.WindowTextBrushKey]=TextBrush;
            Resources[SystemColors.ControlBrushKey]=Side; Resources[SystemColors.ControlTextBrushKey]=TextBrush;
            Resources[SystemColors.HighlightBrushKey]=Accent; Resources[SystemColors.HighlightTextBrushKey]=onAccent;
            Resources[SystemColors.GrayTextBrushKey]=Muted;
            Background=Bg; Foreground=TextBrush;
            themeSignature=ThemeKey();
            ApplyChrome();
            if(tray!=null)ThemeTray(tray.ContextMenuStrip);
        }
        private string ThemeKey()
        {
            return WantsDark()+"/"+SystemParameters.HighContrast+"/"+PreferredAccent(WantsDark()).ToString()+"/"+WindowsTransparency();
        }
        private bool CanAnimate
        { get { return !captureOnly && IsVisible && WindowState!=WindowState.Minimized &&
                    SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast && !appearance.Flag("ReduceMotion"); } }
        private void EnterPage()
        {
            if(CanAnimate)page.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(.78,1,
                new Duration(TimeSpan.FromMilliseconds(125))){ FillBehavior=FillBehavior.Stop });
        }
        private void ApplyChrome()
        {
            var handle=new WindowInteropHelper(this).Handle;
            if(handle==IntPtr.Zero)return;
            var source=HwndSource.FromHwnd(handle);
            bool high=SystemParameters.HighContrast;
            int immersive=!high && dark?1:0, corner=0;
            DwmSetWindowAttribute(handle,20,ref immersive,4);
            DwmSetWindowAttribute(handle,33,ref corner,4);
            int reset=-1;
            var caption=((SolidColorBrush)Side).Color;
            var ink=((SolidColorBrush)TextBrush).Color;
            int captionColor=high?reset:caption.R|(caption.G<<8)|(caption.B<<16);
            int textColor=high?reset:ink.R|(ink.G<<8)|(ink.B<<16);
            DwmSetWindowAttribute(handle,35,ref captionColor,4);
            DwmSetWindowAttribute(handle,36,ref textColor,4);
            int backdrop=!captureOnly && !high && !SystemParameters.IsRemoteSession && WindowsTransparency()?2:1;
            mica=DwmSetWindowAttribute(handle,38,ref backdrop,4)==0 && backdrop==2;
            var margins=new Margins();
            if(mica){margins.Left=margins.Right=margins.Top=margins.Bottom=-1;}
            if(DwmExtendFrameIntoClientArea(handle,ref margins)!=0)mica=false;
            if(source!=null && source.CompositionTarget!=null)
                source.CompositionTarget.BackgroundColor=mica?Colors.Transparent:((SolidColorBrush)Bg).Color;
            Background=mica?Brushes.Transparent:Bg;
        }
        [StructLayout(LayoutKind.Sequential)] private struct Margins { public int Left,Right,Top,Bottom; }
        [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr window,int attribute,ref int value,int bytes);
        [DllImport("dwmapi.dll")] private static extern int DwmExtendFrameIntoClientArea(IntPtr window,ref Margins margins);

        private static Draw.Color ToDraw(Brush brush)
        {
            var c=((SolidColorBrush)brush).Color;
            return Draw.Color.FromArgb(c.R,c.G,c.B);
        }
        private void ThemeTray(Forms.ContextMenuStrip menu)
        {
            menu.Font=Draw.SystemFonts.MenuFont;
            if(SystemParameters.HighContrast) menu.RenderMode=Forms.ToolStripRenderMode.System;
            else menu.Renderer=new Forms.ToolStripProfessionalRenderer(new MenuColors(ToDraw(CardBg),ToDraw(Tint),ToDraw(Outline)));
            menu.BackColor=ToDraw(CardBg); menu.ForeColor=ToDraw(TextBrush);
            foreach(Forms.ToolStripItem item in menu.Items)item.ForeColor=ToDraw(TextBrush);
        }
        private sealed class MenuColors : Forms.ProfessionalColorTable
        {
            private readonly Draw.Color surface,selection,border;
            internal MenuColors(Draw.Color surface,Draw.Color selection,Draw.Color border)
            { this.surface=surface; this.selection=selection; this.border=border; UseSystemColors=false; }
            public override Draw.Color ToolStripDropDownBackground { get { return surface; } }
            public override Draw.Color ImageMarginGradientBegin { get { return surface; } }
            public override Draw.Color ImageMarginGradientMiddle { get { return surface; } }
            public override Draw.Color ImageMarginGradientEnd { get { return surface; } }
            public override Draw.Color MenuItemSelected { get { return selection; } }
            public override Draw.Color MenuItemBorder { get { return border; } }
            public override Draw.Color MenuBorder { get { return border; } }
            public override Draw.Color SeparatorDark { get { return border; } }
            public override Draw.Color SeparatorLight { get { return surface; } }
        }

        private DockPanel Navigation()
        {
            bool collapsed=narrow || paneHidden || appearance.Int("Pane")==1;
            var panel=new DockPanel { Background=Side, LastChildFill=true };
            if(mica) panel.Background=new SolidColorBrush(System.Windows.Media.Color.FromArgb(70,
                ((SolidColorBrush)Side).Color.R,((SolidColorBrush)Side).Color.G,((SolidColorBrush)Side).Color.B));
            var header=new StackPanel { Orientation=Orientation.Horizontal, Margin=new Thickness(7,12,6,13) };
            var toggle=Button(collapsed?"展开导航":"折叠导航",()=>{paneHidden=!collapsed; if(appearance.Int("Pane")==1 && collapsed)appearance["Pane"]=0; Build(); Paint();});
            if(narrow)toggle.IsEnabled=false;
            toggle.Content=Glyph("\uE700",15,SideText);toggle.Padding=new Thickness(9,4,9,4);toggle.Margin=new Thickness(0);
            toggle.Background=Brushes.Transparent;toggle.BorderBrush=Brushes.Transparent;
            header.Children.Add(toggle);
            if(!collapsed){var word=Label("CMCC Connect",14,SideText,true);word.Margin=new Thickness(7,0,0,0);word.VerticalAlignment=VerticalAlignment.Center;header.Children.Add(word);}
            DockPanel.SetDock(header,Dock.Top);panel.Children.Add(header);
            var footer=new StackPanel { Margin=new Thickness(7,0,7,13) };
            footer.Children.Add(NavItem("设置","\uE713",collapsed));
            var statusBox=new StackPanel { Margin=new Thickness(collapsed?1:9,9,0,0) };
            sidebarState=Label("读取后台状态",11,Muted);
            if(!collapsed)statusBox.Children.Add(sidebarState);
            else
            {
                var dot=Glyph("\uEA3A",12,Muted);
                dot.HorizontalAlignment=HorizontalAlignment.Center;
                dot.SetBinding(ToolTipProperty,new System.Windows.Data.Binding("Text"){Source=sidebarState});
                statusBox.Children.Add(dot);
            }
            var version=Label(ClientVersion,collapsed?9:10,Muted); if(collapsed)version.HorizontalAlignment=HorizontalAlignment.Center;
            statusBox.Children.Add(version); footer.Children.Add(statusBox);
            DockPanel.SetDock(footer,Dock.Bottom);panel.Children.Add(footer);
            var list=new StackPanel { Margin=new Thickness(7,0,7,0) };
            string[] names={"总览","网络质量","历史统计","故障中心","远控可靠性"};
            string[] icons={"\uE80F","\uE701","\uE9D9","\uE7BA","\uE7F4"};
            for(int i=0;i<names.Length;i++)list.Children.Add(NavItem(names[i],icons[i],collapsed));
            panel.Children.Add(list);
            return panel;
        }
        private Button NavItem(string title,string glyph,bool collapsed)
        {
            bool selected=nav==title;
            var link=Button(title,async () =>
            {
                if(nav==title)return;
                nav=title; Build(); Paint(); EnterPage(); await Refresh(true);
            });
            link.HorizontalContentAlignment=HorizontalAlignment.Stretch;link.MinHeight=35;
            link.Padding=new Thickness(0);link.Margin=new Thickness(0,0,0,3);
            link.Foreground=SideText;link.Background=selected?Tint:Brushes.Transparent;link.BorderBrush=Brushes.Transparent;
            link.ToolTip=title;
            var item=new DockPanel();
            var bar=new Border {Width=3,Height=14,CornerRadius=new CornerRadius(2),Background=selected?Accent:Brushes.Transparent,Margin=new Thickness(0,0,5,0)};
            item.Children.Add(bar);
            var icon=Glyph(glyph,15,selected?Accent:SideText);
            icon.Margin=new Thickness(5,0,collapsed?0:10,0);
            item.Children.Add(icon);
            if(!collapsed){var label=Label(title,13,SideText,selected);label.VerticalAlignment=VerticalAlignment.Center;item.Children.Add(label);}
            link.Content=item;
            return link;
        }
        private TextBlock Glyph(string symbol,int size,Brush brush)
        {
            var text=Label(symbol,size,brush);text.FontFamily=new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets");
            text.VerticalAlignment=VerticalAlignment.Center;return text;
        }
        private bool RecoveryInProgress(bool fresh)
        {
            var state=status.Text("Stage");
            return fresh && (state=="Recovering" || state=="Verifying");
        }
        private void UpdateActionState(bool fresh)
        {
            bool busy=RecoveryInProgress(fresh);
            if(detectButton!=null)
            {
                detectButton.IsEnabled=!checkPending && !busy;
                detectButton.Content=checkPending?"正在检测…":busy?"恢复检测中…":"立即检测";
            }
            if(portalButton!=null){portalButton.IsEnabled=!portalPending;portalButton.Content=portalPending?"正在查找…":"打开校园网认证";}
            if(pauseButton!=null)pauseButton.IsEnabled=SettingsApplied && (heartbeat.Text("Mode")=="Automatic" || heartbeat.Text("Mode")=="Paused");
            var stage=status.Text("Stage");
            Field("operation",fresh && stage=="Recovering"?"正在执行恢复":fresh && stage=="Verifying"?"正在复测公网":
                checkPending?"检测请求已发送":portalPending?"正在查找认证入口":"",Accent);
            TextBlock label;
            if(fields.TryGetValue("operation",out label))label.Visibility=String.IsNullOrEmpty(label.Text) || label.Text=="未知"?Visibility.Collapsed:Visibility.Visible;
        }
    }
}

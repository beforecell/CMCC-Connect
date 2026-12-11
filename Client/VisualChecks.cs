using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Draw=System.Drawing;

namespace CmccConnect
{
    internal sealed partial class MainWindow
    {
        internal async Task Capture(string directory,string scenario)
        {
            Directory.CreateDirectory(directory);
            Width=Math.Min(1080,SystemParameters.WorkArea.Width-20);
            Height=Math.Min(750,SystemParameters.WorkArea.Height-20);
            darkForced=true;
            if(scenario!=null)
            {
                nav="总览"; dark=true; SetTheme(); Build(); await Refresh(true);
                ApplyScenario(scenario);
                Paint();
                Say("隔离验收 · "+(scenario=="stale"?"过期数据":scenario=="recovering"?"正在恢复":"网络异常"));
                await Dispatcher.InvokeAsync(UpdateLayout,DispatcherPriority.ApplicationIdle).Task;
                CaptureWindow(Path.Combine(directory,scenario+".png"));
                return;
            }
            var pages=new[]{"总览","网络质量","历史统计","故障中心","远控可靠性","设置"};
            for(int i=0;i<pages.Length;i++)
            {
                nav=pages[i];dark=false;SetTheme();Build();await Refresh(true);
                await Dispatcher.InvokeAsync(UpdateLayout,DispatcherPriority.ApplicationIdle).Task;
                CaptureWindow(Path.Combine(directory,(i+1).ToString("00")+"-"+pages[i]+".png"));
            }
            nav="总览";dark=true;SetTheme();Build();await Refresh(true);
            await Dispatcher.InvokeAsync(UpdateLayout,DispatcherPriority.ApplicationIdle).Task;
            CaptureWindow(Path.Combine(directory,"07-总览-深色.png"));
            nav="设置";SetTheme();Build();await Refresh(true);
            await Dispatcher.InvokeAsync(UpdateLayout,DispatcherPriority.ApplicationIdle).Task;
            CaptureWindow(Path.Combine(directory,"10-设置-深色.png"));
            nav="总览";SetTheme();Build();await Refresh(true);
            Width=590;Height=580;
            await Dispatcher.InvokeAsync(UpdateLayout,DispatcherPriority.ApplicationIdle).Task;
            CaptureWindow(Path.Combine(directory,"08-总览-窄窗口.png"));
            CaptureTrayMenu(Path.Combine(directory,"09-托盘菜单.png"));
        }
        private void ApplyScenario(string scenario)
        {
            if(scenario!="stale" && scenario!="recovering" && scenario!="fault")throw new ArgumentException("Unsupported view scenario.");
            var now=DateTimeOffset.Now;
            backendAlive=true;
            heartbeat["Pid"]=2147000000;heartbeat["Monitoring"]=true;heartbeat["State"]=scenario=="fault"?"Portal":"Online";
            heartbeat["AtUtc"]=now.ToString("o");heartbeat["ConfigRevision"]=config.Text("Revision");heartbeat["Mode"]="Automatic";
            var sample=status.Map("Sample");
            sample["Pid"]=heartbeat.Int("Pid");sample["Every"]=30;sample["Source"]="Production";
            sample["At"]=(scenario=="stale"?now.AddMinutes(-9):now).ToString("o");
            sample["State"]=scenario=="fault"?"Portal":scenario=="recovering"?"InternetUnavailable":"Online";
            sample["Link"]="Associated";sample["Latency"]=null;sample["Down"]=null;sample["Up"]=null;
            sample["Http"]=new object[0];liveDown=liveUp=null;
            status["Sample"]=sample;status["Stage"]=scenario=="recovering"?"Recovering":"Checked";
            status["Auth"]=scenario=="fault"?"InteractiveRequired":"Unknown";
            status["Wifi"]=new System.Collections.Generic.Dictionary<string,object>{{"Ssid","CMCC-EDU"}};
            status["RayAtUtc"]=status["ProxyAtUtc"]=null;
        }
        private void CaptureWindow(string file)
        {
            var handle=new WindowInteropHelper(this).Handle;
            RectNative bounds;
            if(GetWindowRect(handle,out bounds) && bounds.Right>bounds.Left && bounds.Bottom>bounds.Top)
            {
                using(var bitmap=new Draw.Bitmap(bounds.Right-bounds.Left,bounds.Bottom-bounds.Top))
                using(var dc=Draw.Graphics.FromImage(bitmap))
                {
                    IntPtr ptr=dc.GetHdc();
                    bool printed;
                    try{printed=PrintWindow(handle,ptr,2);}
                    finally{dc.ReleaseHdc(ptr);}
                    if(printed && bitmap.GetPixel(bitmap.Width/2,bitmap.Height/2).A!=0)
                    {bitmap.Save(file,Draw.Imaging.ImageFormat.Png);return;}
                }
            }
            var visual=(FrameworkElement)Content;
            var dpi=VisualTreeHelper.GetDpi(visual);
            var capture=new RenderTargetBitmap((int)Math.Ceiling(visual.ActualWidth*dpi.DpiScaleX),
                (int)Math.Ceiling(visual.ActualHeight*dpi.DpiScaleY),dpi.PixelsPerInchX,dpi.PixelsPerInchY,PixelFormats.Pbgra32);
            capture.Render(visual);
            var encoder=new PngBitmapEncoder();encoder.Frames.Add(BitmapFrame.Create(capture));
            using(var stream=File.Create(file))encoder.Save(stream);
        }
        private void CaptureTrayMenu(string file)
        {
            CreateTray();
            try
            {
                var menu=tray.ContextMenuStrip;
                menu.PerformLayout();
                var size=menu.GetPreferredSize(Draw.Size.Empty);
                menu.Size=size;
                using(var image=new Draw.Bitmap(size.Width,size.Height))
                {
                    menu.DrawToBitmap(image,new Draw.Rectangle(new Draw.Point(),size));
                    image.Save(file,Draw.Imaging.ImageFormat.Png);
                }
            }
            finally{DisposeTray();}
        }
        [StructLayout(LayoutKind.Sequential)] private struct RectNative {public int Left,Top,Right,Bottom;}
        [DllImport("user32.dll")]private static extern bool GetWindowRect(IntPtr window,out RectNative rect);
        [DllImport("user32.dll")]private static extern bool PrintWindow(IntPtr window,IntPtr context,uint flags);
    }
}

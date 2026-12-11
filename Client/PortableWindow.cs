using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace CmccConnect
{
    internal sealed partial class MainWindow
    {
        private DateTimeOffset lastPortableGuard;
        private TextBox campusName;

        internal async Task StartPortable()
        {
            string missing = local.PortableMode.CheckDependencies();
            if (missing != "")
            {
                local.PortableMode.Log("dependencies", missing);
                Say(missing);
                return;
            }
            local.PortableMode.Log("dependencies", "available");
            await RunPortableGuard(true);
        }

        private async Task RunPortableGuard(bool resume)
        {
            lastPortableGuard = DateTimeOffset.Now;
            try { await Task.Run(() => local.PortableMode.StartGuard(local, resume)); }
            catch (Exception error)
            {
                local.PortableMode.Log("guardian", "failed", error);
                if (IsVisible) Say("后台未能启动，请打开便携目录的启动诊断。");
            }
        }

        private FrameworkElement PortableSettings()
        {
            if (local.PortableMode == null) return new Border { Visibility=Visibility.Collapsed };
            var panel = new StackPanel();
            campusName = new TextBox { Text=Data.Read(Path.Combine(local.Root,"network.local.json")).Text("CampusSsid"),MaxLength=32 };
            panel.Children.Add(SettingsRow("校园网 SSID","留空时识别 CMCC-EDU。其他 SSID 可以手动输入。",campusName));
            panel.Children.Add(Actions(Button("保存校园网名称", SaveCampusName), Button("修复登录启动", RepairPortableStartup),
                Button("停止后台并移除自启", StopPortableBackground)));
            return panel;
        }
        private async void SaveCampusName()
        {
            try
            {
                string value = campusName.Text.Trim();
                if (value.IndexOfAny(new[] {'"','\r','\n','\0'}) >= 0) throw new InvalidDataException("请填写有效的 Wi-Fi 名称。");
                var path = Path.Combine(local.Root, "network.local.json");
                var current = Data.Read(path);
                current["CampusSsid"] = value;
                Data.Write(path,current);
                local.RequestCheck(false);
                Say("校园网名称已保存，下一轮检测将使用此设置。");
                await Refresh(true);
            }
            catch (Exception error)
            {
                local.PortableMode.Log("campus-settings", "failed", error);
                Say("校园网名称无法保存，请检查便携目录权限。");
            }
        }
        private async void RepairPortableStartup()
        {
            try { await Task.Run(() => local.RepairPortableIntegration()); Say("已更新启用的登录项，路径指向当前便携目录。"); }
            catch (Exception error) { local.PortableMode.Log("integration", "repair-failed", error); Say("无法修复登录项，请检查 Windows 任务权限。"); }
        }
        private async void StopPortableBackground()
        {
            if (MessageBox.Show(this,"停止此便携实例的后台并移除它创建的自启项？","CMCC Connect",MessageBoxButton.YesNo,MessageBoxImage.Question)!=MessageBoxResult.Yes) return;
            try
            {
                await Task.Run(() => local.PortableMode.Stop(local));
                config=local.ReadConfig(); Build(); Paint();
                Say("已请求停止此实例的后台。下次打开客户端可重新开始监测。");
            }
            catch (Exception error) { local.PortableMode.Log("integration","cleanup-failed",error); Say("无法移除部分登录项，请检查 Windows 任务权限。"); }
        }
    }
}

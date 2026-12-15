# CMCC Connect Windows x64 便携版

1.0.7 修复唤醒后网卡暂时不可用时的快照错误，以及浏览器请求被进程退出打断后无法重试的问题。

支持江苏移动新版 IP 门户和旧域名门户。连续确认新版登录入口后，自动恢复会请求默认浏览器打开 Windows 联网入口，让校园网提供当前会话的登录页面。登录页需要本人操作时请在浏览器完成。后台不保存会话链接，不操作终端管理，独立公网复测通过后才确认恢复。旧域名门户仍先尝试静默访问。未知门户需要手动处理。

1. 从 [GitHub Releases](https://github.com/beforecell/CMCC-Connect/releases/latest) 下载文件名以 `-win-x64-portable.zip` 结尾的文件及 SHA-256 校验。GitHub 自动列出的 Source code ZIP 面向开发者。
2. 校验 ZIP 后，完整解压到当前 Windows 用户有写权限的常用目录。双击根目录里的 **CMCC Connect.exe**。
3. 第一次打开会在旁边创建 `Data`，保存独立的配置和历史。后台会开始探测，不需要事先安装脚本。校园网自动恢复、Windows 登录自启、代理维护和防止空闲睡眠默认关闭。
4. 如要启用自动恢复，在设置中核对校园网 SSID 并明确打开该功能。默认识别 CMCC-EDU，其他名称可手动填写。未适配的门户通过 Windows 正常流程手动认证。以太网和普通 Wi‑Fi 提供一般 IPv4 公网监测。
5. 登录自启在设置中开启。迁移前可先在设置里停止后台并移除自启，搬移整个目录（包括 `Data`）后重新开启。若已迁移且设置仍保存开启，用设置中的「修复登录启动」更新路径。退出图形界面后后台继续运行。卸载前用「停止后台并移除自启」，然后退出图形界面。
6. 如果启动失败，双击 `Portable-Diagnostics.cmd` 查看诊断。也可直接打开 `Data\startup.log`。反馈时只发送确认脱敏的诊断以及软件和 Windows 版本，避免账号、设备识别信息、代理订阅和认证参数。

要求支持的 Windows 11 x64 版本、系统自带的 .NET Framework 4.8 或更新版本、Windows PowerShell 5.1 和系统 curl。Windows 10 22H2 x64 具有对应系统运行库，运行验证情况以发行说明为准。Windows ARM64 未验收。安装的 Visual Studio、.NET SDK、Git、Python 和 PowerShell 7 都不是运行依赖。 [.NET Framework 对应系统版本](https://learn.microsoft.com/dotnet/framework/install/on-windows-10)

EXE 和 PowerShell 文件当前没有可信代码签名。Windows 可能显示来源提示或按组织策略阻止下载脚本。如果你信任 GitHub 来源并核对了 ZIP 的校验值，可以在 Windows 文件属性中按本机策略处理该下载文件，然后重新完整解压。请保留系统安全功能与全局执行策略。组织策略继续阻止时请找管理员。

便携模式不读取旧安装的用户目录或计划任务。旧版安装和用户数据原样保留。如需升级便携版，先停止旧实例后台，再把新 ZIP 解压到新目录，将旧 `Data` 移到新目录并核对登录路径。

# CMCC Connect 1.0.1

Windows 11 校园网客户端。WPF 界面和 PowerShell 5.1 监测进程独立运行，关闭界面不影响后台。提供实时状态、网络质量、历史统计、故障中心、无人值守信息和设置。

## 安装、修复和启动

1. 下载私有仓库 Release 中的 Windows x64 修订安装包（文件名以 -installfix.zip 结尾）和对应 SHA-256 清单。核对 ZIP 后解压完整目录。
2. 确认 Windows 已保存你有权使用的 CMCC-EDU WLAN 配置。无需预建任务计划。
3. 双击 `Scripts\Install-CMCC.cmd`，或用 Windows PowerShell 执行 `.\Scripts\Install.ps1`。同一入口支持全新安装、覆盖升级及修复。
4. 双击桌面 **CMCC Connect → CMCC Connect**。设置变更由后台心跳回执确认。**立即检测**的快捷键为 F5。

安装前校验文件和程序版本。已联网的生产实例升级时，新实例必须用独立公网探测通过验收。配置和历史留在 `%LOCALAPPDATA%\CMCCConnect`。若 Windows 对下载的脚本显示来源限制，先核对发布物 SHA-256，再对确认的文件执行 Windows 属性里的解除锁定。

## 构建和回归

在 Windows 11 x64 上运行 `Scripts\Build.ps1`。使用系统 .NET Framework 编译器、WPF 和系统 curl，构建无需外部 NuGet 依赖。

```powershell
.\Scripts\Build.ps1
.\Scripts\Install.ps1 -ValidateOnly
.\Tests\Test-CmccCore.ps1 -ModulePath .\Backend\Cmcc-Network.ps1
```

`Tests` 中的独立安装、配置、Watchdog 与后台测试应写入独立的工作目录。检查发布内容需要 Python 3。维护流程和私有数据边界见 `AGENTS.md` 与 `SECURITY.md`。

## 当前状态与回滚

- **设置** 区分自动恢复、临时暂停、仅监测和停止监测。退出托盘 GUI 不停止监测。
- **远控可靠性** 显示系统启动、睡眠、唤醒、当前超时和 RayLink 本机服务。云端可达需要远端验证。
- `Scripts\Stability.ps1 -Hours 24` 与 `-Hours 72` 读取当前版本的采样，每次报告实际有效时长、覆盖率和资源趋势。
- `Scripts\Rollback.ps1 -Preview` 可预览离线回滚。如果无法连接 GitHub，也可直接运行 `%LOCALAPPDATA%\CMCCConnect\Rollback\previous\Restore-Offline.ps1`。需要卸载时先执行 `Scripts\Uninstall.ps1 -Preview`。

旧版源码、使用文档与验收在 `v1.0.0` 标签。早期 PowerShell 快照在 `archive/backends` 分支，来源和保留范围写在各快照目录。

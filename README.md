# CMCC Connect

Windows 11 校园网客户端与独立保活后台。客户端用 WPF，后台用 Windows PowerShell 5.1、系统 curl 和当前用户的任务计划。项目在私有 GitHub 仓库维护，正式二进制由 Releases 提供。

## 构建与 1.0.0 历史版本

在 Windows 11 x64 上执行 `Scripts\Build.ps1`。构建使用系统随附的 .NET Framework 编译器，无额外 NuGet 依赖。`Docs` 包含对应的使用说明、架构及脱敏验收记录。

1.0.0 归档移除了机器专属网卡 GUID。运行历史版本前，需要在本地把 `Backend\Cmcc-Network.ps1` 和 `Backend\settings.schema.json` 中的全零占位替换为已获授权使用的网卡标识。1.0.0 的安装脚本依赖已存在的本机 Watchdog 任务，首次部署可以使用新版安装器。

`History` 在 `archive/backends` 分支。时间标签来自可核实的快照名称或备份证据，提交创建时间属于本次归档。运行数据和个人凭据保存在本机。

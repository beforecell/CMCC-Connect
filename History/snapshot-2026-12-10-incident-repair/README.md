# snapshot-2026-12-10-incident-repair

从可核对的文件备份导入。目录标签采用备份名或现场确认的事件。Git 作者与提交时间属于此次归档。
早期维护者和原始 Git 提交关系缺少独立记录。文件列表只包括此次快照能确认的原件。
机器专属网卡标识已置为全零占位。恢复时按本机已授权的校园网配置填入实际网卡标识。
早期脚本硬编码的个人目录已改为系统环境变量。
这些 PowerShell 5.1 快照用于追溯。旧版持有单点探测、门户误判或缺少日志的已知限制。

| 备份名 | 归档文件 | 脱敏后 SHA-256 |
| --- | --- | --- |
| `CMCC-Daemon.ps1` | `CMCC-Daemon.ps1` | `f3afcb9320d8b4af2c726ef7d5b206a25e7b4af6ff218b762d82f5bd8d4cc1e1` |
| `Cmcc-Network.ps1` | `Cmcc-Network.ps1` | `094b8d6d17d313a1fdda68ab08b74ffdcd0a8e785618e3e512a548955b69bcd6` |
| `CMCC-Watchdog.ps1` | `CMCC-Watchdog.ps1` | `7e3602e369d60115d9b56512cc04768c244ca6e15d16593f4873ef6d85b8a8eb` |
| `Connect-CMCC.ps1` | `Connect-CMCC.ps1` | `174f3747c3f5ef10f2ede72dc177bcb05cacf59aedcdf5f3220e497a631ec841` |
| `Toggle-CMCCDaemon.ps1` | `Toggle-CMCCDaemon.ps1` | `ac44a88dbb30ed85a786286c0a5af37fac586bc31ae875e2aa06cf1f9df1f983` |

该版本增加多目标探测、分类恢复和独立 Watchdog。配套任务安装脚本采用交互令牌。
主报告含个人设备日志的定位信息，脱敏的共同结论见正式版本文档。恢复脚本需要本机原先的备份。

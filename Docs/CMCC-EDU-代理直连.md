# CMCC-EDU 认证与代理直连

`wlan.jsyd139.com` 是本次 Windows 公网探测被重定向到的江苏移动认证入口。`msftconnecttest.com` 和 `msftncsi.com` 是 Windows 联网检测域名，认证入口与探测域名需要经过校园网直连路径。 [Microsoft NCSI 文档](https://learn.microsoft.com/en-us/troubleshoot/windows-client/networking/internet-explorer-edge-open-connect-corporate-public-network)

## 极速网络自定义规则

新版江苏移动门户使用 `36.212.17.85:10551`。启用自动恢复和极速网络直连维护后，后台会把该主机和端口加入 Windows 代理例外。显式使用代理的客户端可参考 [校园网直连规则](cmcc-direct-rules.txt)，其中 IP 规则仅匹配该单个地址。若要导入，先导出原列表，合并去重后按追加模式导入。

Windows 系统代理的例外列表在代理应用外另行生效。如需设置，加入 `jsyd139.com`、`msftconnecttest.com`、`msftncsi.com` 及对应的 `*.` 子域名模式。代理应用重新启用系统代理后，可核对这些例外是否仍然存在。

## 本次观察与验证

- 故障期间 Wi‑Fi 保持关联。CMCC 后台绑定校园网 Wi‑Fi，绕开系统代理后仍收到运营商的 HTTP 302。四次门户访问均未获得通过公网复测的证据。
- 公网恢复前曾观察到系统代理关闭和浏览器打开门户。日志不足以确认关闭代理是不是恢复的必要条件，也不足以确认运营商重新要求认证的原因。
- 添加直连规则后，公网状态保持在线，显式经过极速网络的两个探测均通过。真实认证过期后的浏览器流程尚未复测。

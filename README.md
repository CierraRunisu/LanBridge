# 岚桥 LanBridge

岚桥是面向 OpenWrt 系路由器的网页代理管理插件。它支持 Xray 和 Mihomo 两种内核，日常的启停、切换、订阅更新、DNS 和分流管理都可以在局域网网页完成。两个内核互斥运行。

## 功能

| 功能 | 网页操作 |
| --- | --- |
| Xray 节点与订阅 | 导入和编辑节点、更新预览、关键词过滤、节点回收、批量 TCPing 和 URLTest、故障切换 |
| Mihomo 配置 | 使用本地 subconverter 转换多条订阅和节点链接，保存多份配置，编辑完整 YAML、自定义规则和策略组，通过本地 Zashboard 查看连接 |
| 转换模板 | 上传或粘贴 INI，校验后保存，可编辑、改名、下载和删除 |
| 透明代理与分流 | Redir 和 TProxy、目标端口过滤、按设备分配直连／代理／阻断策略、中国大陆 IP 绕过和分流结果解释 |
| DNS | Xray、Mihomo 共用双 dnsproxy，分别设置国内和国外上游，支持加密 DNS、引导与节点解析、备用上游、缓存和 TTL |
| 维护 | 配置备份与恢复、网络诊断、可视化任务、开机延时、组件与规则更新 |

## 下载与安装

需要一台 **ARM64 或 AMD64 的 OpenWrt 系路由器**和一个持久挂载目录。透明代理依赖固件的 iptables 支持，TProxy 额外需要对应内核扩展及策略路由。只有 nftables/fw4 的固件需先核对兼容性。

| `uname -m` 输出 | 安装包 |
| --- | --- |
| `aarch64` 或 `arm64` | [`LanBridge-0.3.2-arm64.tar.gz`](https://github.com/CierraRunisu/LanBridge/releases/download/v0.3.2/LanBridge-0.3.2-arm64.tar.gz) |
| `x86_64` 或 `amd64` | [`LanBridge-0.3.2-amd64.tar.gz`](https://github.com/CierraRunisu/LanBridge/releases/download/v0.3.2/LanBridge-0.3.2-amd64.tar.gz) |
| 上述两种架构，安装后在线下载组件 | [`LanBridge-0.3.2-no-core.tar.gz`](https://github.com/CierraRunisu/LanBridge/releases/download/v0.3.2/LanBridge-0.3.2-no-core.tar.gz) |

上传对应的 `.tar.gz` 到路由器。解压后通过 SSH 以 root 执行安装器，后续操作在网页完成。完整命令、校验方法和迁移步骤见[部署使用说明](docs/installation.md)。

安装器会打印管理网址，默认使用路由器的 LAN 地址和 `8889` 端口。初始登录为 `admin / admin`，登录后请修改密码。安装只拉起管理网页。启动代理前，请导入有效的 Xray 节点，或用本地转换生成含有效节点和规则的 Mihomo 配置。

## 使用与维护

- 在「节点与订阅」维护 Xray 节点，在「订阅转换」管理 Mihomo 配置及模板。转换服务在本机运行，订阅地址会发送到对应订阅服务商以获取节点。
- 在「工具与日志」检测上游发布、更新规则、运行网络诊断，或下载配置备份。向他人分享问题日志时，请删去订阅地址和节点凭据。
- 遇到兼容问题时请提供岚桥版本、路由器架构、固件版本、所选内核和代理模式，以及脱敏日志。 [提交 Issue](https://github.com/CierraRunisu/LanBridge/issues)

## 许可证

岚桥源码采用 [GNU GPL v3](LICENSE)。安装包所含内核、面板和规则各自遵循上游许可。 [第三方组件与来源](THIRD_PARTY.md)

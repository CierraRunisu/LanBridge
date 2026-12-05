# 岚桥 LanBridge

**在一个局域网页面管理 OpenWrt 路由器的代理、DNS、分流与远程接入。**

在电脑上浏览网页、在电视上看视频、让 NAS 直连，一台路由器上的设备可以各有自己的网络策略。岚桥把节点订阅、本地配置转换、DNS 上游和运行诊断放进同一个网页。首次安装后，日常启停、改规则、测速和更新都能用浏览器完成。

支持 **Xray / Mihomo 双内核**。两种模式共用透明代理端口过滤、设备策略和双 dnsproxy 设置。透明代理由所选内核接管，启用远程接入后可在同一网页管理入站与客户端。

[下载稳定版](https://github.com/CierraRunisu/LanBridge/releases/latest) · [部署使用说明](docs/installation.md) · [反馈问题](https://github.com/CierraRunisu/LanBridge/issues)

## 哪些场景适合岚桥？

- **给不同设备指定路线。** 例如让 NAS 直连、让工作电脑使用指定节点或策略组。可以按设备 IP、网段或目标端口设定策略，并在「分流结果解释」里查看连接经过了哪些判断。
- **订阅更新前先看变化。** 用关键词过滤节点，查看新增、变更和移除。Mihomo 可以先生成一份候选配置，对照节点和规则的变化，再决定是否启用。
- **把 Mihomo 订阅转换留在路由器上。** 批量粘贴订阅网址或节点链接，用本地模板生成配置。日用和备用配置可以各自保存，再用本地 Zashboard 选策略组、查看连接。
- **给自己的设备配置远程接入。** 可给每台设备独立建客户端、发节点链接或订阅，并设置配额和到期时间。改动应用前能看到对运行服务的影响。
- **换路由器时迁移配置。** 从网页导出节点、订阅、DNS、设备策略、任务和自定义模板，上传到新设备后先预览再恢复。

## Xray 和 Mihomo 怎么选？

| 内核 | 适合 | 网页里能做什么 |
| --- | --- | --- |
| **Xray** | 单独管理节点、按节点测速和切换 | 导入节点链接及支持的 Clash YAML 节点，按协议编辑参数并校验，批量 TCPing / URLTest 并按延迟排序，设置直连、代理、阻断与故障切换 |
| **Mihomo** | 按服务分组、使用订阅模板和策略组 | 通过本地 subconverter 生成多份配置，编辑完整 YAML 或覆写规则与策略组。策略组支持手动选择、自动测速、故障切换和负载均衡 |

Mihomo 的「模板管理」支持上传 `.ini` 或粘贴内容。自定义模板可先校验再保存，也可以编辑、改名、下载和删除。转换由路由器上的 subconverter 执行，订阅地址用于向相应服务商获取内容。

## 两种内核共用的功能

### 远程接入

- **入站与客户端管理。** 支持 VLESS、VMess、Trojan，以及经典 AEAD 和 SS2022 Shadowsocks。按入站管理凭据与加密选项，按客户端或分组分享兼容链接、二维码和订阅。
- **使用量与变更预览。** 查看累计流量、采样速率和配额，按客户端设置到期时间。应用前查看变更与重启影响，只改备注等信息时无需重启。
- **监听与出站。** 支持 LAN IPv4、自定义监听和 WAN 地址诊断。Xray 模式共用 Xray 进程，Mihomo 模式用独立 Xray 提供入站。每个入站可跟随当前内核分流、直连或使用指定 Xray 节点。 [远程接入使用说明](docs/remote-access.md)

### 透明代理与分流

「代理与分流 → 全局绕过代理内核」在 Xray 和 Mihomo 下共用。填写域名（如 example.com）、域名关键词（如 keyword:example）或 IPv4 / IPv6 地址及 CIDR 网段。符合条件的透明代理流量会在防火墙阶段直连。域名规则随经过路由器 DNS 的解析结果更新。[填写示例和使用条件](docs/installation.md#全局绕过代理内核)

支持 Redir、TProxy、透明代理目标端口过滤，以及中国大陆 IP 绕过。开启大陆 IP 绕过后，命中的连接在进入核心前直连。设备策略可按来源 IP 或网段设置 TCP、UDP、目标端口以及直连、代理、阻断动作。分流解释会展示设备策略、大陆 IP 绕过和端口过滤等判断，Mihomo 有对应的实时连接时还会显示实际命中的规则。

### DNS 解析

岚桥使用两个 dnsproxy 实例，分别处理国内和国外解析。支持 DoH、DoT、DoQ、UDP、TCP 和 DNS Stamp，可单独配置引导 DNS、节点解析和备用上游。网页可设置普通、Fastest addr 或并行查询，也可调整缓存容量、乐观缓存和 TTL。

Xray 和 Mihomo 共用 IPv6 DNS 与 EDNS Client Subnet 设置。可以全局过滤 AAAA，或仅过滤走国外上游的 AAAA。ECS 默认关闭，开启后可为国内和国外上游分别指定发送的地址前缀。 [DNS 设置说明](docs/installation.md#ipv6-解析与-ecs)

### 维护与排障

一键诊断可检查核心、监听端口、DNS、直连与代理出口，并导出结果。网页支持更新 Xray、Mihomo、subconverter 和 Geo 数据，转换模板与规则支持回退上一版。订阅、规则更新和备份可安排为定时任务，代理可设置开机延时。

## 下载与安装

安装包适用于 **ARM64 或 AMD64 的 OpenWrt 系路由器**，建议安装到持久挂载盘。透明代理依赖固件提供 iptables 功能，TProxy 还需要相应内核扩展和策略路由。只有 nftables/fw4 的固件请先核对兼容性。

| `uname -m` 输出 | 选择 |
| --- | --- |
| `aarch64` / `arm64` | [ARM64 安装包](https://github.com/CierraRunisu/LanBridge/releases/download/v0.4.2/LanBridge-0.4.2-arm64.tar.gz) |
| `x86_64` / `amd64` | [AMD64 安装包](https://github.com/CierraRunisu/LanBridge/releases/download/v0.4.2/LanBridge-0.4.2-amd64.tar.gz) |
| 上述两种架构，计划从网页下载组件 | [无核心安装包](https://github.com/CierraRunisu/LanBridge/releases/download/v0.4.2/LanBridge-0.4.2-no-core.tar.gz) |

下载后可用发布页的 `SHA256SUMS.txt` 校验。带核心的安装包已附运行组件，适合路由器暂时无法访问发布源时安装。无核心包可先打开管理网页，再在「工具与日志」点「在线下载匹配组件」。 [稳定版发布页](https://github.com/CierraRunisu/LanBridge/releases/latest)

1. 把对应的 `.tar.gz` 上传到路由器，解压后通过 SSH 以 root 执行 `install.sh`。 [完整安装命令](docs/installation.md#2-上传并安装)
2. 打开安装器打印的局域网网址，默认端口 `8889`。初始登录为 `admin / admin`，登录后请修改密码。
3. 在「节点与订阅」导入可用的 Xray 节点，或在「订阅转换」生成包含有效节点和规则的 Mihomo 配置。回到「概览」选择内核并手动启动代理。

首次安装只启动管理网页。重装或迁移前，可以在「配置备份与恢复」下载备份。备份含有订阅地址、节点凭据和管理员设置，请仅在你控制的设备间传递。 [备份与迁移说明](docs/installation.md)

## 遇到问题

先在「工具与日志」运行网络诊断，或在「分流结果解释」输入要检查的域名、目标端口和来源设备。提交问题时请附上岚桥版本、设备架构、固件版本、内核和代理模式，以及能复现问题的步骤。请从日志中删去订阅网址、节点密码和管理凭据。 [提交 Issue](https://github.com/CierraRunisu/LanBridge/issues/new)

## 开源与致谢

岚桥源码采用 GNU GPL v3。独立发布的内核、面板、转换器和规则沿用各自的许可证。感谢 PassWall、fancyss 和 ShellCrash 提供实现参考。 [许可证](LICENSE) · [第三方组件与来源](THIRD_PARTY.md)

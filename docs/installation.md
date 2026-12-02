# 岚桥 0.4.1 部署与使用说明

本包适用于 **ARM64（aarch64）或 AMD64（x86_64）的 OpenWrt 系路由器**。岚桥的透明代理目前使用 iptables，并依赖路由器固件及内核提供对应功能。TPROXY 模式还需要固件支持 TPROXY 和策略路由。只提供 nftables/fw4 或缺少对应内核扩展的固件，不能保证透明代理可用。

## 1. 选安装包

在路由器 SSH 中执行 `uname -m`，按输出选下表中的一个文件。

| 架构或用途 | 文件 | 说明 |
| --- | --- | --- |
| aarch64 / arm64 | `LanBridge-0.4.1-arm64.tar.gz` | 含 ARM64 的 Xray、Mihomo、dnsproxy、yq 和本地 subconverter |
| x86_64 / amd64 | `LanBridge-0.4.1-amd64.tar.gz` | 含 AMD64 的相同组件 |
| 两种架构均可，想自行拉取组件 | `LanBridge-0.4.1-no-core.tar.gz` | 含网页管理运行环境、公共规则及本地面板。安装后到网页下载组件，需要联网 |

带核心的包包含 Xray 26.11.9、Mihomo v1.19.34、SubConverter-Extended v1.11.12、dnsproxy v0.86.0 和 yq v4.54.1，另附 mosdns v5.3.4 供旧配置兼容。归档里没有私人订阅、节点、备份或原路由器账号密码。初始管理账号由安装程序初始化。

下载后可对照同一发布页的 `SHA256SUMS.txt` 校验文件。Windows PowerShell 使用 `Get-FileHash 文件名 -Algorithm SHA256`，Linux 使用 `sha256sum 文件名`。

## 2. 上传并安装

1. 从 GitHub Releases 下载所需的 `.tar.gz`，或从合并交付 ZIP 取出对应的安装包。用 SCP、SFTP 或路由器自己的上传工具，把安装包上传到路由器的**持久挂载盘**。
2. SSH 登录路由器，用 root 执行下列命令。把路径改成你自己的挂载目录，文件名也要对应所选架构。确认挂载盘有足够空闲空间，建议至少 512 MB。示例使用 ARM64 包。

```sh
cd /mnt/your-disk
mkdir lanbridge-install
tar -xzf LanBridge-0.4.1-arm64.tar.gz -C lanbridge-install
sh lanbridge-install/install.sh --check
sh lanbridge-install/install.sh /mnt/your-disk/LanBridge
```

安装器会校验包内文件，并检测本机架构。目标目录已存在时会停止，请先在旧岚桥的「配置备份与恢复」中下载备份，再安排迁移。8889 已被占用时，可以自定义端口。

```sh
LANBRIDGE_WEB_PORT=8890 sh lanbridge-install/install.sh /mnt/your-disk/LanBridge
```

安装器会从 OpenWrt LAN 设置读取管理地址。自定义网络无法自动识别时，可另设 `LANBRIDGE_BIND_IP` 为路由器的实际 LAN IPv4。安装成功后可删除刚解压的 `lanbridge-install` 目录以节省空间。 正式部署内容集中放在指定的 `LanBridge` 目录，带核心的包会把 `subconverter/` 和 `subconverter-local/` 一并装在里面。转换器首次运行后，`subconverter.update/` 也在同一目录下。

## 3. 第一次开网页

- 打开安装器打印的网址。默认是 `http://你的路由器局域网IP:8889/`，初始账号和密码均为 `admin`。在网页中修改初始密码。
- 使用 no-core 包时，到「工具与日志」里的架构与组件区，点「下载匹配组件」，等校验和安装完成。下载需要路由器能访问上游发布源。
- 初次安装只启动网页。代理停在未配置状态，添加节点或生成配置后，从概览手动启动。以后日常管理都走网页。概览可以查看和启停开机自启，并运行网络诊断。
- 启动岚桥前，先停止同一台路由器上其他负责透明代理、DNS 劫持或相同监听端口的插件。岚桥一次只用所选内核接管透明代理。

## 4. 配置两种模式

- **Mihomo**（初始选择）｜在「订阅转换」中逐行填入订阅网址或受支持的节点链接，选择本地规则模板，生成并启用配置。回到概览启动，再打开本地 Zashboard 选择策略组。启动需要有效代理节点和分流规则。 已保存配置可在配置列表点「编辑 YAML」查看和校验完整文件。重新转换可能覆盖手动修改。展开「模板管理」可上传或粘贴自定义 INI、先校验，再保存到模板列表。自定义模板可在同处编辑、改名、下载和删除。
- **Xray**｜在「节点与订阅」导入节点链接，或添加订阅并更新。确认节点库中已有可用节点，然后从概览切换到 Xray，选节点并启动。维护 Xray 节点库无需先切换模式。 编辑节点时按协议选择传输、安全和加密等选项。地址、密码和自定义参数可填写，保存失败时按字段提示修改。
- **远程接入**｜可创建 VLESS、VMess、Trojan 或 Shadowsocks 入站，管理客户端和订阅。Xray 模式共用核心，Mihomo 模式使用独立 Xray 提供入站。新增配置默认先存草稿，从网页预览影响后再应用。 [远程接入说明](https://github.com/CierraRunisu/LanBridge/blob/v0.4.1/docs/remote-access.md)
- **分流和 DNS**｜Xray 使用「Xray 自定义分流」和对应 DNS 配置。Mihomo 在转换后的配置上叠加「Mihomo 配置覆写」和策略组，并可在网页编辑内置 DNS 上游。端口过滤等透明代理设置由两种模式共用。新装默认启用两种内核共用的双 dnsproxy。透明代理可选 Redir（TCP）或 TProxy（TCP，可选 UDP）。
- **更新和计划**｜「工具与日志」可查询官方最新发布的 Xray、Mihomo，也可手动更新 GeoIP、GeoSite、大陆 IP 绕过名单、大陆 DNS 域名名单和转换模板；本地转换规则可从同一页回退到上一版。同页的「subconverter 引擎更新」单独更新转换程序。已有转换服务运行时会短暂重启，现有转换模板保留。定时更新在「可视化任务管理」中按需启用并保存。核心更新选择最新发布，包含预发布版本。
- **备份**｜更换设备或重装前下载配置备份。备份包含订阅、节点凭据和管理员设置，请仅在你控制的设备之间传递。恢复后用备份中的密码登录，网页地址和端口取当前设备的设置。

### IPv6 解析与 ECS

在「DNS 设置 → DNS 双实例」中配置，Xray 和 Mihomo 共用。

- 关闭「返回 IPv6 地址（AAAA）」会过滤国内外的客户端 AAAA 查询。总开关开启时，关闭「国外解析返回 IPv6 地址」仅影响按当前模式走国外上游的域名。
- 开启「EDNS Client Subnet（ECS）」后，可分别填写国内和国外 ECS 地址。使用单个 IPv4 或 IPv6 地址，上游可能收到该地址的网络前缀。留空时由 dnsproxy 按请求处理。
- 点「保存 DNS 设置」应用。代理运行中保存会短暂重启服务。IPv6 流量是否由透明代理接管仍取决于原来的 IPv6 透明代理设置。

## 5. 常见问题

- **管理页打不开**｜检查安装器打印的 LAN 地址和端口，确认电脑与路由器处在同一可达的局域网。在 SSH 中检查挂载盘是否已挂载，必要时运行 `sh /mnt/your-disk/LanBridge/scripts/manage-web.sh start`。
- **代理无法启动**｜先读概览的就绪提示和「工具与日志」。检查节点或 Mihomo 配置、固件是否支持所选透明代理模式，以及监听端口是否被占用。
- **转换失败**｜确认本地 subconverter 已安装并可启动，且 25500 未被其他服务占用。通过转换页的「启动 / 检查转换服务」查看提示。
- **升级或在线下载失败**｜看工具页日志。部分 GitHub 请求可能被限流，网络恢复后可重试。无外网时建议直接使用对应架构的带核心安装包。

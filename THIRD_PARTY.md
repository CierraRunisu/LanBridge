# 第三方组件与规则

岚桥代码采用 GNU GPL v3。安装包中各第三方程序、规则和资源适用其各自的许可及版权声明。

| 组件 | 源代码与发布版本 |
| --- | --- |
| Xray | [XTLS/Xray-core v26.11.9](https://github.com/XTLS/Xray-core/tree/v26.11.9) |
| Mihomo | [MetaCubeX/mihomo v1.19.34](https://github.com/MetaCubeX/mihomo/tree/v1.19.34) |
| dnsproxy | [AdguardTeam/dnsproxy v0.86.0](https://github.com/AdguardTeam/dnsproxy/tree/v0.86.0) |
| SubConverter-Extended | [Aethersailor/SubConverter-Extended v1.11.12](https://github.com/Aethersailor/SubConverter-Extended/tree/v1.11.12) |
| yq | [mikefarah/yq v4.54.1](https://github.com/mikefarah/yq/tree/v4.54.1) |
| mosdns（域名绕过与旧配置兼容） | [IrineSistiana/mosdns v5.3.4](https://github.com/IrineSistiana/mosdns/tree/v5.3.4) |
| Zashboard | [Zephyruso/zashboard v3.30.0](https://github.com/Zephyruso/zashboard/tree/v3.30.0) |
| 3x-ui 原版面板与管理后端 | [MHSanaei/3x-ui v3.12.0，GNU GPL v3](https://github.com/MHSanaei/3x-ui/tree/v3.12.0) |
| 节点二维码 | [qrcode-generator 2.0.4](https://www.npmjs.com/package/qrcode-generator/v/2.0.4) |
| OpenWrt 管理运行环境 | [OpenWrt v24.10.4](https://github.com/openwrt/openwrt/tree/v24.10.4)、[packages](https://github.com/openwrt/packages)、[LuCI](https://github.com/openwrt/luci) |

安装包的 `payload/COMPONENT-SOURCES.json` 和 `payload/runtime/SOURCES.json` 列出二进制分发地址、版本与 SHA-256。SubConverter-Extended 的便携运行库随其官方包分发，所带的第三方声明保留在 `payload/subconverter/base/third-party-licenses/`。Zashboard 的第三方声明在 `payload/web/zashboard/THIRD_PARTY_NOTICES.md`。

公共转换模板和规则的下载地址见安装包中的 `payload/subconverter-local/bundled/resources.tsv`。上游包括 [ShellCrash](https://github.com/juewuy/ShellCrash)、[ACL4SSR](https://github.com/ACL4SSR/ACL4SSR)、[dler-io/Rules](https://github.com/dler-io/Rules) 和 [DustinWin](https://github.com/DustinWin)。Geo 规则及中国大陆绕过名单采用公共数据源，当前的在线更新源可在项目的 `scripts/libs/` 更新脚本中查看。

感谢 [PassWall](https://github.com/Openwrt-Passwall/openwrt-passwall)、[fancyss](https://github.com/hq450/fancyss) 和 [ShellCrash](https://github.com/juewuy/ShellCrash) 对路由器代理管理的实现参考。

# 搞行程 V1.02+3 候选交接

Windows 现用版为 V1.01+2，安装在 `D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe`。本轮 Windows 验收使用隔离候选和合成资料。Mac 使用 GitHub Actions 的 Apple Silicon 标准运行器。原应用安装、资料和入口由用户指定的正式发布流程接续。

## Windows

| 内容 | 已核验值 |
| --- | --- |
| 候选包 | `GaoXingCheng-Windows-1.02-build3-x64.msi` |
| MSI SHA-256 | `bb458fca2bc34a833e33d5f4a0fa05740d9eb90ff9803b4e24b887fb68f61860` |
| 主 EXE SHA-256 | `a8f5cde5e7d604aeb7a27c345a6fd6e9176d675a5e59a42e4de9a690fab24b1f` |
| ICO SHA-256 | `9e2cbc4ffb8c3c666798d4f523edb42d2b190fdcbe2096003e13a75e0ee8538e` |

- 实际安装器在独立产品身份和临时目录中完成 V1.01+2 → V1.02+3 升级和卸载，合成资料和附件逐字节一致。正式 D 盘程序、注册和快捷方式的指纹一致。
- 冻结 EXE 在真实 WebView2 中通过今天、改签预览和批量平移、清单模板、安全分享、订单文字、实际 .ics 选择和逐项合入。足迹回归验证首次照片缺失、恢复再迁入、原 ID 和停靠点关联重启读回、HEIC/PNG 解码和 SHA-256、重复导入和冷启动协议。
- 150% 缩放下实际窗口图标为 24 和 48 px，Explorer 通知区域登记成功。关闭隐藏、托盘重开、彻底退出通过。MSI 的开始菜单和桌面表项、协议、ICO 和 EXE 的 26 档帧均已核验。正式升级仍需从系列图标目录重新核对两条实际快捷方式。
- AI 使用真实公开 HTTPS 页面、PNG 和 WebM 入口。OpenAI 返回值由合成响应提供。DPAPI 掩码、私有地址拦截、预览后发送、确认或取消、写入失败后无重复请求重试、关闭视觉后仅保留正文均已通过。实际确认框覆盖重叠合入、替换同名模板、移除草稿和清除密钥。

## Apple Silicon

[原生运行记录](https://github.com/UCASerYff/GaoXingCheng/actions/runs/46132084808) 已通过 arm64 构建、钥匙串、AI 样本写入、合成 SQLite 足迹迁移与证据留存。真实 WKWebView 走通确认、取消和关闭、订单与日历合入、改签、清单、足迹照片和重载。验证包采用 ad-hoc 签名。CI 检查显示原 Apple Development 身份和有效私钥未安装。

在原 Apple Silicon Mac 解开冻结源码，从项目根目录核对签名身份和构建。

```bash
bash mac/build.sh --check-signing
bash mac/build.sh
(cd Release && shasum -a 256 -c GaoXingCheng-1.02.dmg.sha256)
```

应产生 `Release/GaoXingCheng-1.02.dmg` 和同名 SHA-256。沿用团队 `5G96498KGJ` 和应用标识 `com.gaoseries.GaoXingCheng`，正式签名由脚本核验。原 Mac 仍需核验真实旧 App Group、照片、原 WidgetKit 链接和菜单栏。详见 [Mac 现场验收](../mac/README.md) 与 [足迹交接](footprint-upgrade.md)。

正式 main、Release、D 盘升级和两处网站按两款应用的联合交付流程推进。本轮预算和费用记录仍由搞积蓄承担。

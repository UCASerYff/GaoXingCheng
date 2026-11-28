# 搞行程 macOS

支持 Apple Silicon 与 macOS 14 及以上。正式入口为 `/Applications/搞行程.app`，应用标识为 `com.gaoseries.GaoXingCheng`。资料目录为 `~/Library/Application Support/GaoSeries/GaoXingCheng/`，内含 `library.json` 与按 SHA-256 去重的 `attachments/`。菜单栏和 Dock 可重开已关闭的主窗口。通过菜单栏退出时，程序先等待资料操作完成。若表单尚未提交，窗口会重新打开。

## 构建与安装

在原签名 Apple Silicon Mac 下载本次交付的确定源码版本，使用完整 Xcode，在项目根目录运行。

```bash
bash mac/build.sh --verify-only
bash mac/build.sh --check-signing
bash mac/build.sh
bash mac/install.sh --no-launch
```

`--verify-only` 编译 ARM64 应用和隔离测试，在临时目录运行 SQLite 迁移。测试先用缺失照片触发失败，修复后重试，再关库重开，核对原 SQLite ID、关联行程、照片 SHA-256 和 JPEG 解码。重复导入须保持相同修订号。测试还核对旧链接、原资料留存和交接凭据。正式签名使用已有 Apple Development 身份和团队 `5G96498KGJ`，需要签名证书对应的私钥。正式 DMG 和同名 SHA-256 在项目 `Release/` 下。签名校验包含应用标识、团队和旧足迹共享组。安装前完全退出搞行程。安装器先核对包和现用主资料摘要，安装后核对 LaunchServices 与 Spotlight 的正式入口。

在 ARM64 GitHub Actions 或本机运行验证时，可设 `GAO_MAC_VALIDATION_ARTIFACT_DIR` 为验证输出路径。脚本在本地签名检查后输出带 `VALIDATION` 的 ZIP 和同名校验文件。该候选使用 ad-hoc 签名，用于本地或 CI 验证。验证包不携带接入旧足迹共享组的正式签名。只有正式构建流程才生成 `Release/` 下的签名 DMG。

`--verify-only` 还会用单独的临时应用运行实际 WKWebView 验证。它通过本机界面录入订单文字和 .ics 文件，校对后合入行程。它检查原生确认的接受、取消和关闭，确认收件箱删除与保留路径，验证跨时区及午夜提示、改签平移、行前清单、默认分享字段和旧足迹附件重新读取。验证程序只接受隔离资料和合成旧库，输出的验证 ZIP 使用独立编译的正常应用程序。

## 收件箱与 AI 导入

确认短信、订单文本、.ics 日历和票据可先进入本机收件箱。新建、分配和编辑草稿遵循与行程相同的原子保存流程。收件箱、清单模板和足迹的日期与停靠点关联保存在现有资料格式中。

用户填写的 OpenAI 密钥、所选模型和视觉选项保存在系统钥匙串。隔离资料目录使用独立钥匙串账户。界面只返回固定掩码及配置状态。先从本地文件或公开链路准备材料，再由用户确认发送到界面列出的服务。确认页给出实际文本和图片。公开 HTTP/HTTPS 只允许标准端口，重定向重新验证连接地址，AI 请求发往固定 OpenAI HTTPS 接口。图片和视频选择通过本机面板，页面在本机提取可读文字、可用字幕和代表帧。解码或网络失败时可改用截图、字幕文件或文字。草稿保留可校对字段，AI 不直接写入行程。

构建自带合成钥匙串与服务模拟测试，覆盖密钥隔离、触发请求前预览、按配置发送视觉材料、重试、取消、草稿结构与时区、公开地址固定与重定向限制。若需另验真正的公开 HTTPS 读取，可在可信运行器上设置 `GAO_VERIFY_PUBLIC_FETCH=1`，此项无需 API 密钥。正式 AI 服务验证由用户在界面填自己的密钥并主动确认。

## macOS 桌面验收

用独立资料目录与合成旧库验证菜单栏、Dock、行程卡和迁移。在项目根目录运行以下命令。系统临时目录由 `mktemp` 创建，把命令中的 `$qa` 用于后续同一轮验收。

```bash
qa=$(mktemp -d "${TMPDIR:-/private/tmp}/gaoxingcheng-acceptance.XXXXXXXX")
xcrun swiftc -parse-as-library mac/LibraryStore.swift mac/RhythmFootprints.swift mac/ModelTest.swift -lsqlite3 -o "$qa/ModelTest"
"$qa/ModelTest" --prepare "$qa/source"
open -a '/Applications/搞行程.app' --args --data-dir "$qa/data" --legacy-dir "$qa/source/legacy"
```

1. 新建一个跨时区出差行程，增加车票、酒店、会场和预约编号，勾选清单。从检索进入相应事项，核对行程当地、行程默认和本机时区显示。加入本机 PDF，断网后打开附件和行程卡，并手动保存分享文件。
2. 打开「足迹」，导入合成旧库。应看到四条足迹和相应年月日精度，统计图包含有年份的三条足迹。将原照片所在足迹关联到新行程，关窗重开后，从该足迹打开原 JPEG 再导入一次。仍为四条记录，关联保持。终端分别运行 `open 'gaoxingcheng://footprints/map?scope=china'` 和 `open 'gaoxingcheng://footprints/map?scope=world'`，同一窗口应分别打开中国和世界足迹地图。
3. 关窗后用菜单栏及 Dock 重开。确认只有一份窗口。编辑期间发出退出命令，保存后再次退出。直接打开同一隔离资料目录，复查行前清单、附件和足迹关联。
4. 核对 Finder、Dock 和菜单栏图标，以及唯一正式入口。结束验收后完全退出应用，核对 `$qa` 为本轮临时目录，再清理它。

## 足迹交接

先装搞行程，完全退出搞节奏，再在搞行程足迹页导入。正式签名的应用读取搞节奏活跃 App Group 中的 `Integration/Modules/Footprints/footprints.sqlite`、照片和旧安装包里的离线城市资料。若系统共享组权限暂不可用，可在文件选择器中选择已有的足迹源目录。原安装供复用内置城市目录，源库含内置城市时应保留它。导入通过 SQLite 只读事务和复制后的附件校验提交，原库继续在搞节奏原路径。新库保留原始 SQLite 逻辑行、时间精度、原旅行、未关联照片及旅行列车进度。新足迹页提供地图、统计和关联行程，过渡期间的可玩旅行列车仍在搞节奏。

旧 App Group 使用 Team ID 前缀，macOS 通过签名团队和权限声明识别该组，无需为这个标识单独创建 provisioning profile。macOS 15 及以后保护共享容器，沿用系列 Apple Development 签名的实际授权与可能的系统提示需要在原 Mac 核对。 [Apple 的 App Group 容器说明](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)

确认签名安装、真实历史回查和合成测试后，完全退出两款应用，再从终端执行生成交接凭据的命令。此命令将当前原足迹和搞行程中的历史及附件重新比对，成功才在搞行程资料目录写入 `footprints-mac-handoff.json`。

```bash
'/Applications/搞行程.app/Contents/MacOS/GaoXingCheng' --prepare-rhythm-handoff
```

随后测试搞节奏的 V4.14 构建 16。先升级搞节奏的用户会继续用原足迹入口，直到交接校验通过。先安装搞行程的用户在交接前可在任一应用查看历史。过渡版旧 WidgetKit 点击经过搞节奏，凭据通过时打开搞行程足迹，缺失或失效时打开搞节奏原足迹。列车和阅读导出继续由过渡版搞节奏提供。实机确认两种升级顺序、旧别名链接、现存小组件及游戏进度后，再单独验证物理移出旧小组件及旅行列车迁移。

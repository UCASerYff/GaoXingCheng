# 搞行程 macOS V1.03

支持 Apple Silicon 与 macOS 14 及以上。正式入口为 `/Applications/搞行程.app`，应用标识为 `com.gaoseries.GaoXingCheng`。资料目录为 `~/Library/Application Support/GaoSeries/GaoXingCheng/`，内含 `library.json` 与按 SHA-256 去重的 `attachments/`。菜单栏和 Dock 可重开已关闭的主窗口。通过菜单栏退出时，程序先等待资料操作完成。若表单尚未提交，窗口会重新打开。

## 构建与安装

在原签名 Apple Silicon Mac 下载本次交付的确定源码版本，使用完整 Xcode，在项目根目录运行。

```bash
bash mac/build.sh --verify-only
bash mac/build.sh --check-signing
bash mac/build.sh
bash mac/install.sh --no-launch
```

`--verify-only` 编译 ARM64 应用、足迹小组件和隔离测试。合成旧库验收到访原 ID、日期、行程关联、照片修复重试与重开、原在途列车状态与一次性结算、重复导入、来源冲突及 1.02 归档补种。组件测试生成离线地图，核对统计、重复写入和中国与世界地图的点击地址。正式签名使用已有 Apple Development 身份和团队 `5G96498KGJ`，需要对应私钥。签名核对主应用、嵌入组件、团队及新旧共享组。正式 DMG 和同名 SHA-256 在项目 `Release/` 下。安装前完全退出搞行程。安装器先校验现用主资料，安装后核对 LaunchServices 与 Spotlight。

在 ARM64 GitHub Actions 或本机运行验证时，可设 `GAO_MAC_VALIDATION_ARTIFACT_DIR` 为验证输出路径。脚本在本地签名检查后输出带 `VALIDATION` 的 ZIP 和同名校验文件。该候选使用 ad-hoc 签名，用于本地或 CI 验证。验证包不携带接入旧足迹共享组的正式签名。只有正式构建流程才生成 `Release/` 下的签名 DMG。

`--verify-only` 另以临时应用运行实际 WKWebView 验证。覆盖订单及 .ics 导入、原生确认、行程更新、旧附件读取、列车正常桥调用与深链重开。测试程序只接受隔离资料和合成旧库，验证 ZIP 使用正常应用程序。

## 收件箱与 AI 导入

确认短信、订单文本、.ics 日历和票据可先进入本机收件箱。新建、分配和编辑草稿遵循与行程相同的原子保存流程。收件箱、清单模板和足迹的日期与停靠点关联保存在现有资料格式中。

用户填写的 OpenAI 密钥、所选模型和视觉选项保存在系统钥匙串。隔离资料目录使用独立钥匙串账户。界面只返回固定掩码及配置状态。先从本地文件或公开链路准备材料，再由用户确认发送到界面列出的服务。确认页给出实际文本和图片。公开 HTTP/HTTPS 只允许标准端口，重定向重新验证连接地址，AI 请求发往固定 OpenAI HTTPS 接口。图片和视频选择通过本机面板，页面在本机提取可读文字、可用字幕和代表帧。解码或网络失败时可改用截图、字幕文件或文字。草稿保留可校对字段，AI 不直接写入行程。

构建自带合成钥匙串与服务模拟测试，覆盖密钥隔离、触发请求前预览、按配置发送视觉材料、重试、取消、草稿结构与时区、公开地址固定与重定向限制。若需另验真正的公开 HTTPS 读取，可在可信运行器上设置 `GAO_VERIFY_PUBLIC_FETCH=1`，此项无需 API 密钥。正式 AI 服务验证由用户在界面填自己的密钥并主动确认。

## macOS 桌面验收

用独立资料目录与合成旧库验证菜单栏、Dock、行程卡和迁移。在项目根目录运行以下命令。系统临时目录由 `mktemp` 创建，把命令中的 `$qa` 用于后续同一轮验收。

```bash
qa=$(mktemp -d "${TMPDIR:-/private/tmp}/gaoxingcheng-acceptance.XXXXXXXX")
xcrun swiftc -swift-version 5 -parse-as-library mac/LibraryStore.swift mac/RhythmFootprints.swift \
    mac/Train/TrainData.swift mac/Train/TrainEngine.swift mac/Train/TravelTrainSnapshot.swift \
    mac/ModelTest.swift -lsqlite3 -o "$qa/ModelTest"
"$qa/ModelTest" --prepare "$qa/source"
open -a '/Applications/搞行程.app' --args --data-dir "$qa/data" --legacy-dir "$qa/source/legacy"
```

1. 新建一个跨时区出差行程，增加车票、酒店、会场和预约编号，勾选清单。从检索进入相应事项，核对行程当地、行程默认和本机时区显示。加入本机 PDF，断网后打开附件和行程卡，并手动保存分享文件。
2. 打开「足迹」，导入合成旧库。应看到四条足迹和相应年月日精度，统计图包含有年份的三条足迹。将原照片所在足迹关联到新行程，关窗重开后，从该足迹打开原 JPEG 再导入一次。仍为四条记录，关联保持。终端分别运行 `open 'gaoxingcheng://footprints/map?scope=china'` 和 `open 'gaoxingcheng://footprints/map?scope=world'`，同一窗口应分别打开中国和世界足迹地图。
3. 用工具栏的「旅行列车」、菜单栏入口和 `open 'gaoxingcheng://footprints/train'` 打开同一列车窗口。验证 3D 列车、车辆建造与升级、车厢排序和内部、地图进度、照片以及连续观光。关闭后重开，核对已保存车厢、路线和物资。另用未导入旧资料的独立目录添加两个带坐标的足迹，验证发车并从同一窗口在途重开。
4. 核对 Finder、Dock 和菜单栏图标，以及唯一正式入口。结束验收后完全退出应用，核对 `$qa` 为本轮临时目录，再清理它。

## 足迹、列车与小组件交接

先装搞行程，完全退出搞节奏，再在搞行程足迹页导入。正式签名的应用能读取旧活跃 App Group 的 `Integration/Modules/Footprints/footprints.sqlite` 和同级照片。也可以手动选择包含 SQLite 与照片的旧目录。内置城市由搞行程随包的 `Geography.json` 解析，出处、许可证和摘要在同级 `Geography-LICENSE.txt` 与 `DatasetManifest.json`。原库和原件留在旧路径，导入保存原始行、日期精度、旅行、未关联照片和列车存档。完成过 1.02 导入的资料可由已核验的归档补种列车。若旧端与新端均有进度，导入报告冲突并保留两份资料。

搞节奏 Mac 4.13 用 ISO-8601 字符串保存列车的出发、到站和上次巡游时间。搞行程读取带或不带小数秒的 ISO-8601，也兼容已有资料中自 2001 年起算的 Cocoa 秒数。回执摘要使用源数据中的原始日期表示。

旧 App Group 使用 Team ID 前缀，macOS 通过签名团队和权限声明识别该组，无需为这个标识单独创建 provisioning profile。macOS 15 及以后保护共享容器，沿用系列 Apple Development 签名的实际授权与可能的系统提示需要在原 Mac 核对。 [Apple 的 App Group 容器说明](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)

确认签名安装、真实历史回查和合成测试后，完全退出两款应用，再从终端执行生成交接凭据的命令。它核对旧 App Group 的当前 SQLite、两侧到访与照片、列车及源绝对路径，成功后原子写入 `footprints-mac-handoff-v2.json`。已有 v1 文件保留。仅用 1.02 归档复验时可在后面加 `--from-verified-import`，该凭据标为 `verified-import`，源路径记为空。退役验收使用来源为 `sqlite` 的 v2 凭据。实际清理前，旧端仍需独立锁定并核对自己的当前旧库。

```bash
'/Applications/搞行程.app/Contents/MacOS/GaoXingCheng' --prepare-rhythm-handoff
```

旧端退役应在两端回查通过之后进行。用原签名 Mac 的临时 macOS 用户账号验证新组件的真实共享组，使用默认资料路径启动应用，添加带坐标的足迹。运行 `pluginkit -m -A -i com.gaoseries.GaoXingCheng.footprints.widgets` 核对插件识别，在桌面添加搞行程「点亮地图」，点卡片确认打开当时的中国或世界地图。隔离 `--data-dir` 模式的离线组件测试使用临时目录。旧端安装者另核对其原足迹 Widget 已退役，并检查原来其他组件仍可用。

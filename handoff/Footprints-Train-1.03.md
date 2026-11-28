# 足迹与旅行列车迁入验收

接收端为搞行程 V1.03+4，Windows 与 macOS 共用版本。主入口、菜单和小组件均属于搞行程。地图链接为 `gaoxingcheng://footprints/map?scope=world` 或 `gaoxingcheng://footprints/map?scope=china`。旅行列车为 `gaoxingcheng://footprints/train`。Win 和 Mac 均需核对冷启动与已有实例下的行为。Mac 需在小组件库重新加入搞行程的「点亮地图」，旧桌面布局需要用户重新添加。

## 迁入资料

| 平台 | 标准旧库目录 | 搞行程归档键 |
| --- | --- | --- |
| Windows | `%APPDATA%\GaoSeries\Rhythm\Integration\Modules\Footprints` | `imports.rhythmWindows` |
| macOS | 团队 `5G96498KGJ` 的共享组 `5G96498KGJ.com.gaojiezou.rhythm` 下的 `Integration/Modules/Footprints` | `imports.rhythmMac` |

手选旧目录或 SQLite 时，`Photos` 仍在原库旁。总记录保留原 SQLite 逻辑行、原 ID、旅程与日期精度。照片按已登记 SHA-256 存入搞行程自己的附件目录，未关联的已登记照片也在归档中。应用内历史显示 ID 为 `rhythm:<小写旧 ID>`。列车源为 `items(kind='meta', id='main').payload.train`，包含物资、五类已领奖 ID、车厢等级和编排、巡游资格时间、当前车站、目的地和在途旅程。正式 Mac 4.13 写入 ISO-8601 文本。Mac 接收端支持带小数和不带小数的 ISO-8601 时间，也支持归档里自 2001-01-01T00:00:00Z 起的秒数。Windows 继续读取旧版使用的 2001 年参考历元秒数。旧列车源摘要按原始 JSON 对象核验。

1.02 历史用户可以靠原始行摘要核验已归档的旧列车，不用加装旧应用。同源再次读取时保留搞行程的游玩进度。只有旧端进度变化而搞行程停在接收基线时才采用更新。两边都推进则保存旧的新快照和搞行程当前进度，列车导入报告冲突。

## 双端回执

`footprints-windows-handoff-v2.json` 与 `footprints-mac-handoff-v2.json` 内容遵循搞节奏的退役契约。已有 v1 回执留在原处。

| 字段 | 内容 |
| --- | --- |
| `schemaVersion`、`platform` | `2` 和 `windows` 或 `mac` |
| `sourceEvidence` | `sqlite` 为当前原库，`verified-import` 为已核验的 1.02 归档 |
| `source`、`fingerprint` | Windows 用原库绝对路径。Mac 的 `source` 为 `GaoJieZou.mac.sqlite.items`，当前旧库的规范绝对路径单独记为 `sourcePath`。`fingerprint` 沿用原 1.02 逻辑行摘要 |
| `visitIds`、`assets` | 目标已核对的到访显示 ID 与各原照片的 `name`、`sha256`、`size` |
| `train.sourceSHA256` | 旧 `train` 对象摘要。Windows 用 ASCII 紧凑 JSON，递归排序键且拒绝非有限数。Mac 用 `JSONSerialization` 排序键及不转义斜杠。合法缺少列车字段时为 `null` |
| `train.archiveVerified`、`train.available`、`train.outcome` | 两项核验为真。结果为 `seeded`、`retained` 或 `no-source-train` |

## 顺序与清理门禁

1. 先用隔离的标准结构旧库验收。包括数据库 WAL 中的已提交数据、缺图修复、附件摘要、已有行程关联、源列车推进与两端进度冲突。卸除旧应用的隔离环境中还能独立新建足迹、看地图和组件、开列车、重启并续玩。
2. 核对两款应用的实际安装身份。Windows 从各项目可信的正式 GitHub Release 核对安装包 SHA-256，逐字节比对 MSI 内载荷与实际安装的 EXE，并核对 Windows Installer 登记、版本、实际安装路径和本机功能。记录 MSI 和 EXE 的 Authenticode 状态，有签名时须验签。当前 Windows 候选为 `NotSigned`，正式发布件及本机正式安装仍待核验。Mac 在原签名机核对 Apple Development 签名、Team ID、组件 App Group、旧容器可读性和组件点击结果。
3. 在仍使用旧库的账户先完全退出两款应用，禁用旧组件和 CLI，持有迁出端维护锁。Windows 接收端 `GaoXingCheng.exe --verify-rhythm-handoff` 只读验证现有库、v2 回执、当前 SQLite、历史记录和原照片。返回码 0 表示通过，1 表示未通过，2 表示搞行程仍在运行。Mac 使用 [原签名机说明](../mac/README.md) 的接收端命令。
4. 删除工具单独运行，默认预检，执行需明确确认。只有当前 SQLite 的回执、可打开的目标历史与照片、完整列车源摘要、严格标准目录和文件清单同时通过才允许删除。持锁后重新核对源身份、最新 SQLite WAL、照片和已登记文件。目录或文件发现链接、重解析点、未知条目、状态变化或列车冲突时停止。删除范围仅限旧 `Footprints` 内的已核对条目，保留共享组的 `authority.json`、Health、SharedSleep、计时和 SourceArchives。
5. 在两端实际候选都验收通过后再切换正式搞节奏。完全退役的搞节奏已不提供旧足迹或列车入口。已迁入的搞行程用户使用新入口。尚未迁入的用户仍可从保留的 SQLite 和 Photos 手动导入。

## Windows 本地结果

- Windows 34 项 Python 回归和 15 项共享逻辑回归通过。原 SQLite、WAL 和照片摘要在合成迁入前后保持一致。包含已提交但未写回主库的 WAL、同源重试、一次奖励、两边进度冲突、旧 v1 和归档回执的预检拒绝。
- 冻结 EXE 内只有 WinForms 和 Edge Chromium 后端、单份 x64 WebView2 Loader。实际桌面运行 Edge `158.0.4370.45`。隔离模拟找不到 Runtime 或控件初始化失败均显示原生修复提示，以退出码 1 退出，资料目录未创建。无 Runtime 的只读交接命令正常退出。[冻结载荷检查](Windows-1.03-webview2.json)
- 实际生成的 v2 回执已由 Windows 冻结 EXE 和搞节奏迁出端的隔离门禁模型读取。模型覆盖正式 Release 摘要、载荷和登记证据、按实际状态验签，以及拒绝仅有归档的回执。[收发核验证据](Windows-1.03-receipt-interop.json)
- 冻结 EXE 在 150% Windows 桌面通过真实 WebView2、路线冷启动与已有实例、3D 发车和车厢、重启续跑、原生地图小组件及退出。历史 HEIC 和 PNG 打开后仍保持原图摘要。[桌面记录](Windows-1.03-desktop.json) · [合成列车画面](Windows-1.03-train.png)
- 通过 MSI 静态校验和 1.02+3 → 1.03+4 的隔离升级及卸载。隔离数据完整保留。[包校验](Windows-1.03-package.json) · [隔离升级](Windows-1.03-msi-upgrade.json)

## macOS 后续验收

在原签名 Apple Silicon Mac 上检出同一源码，依次运行 `bash mac/build.sh --verify-only`、`bash mac/build.sh --check-signing`、`bash mac/build.sh`。验收该机安装后的实际容器可读性、历史照片打开与摘要、新旧 WidgetKit 的身份与点击、列车深链和 SQLite v2 回执。Windows 工位已检查打包脚本、组件信息和离线城市目录，编译、DMG 签名和实机迁入仍需该 Mac。

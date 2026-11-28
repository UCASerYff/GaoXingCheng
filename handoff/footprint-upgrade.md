# 搞节奏足迹交接

搞行程 V1.00 读取现用的搞节奏 schema 1 足迹 SQLite。Windows 默认来源为 `%APPDATA%\GaoSeries\Rhythm\Integration\Modules\Footprints\footprints.sqlite`。macOS 来源为 `~/Library/Group Containers/5G96498KGJ.com.gaojiezou.rhythm/Integration/Modules/Footprints/footprints.sqlite`，并检查同组的 Integration authority。原资料和照片位于原处。

## 建议升级顺序

1. 安装搞行程 V1.00。在足迹页执行「导入或重新核对」。Mac 优先退出搞节奏后读取旧共享组，系统要求时可手动选择足迹库文件夹。
2. 在搞行程搜索一条旧足迹，核对日期精度、地点、旧旅程名和照片，再把一条旧足迹关联到必要的新行程。重新导入时，同一访问编号保留已有的本机行程关联。
3. 随后使用配套搞节奏 V4.14 的对应平台构建。Windows 构建 8 检查新安装的协议、回执和资料内容。Mac 构建 16 还需原签名实机运行 `--prepare-rhythm-handoff`，详见 Mac 说明。
4. 搞节奏提前更新时，旧入口保持可用。通过交接检查后，旧桌面入口、原链接与小组件转往搞行程。原库变化、接收资料损坏、目标卸载或签名/注册失效时，旧入口可继续使用。旧旅行列车和完整统计状态仍由来源持有，旧照片、原始记录和游玩进度均保存在资料或原库中。

## 迁移可重试

迁移逐条保留历史记录、日期精度、地点、旧旅程索引、照片索引和可识别的新视图。未知记录和旧统计偏好保存在迁移记录中。已经核验的同内容照片只存一份，也保留原库中已登记但暂未关联某条足迹的照片。出现不可读记录、旧照片缺失或摘要变化时，先修复原库或照片权限，再重新核对。迁移回执只在目标资料提交并重新读取确认后生成，失败后可再次尝试。

## 搞节奏候选交接

迁出候选在独立工作树的 `codex/footprints-handoff-4.14` 分支，本地提交 `253ed99f8308d6216b777d480e22ea17957e7f24`，基于 `49d98e1b`。Windows 涉及协议、今天/工作台/乐园入口、桌面足迹小组件和写入守卫，版本为 4.14+8。Mac 涉及宿主、足迹模块、工作区入口、WidgetKit 路由和签名验证，版本为 4.14+16。

- Windows 修改 `windows/README.md`、`windows/src/gaojiezou/{desktop,footprint_handoff,store,version,web,widgets}.py`、`windows/src/gaojiezou/assets/{app,estate-ui,rhythm-ui}.js`、`windows/tests/{test_footprint_handoff.py,test_windows_port.py,world_browser_smoke.mjs}`。
- Mac 修改 `Host/{AppMain,FootprintsHandoff}.swift`、`Info.plist`、`Module.swift`、`Sources/{WorkspaceContentView,WorkspaceViews}.swift`、`Tests/test_no_backup_ui.py`、`docs/V4.14-footprints-handoff-mac.md`、`scripts/verify_macos_candidate.sh`。

Windows 候选通过 87 项回归。使用搞行程实际生成的合成回执，验证首次迁入、重跑零新增、旧应用接收回执，以及接收附件丢失时恢复旧入口。Mac 候选通过无备份静态检查，仍需在使用原签名的 Apple Silicon Mac 上验证真实 App Group、开发签名、窗口和 WidgetKit。

候选仍在本地，搞节奏原会话负责两端复核、打包、推送、安装和正式退役。复核 Windows 候选时同时关注旅行列车的旧入口。交接生效后，当前 Windows 候选把该入口转向新足迹页，旧库仍保有列车进度。Mac 候选保留原列车玩法入口。

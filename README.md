# 搞行程 V1.01

搞行程是搞系列独立的离线行程工作台，用来安排旅行、出差和会议。关闭主窗口后，可从 Windows 通知区域或 macOS 菜单栏重开。需要完全退出时，使用托盘或应用菜单中的退出操作。

- 在日期与时间线上整理交通、酒店、会场、地址、预订编号和本地附件。跨时区的安排可分别指定开始、结束时区，并按原时区或选定时区查看。
- 每次行程有独立的行前清单。快速搜索支持名称、日期、地址、预订编号和附件名。
- 行程卡可离线打开并手动导出纯文本。分享前可以预览，也可以选择是否包含预订编号。附件留在本机。
- 足迹支持记录地点、查看离线分布和到访统计，并关联到任一行程。可导入搞节奏历史记录，保留原有年、月、日精度、里程碑资料以及照片。

## 安装和资料

Windows 10/11 x64 使用 `windows/dist/GaoXingCheng-Windows-1.01-build2-x64.msi`，需要 Microsoft Edge WebView2 Runtime。Mac 正式包名为 `GaoXingCheng-1.01.dmg`，当前源代码目标为 Apple Silicon 与 macOS 14 或以上。

行程、清单、足迹和迁移索引在独立的 `library.json` 中，附件按内容摘要保存。Windows 资料目录为 `%APPDATA%\GaoSeries\GaoXingCheng`。macOS 资料目录为 `~/Library/Application Support/GaoSeries/GaoXingCheng`。升级和卸载保留这些资料。

- [Windows 安装和构建](windows/README.md)
- [macOS 签名、测试和安装](mac/README.md)
- [足迹升级顺序和故障处理](handoff/footprint-upgrade.md)

# 搞行程

- 搞系列独立应用，技术名 GaoXingCheng，应用标识 com.gaoseries.GaoXingCheng。Windows 本机现用 V1.01+2，本轮验证候选 V1.02+3。后续每次正式发行版本增加 0.01，构建号增加 1。VERSION 和 BUILD 是两端共同的版本来源。
- 正式本机入口为 Windows `D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe` 与 macOS `/Applications/搞行程.app`。关闭主窗后保留通知区域或菜单栏入口。明确退出时先等待写入并确认未保存的编辑。
- Windows 本机资料位于 `%APPDATA%\GaoSeries\GaoXingCheng`，macOS 位于 `~/Library/Application Support/GaoSeries/GaoXingCheng`。升级及卸载保留行程、足迹和附件。资料无效或主文件异常缺失时停止写入。更新和迁移遵循系列无备份约定。
- 足迹只读迁入。保留原库与照片文件，迁移重试保留浏览后的本机行程关联。原始记录、照片索引和迁移回执属于现用行程资料。合成测试必须指定本应用隔离资料目录。
- Windows 发行包和同名 SHA-256 放在 `windows/dist/`，macOS 放在 `Release/`。Mac 正式构建使用已授权 Apple Development 签名团队 5G96498KGJ。Windows 包标明实际 Authenticode 状态。
- Git 只包含源码、许可素材、文档和合成测试。GitHub 远端、Release 和网站按当轮授权发布。Windows 标签 `windows-v<版本>-build.<构建号>` 且不替代 macOS Latest，Mac 标签 `v<版本>`。正式发布不上传个人资料或运行私有记录。
- AI 密钥各应用独立保存。Windows 使用当前用户 DPAPI，macOS 使用钥匙串。日志、确认证据和 Git 都不得含密钥或用户所提交的材料。模型只接收用户确认的材料，公开取源和模型提交是两个操作。

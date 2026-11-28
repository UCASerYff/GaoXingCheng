# 搞行程官网入口交接

拟在搞系列总览新增 `xingcheng`，详情页位于 [搞系列／搞行程](https://ucaseryff.github.io/gao-apps/xingcheng/)。个人主页与搞佳肴同一批更新，由主会话负责；本项目未改个人主页和 `gao-apps` 工作区。发布前核验下列目标地址。

## 文案

| 用途 | 中文 | English |
| --- | --- | --- |
| 分类 | 行程与足迹 | Itineraries and footprints |
| 简介 | 按日期整理旅行、出差和会议。离线查看时间线、预订信息、附件和行前清单。 | Organize trips, business travel, and conferences by date. Access timelines, reservations, attachments, and checklists offline. |
| 功能 | 行程时间线 · 跨时区交通、住宿和会场，同页查看地址、预订编号和本机附件。 | Itinerary timeline · View transport, lodging, venues, addresses, reservation references, and local attachments across time zones. |
| 功能 | 行前清单与分享 · 勾选准备事项并预览或保存离线行程卡。 | Checklists and sharing · Check off preparations, then preview or save an offline itinerary card. |
| 功能 | 足迹与历史 · 查看分布和到访记录，把旧足迹关联到某次行程。 | Footprints and history · View places you visited and link historical footprints to a trip. |
| 官网图标 | 使用 `assets/AppIcon.png`。 | Use `assets/AppIcon.png`. |

## 版本和下载

应用标识 `com.gaoseries.GaoXingCheng`，项目名 `UCASerYff/GaoXingCheng`，版本来源为仓库根目录 VERSION 与发布标签。以下为计划发布地址，未验证可下载。

- [源码仓库](https://github.com/UCASerYff/GaoXingCheng)和[发行列表](https://github.com/UCASerYff/GaoXingCheng/releases)
- Windows V1.00+1 使用标签 `windows-v1.00-build.1`。独立 Windows 发行设置 `make_latest=false`。[MSI](https://github.com/UCASerYff/GaoXingCheng/releases/download/windows-v1.00-build.1/GaoXingCheng-Windows-1.00-build1-x64.msi) · [SHA-256](https://github.com/UCASerYff/GaoXingCheng/releases/download/windows-v1.00-build.1/GaoXingCheng-Windows-1.00-build1-x64.msi.sha256)
- macOS V1.00 使用标签 `v1.00`。仅在实际签名和验收后发布。[DMG](https://github.com/UCASerYff/GaoXingCheng/releases/download/v1.00/GaoXingCheng-1.00.dmg) · [SHA-256](https://github.com/UCASerYff/GaoXingCheng/releases/download/v1.00/GaoXingCheng-1.00.dmg.sha256)

在 `tools/content.py` 和 `tools/i18n.py` 追加相同 slug 的两种语言内容，使用现有下载槽展示平台发布状态。运行 `python tools/update_latest.py` 和 `python tools/build_site.py`。先核对 Release 资产和同名摘要都能下载，再上线对应平台下载；仅发布 Windows 时，macOS 沿用页面已有的「暂不可用」状态。

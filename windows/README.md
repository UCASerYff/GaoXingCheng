# 搞行程 Windows

面向 Windows 10/11 x64。V1.03+4 的包名为 `GaoXingCheng-Windows-1.03-build4-x64.msi`。Windows 使用当前用户的 MSI 安装，桌面入口需要 Microsoft Edge WebView2 Evergreen Runtime（x64）。启动时先探测 Runtime，再等待 WebView2 控件成功初始化。Runtime 缺失或初始化失败时显示安装或修复提示。程序和 MSI 的 Authenticode 状态为未签名。

核对同名 SHA-256 后运行已通过正式发布的 MSI。首次常规安装默认使用 `%LOCALAPPDATA%\GaoXingCheng`。采用 D 盘布局时可用以下命令。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\windows\dist\GaoXingCheng-Windows-1.03-build4-x64.msi
msiexec.exe /i .\windows\dist\GaoXingCheng-Windows-1.03-build4-x64.msi INSTALLFOLDER=D:\GaoSeries\GaoXingCheng
```

安装会建立桌面和开始菜单入口并注册 `gaoxingcheng://footprints`。应用关闭窗口后留驻托盘。托盘菜单可打开主窗、旅行列车或点亮地图小组件，也可彻底退出。升级前先退出，再运行新版 MSI。升级与卸载保留 `%APPDATA%\GaoSeries\GaoXingCheng`。

系列工作站把本版 `assets\app.ico` 放到 `D:\GaoSeries\ShortcutIcons\GaoXingCheng.ico` 后，可运行 `windows\bind-local-shortcuts.ps1`，使桌面和开始菜单入口使用系列图标目录。

## 构建和验证

在 Windows x64 开发机使用 Python 3.11 或 3.12、PowerShell 7 和 Node.js 22 或以上。构建使用固定版本的依赖及带 SHA-256 校验的 WiX 3.14.1。`windows/build.ps1` 解查冻结 EXE，校验 WinForms 和 Edge Chromium 后端、唯一的 x64 WebView2 Loader，以及地图小组件和时区资源。

```powershell
python -m pip install -r .\windows\requirements-build.txt
node --test .\tests\core.test.cjs
python -B -m unittest discover -s tests -p "test_windows*.py"
pwsh -File .\windows\build.ps1
```

桌面验收使用真实 WebView2 和 Explorer 消息循环。脚本只使用新生成的隔离行程与足迹库，测试时需要 150% 的 Windows 桌面缩放。可传入已安装或构建的 EXE。脚本也在单个测试进程内模拟 Runtime 缺失，核对原生提示、退出码和资料目录。Windows 版内置 PNG 和 HEIC/HEIF 预览，HEIC 需要系统的 HEIF/HEVC 图像支持。预览解码后原件保持原样。

```powershell
node .\tests\windows-installed.mjs D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe
python -B .\windows\verify-package.py .\windows\dist\GaoXingCheng-Windows-1.03-build4-x64.msi D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe
pwsh -File .\windows\verify-shortcuts.ps1
```

安装包的静态验收复用同层 `GaoSeriesAcceptance\windows-icon-acceptance` 的图标和 MSI 工具。也可通过 `--series-acceptance` 显式指定该工具目录。需要直接核对快捷方式选帧时，对每个 `.lnk` 路径传入一个 `--shortcut` 参数。

历史足迹清理预检须先从项目可信的正式 GitHub Release 核对 MSI 的 SHA-256，再用 `verify-package.py` 比对 MSI 内载荷与 Windows Installer 实际登记路径中的 EXE。还须核对安装登记的产品和版本、实际本机启动与迁入功能。记录 MSI 和 EXE 的 Authenticode 状态，有签名时核验其有效性。之后按独立的 v2 回执、源库和排他检查执行预检。[清理交接](../README.md#footprints-train-handoff)

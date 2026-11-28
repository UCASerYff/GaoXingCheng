# 搞行程 Windows

面向 Windows 10/11 x64。现用构建 V1.01+2，待验收的 V1.02+3 安装包名为 `GaoXingCheng-Windows-1.02-build3-x64.msi`。Windows 使用当前用户的 MSI 安装，需已安装 Microsoft Edge WebView2 Runtime。程序和 MSI 未做 Authenticode 签名。

核对同名 SHA-256 后运行已通过正式发布的 MSI。首次常规安装默认使用 `%LOCALAPPDATA%\GaoXingCheng`。以下命令以现用版为例，已有 D 盘搞系列布局的工作站可在正式升级时替换为同平台对应的新包。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\windows\dist\GaoXingCheng-Windows-1.01-build2-x64.msi
msiexec.exe /i .\windows\dist\GaoXingCheng-Windows-1.01-build2-x64.msi INSTALLFOLDER=D:\GaoSeries\GaoXingCheng
```

安装会建立桌面和开始菜单入口并注册 `gaoxingcheng://footprints`。应用关闭窗口后留驻托盘，点击图标恢复窗口，从托盘菜单选择「退出搞行程」彻底退出。升级前先退出，再运行新版 MSI。升级与卸载保留 `%APPDATA%\GaoSeries\GaoXingCheng`。

系列工作站把本版 `assets\app.ico` 放到 `D:\GaoSeries\ShortcutIcons\GaoXingCheng.ico` 后，可运行 `windows\bind-local-shortcuts.ps1`，使桌面和开始菜单入口使用系列图标目录。

## 构建和验证

在 Windows x64 开发机使用 Python 3.11 或 3.12、PowerShell 7 和 Node.js 22 或以上。构建使用固定版本的依赖及带 SHA-256 校验的 WiX 3.14.1。详见 `windows/build.ps1` 的参数。

```powershell
python -m pip install -r .\windows\requirements-build.txt
node --test .\tests\core.test.cjs
python -B -m unittest discover -s tests -p "test_windows*.py"
pwsh -File .\windows\build.ps1
```

桌面验收使用真实 WebView2 和 Explorer 消息循环。脚本只使用新生成的隔离行程与足迹库，测试时需要 150% 的 Windows 桌面缩放。可传入已安装或构建的 EXE。Windows 版内置 PNG 和 HEIC/HEIF 预览，HEIC 需要系统的 HEIF/HEVC 图像支持。预览解码后不改写原件。

```powershell
node .\tests\windows-installed.mjs D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe
python -B .\windows\verify-package.py .\windows\dist\GaoXingCheng-Windows-1.01-build2-x64.msi D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe
pwsh -File .\windows\verify-shortcuts.ps1
```

安装包的静态验收复用同层 `GaoSeriesAcceptance\windows-icon-acceptance` 的图标和 MSI 工具。也可通过 `--series-acceptance` 显式指定该工具目录。需要直接核对快捷方式选帧时，对每个 `.lnk` 路径传入一个 `--shortcut` 参数。

# 搞行程 Windows

面向 Windows 10/11 x64，构建 V1.00+1。Windows 使用当前用户的 MSI 安装，需已安装 Microsoft Edge WebView2 Runtime。此版本的程序和 MSI 未做 Authenticode 签名。

核对同名 SHA-256 后运行 MSI。首次常规安装默认使用 `%LOCALAPPDATA%\GaoXingCheng`。已有 D 盘搞系列布局的工作站使用以下命令安装到系列目录。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\windows\dist\GaoXingCheng-Windows-1.00-build1-x64.msi
msiexec.exe /i .\windows\dist\GaoXingCheng-Windows-1.00-build1-x64.msi INSTALLFOLDER=D:\GaoSeries\GaoXingCheng
```

安装会建立桌面和开始菜单入口并注册 `gaoxingcheng://footprints`。应用关闭窗口后留驻托盘，点击图标恢复窗口，从托盘菜单选择「退出搞行程」彻底退出。升级前先退出，再运行新版 MSI。升级与卸载保留 `%APPDATA%\GaoSeries\GaoXingCheng`。

## 构建和验证

在 Windows x64 开发机使用 Python 3.11 或 3.12、PowerShell 7 和 Node.js 22 或以上。构建使用固定版本的依赖及带 SHA-256 校验的 WiX 3.14.1。详见 `windows/build.ps1` 的参数。

```powershell
python -m pip install -r .\windows\requirements-build.txt
node --test .\tests\core.test.cjs
python -B -m unittest discover -s tests -p "test_windows*.py"
pwsh -File .\windows\build.ps1
```

桌面验收使用真实 WebView2 和 Explorer 消息循环。脚本只使用新生成的隔离行程与足迹库，测试时需要 150% 的 Windows 桌面缩放。可传入已安装或构建的 EXE。

```powershell
node .\tests\windows-installed.mjs D:\GaoSeries\GaoXingCheng\GaoXingCheng.exe
```

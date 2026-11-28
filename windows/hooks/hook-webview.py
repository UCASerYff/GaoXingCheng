"""Freeze the JavaScript bridge and the x64 Edge WebView2 backend."""

from pathlib import Path

from PyInstaller.utils.hooks import copy_metadata, get_package_paths


_, package_path = get_package_paths("webview")
package = Path(package_path)
datas = [(str(package / "js"), "webview/js"), *copy_metadata("pywebview")]
binaries = [
    (str(package / "lib" / assembly), "webview/lib")
    for assembly in ("Microsoft.Web.WebView2.Core.dll", "Microsoft.Web.WebView2.WinForms.dll")
]
loader_directory = "lib/runtimes/win-x64/native"
binaries.append((str(package / loader_directory / "WebView2Loader.dll"), "webview/" + loader_directory))
hiddenimports = ["webview.platforms.winforms", "webview.platforms.edgechromium"]

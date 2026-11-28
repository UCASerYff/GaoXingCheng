"""Windows desktop application entry and local file bridge."""

from __future__ import annotations

import argparse
import base64
import ctypes as c
import hashlib
from importlib.util import find_spec
import os
from pathlib import Path
from queue import Empty, SimpleQueue
import shutil
import sys
import tempfile
from threading import Event
import time
from urllib.parse import parse_qs, urlsplit

import legacy
import native
from import_ai import AIImport, ImportFailure
from photo_preview import PhotoPreviewError, preview_photo
from store import Library, LibraryError
from widgets import FootprintWidget


ROUTES = ("show", "footprints", "footprints-world", "footprints-china", "train")
PAGE_SCRIPTS = {
    "footprints": "window.gaoRoute?.('footprints')",
    "footprints-world": "window.gaoRoute?.('footprints', null, null, 'map', 'world')",
    "footprints-china": "window.gaoRoute?.('footprints', null, null, 'map', 'china')",
    "train": "setTimeout(() => window.gaoRoute?.('train'), 0)",
}
SAFE_PREVIEW = {".pdf", ".docx", ".xlsx", ".pptx", ".txt", ".csv", ".md", ".png", ".jpg",
                ".jpeg", ".webp", ".gif", ".bmp", ".heic", ".tif", ".tiff", ".mp4", ".mov"}
IN_APP_PHOTOS = {".heic", ".heif", ".png"}
TRAIN_ART = {"materials": "WorldMaterialsV357.webp", "meadow": "EstateMeadowV352.webp", "foliage": "FoliageV357.webp"}
WEBVIEW2_LOADER = Path("lib", "runtimes", "win-x64", "native", "WebView2Loader.dll")
WEBVIEW2_ERROR = "无法启动搞行程。请安装或修复 Microsoft Edge WebView2 Evergreen Runtime（x64），然后重新打开应用。"
MSHTML_BACKEND = "webview.platforms.mshtml"


class WebView2Unavailable(RuntimeError):
    pass


def installed_webview2_version(loader_path: Path) -> str:
    """Query the SDK loader rather than inferring availability from registry keys."""
    try:
        probe = c.WinDLL(str(loader_path)).GetAvailableCoreWebView2BrowserVersionString
        probe.argtypes = (c.c_wchar_p, c.POINTER(c.c_void_p))
        probe.restype = c.c_long
        release = c.WinDLL("ole32").CoTaskMemFree
        release.argtypes = (c.c_void_p,)
        release.restype = None
    except (OSError, AttributeError):
        raise WebView2Unavailable("搞行程的 WebView2 Loader 无法读取。请重新安装完整的 Windows 安装包。") from None

    version = c.c_void_p()
    try:
        if probe(None, c.byref(version)) < 0 or not version.value:
            raise WebView2Unavailable(WEBVIEW2_ERROR)
        return c.wstring_at(version).strip()
    finally:
        if version.value:
            release(version)


def require_webview2():
    if getattr(sys, "frozen", False):
        package = Path(sys._MEIPASS) / "webview"
    else:
        spec = find_spec("webview")
        if spec is None or spec.origin is None:
            raise WebView2Unavailable("无法读取搞行程的 Windows 界面依赖。请重新安装完整的 Windows 安装包。")
        package = Path(spec.origin).parent
    loader_path = package / WEBVIEW2_LOADER
    if not installed_webview2_version(loader_path):
        raise WebView2Unavailable(WEBVIEW2_ERROR)

    try:
        import webview
        from webview import util
        from webview.guilib import initialize

        # pywebview 6.1 still tries MSHTML when its WinForms Edge detection fails, even with a forced GUI.
        platforms = sys.modules.get("webview.platforms")
        if sys.modules.get(MSHTML_BACKEND) is not None or getattr(platforms, "mshtml", None) is not None:
            raise WebView2Unavailable(WEBVIEW2_ERROR)
        sys.modules[MSHTML_BACKEND] = None

        resolve = util.interop_dll_path

        def resolve_edge_path(name):
            # pywebview 6.1 probes all three directories when importing its Edge backend.
            if name in ("win-arm64", "win-x86"):
                return str(loader_path.parent)
            return resolve(name)

        util.interop_dll_path = resolve_edge_path
        try:
            backend = initialize("edgechromium")
        finally:
            util.interop_dll_path = resolve
    except Exception:
        raise WebView2Unavailable(WEBVIEW2_ERROR) from None
    if getattr(backend, "renderer", None) != "edgechromium":
        raise WebView2Unavailable(WEBVIEW2_ERROR)
    return webview


def error(message: str):
    c.windll.user32.MessageBoxW(None, message, native.APP_NAME, 0x10)


def route_command(raw: str | None) -> str | None:
    if raw is None:
        return "show"
    parsed = urlsplit(raw)
    if parsed.scheme != "gaoxingcheng" or parsed.netloc != "footprints" or parsed.fragment:
        return None
    path = parsed.path.rstrip("/")
    if not path and not parsed.query:
        return "footprints"
    if path == "/train" and not parsed.query:
        return "train"
    if path == "/map":
        query = parse_qs(parsed.query, keep_blank_values=True)
        if query in ({}, {"scope": ["world"]}):
            return "footprints-world"
        if query == {"scope": ["china"]}:
            return "footprints-china"
    return None


class Bridge:
    def __init__(self, library, webview, version, build, temp, isolated=False):
        self.library = library
        self.webview = webview
        self.version = version
        self.build = build
        self.temp = temp
        self.ai = AIImport(library.directory, isolated=isolated)
        self.window = None

    def dispatch(self, method, args):
        try:
            if not isinstance(args, dict):
                raise LibraryError("桌面操作参数无效。")
            if method == "bootstrap":
                return {"ok": True, "value": {
                    "library": self.library.read(), "version": self.version, "build": self.build,
                    "legacyAvailable": legacy.source_available(self.library.legacy_source),
                    "legacyPicker": True, "chooseLegacyFile": True, "desktopWidget": True,
                    "legacyTransferred": self.library.legacy_transferred(),
                }}
            if method == "write":
                result = {"library": self.library.write(args["library"], args["expectedRevision"])}
            elif method == "loadTrain":
                result = self.library.train()
            elif method == "changeTrain":
                result = self.library.train(args["action"], args.get("payload", {}))
            elif method == "loadTrainArt":
                result = {key: "data:image/webp;base64," + base64.b64encode((self.train_art / name).read_bytes()).decode("ascii")
                          for key, name in TRAIN_ART.items()}
            elif method == "showFootprintWidget":
                self.widget.show()
                result = {}
            elif method == "aiStatus":
                result = self.ai.status()
            elif method == "aiConfigure":
                result = self.ai.configure(args)
            elif method == "aiClear":
                result = self.ai.clear()
            elif method == "aiFetch":
                result = self.ai.fetch(args)
            elif method == "aiPrepare":
                result = self.ai.prepare(args)
            elif method == "aiExtract":
                result = self.ai.extract(args)
            elif method == "aiCancel":
                result = self.ai.cancel(args)
            elif method == "attach":
                selection = self.window.create_file_dialog(self.webview.FileDialog.OPEN, allow_multiple=False)
                result = {"attachment": self.library.add_attachment(Path(selection[0])) if selection else None}
            elif method == "openAttachment":
                result = self._open_attachment(args["attachment"])
            elif method == "share":
                result = self._share(args)
            elif method in ("importLegacy", "pickLegacy"):
                source = None
                if method == "pickLegacy" or not legacy.source_available(self.library.legacy_source):
                    selection = self.window.create_file_dialog(self.webview.FileDialog.OPEN,
                                                               allow_multiple=False, file_types=("SQLite (*.sqlite)",))
                    if not selection:
                        return {"ok": True, "value": {"library": self.library.read(), "importResult": {"cancelled": True}}}
                    source = Path(selection[0])
                library, summary = self.library.import_legacy(source)
                result = {"library": library, "importResult": summary}
            elif method == "openURL":
                url = urlsplit(args["url"])
                if url.scheme != "https" or url.netloc != "maps.apple.com" or url.path != "/" or not url.query.startswith("ll="):
                    raise LibraryError("不支持此地图地址。")
                os.startfile(url.geturl())
                result = {}
            else:
                raise LibraryError("未知的桌面操作。")
            return {"ok": True, "value": result}
        except (LibraryError, legacy.LegacyImportError, PhotoPreviewError, ImportFailure) as failure:
            return {"ok": False, "error": str(failure)}
        except (OSError, ValueError, KeyError, TypeError, UnicodeError):
            return {"ok": False, "error": "无法完成本机操作，请检查资料路径和文件权限。"}

    def _share(self, args):
        text, name = args["text"], args["name"]
        if not isinstance(text, str) or not text or len(text.encode("utf-8")) > 2_000_000:
            raise LibraryError("分享内容为空或过长。")
        if not isinstance(name, str) or Path(name).name != name or not name.endswith(".txt"):
            raise LibraryError("分享文件名无效。")
        selected = self.window.create_file_dialog(self.webview.FileDialog.SAVE, save_filename=name,
                                                  file_types=("文本文件 (*.txt)",))
        if not selected:
            return {"saved": False}
        destination = Path(selected if isinstance(selected, str) else selected[0])
        destination.write_text(text, encoding="utf-8-sig")
        return {"saved": True}

    def _open_attachment(self, entry):
        suffix = Path(entry["name"]).suffix.lower()
        source = self.library.attachment_path(entry, verify=suffix not in IN_APP_PHOTOS)
        if suffix in IN_APP_PHOTOS:
            original = source.read_bytes()
            digest = hashlib.sha256(original).hexdigest()
            if digest != entry["sha256"]:
                raise LibraryError("附件校验失败。")
            png = preview_photo(original, suffix)
            return {"preview": "data:image/png;base64," + base64.b64encode(png).decode("ascii")}
        directory = self.temp / entry["sha256"]
        directory.mkdir(exist_ok=True)
        target = directory / entry["name"]
        if not target.exists():
            shutil.copyfile(source, target)
        if target.suffix.lower() in SAFE_PREVIEW:
            os.startfile(target)
        else:
            os.startfile(directory)
        return {}


class Desktop:
    def __init__(self, webview, entry, icon, version, instance, bridge, command):
        self.commands = SimpleQueue()
        self.stopping = False
        self.waiting_for_save = 0
        self.hwnd = None
        self.bridge = bridge
        self.runtime_ready = Event()
        self.startup_failed = True
        self.icons = native.WindowIcons(icon)
        self.widget = FootprintWidget(bridge.library, entry.with_name("footprint-atlas-data.js"), icon,
                                      lambda scope: self.commands.put("footprints-" + scope))
        bridge.widget = self.widget
        bridge.train_art = entry.with_name("train-art")
        self.tray = native.Tray(instance.name, icon, self.show, self.request_exit, self.widget.show,
                                lambda: self.commands.put("train"))
        self.window = webview.create_window(f"{native.APP_NAME} V{version}", entry.as_uri(), hidden=True,
                                            width=1210, height=795, min_size=(660, 470),
                                            background_color="#fbfaf7", text_select=True)
        bridge.window = self.window
        self.window.events.closing += self.closing
        self.window.events.before_show += self._watch_runtime
        if command != "show":
            self.commands.put(command)

    def _watch_runtime(self):
        try:
            browser = self.window.native.webview
            browser.CoreWebView2InitializationCompleted += self._runtime_initialized
            if browser.CoreWebView2 is not None:
                self._finish_startup(True)
        except Exception:
            self._finish_startup(False)

    def _runtime_initialized(self, _sender, event):
        self._finish_startup(bool(event.IsSuccess))

    def _finish_startup(self, success):
        if self.stopping or self.runtime_ready.is_set():
            return
        if success:
            try:
                self.window.expose(self.bridge.dispatch, self.flush_result)
            except Exception:
                success = False
        self.startup_failed = not success
        self.runtime_ready.set()

    def _abort_startup(self):
        self.stopping = True
        if self.window.native is None:
            return
        browser = self.window.native.browser
        if browser.webview.CoreWebView2 is None:
            # pywebview 6.1's private-mode teardown requires a browser process. The failed profile is already temporary.
            browser.clear_user_data = lambda: None
        self.window.destroy()

    def show(self, code=0):
        if 0 <= code < len(ROUTES):
            self.commands.put(ROUTES[code])

    def request_exit(self):
        self.commands.put("exit")

    def closing(self):
        if self.stopping:
            return True
        self.commands.put("hide" if self.tray.active else "exit")
        return False

    def _finish_exit(self, result):
        self.waiting_for_save = 0
        if result != "saved":
            self.window.show()
            error("当前编辑尚未保存或保存仍在进行，请检查后再退出。")
            return
        self.stopping = True
        self.window.destroy()

    def flush_result(self, result):
        if self.waiting_for_save:
            self.commands.put("saved" if result == "saved" else "failed")

    def _flush(self):
        if self.waiting_for_save:
            return
        if not self.window.events.loaded.is_set():
            self._finish_exit("saved")
            return
        self.waiting_for_save = time.monotonic() + 12
        try:
            self.window.run_js("Promise.resolve(window.gaoFlushPending?.()).then("
                               "() => window.pywebview.api.flush_result('saved'), "
                               "() => window.pywebview.api.flush_result('failed'))")
        except Exception:
            self._finish_exit("failed")

    def run(self):
        if not self.window.events.shown.wait(20) or not self.runtime_ready.wait(20) or self.startup_failed:
            self._abort_startup()
            return
        self.window.show()
        self.hwnd = int(self.window.native.Handle.ToInt64())
        self.icons.refresh(self.hwnd)
        self.tray.start()
        while not self.stopping:
            self.icons.refresh(self.hwnd)
            if self.waiting_for_save and time.monotonic() > self.waiting_for_save:
                self._finish_exit("failed")
            try:
                command = self.commands.get(timeout=0.4)
            except Empty:
                continue
            if command == "show" or command in PAGE_SCRIPTS:
                self.window.show()
                if native.is_iconic(self.hwnd):
                    native.show_window(self.hwnd, 9)
                native.set_foreground(self.hwnd)
                if command in PAGE_SCRIPTS and self.window.events.loaded.wait(12):
                    self.window.run_js(PAGE_SCRIPTS[command])
            elif command == "hide":
                self.window.hide()
            elif command == "exit":
                self._flush()
            elif self.waiting_for_save and command in ("saved", "failed"):
                self._finish_exit(command)


def main():
    parser = argparse.ArgumentParser(description=native.APP_NAME)
    parser.add_argument("route", nargs="?")
    parser.add_argument("--data-dir", type=Path)
    parser.add_argument("--legacy-dir", type=Path)
    parser.add_argument("--version", action="store_true")
    parser.add_argument("--verify-rhythm-handoff", action="store_true")
    args = parser.parse_args()
    resources = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent.parent
    version = (resources / "VERSION").read_text(encoding="ascii").strip()
    build = (resources / "BUILD").read_text(encoding="ascii").strip()
    if args.version:
        print(f"{version}+{build}")
        return 0
    if args.legacy_dir and not args.data_dir:
        parser.error("--legacy-dir requires --data-dir")
    command = route_command(args.route)
    if command is None:
        parser.error("unrecognized route")
    directory = (args.data_dir or Path(os.environ["APPDATA"]) / "GaoSeries" / "GaoXingCheng").resolve()
    identity = hashlib.sha256(os.path.normcase(str(directory)).encode("utf-8")).hexdigest()[:24]
    instance = native.SingleInstance(identity)
    try:
        if args.verify_rhythm_handoff:
            if args.route:
                parser.error("--verify-rhythm-handoff cannot open an application route")
            if instance.existing:
                return 2
            try:
                return 0 if Library(directory, args.legacy_dir).verify_legacy_handoff() else 1
            except (ValueError, OSError, RecursionError) as failure:
                if sys.stderr:
                    print(str(failure), file=sys.stderr)
                return 1
        if instance.existing:
            return 0 if instance.activate(ROUTES.index(command)) else 1
        native.set_process_identity()
        try:
            webview = require_webview2()
        except WebView2Unavailable as failure:
            error(str(failure))
            return 1

        webview.settings["ALLOW_FILE_URLS"] = True
        webview.settings["OPEN_EXTERNAL_LINKS_IN_BROWSER"] = False
        webview.settings["ALLOW_DOWNLOADS"] = False
        entry = resources / "app" / "index.html"
        icon = (resources if getattr(sys, "frozen", False) else resources / "assets") / "app.ico"
        library = Library(directory, args.legacy_dir)
        with tempfile.TemporaryDirectory(prefix="GaoXingCheng-desktop-", ignore_cleanup_errors=True) as temporary:
            temp = Path(temporary)
            bridge = Bridge(library, webview, version, build, temp / "open", isolated=args.data_dir is not None)
            bridge.temp.mkdir()
            desktop = Desktop(webview, entry, icon, version, instance, bridge, command)
            try:
                webview.start(desktop.run, gui="edgechromium", private_mode=True, storage_path=str(temp / "webview"))
            finally:
                if desktop.tray.thread.ident is not None:
                    desktop.tray.close()
                desktop.widget.close()
                desktop.icons.close()
            if desktop.startup_failed:
                error(WEBVIEW2_ERROR)
                return 1
        return 0
    finally:
        instance.close()


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception:
        error("搞行程无法启动。请检查 Microsoft Edge WebView2 Runtime 和本机文件权限。")
        raise

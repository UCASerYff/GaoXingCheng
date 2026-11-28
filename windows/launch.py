"""Windows desktop application entry and local file bridge."""

from __future__ import annotations

import argparse
import base64
import ctypes as c
import hashlib
import os
from pathlib import Path
from queue import Empty, SimpleQueue
import re
import shutil
import sys
import tempfile
import time
from urllib.parse import urlsplit
import winreg

import legacy
import native
from import_ai import AIImport, ImportFailure
from photo_preview import PhotoPreviewError, preview_photo
from store import Library, LibraryError


LEGACY_ROUTE = "gaojiezou://footprints"
ENTRY_ROUTE = "gaoxingcheng://footprints"
SAFE_PREVIEW = {".pdf", ".docx", ".xlsx", ".pptx", ".txt", ".csv", ".md", ".png", ".jpg",
                ".jpeg", ".webp", ".gif", ".bmp", ".heic", ".tif", ".tiff", ".mp4", ".mov"}
IN_APP_PHOTOS = {".heic", ".heif", ".png"}


def error(message: str):
    c.windll.user32.MessageBoxW(None, message, native.APP_NAME, 0x10)


def legacy_route_available() -> bool:
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Classes\gaojiezou\shell\open\command") as key:
            command = winreg.QueryValueEx(key, "")[0]
        match = re.fullmatch(r'"([^"]+)"\s+"%1"', command, re.I)
        target = Path(match[1]) if match else None
        return bool(target and target.name.lower() == "gaojiezou.exe" and target.is_file())
    except (OSError, TypeError):
        return False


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
                    "legacyRoute": legacy_route_available(), "legacyTransferred": self.library.legacy_transferred(),
                }}
            if method == "write":
                result = {"library": self.library.write(args["library"], args["expectedRevision"])}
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
            elif method == "importLegacy":
                library, summary = self.library.import_legacy()
                result = {"library": library, "importResult": summary}
            elif method == "openLegacy":
                if not legacy_route_available():
                    raise LibraryError("找不到搞节奏的足迹入口。")
                os.startfile(LEGACY_ROUTE)
                result = {}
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
    def __init__(self, webview, entry, icon, version, instance, bridge, footprints):
        self.commands = SimpleQueue()
        self.stopping = False
        self.waiting_for_save = 0
        self.hwnd = None
        self.icons = native.WindowIcons(icon)
        self.tray = native.Tray(instance.name, icon, self.show, self.request_exit)
        self.window = webview.create_window(f"{native.APP_NAME} V{version}", entry.as_uri(), js_api=bridge,
                                            width=1210, height=795, min_size=(660, 470),
                                            background_color="#fbfaf7", text_select=True)
        bridge.window = self.window
        self.window.events.closing += self.closing
        self.window.expose(self.flush_result)
        if footprints:
            self.commands.put("footprints")

    def show(self, footprints=False):
        self.commands.put("footprints" if footprints else "show")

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
        self.window.events.shown.wait()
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
            if command in ("show", "footprints"):
                self.window.show()
                if native.is_iconic(self.hwnd):
                    native.show_window(self.hwnd, 9)
                native.set_foreground(self.hwnd)
                if command == "footprints" and self.window.events.loaded.wait(12):
                    self.window.run_js("window.gaoRoute?.('footprints')")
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
    args = parser.parse_args()
    resources = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent.parent
    version = (resources / "VERSION").read_text(encoding="ascii").strip()
    build = (resources / "BUILD").read_text(encoding="ascii").strip()
    if args.version:
        print(f"{version}+{build}")
        return 0
    if args.legacy_dir and not args.data_dir:
        parser.error("--legacy-dir requires --data-dir")
    footprints = (args.route or "").rstrip("/").lower() == ENTRY_ROUTE
    if args.route and not footprints:
        parser.error("unrecognized route")
    directory = (args.data_dir or Path(os.environ["APPDATA"]) / "GaoSeries" / "GaoXingCheng").resolve()
    identity = hashlib.sha256(os.path.normcase(str(directory)).encode("utf-8")).hexdigest()[:24]
    instance = native.SingleInstance(identity)
    try:
        if instance.existing:
            return 0 if instance.activate(footprints) else 1
        native.set_process_identity()
        import webview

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
            desktop = Desktop(webview, entry, icon, version, instance, bridge, footprints)
            try:
                webview.start(desktop.run, gui="edgechromium", private_mode=True, storage_path=str(temp / "webview"))
            finally:
                if desktop.tray.thread.ident is not None:
                    desktop.tray.close()
                desktop.icons.close()
        return 0
    finally:
        instance.close()


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception:
        error("搞行程无法启动。请检查 Microsoft Edge WebView2 Runtime 和本机文件权限。")
        raise

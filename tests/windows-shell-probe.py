"""Observe the installed app's actual Windows HWND and Explorer tray entry."""

import argparse
import ctypes as c
from ctypes import wintypes as w
import hashlib
import json
import os
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'windows'))
import native


class IconInfo(c.Structure):
    _fields_ = [("icon", w.BOOL), ("x", w.DWORD), ("y", w.DWORD), ("mask", w.HBITMAP), ("color", w.HBITMAP)]


class Bitmap(c.Structure):
    _fields_ = [("kind", w.LONG), ("width", w.LONG), ("height", w.LONG), ("stride", w.LONG),
                ("planes", w.WORD), ("depth", w.WORD), ("bits", w.LPVOID)]


class Notification(c.Structure):
    _fields_ = [("size", w.DWORD), ("window", w.HWND), ("id", w.UINT), ("guid", c.c_ubyte * 16)]


class ProcessEntry(c.Structure):
    _fields_ = [("size", w.DWORD), ("usage", w.DWORD), ("pid", w.DWORD), ("heap", c.c_size_t),
                ("module", w.DWORD), ("threads", w.DWORD), ("parent", w.DWORD), ("priority", w.LONG),
                ("flags", w.DWORD), ("exe", w.WCHAR * 260)]


class BitmapHeader(c.Structure):
    _fields_ = [("size", w.DWORD), ("width", w.LONG), ("height", w.LONG), ("planes", w.WORD),
                ("bits", w.WORD), ("compression", w.DWORD), ("image_size", w.DWORD),
                ("x_density", w.LONG), ("y_density", w.LONG), ("palette", w.DWORD), ("important", w.DWORD)]


ARTWORK = Path(__file__).resolve().parent.parent / "assets" / "app.ico"


def size(handle):
    result = IconInfo()
    icon_info = native.bind(native.user, "GetIconInfo", w.BOOL, w.HICON, c.POINTER(IconInfo))
    if not icon_info(handle, c.byref(result)):
        return None
    gdi = c.WinDLL("gdi32", use_last_error=True)
    delete = native.bind(gdi, "DeleteObject", w.BOOL, w.HANDLE)
    get_object = native.bind(gdi, "GetObjectW", c.c_int, w.HANDLE, c.c_int, w.LPVOID)
    try:
        shape = Bitmap()
        if get_object(result.color or result.mask, c.sizeof(shape), c.byref(shape)):
            return [shape.width, shape.height if result.color else shape.height // 2]
    finally:
        if result.color:
            delete(result.color)
        if result.mask:
            delete(result.mask)


def pixels(handle, width, height):
    gdi = c.WinDLL("gdi32", use_last_error=True)
    create_dc = native.bind(gdi, "CreateCompatibleDC", w.HDC, w.HDC)
    create_dib = native.bind(gdi, "CreateDIBSection", w.HBITMAP, w.HDC, c.POINTER(BitmapHeader), w.UINT,
                              c.POINTER(c.c_void_p), w.HANDLE, w.DWORD)
    select = native.bind(gdi, "SelectObject", w.HANDLE, w.HDC, w.HANDLE)
    delete_dc = native.bind(gdi, "DeleteDC", w.BOOL, w.HDC)
    delete_object = native.bind(gdi, "DeleteObject", w.BOOL, w.HANDLE)
    draw = native.bind(native.user, "DrawIconEx", w.BOOL, w.HDC, c.c_int, c.c_int, w.HICON,
                       c.c_int, c.c_int, w.UINT, w.HBRUSH, w.UINT)
    target = create_dc(None)
    assert target
    image = None
    try:
        header = BitmapHeader(c.sizeof(BitmapHeader), width, -height, 1, 32)
        ptr = c.c_void_p()
        image = create_dib(target, c.byref(header), 0, c.byref(ptr), None, 0)
        assert image and ptr.value
        old = select(target, image)
        try:
            assert draw(target, 0, 0, handle, width, height, 0, None, 3)
            return hashlib.sha256(c.string_at(ptr, width * height * 4)).hexdigest()
        finally:
            select(target, old)
    finally:
        if image:
            delete_object(image)
        delete_dc(target)


def inspect_tray_icon() -> dict:
    captured = []
    orig = native.notify

    def inspect(action, pointer):
        result = orig(action, pointer)
        if action == 0 and result:
            data = c.cast(pointer, c.POINTER(native.NotifyData)).contents
            dimensions = size(data.icon)
            captured.append({"size": dimensions, "sha256": pixels(data.icon, *dimensions)})
        return result

    native.notify = inspect
    def noop():
        pass

    tray = native.Tray(native.APP_ID + ".Acceptance." + str(os.getpid()), ARTWORK, noop, noop, noop, noop)
    try:
        tray.start()
        assert tray.active and captured
        taskbar = native.find_window("Shell_TrayWnd", None)
        dpi = (taskbar and native.get_dpi(taskbar)) or native.get_system_dpi() or 96
        expected = [native.get_metric(49, dpi), native.get_metric(50, dpi)]
        assert captured[0]["size"] == expected
        original = native.WindowIcons(ARTWORK)
        try:
            assert captured[0]["sha256"] == pixels(original.at(*expected), *expected)
        finally:
            original.close()
        return {"notificationIcon": {**captured[0], "matchesArtwork": True}, "taskbarDpi": dpi}
    finally:
        tray.close()
        native.notify = orig


def inspect_shell_source(path: Path) -> dict:
    extract = native.bind(native.shell, "SHDefExtractIconW", c.c_long, w.LPCWSTR, c.c_int, w.UINT,
                          c.POINTER(w.HICON), c.POINTER(w.HICON), w.UINT)
    frames = {}
    original = native.WindowIcons(ARTWORK)
    try:
        for side in (16, 24, 32, 48, 60, 64, 72, 84, 96, 128, 256):
            handle = w.HICON()
            assert extract(str(path), 0, 0, c.byref(handle), None, side) == 0 and handle.value
            try:
                actual = size(handle)
                assert actual == [side, side]
                digest = pixels(handle, side, side)
                assert digest == pixels(original.at(side, side), side, side)
                frames[str(side)] = {"size": actual, "sha256": digest}
            finally:
                native.destroy_icon(handle)
    finally:
        original.close()
    return frames


def synthetic_process_tree(root_pid):
    create = native.bind(native.kernel, "CreateToolhelp32Snapshot", w.HANDLE, w.DWORD, w.DWORD)
    first = native.bind(native.kernel, "Process32FirstW", w.BOOL, w.HANDLE, c.POINTER(ProcessEntry))
    following = native.bind(native.kernel, "Process32NextW", w.BOOL, w.HANDLE, c.POINTER(ProcessEntry))
    close = native.bind(native.kernel, "CloseHandle", w.BOOL, w.HANDLE)
    snapshot = create(2, 0)  # TH32CS_SNAPPROCESS
    if not snapshot or snapshot == c.c_void_p(-1).value:
        raise c.WinError(c.get_last_error())
    parents = {}
    entry = ProcessEntry(size=c.sizeof(ProcessEntry))
    try:
        available = first(snapshot, c.byref(entry))
        while available:
            parents[entry.pid] = entry.parent
            available = following(snapshot, c.byref(entry))
    finally:
        close(snapshot)
    descendants = {root_pid}
    remaining = dict(parents)
    while children := {pid for pid, parent in remaining.items() if parent in descendants}:
        descendants.update(children)
        for pid in children:
            del remaining[pid]
    return descendants


def inspect_startup_error(root_pid):
    descendants = synthetic_process_tree(root_pid)
    owner = native.bind(native.user, "GetWindowThreadProcessId", w.DWORD, w.HWND, c.POINTER(w.DWORD))
    visible = native.bind(native.user, "IsWindowVisible", w.BOOL, w.HWND)
    window_class = native.bind(native.user, "GetClassNameW", c.c_int, w.HWND, w.LPWSTR, c.c_int)
    title_of = native.bind(native.user, "GetWindowTextW", c.c_int, w.HWND, w.LPWSTR, c.c_int)
    callback = c.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    enum_windows = native.bind(native.user, "EnumWindows", w.BOOL, callback, w.LPARAM)
    enum_children = native.bind(native.user, "EnumChildWindows", w.BOOL, w.HWND, callback, w.LPARAM)
    dialogs = []
    messages = []

    @callback
    def find_dialog(hwnd, _):
        pid = w.DWORD()
        owner(hwnd, c.byref(pid))
        if pid.value in descendants and visible(hwnd):
            classname, title = c.create_unicode_buffer(64), c.create_unicode_buffer(128)
            window_class(hwnd, classname, len(classname))
            title_of(hwnd, title, len(title))
            if classname.value == "#32770" and title.value == native.APP_NAME:
                dialogs.append(hwnd)
        return True

    @callback
    def read_message(hwnd, _):
        classname = c.create_unicode_buffer(64)
        window_class(hwnd, classname, len(classname))
        if classname.value == "Static":
            message = c.create_unicode_buffer(1024)
            native.send(hwnd, 0x000D, len(message), c.addressof(message), 0x22, 2000, None)  # WM_GETTEXT
            messages.append(message.value)
        return True

    enum_windows(find_dialog, 0)
    if len(dialogs) != 1:
        return {}
    prompt = dialogs[0]
    enum_children(prompt, read_message, 0)
    text = " ".join(messages)
    if not native.post(prompt, native.WM_CLOSE, 0, 0):
        raise c.WinError(c.get_last_error())
    return {"dialog": True, "webview2Repair": all(part in text for part in ("WebView2", "x64", "修复"))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("command", choices=("probe", "close", "open-from-tray", "exit", "tray-icon", "icon-source", "file",
                                            "widget", "close-widget", "startup-error"))
    parser.add_argument("filename", nargs="?")
    args = parser.parse_args()
    native.set_process_identity()
    if args.command == "tray-icon":
        print(json.dumps(inspect_tray_icon()))
        return
    if args.command == "icon-source":
        print(json.dumps(inspect_shell_source(args.directory.resolve())))
        return
    if args.command == "startup-error":
        print(json.dumps(inspect_startup_error(int(args.filename))))
        return
    identity = hashlib.sha256(os.path.normcase(str(args.directory.resolve())).encode("utf-8")).hexdigest()[:24]
    name = native.APP_ID + "." + identity
    tray = native.find_window(name, name)
    if not tray:
        print("{}")
        return

    with_id = native.bind(native.user, "GetWindowThreadProcessId", w.DWORD, w.HWND, c.POINTER(w.DWORD))
    is_visible = native.bind(native.user, "IsWindowVisible", w.BOOL, w.HWND)
    title_of = native.bind(native.user, "GetWindowTextW", c.c_int, w.HWND, w.LPWSTR, c.c_int)
    each_window = c.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    get_windows = native.bind(native.user, "EnumWindows", w.BOOL, each_window, w.LPARAM)
    class_of = native.bind(native.user, "GetClassNameW", c.c_int, w.HWND, w.LPWSTR, c.c_int)
    target_pid = w.DWORD()
    with_id(tray, c.byref(target_pid))
    found = []
    dialogs = []
    widgets = []

    @each_window
    def inspect(hwnd, _):
        pid = w.DWORD()
        with_id(hwnd, c.byref(pid))
        if pid.value == target_pid.value:
            title = c.create_unicode_buffer(128)
            title_of(hwnd, title, len(title))
            if title.value == native.APP_NAME or title.value.startswith(native.APP_NAME + " V"):
                found.append(hwnd)
            if title.value == native.APP_NAME + " · 点亮地图":
                widgets.append(hwnd)
            classname = c.create_unicode_buffer(64)
            class_of(hwnd, classname, len(classname))
            if classname.value == "#32770" and is_visible(hwnd):
                dialogs.append(hwnd)
        return True

    get_windows(inspect, 0)
    if args.command in ("widget", "close-widget"):
        widget = next((handle for handle in widgets if is_visible(handle)), None)
        if widget and args.command == "close-widget":
            assert native.post(widget, native.WM_CLOSE, 0, 0)
        print(json.dumps({"widget": widget, "visible": bool(widget)}))
        return
    if len(found) != 1:
        print(json.dumps({"tray": tray, "windows": len(found)}))
        return

    hwnd = found[0]
    if args.command == "file":
        if len(dialogs) != 1:
            print("{}")
            return
        popup = dialogs[0]
        get_item = native.bind(native.user, "GetDlgItem", w.HWND, w.HWND, c.c_int)
        each_child = native.bind(native.user, "EnumChildWindows", w.BOOL, w.HWND, each_window, w.LPARAM)
        edits = []

        @each_window
        def edit_field(handle, _):
            name = c.create_unicode_buffer(64)
            class_of(handle, name, len(name))
            if name.value == "Edit" and is_visible(handle):
                edits.append(handle)
            return True

        filename_host = get_item(popup, 1148)
        each_child(filename_host or popup, edit_field, 0)
        if not edits:
            print("{}")
            return
        value = c.create_unicode_buffer(args.filename)
        native.send(edits[-1], 0x0C, 0, c.addressof(value), 0x22, 2000, None)
        accepted = get_item(popup, 1)
        if accepted:
            native.post(accepted, 0x00F5, 0, 0)  # BM_CLICK
        print(json.dumps({"filled": bool(accepted)}))
    elif args.command == "close":
        assert native.post(hwnd, native.WM_CLOSE, 0, 0)
    elif args.command == "open-from-tray":
        assert native.post(tray, native.WM_NOTIFY, 1, 0x0202)
    elif args.command == "exit":
        assert native.post(tray, native.WM_EXIT, 0, 0)
    else:
        dpi = native.get_dpi(hwnd)
        sizes = {}
        original = native.WindowIcons(ARTWORK)
        try:
            for kind, metric_x, metric_y in ((0, 49, 50), (1, 11, 12)):
                icon = c.c_size_t()
                native.send(hwnd, 0x7F, kind, dpi, 0x22, 500, c.byref(icon))  # WM_GETICON
                expected = [native.get_metric(metric_x, dpi), native.get_metric(metric_y, dpi)]
                actual = size(icon.value)
                sha = pixels(icon.value, *actual) if actual else None
                sizes[str(kind)] = {"actual": actual, "expected": expected, "sha256": sha,
                                    "matchesArtwork": sha == pixels(original.at(*expected), *expected)}
        finally:
            original.close()
        area = w.RECT()
        access_tray = native.bind(native.shell, "Shell_NotifyIconGetRect", c.c_long,
                                  c.POINTER(Notification), c.POINTER(w.RECT))
        registered = access_tray(c.byref(Notification(c.sizeof(Notification), tray, 1)), c.byref(area)) >= 0
        print(json.dumps({"window": hwnd, "visible": bool(is_visible(hwnd)), "tray": tray, "registered": registered,
                          "bounds": [area.left, area.top, area.right, area.bottom], "dpi": dpi, "icons": sizes}))


if __name__ == "__main__":
    main()

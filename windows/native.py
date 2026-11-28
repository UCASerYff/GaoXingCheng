"""Windows shell integration adapted from the series' GaoJiaYao shell."""

from __future__ import annotations

import ctypes as c
from ctypes import wintypes as w
from pathlib import Path
import threading


APP_ID = "com.gaoseries.GaoXingCheng"
APP_NAME = "搞行程"
WM_CONTROL = 0x8001
WM_NOTIFY = 0x8002
WM_EXIT = 0x8003
WM_SETICON = 0x0080
WM_CLOSE = 0x0010
LRESULT = c.c_ssize_t
WNDPROC = c.WINFUNCTYPE(LRESULT, w.HWND, w.UINT, w.WPARAM, w.LPARAM)
user = c.WinDLL("user32", use_last_error=True)
kernel = c.WinDLL("kernel32", use_last_error=True)
shell = c.WinDLL("shell32", use_last_error=True)


def bind(dll, name, result, *arguments):
    method = getattr(dll, name)
    method.restype = result
    method.argtypes = arguments
    return method


class WindowClass(c.Structure):
    _fields_ = [("style", w.UINT), ("callback", WNDPROC), ("cls_extra", c.c_int),
                ("window_extra", c.c_int), ("instance", w.HINSTANCE), ("icon", w.HICON),
                ("cursor", w.HANDLE), ("background", w.HBRUSH), ("menu", w.LPCWSTR), ("name", w.LPCWSTR)]


class NotifyData(c.Structure):
    _fields_ = [("size", w.DWORD), ("window", w.HWND), ("id", w.UINT), ("flags", w.UINT),
                ("message", w.UINT), ("icon", w.HICON), ("tip", w.WCHAR * 128), ("state", w.DWORD),
                ("state_mask", w.DWORD), ("info", w.WCHAR * 256), ("version", w.UINT),
                ("info_title", w.WCHAR * 64), ("info_flags", w.DWORD), ("guid", c.c_ubyte * 16),
                ("balloon_icon", w.HICON)]


get_instance = bind(kernel, "GetModuleHandleW", w.HMODULE, w.LPCWSTR)
get_dpi = bind(user, "GetDpiForWindow", w.UINT, w.HWND)
get_system_dpi = bind(user, "GetDpiForSystem", w.UINT)
get_metric = bind(user, "GetSystemMetricsForDpi", c.c_int, c.c_int, w.UINT)
load_icon = bind(user, "LoadImageW", w.HANDLE, w.HINSTANCE, w.LPCWSTR, w.UINT, c.c_int, c.c_int, w.UINT)
destroy_icon = bind(user, "DestroyIcon", w.BOOL, w.HICON)
find_window = bind(user, "FindWindowW", w.HWND, w.LPCWSTR, w.LPCWSTR)
post = bind(user, "PostMessageW", w.BOOL, w.HWND, w.UINT, w.WPARAM, w.LPARAM)
send = bind(user, "SendMessageTimeoutW", LRESULT, w.HWND, w.UINT, w.WPARAM, w.LPARAM,
            w.UINT, w.UINT, c.POINTER(c.c_size_t))
default_proc = bind(user, "DefWindowProcW", LRESULT, w.HWND, w.UINT, w.WPARAM, w.LPARAM)
set_foreground = bind(user, "SetForegroundWindow", w.BOOL, w.HWND)
is_iconic = bind(user, "IsIconic", w.BOOL, w.HWND)
show_window = bind(user, "ShowWindow", w.BOOL, w.HWND, c.c_int)
register_class = bind(user, "RegisterClassW", w.ATOM, c.POINTER(WindowClass))
unregister_class = bind(user, "UnregisterClassW", w.BOOL, w.LPCWSTR, w.HINSTANCE)
register_message = bind(user, "RegisterWindowMessageW", w.UINT, w.LPCWSTR)
create_window = bind(user, "CreateWindowExW", w.HWND, w.DWORD, w.LPCWSTR, w.LPCWSTR, w.DWORD,
                     c.c_int, c.c_int, c.c_int, c.c_int, w.HWND, w.HMENU, w.HINSTANCE, w.LPVOID)
destroy_window = bind(user, "DestroyWindow", w.BOOL, w.HWND)
get_message = bind(user, "GetMessageW", c.c_int, c.POINTER(w.MSG), w.HWND, w.UINT, w.UINT)
translate = bind(user, "TranslateMessage", w.BOOL, c.POINTER(w.MSG))
dispatch = bind(user, "DispatchMessageW", LRESULT, c.POINTER(w.MSG))
quit_message = bind(user, "PostQuitMessage", None, c.c_int)
notify = bind(shell, "Shell_NotifyIconW", w.BOOL, w.DWORD, c.POINTER(NotifyData))
create_menu = bind(user, "CreatePopupMenu", w.HMENU)
append_menu = bind(user, "AppendMenuW", w.BOOL, w.HMENU, w.UINT, c.c_size_t, w.LPCWSTR)
get_cursor = bind(user, "GetCursorPos", w.BOOL, c.POINTER(w.POINT))
track_menu = bind(user, "TrackPopupMenu", w.BOOL, w.HMENU, w.UINT, c.c_int, c.c_int,
                  c.c_int, w.HWND, c.c_void_p)
destroy_menu = bind(user, "DestroyMenu", w.BOOL, w.HMENU)


def set_process_identity() -> None:
    configure_dpi = bind(user, "SetProcessDpiAwarenessContext", w.BOOL, w.HANDLE)
    configure_dpi(c.c_void_p(-4))  # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
    bind(shell, "SetCurrentProcessExplicitAppUserModelID", c.c_long, w.LPCWSTR)(APP_ID)


class SingleInstance:
    def __init__(self, identity: str):
        self.name = APP_ID + "." + identity
        create_mutex = bind(kernel, "CreateMutexW", w.HANDLE, w.LPVOID, w.BOOL, w.LPCWSTR)
        self.handle = create_mutex(None, False, "Local\\" + self.name)
        if not self.handle:
            raise c.WinError(c.get_last_error())
        self.existing = c.get_last_error() == 183

    def activate(self, route=0) -> bool:
        import time

        for _ in range(80):
            hwnd = find_window(self.name, self.name)
            if hwnd:
                pid = w.DWORD()
                bind(user, "GetWindowThreadProcessId", w.DWORD, w.HWND, c.POINTER(w.DWORD))(hwnd, c.byref(pid))
                bind(user, "AllowSetForegroundWindow", w.BOOL, w.DWORD)(pid)
                return bool(post(hwnd, WM_CONTROL, route, 0))
            time.sleep(0.05)
        return False

    def close(self) -> None:
        bind(kernel, "CloseHandle", w.BOOL, w.HANDLE)(self.handle)


class WindowIcons:
    def __init__(self, path: Path):
        self.path = str(path)
        self.handles = {}
        self.dpi = None

    def at(self, width: int, height: int):
        size = (width, height)
        if size not in self.handles:
            icon = load_icon(None, self.path, 1, width, height, 0x10)  # IMAGE_ICON, LR_LOADFROMFILE
            if icon:
                self.handles[size] = icon
        return self.handles.get(size)

    def refresh(self, hwnd) -> None:
        dpi = get_dpi(hwnd)
        if not dpi or dpi == self.dpi:
            return
        self.dpi = dpi
        for kind, x, y in ((0, 49, 50), (1, 11, 12)):
            icon = self.at(get_metric(x, dpi), get_metric(y, dpi))
            if icon:
                send(hwnd, WM_SETICON, kind, icon, 0x22, 500, None)

    def close(self) -> None:
        for icon in self.handles.values():
            destroy_icon(icon)
        self.handles.clear()


class Tray:
    def __init__(self, identity: str, path: Path, show, exit_app, widget, train):
        self.name = identity
        self.icons = WindowIcons(path)
        self.show = show
        self.exit = exit_app
        self.widget = widget
        self.train = train
        self.ready = threading.Event()
        self.window = None
        self.active = False
        self.taskbar_created = register_message("TaskbarCreated")
        self.callback = WNDPROC(self._wndproc)
        self.thread = threading.Thread(target=self._run, name="GaoXingChengTray", daemon=True)

    def start(self) -> None:
        self.thread.start()
        self.ready.wait(3)

    def close(self) -> None:
        if self.window:
            post(self.window, WM_CLOSE, 0, 0)
        self.thread.join(timeout=2)

    def _data(self, hwnd) -> NotifyData:
        data = NotifyData(size=c.sizeof(NotifyData), window=hwnd, id=1)
        return data

    def _attach(self, hwnd) -> None:
        taskbar = find_window("Shell_TrayWnd", None)
        dpi = (taskbar and get_dpi(taskbar)) or get_system_dpi() or 96
        icon = self.icons.at(get_metric(49, dpi), get_metric(50, dpi))
        if not icon:
            return
        data = self._data(hwnd)
        data.flags = 1 | 2 | 4  # NIF_MESSAGE | NIF_ICON | NIF_TIP
        data.message = WM_NOTIFY
        data.icon = icon
        data.tip = APP_NAME
        self.active = bool(notify(1 if self.active else 0, c.byref(data)))
        if not self.active:
            self.active = bool(notify(0, c.byref(data)))

    def _popup(self, hwnd) -> None:
        menu = create_menu()
        if not menu:
            return
        try:
            append_menu(menu, 0, 1, "打开搞行程")
            append_menu(menu, 0, 4, "旅行列车")
            append_menu(menu, 0, 3, "点亮地图小组件")
            append_menu(menu, 0, 2, "退出搞行程")
            cursor = w.POINT()
            get_cursor(c.byref(cursor))
            set_foreground(hwnd)
            action = track_menu(menu, 0x100 | 0x2, cursor.x, cursor.y, 0, hwnd, None)
            post(hwnd, 0, 0, 0)
            if action == 1:
                self.show()
            elif action == 2:
                self.exit()
            elif action == 3:
                self.widget()
            elif action == 4:
                self.train()
        finally:
            destroy_menu(menu)

    def _wndproc(self, hwnd, message, wparam, lparam):
        if message == WM_CLOSE:
            destroy_window(hwnd)
        elif message == 0x0002:  # WM_DESTROY
            if self.active:
                notify(2, c.byref(self._data(hwnd)))
            self.active = False
            quit_message(0)
        elif message == self.taskbar_created:
            self.active = False
            self._attach(hwnd)
        elif message in (0x007E, 0x02E0, 0x001A):  # display, DPI, system settings
            self._attach(hwnd)
        elif message == WM_CONTROL:
            self.show(wparam)
        elif message == WM_EXIT:
            self.exit()
        elif message == WM_NOTIFY:
            if lparam == 0x0202:  # WM_LBUTTONUP
                self.show()
            elif lparam in (0x0205, 0x007B):  # right click and keyboard menu
                self._popup(hwnd)
        else:
            return default_proc(hwnd, message, wparam, lparam)
        return 0

    def _run(self) -> None:
        instance = get_instance(None)
        window_class = WindowClass(callback=self.callback, instance=instance, name=self.name)
        registered = register_class(c.byref(window_class))
        try:
            if registered:
                self.window = create_window(0, self.name, self.name, 0, 0, 0, 0, 0, None, None, instance, None)
            if self.window:
                self._attach(self.window)
            self.ready.set()
            if self.window:
                message = w.MSG()
                while get_message(c.byref(message), None, 0, 0) > 0:
                    translate(c.byref(message))
                    dispatch(c.byref(message))
        finally:
            self.window = None
            if registered:
                unregister_class(self.name, instance)
            self.icons.close()
            self.ready.set()

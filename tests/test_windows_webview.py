"""Verify the Windows WebView2 startup gate with isolated native and UI substitutes."""

from contextlib import redirect_stdout
import ctypes as c
from importlib import import_module
from io import StringIO
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import ModuleType, SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))
import launch


class LoaderTests(unittest.TestCase):
    def probes(self, status, result):
        buffer = c.create_unicode_buffer(result)
        free = MagicMock()

        def available(_folder, pointer):
            if result:
                c.cast(pointer, c.POINTER(c.c_void_p))[0] = c.addressof(buffer)
            return status

        loader = SimpleNamespace(GetAvailableCoreWebView2BrowserVersionString=MagicMock(side_effect=available))
        ole = SimpleNamespace(CoTaskMemFree=free)
        return loader, ole, buffer

    def test_native_loader_returns_and_frees_the_installed_version(self):
        loader, ole, buffer = self.probes(0, "158.0.4370.45")
        path = Path("fixture") / "WebView2Loader.dll"
        with patch.object(launch.c, "WinDLL", side_effect=(loader, ole)) as dll:
            self.assertEqual(launch.installed_webview2_version(path), "158.0.4370.45")
        self.assertEqual(Path(dll.call_args_list[0].args[0]), path)
        self.assertEqual(ole.CoTaskMemFree.call_args.args[0].value, c.addressof(buffer))

    def test_missing_runtime_or_failed_hresult_never_counts_as_version(self):
        for status, version in ((0, ""), (-2147024894, ""), (-2147024894, "158.0.4370.45")):
            with self.subTest(status=status, version=version):
                loader, ole, buffer = self.probes(status, version)
                with patch.object(launch.c, "WinDLL", side_effect=(loader, ole)):
                    with self.assertRaisesRegex(launch.WebView2Unavailable, r"WebView2"):
                        launch.installed_webview2_version(Path("WebView2Loader.dll"))
                if version:
                    self.assertEqual(ole.CoTaskMemFree.call_args.args[0].value, c.addressof(buffer))
                else:
                    ole.CoTaskMemFree.assert_not_called()

    def test_missing_loader_is_reported_as_a_package_problem(self):
        with patch.object(launch.c, "WinDLL", side_effect=OSError):
            with self.assertRaisesRegex(launch.WebView2Unavailable, r"WebView2"):
                launch.installed_webview2_version(Path("WebView2Loader.dll"))


class DesktopStartupTests(unittest.TestCase):
    def setUp(self):
        self.webview = ModuleType("webview")
        self.gui = ModuleType("webview.guilib")
        self.util = ModuleType("webview.util")
        self.util.interop_dll_path = MagicMock(side_effect=lambda name: f"original/{name}")
        self.webview.util = self.util
        self.gui.initialize = MagicMock(return_value=SimpleNamespace(renderer="edgechromium"))
        self.spec = SimpleNamespace(origin=str(Path.cwd() / "webview" / "__init__.py"))
        self.modules = {"webview": self.webview, "webview.guilib": self.gui, "webview.util": self.util}

    def test_runtime_probe_uses_x64_loader_and_refuses_a_different_renderer(self):
        with (patch.dict(sys.modules, self.modules),
              patch.object(launch, "find_spec", return_value=self.spec),
              patch.object(launch, "installed_webview2_version", return_value="158.0.4370.45") as probe):
            self.assertIs(launch.require_webview2(), self.webview)
            self.assertEqual(launch.WEBVIEW2_LOADER,
                             Path("lib", "runtimes", "win-x64", "native", "WebView2Loader.dll"))
            probe.assert_called_once_with(Path(self.spec.origin).parent / launch.WEBVIEW2_LOADER)
            self.gui.initialize.assert_called_once_with("edgechromium")
            self.gui.initialize.return_value = SimpleNamespace(renderer="mshtml")
            with self.assertRaisesRegex(launch.WebView2Unavailable, r"WebView2"):
                launch.require_webview2()

    def test_missing_runtime_does_not_initialize_pywebview(self):
        with (patch.dict(sys.modules, self.modules),
              patch.object(launch, "find_spec", return_value=self.spec),
              patch.object(launch, "installed_webview2_version", side_effect=launch.WebView2Unavailable("WebView2 missing"))):
            with self.assertRaisesRegex(launch.WebView2Unavailable, r"WebView2 missing"):
                launch.require_webview2()
        self.gui.initialize.assert_not_called()

    def test_winforms_fallback_cannot_import_mshtml(self):
        def initialize(gui):
            self.assertEqual(gui, "edgechromium")
            self.assertIn(launch.MSHTML_BACKEND, sys.modules)
            self.assertIsNone(sys.modules[launch.MSHTML_BACKEND])
            import_module(launch.MSHTML_BACKEND)

        self.gui.initialize.side_effect = initialize
        with (patch.dict(sys.modules, self.modules),
              patch.object(launch, "find_spec", return_value=self.spec),
              patch.object(launch, "installed_webview2_version", return_value="158.0.4370.45")):
            with self.assertRaisesRegex(launch.WebView2Unavailable, r"WebView2"):
                launch.require_webview2()
        self.gui.initialize.assert_called_once_with("edgechromium")

    def test_frozen_pywebview_resolves_architecture_lookups_to_the_only_native_loader(self):
        frozen_directory = Path.cwd() / "_MEI-fixture"
        loader = frozen_directory / "webview" / launch.WEBVIEW2_LOADER
        original = self.util.interop_dll_path

        def initialize(_gui):
            resolver = self.util.interop_dll_path
            self.assertEqual(Path(resolver("win-arm64")), loader.parent)
            self.assertEqual(Path(resolver("win-x86")), loader.parent)
            self.assertEqual(resolver("win-x64"), "original/win-x64")
            self.assertEqual(resolver("Microsoft.Web.WebView2.Core.dll"),
                             "original/Microsoft.Web.WebView2.Core.dll")
            return SimpleNamespace(renderer="edgechromium")

        with (patch.dict(sys.modules, self.modules),
              patch.object(sys, "frozen", True, create=True),
              patch.object(sys, "_MEIPASS", str(frozen_directory), create=True),
              patch.object(launch, "installed_webview2_version", return_value="158.0.4370.45") as probe):
            self.gui.initialize.side_effect = initialize
            self.assertIs(launch.require_webview2(), self.webview)
            self.assertIs(self.util.interop_dll_path, original)
            probe.assert_called_once_with(loader)
            self.gui.initialize.side_effect = RuntimeError("Synthetic backend failure")
            with self.assertRaises(launch.WebView2Unavailable):
                launch.require_webview2()
            self.assertIs(self.util.interop_dll_path, original)

    def hidden_desktop(self):
        with (patch.object(launch.native, "WindowIcons"),
              patch.object(launch.native, "Tray"),
              patch.object(launch, "FootprintWidget")):
            webview = MagicMock()
            desktop = launch.Desktop(webview, Path.cwd() / "index.html", Path("app.ico"), "1.03",
                                     SimpleNamespace(name="fixture"), MagicMock(), "show")
            self.assertTrue(webview.create_window.call_args.kwargs["hidden"])
            self.assertNotIn("js_api", webview.create_window.call_args.kwargs)
        return desktop

    def test_core_initialization_failure_keeps_window_bridge_and_tray_unavailable(self):
        desktop = self.hidden_desktop()
        browser = desktop.window.native.browser
        browser.webview.CoreWebView2 = None
        original_cleanup = browser.clear_user_data
        desktop._runtime_initialized(None, SimpleNamespace(IsSuccess=False))
        desktop.run()
        self.assertTrue(desktop.startup_failed)
        desktop.window.expose.assert_not_called()
        desktop.window.show.assert_not_called()
        desktop.tray.start.assert_not_called()
        desktop.window.destroy.assert_called_once_with()
        self.assertIsNot(browser.clear_user_data, original_cleanup)
        browser.clear_user_data()
        original_cleanup.assert_not_called()

    def test_success_exposes_only_the_application_bridge_once(self):
        desktop = self.hidden_desktop()
        desktop.window.expose.assert_not_called()
        desktop._runtime_initialized(None, SimpleNamespace(IsSuccess=True))
        desktop._runtime_initialized(None, SimpleNamespace(IsSuccess=True))
        self.assertFalse(desktop.startup_failed)
        self.assertTrue(desktop.runtime_ready.is_set())
        desktop.window.expose.assert_called_once_with(desktop.bridge.dispatch, desktop.flush_result)

    def test_main_reports_missing_runtime_before_creating_application_state(self):
        instance = MagicMock(existing=False)
        with TemporaryDirectory() as temporary:
            data = Path(temporary) / "isolated-travel"
            with (patch.object(sys, "argv", ["GaoXingCheng", "--data-dir", str(data)]),
                  patch.object(launch.native, "SingleInstance", return_value=instance),
                  patch.object(launch.native, "set_process_identity"),
                  patch.object(launch, "require_webview2", side_effect=launch.WebView2Unavailable(launch.WEBVIEW2_ERROR)),
                  patch.object(launch, "error") as error,
                  patch.object(launch, "Desktop") as desktop,
                  patch.object(launch, "Library") as library):
                self.assertEqual(launch.main(), 1)
            error.assert_called_once_with(launch.WEBVIEW2_ERROR)
            self.assertFalse(data.exists())
        library.assert_not_called()
        desktop.assert_not_called()
        instance.close.assert_called_once_with()

    def test_cli_and_existing_instance_forwarding_do_not_probe_for_browser(self):
        with TemporaryDirectory() as temporary:
            data = Path(temporary) / "isolated-travel"
            instance = MagicMock(existing=False)
            library = MagicMock()
            library.return_value.verify_legacy_handoff.return_value = True
            with (patch.object(launch.native, "SingleInstance", return_value=instance),
                  patch.object(launch, "Library", library),
                  patch.object(launch, "require_webview2") as probe,
                  redirect_stdout(StringIO()) as output):
                with patch.object(sys, "argv", ["GaoXingCheng", "--version"]):
                    self.assertEqual(launch.main(), 0)
                    self.assertRegex(output.getvalue(), r"^\d+\.\d+\+\d+\s*$")
                with patch.object(sys, "argv", ["GaoXingCheng", "--data-dir", str(data), "--verify-rhythm-handoff"]):
                    self.assertEqual(launch.main(), 0)
                instance.existing = True
                instance.activate.return_value = True
                with patch.object(sys, "argv", ["GaoXingCheng", "--data-dir", str(data), "gaoxingcheng://footprints/train"]):
                    self.assertEqual(launch.main(), 0)
            probe.assert_not_called()
            library.return_value.verify_legacy_handoff.assert_called_once_with()
            instance.activate.assert_called_once_with(launch.ROUTES.index("train"))


if __name__ == "__main__":
    unittest.main()

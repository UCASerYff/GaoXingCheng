"""Verify the Windows executable's embedded Edge-only runtime."""

import argparse
import json
from pathlib import Path
from struct import unpack_from

from PyInstaller.archive.readers import CArchiveReader


EDGE_BACKENDS = {"webview.platforms.edgechromium", "webview.platforms.winforms"}
EDGE_LOADER = "webview/lib/runtimes/win-x64/native/WebView2Loader.dll"
EDGE_DLLS = {
    EDGE_LOADER,
    "webview/lib/Microsoft.Web.WebView2.Core.dll",
    "webview/lib/Microsoft.Web.WebView2.WinForms.dll",
}
CLR_LOADER = "clr_loader/ffi/dlls/amd64/ClrLoader.dll"
NATIVE_X64 = {EDGE_LOADER, CLR_LOADER, "_tkinter.pyd", "tcl86t.dll", "tk86t.dll"}
REQUIRED_FILES = NATIVE_X64 | EDGE_DLLS | {
    "_tcl_data/init.tcl", "_tk_data/tk.tcl", "tzdata/zoneinfo/UTC",
    "pythonnet/runtime/Python.Runtime.dll", "app/index.html",
}


def pe_machine(binary: bytes) -> int:
    header, = unpack_from("<I", binary, 0x3C)
    if binary[:2] != b"MZ" or binary[header:header + 4] != b"PE\0\0":
        raise ValueError("Invalid native PE file in the frozen archive.")
    machine, = unpack_from("<H", binary, header + 4)
    return machine


def verify(executable: Path) -> dict:
    archive = CArchiveReader(str(executable))
    names = {name.replace("\\", "/"): name for name in archive.toc}
    if missing := REQUIRED_FILES - names.keys():
        raise ValueError(f"Frozen runtime files are missing: {sorted(missing)}")
    pyz, = [name for name, record in archive.toc.items() if record[-1] == "z"]
    modules = archive.open_embedded_archive(pyz).toc
    backends = {module for module in modules if module.startswith("webview.platforms.")}
    if backends != EDGE_BACKENDS or any(name.startswith("webview/platforms/") for name in names):
        raise ValueError(f"Unexpected frozen WebView backends: {sorted(backends)}")
    if {name for name in names if name.startswith("webview/lib/")} != EDGE_DLLS:
        raise ValueError("The frozen WebView library must contain only Edge Core, WinForms, and the x64 loader.")
    if {name for name in names if name.casefold().split("/")[-1] == "webview2loader.dll"} != {EDGE_LOADER}:
        raise ValueError("The frozen archive must contain exactly one WebView2 loader.")
    if {name for name in names if name.startswith("clr_loader/ffi/dlls/")} != {CLR_LOADER}:
        raise ValueError("The frozen CLR library must contain only the x64 native loader.")
    if {name for name in names if name.casefold().split("/")[-1] == "clrloader.dll"} != {CLR_LOADER}:
        raise ValueError("The frozen archive must contain exactly one CLR loader.")
    if any("webbrowserinterop" in name.casefold() for name in names):
        raise ValueError("IE interop is still present in the frozen archive.")
    if not {"tkinter", "tkinter.ttk"}.issubset(modules):
        raise ValueError("The native footprint widget is missing Tkinter modules.")
    if not any(name.startswith("webview/js/") and name.endswith(".js") for name in names):
        raise ValueError("The WebView JavaScript bridge is missing.")
    for name in sorted(NATIVE_X64):
        if pe_machine(archive.extract(names[name])) != 0x8664:
            raise ValueError(f"Frozen native file is not x64: {name}")

    return {"webviewBackends": sorted(backends), "webviewLibraries": sorted(EDGE_DLLS),
            "nativeX64": sorted(NATIVE_X64), "tkinterAndTimezone": True,
            "archiveEntries": len(names), "pythonModules": len(modules)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    print(json.dumps(verify(parser.parse_args().executable), indent=2))

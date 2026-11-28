"""Verify the Windows installer and its packed EXE without running installation."""

from __future__ import annotations

import argparse
import ctypes as ct
from ctypes import wintypes as wt
import hashlib
import json
import os
from pathlib import Path
import runpy
import struct
import subprocess
from tempfile import TemporaryDirectory
from uuid import UUID
from xml.etree import ElementTree


ROOT = Path(__file__).resolve().parent.parent
SERIES_ACCEPTANCE = ROOT.parent / "GaoSeriesAcceptance" / "windows-icon-acceptance"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def ico_frames(data: bytes) -> dict[int, bytes]:
    reserved, file_type, count = struct.unpack_from("<HHH", data)
    require(reserved == 0 and file_type == 1, "Invalid ICO header")
    frames = {}
    for index in range(count):
        width, height, _, _, planes, bits, length, offset = struct.unpack_from("<4BHHII", data, 6 + index * 16)
        size = width or 256
        require(width == height and planes == 1 and bits == 32 and size not in frames,
                "Invalid or repeated icon frame")
        payload = data[offset:offset + length]
        require(len(payload) == length, f"Incomplete {size} px icon frame")
        frames[size] = payload
    return frames


def checksums(msi: Path, exe: Path) -> tuple[str, str]:
    expected_msi, expected_name = Path(str(msi) + ".sha256").read_text("ascii").strip().split(maxsplit=1)
    actual_msi = digest(msi.read_bytes())
    require(expected_name == msi.name and actual_msi == expected_msi, "MSI checksum mismatch")
    return actual_msi, digest(exe.read_bytes())


def read_icon_table(db) -> bytes:
    with db.view("SELECT `Data` FROM `Icon` WHERE `Name` = ?", "GaoXingCheng.ico") as view:
        for row in db.records(view):
            result = bytearray()
            buffer = ct.create_string_buffer(65536)
            while True:
                length = ct.c_ulong(len(buffer))
                code = db.read_stream(row, 1, buffer, ct.byref(length))
                require(code == 0, f"MSI icon stream returned {code}")
                if length.value == 0:
                    return bytes(result)
                result.extend(buffer.raw[:length.value])
    raise ValueError("MSI icon is missing")


def rows(db, query: str, columns: int) -> list[tuple[str, ...]]:
    with db.view(query) as view:
        return [tuple(db.string(row, column) for column in range(1, columns + 1)) for row in db.records(view)]


def verify_tables(db, icon_data: bytes) -> dict:
    require(read_icon_table(db) == icon_data, "MSI icon differs from the source ICO")
    shortcuts = rows(db, "SELECT `Shortcut`, `Directory_`, `Target`, `WkDir`, `Icon_` FROM `Shortcut`", 5)
    require(set(shortcuts) == {
        ("DesktopEntry", "DesktopFolder", "[INSTALLFOLDER]GaoXingCheng.exe", "INSTALLFOLDER", "GaoXingCheng.ico"),
        ("StartEntry", "ProgramMenuFolder", "[INSTALLFOLDER]GaoXingCheng.exe", "INSTALLFOLDER", "GaoXingCheng.ico"),
    }, "Unexpected desktop or Start menu shortcut record")
    identities = rows(db, "SELECT `Shortcut_`, `PropertyKey`, `PropVariantValue` FROM `MsiShortcutProperty`", 3)
    require(set(identities) == {
        ("DesktopEntry", "System.AppUserModel.ID", "com.gaoseries.GaoXingCheng"),
        ("StartEntry", "System.AppUserModel.ID", "com.gaoseries.GaoXingCheng"),
    }, "Incorrect shortcut application identity")
    registry = rows(db, "SELECT `Key`, `Name`, `Value` FROM `Registry`", 3)
    url_key = r"Software\Classes\gaoxingcheng"
    command = '"[INSTALLFOLDER]GaoXingCheng.exe" "%1"'
    require((url_key, "URL Protocol", "") in registry and (url_key + r"\shell\open\command", "", command) in registry,
            "URI protocol registration or command is missing")
    require((r"Software\GaoSeries\GaoXingCheng", "InstallPath", "[INSTALLFOLDER]") in registry,
            "Install directory is not recorded for upgrades")
    install_path = rows(db, "SELECT `Directory_Parent`, `DefaultDir` FROM `Directory` WHERE `Directory`='INSTALLFOLDER'", 2)
    require(len(install_path) == 1 and install_path[0][0] == "LocalAppDataFolder"
            and install_path[0][1].split("|")[-1] == "GaoXingCheng", "Incorrect default install directory")
    product = dict(rows(db, "SELECT `Property`, `Value` FROM `Property`", 2))
    version = (ROOT / "VERSION").read_text("ascii").strip()
    revision = (ROOT / "BUILD").read_text("ascii").strip()
    expected_version = ".".join(str(int(part)) for part in (*version.split("."), revision))
    require(product.get("ProductVersion") == expected_version, "MSI version differs from the release source")
    require(product.get("ProductName") == "搞行程" and not product.get("ALLUSERS"), "Unexpected MSI identity or install scope")
    return {
        "default_install": r"%LOCALAPPDATA%\GaoXingCheng",
        "product_code": product["ProductCode"],
        "product_version": product["ProductVersion"],
        "upgrade_code": product["UpgradeCode"],
        "shortcut_app_id": "com.gaoseries.GaoXingCheng",
        "shortcut_directories": ["Desktop", "Programs"],
        "protocol_command": command,
        "icon_stream_sha256": digest(icon_data),
    }


def verify_cabinet(db, scratch: Path, exe_sha: str) -> None:
    file_id, size, _, _, stream = db.cabinet_file("GaoXingCheng.exe")
    cabinet = scratch / "payload.cab"
    db.copy_cabinet(stream, cabinet)
    output = scratch / "expanded"
    output.mkdir()
    expand = Path(os.environ["SystemRoot"]) / "System32" / "expand.exe"
    # With a one-file cabinet, -R preserves the internal MSI file identifier.
    subprocess.run([str(expand), "-R", str(cabinet), f"-F:{file_id}", str(output)],
                   check=True, capture_output=True, creationflags=subprocess.CREATE_NO_WINDOW, timeout=120)
    extracted = output / file_id
    require(list(output.iterdir()) == [extracted] and extracted.stat().st_size == size,
            "MSI cabinet did not expand to its declared EXE")
    require(digest(extracted.read_bytes()) == exe_sha, "MSI packaged EXE differs from the candidate")


def verify_exe(inspector: dict, exe: Path, icon_path: Path, frames: dict[int, bytes]) -> dict:
    win = inspector["Win32"]()
    module = win.load_module(str(exe), None, 0x02 | 0x20)
    if not module:
        raise ct.WinError(ct.get_last_error())
    try:
        groups = win.groups(module)
        require(len(groups) == 1, "Unexpected number of PE icon groups")
        group = groups[0]
        packed = {width or 256: data for (width, *_), data in win.group_members(module, group)}
        require(packed == frames, "PE icon resources differ from the original ICO entries")
        for size in frames:
            reference = win.via_ico(icon_path, size).tobytes()
            require(win.via_resource(module, group, size).tobytes() == reference,
                    f"Unexpected User32 pixels at {size} px")
            require(win.via_shell(exe, size).tobytes() == reference, f"Unexpected Shell pixels at {size} px")

        manifest = ElementTree.fromstring(win.resource(module, 1, 24).rstrip(b"\0"))
        identity = manifest.find("{urn:schemas-microsoft-com:asm.v1}assemblyIdentity")
        require(identity is not None and identity.attrib.get("name") == "com.gaoseries.GaoXingCheng",
                "PE embedded manifest has the wrong application identity")
        awareness = manifest.find(".//{http://schemas.microsoft.com/SMI/2016/WindowsSettings}dpiAwareness")
        require(awareness is not None and awareness.text == "PerMonitorV2", "PerMonitorV2 manifest is missing")
    finally:
        win.free_module(module)
    return {"icon_frames_px": sorted(frames), "native_pixel_match": True, "dpi_awareness": "PerMonitorV2"}


def com_method(instance, index, *arguments):
    vtable = ct.cast(instance, ct.POINTER(ct.POINTER(ct.c_void_p)))[0]
    return ct.WINFUNCTYPE(ct.c_long, ct.c_void_p, *arguments)(vtable[index])


def com_guid(text):
    return (ct.c_ubyte * 16).from_buffer_copy(UUID(text).bytes_le)


def verify_shortcut_icon(inspector: dict, path: Path, icon_path: Path) -> dict:
    shell = ct.WinDLL("shell32")
    ole = ct.WinDLL("ole32")
    bind = inspector["dll_function"]
    win = inspector["Win32"]()
    pointer = ct.POINTER(ct.c_void_p)
    initialize = bind(ole, "CoInitializeEx", ct.c_long, ct.c_void_p, wt.DWORD)
    uninitialize = bind(ole, "CoUninitialize", None)
    parse = bind(shell, "SHParseDisplayName", ct.c_long, wt.LPCWSTR, ct.c_void_p, pointer, wt.DWORD, ct.c_void_p)
    parent = bind(shell, "SHBindToParent", ct.c_long, ct.c_void_p, ct.c_void_p, pointer, pointer)
    free = bind(ole, "CoTaskMemFree", None, ct.c_void_p)
    require(initialize(None, 2) in (0, 1), "Unable to initialize COM for shortcut inspection")
    absolute = ct.c_void_p()
    folder = ct.c_void_p()
    leaf = ct.c_void_p()
    extractor = ct.c_void_p()
    sizes = (16, 24, 32, 48, 60, 72, 84, 96)
    try:
        require(parse(str(path), None, ct.byref(absolute), 0, None) == 0, "Unable to resolve shortcut with Shell")
        folder_id = com_guid("000214e6-0000-0000-c000-000000000046")
        require(parent(absolute, folder_id, ct.byref(folder), ct.byref(leaf)) == 0, "Unable to bind shortcut folder")
        # IShellFolder::GetUIObjectOf obtains the same extractor Explorer uses for this link.
        get_object = com_method(folder, 10, wt.HWND, wt.UINT, pointer, ct.c_void_p, ct.c_void_p, pointer)
        extractor_id = com_guid("000214fa-0000-0000-c000-000000000046")
        require(get_object(folder, None, 1, ct.byref(leaf), extractor_id, None, ct.byref(extractor)) == 0,
                "Shortcut does not provide IExtractIconW")
        get_location = com_method(extractor, 3, wt.UINT, wt.LPWSTR, wt.UINT,
                                  ct.POINTER(ct.c_int), ct.POINTER(wt.UINT))
        source = ct.create_unicode_buffer(32768)
        index = ct.c_int()
        flags = wt.UINT()
        require(get_location(extractor, 0, source, len(source), ct.byref(index), ct.byref(flags)) == 0,
                "Shell link did not resolve an icon location")
        extract = com_method(extractor, 4, wt.LPCWSTR, wt.UINT, ct.POINTER(wt.HICON), ct.POINTER(wt.HICON), wt.UINT)
        for size in sizes:
            icon = wt.HICON()
            result = extract(extractor, source, index.value, ct.byref(icon), None, size)
            if result != 0 and icon:
                win.destroy_icon(icon)
            require(result == 0, f"Shell link did not extract a {size} px icon")
            require(win.get_icon(icon, size).tobytes() == win.via_ico(icon_path, size).tobytes(),
                    f"Shortcut Shell pixels differ at {size} px")
    finally:
        for item in (extractor, folder):
            if item:
                com_method(item, 2)(item)
        if absolute:
            free(absolute)
        uninitialize()
    return {"name": path.name, "folder": path.parent.name, "frames_px": list(sizes)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("msi", type=Path)
    parser.add_argument("exe", type=Path)
    parser.add_argument("--series-acceptance", type=Path, default=SERIES_ACCEPTANCE)
    parser.add_argument("--shortcut", type=Path, action="append", default=[],
                        help="Verify native icon extraction from an actual shell link")
    options = parser.parse_args()
    inspector = runpy.run_path(str(options.series_acceptance / "inspect_icons.py"))
    installer = runpy.run_path(str(options.series_acceptance / "extract_msi.py"))
    msi = options.msi.resolve(strict=True)
    exe = options.exe.resolve(strict=True)
    icon = ROOT / "assets" / "app.ico"
    icon_data = icon.read_bytes()
    msi_sha, exe_sha = checksums(msi, exe)
    with TemporaryDirectory(prefix="GaoXingCheng-MSI-", dir=exe.parent) as temporary:
        with installer["Database"](msi) as db:
            metadata = verify_tables(db, icon_data)
            verify_cabinet(db, Path(temporary), exe_sha)
    metadata.update(verify_exe(inspector, exe, icon, ico_frames(icon_data)))
    if options.shortcut:
        metadata["shortcut_native_pixels"] = [
            verify_shortcut_icon(inspector, link.resolve(strict=True), icon) for link in options.shortcut
        ]
    metadata.update({"msi_name": msi.name, "msi_sha256": msi_sha, "exe_sha256": exe_sha, "payload_matches": True})
    print(json.dumps(metadata, indent=2, ensure_ascii=True))


if __name__ == "__main__":
    main()

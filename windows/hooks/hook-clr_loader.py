"""Freeze the x64 native .NET Framework bridge."""

from pathlib import Path

from PyInstaller.utils.hooks import get_package_paths


_, package = get_package_paths("clr_loader")
engine = "ffi/dlls/amd64"
binaries = [(str(Path(package) / engine / "ClrLoader.dll"), "clr_loader/" + engine)]

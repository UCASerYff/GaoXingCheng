"""Verify a real Windows Installer major upgrade using disposable identities and synthetic data."""

from __future__ import annotations

import argparse
import ctypes
from ctypes import wintypes
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
import uuid
import warnings
import winreg

with warnings.catch_warnings():
    warnings.simplefilter("ignore", DeprecationWarning)
    import msilib

APP = "GaoXingCheng.exe"
FAMILY = "{405F572C-E848-47BB-B774-1F9C1A127B15}"
STATE_KEY = r"Software\GaoSeries\GaoXingCheng"
PROTOCOL = r"Software\Classes\gaoxingcheng"
ROOT = Path(__file__).resolve().parents[1]
COMPONENTS = {
    "ApplicationFiles": "INSTALLFOLDER", "FootprintsProtocol": "INSTALLFOLDER",
    "StartShortcut": "ProgramMenuFolder", "DesktopShortcut": "DesktopFolder",
}
TABLES = frozenset((
    "_Validation", "AdminExecuteSequence", "AdminUISequence", "AdvtExecuteSequence", "AppSearch", "Property", "Binary",
    "CheckBox", "Component", "Directory", "Control", "Dialog", "ControlCondition", "ControlEvent", "CustomAction",
    "EventMapping", "Feature", "FeatureComponents", "File", "Icon", "InstallExecuteSequence", "InstallUISequence",
    "LaunchCondition", "ListBox", "Media", "MsiShortcutProperty", "Shortcut", "Registry", "RegLocator", "RemoveFile",
    "Signature", "TextStyle", "UIText", "Upgrade",
))
UPGRADE_FIELDS = "UpgradeCode VersionMin VersionMax Language Attributes Remove ActionProperty"


@dataclass(frozen=True)
class Package:
    path: Path
    sha256: str
    product: str
    version: tuple[int, int, int]

    @property
    def label(self) -> str:
        major, minor, build = self.version
        return f"{major}.{minor:02d}+{build}"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def guid(value: uuid.UUID) -> str:
    return "{" + str(value).upper() + "}"


def checksum(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def rows(database, table: str, fields: str, integers=()) -> list[tuple]:
    columns = ", ".join("[" + field + "]" for field in fields.split())
    # Windows Installer uses backtick quoting for reserved column names.
    columns = columns.replace("[", chr(96)).replace("]", chr(96))
    view = database.OpenView("SELECT " + columns + " FROM " + chr(96) + table + chr(96))
    try:
        view.Execute(None)
        output = []
        while record := view.Fetch():
            output.append(tuple(record.GetInteger(index) if index in integers else record.GetString(index)
                                for index in range(1, len(fields.split()) + 1)))
        return output
    finally:
        view.Close()


def execute(database, query: str, *values) -> None:
    view = database.OpenView(query.replace("@", chr(96)))
    try:
        params = msilib.CreateRecord(len(values)) if values else None
        for column, value in enumerate(values, 1):
            if isinstance(value, int):
                params.SetInteger(column, value)
            elif value is not None:
                params.SetString(column, value)
        view.Execute(params)
    finally:
        view.Close()


def properties(database) -> dict:
    return dict(rows(database, "Property", "Property Value"))


def inspect_package(source: Path) -> Package:
    path = source.resolve(strict=True)
    actual = checksum(path)
    sidecar = path.with_name(path.name + ".sha256").read_text(encoding="ascii").strip().split(maxsplit=1)
    require(sidecar == [actual, path.name], "MSI does not match its official checksum.")
    database = msilib.OpenDatabase(str(path), msilib.MSIDBOPEN_READONLY)
    props = properties(database)
    template = database.GetSummaryInformation(0).GetProperty(msilib.PID_TEMPLATE)
    if isinstance(template, bytes):
        template = template.decode("ascii")
    require(template.split(";")[0] == "x64" and not props.get("ALLUSERS"), "Expected a current-user x64 package.")
    require(props.get("UpgradeCode") == FAMILY and props.get("ARPPRODUCTICON") == "GaoXingCheng.ico",
            "Unexpected application identity.")
    reported = props.get("ProductVersion", "")
    require(re.fullmatch(r"\d+\.\d+\.\d+", reported) is not None, "Invalid MSI ProductVersion.")
    product = props["ProductCode"]
    require(product == guid(uuid.UUID(product)), "Invalid MSI ProductCode.")
    return Package(path, actual, product, tuple(map(int, reported.split("."))))


def clone_package(package: Package, output: Path, namespace: uuid.UUID) -> tuple[str, str, str]:
    family = guid(uuid.uuid5(namespace, "upgrade"))
    product = guid(uuid.uuid5(namespace, package.product))
    package_id = guid(uuid.uuid4())
    disposable_key = STATE_KEY + ".MSIProbe." + namespace.hex
    with package.path.open("rb") as source, output.open("xb") as target:
        shutil.copyfileobj(source, target)

    require(checksum(output) == package.sha256, "Release package changed while being copied.")
    database = msilib.OpenDatabase(str(output), msilib.MSIDBOPEN_TRANSACT)
    require({name for (name,) in rows(database, "_Tables", "Name")} <= TABLES, "Unexpected MSI system table.")
    require(rows(database, "CustomAction", "Action Type Source Target", (2,)) ==
            [("SetINSTALLFOLDER", 51, "INSTALLFOLDER", "[GAO_PREVIOUS_LOCATION]")], "Unexpected MSI custom action.")
    require({(name, parent) for name, parent in rows(database, "Directory", "Directory Directory_Parent")} ==
            {("INSTALLFOLDER", "LocalAppDataFolder"), ("LocalAppDataFolder", "TARGETDIR"), ("TARGETDIR", ""),
             ("DesktopFolder", "TARGETDIR"), ("ProgramMenuFolder", "TARGETDIR")}, "Unexpected directory topology.")
    require(rows(database, "RemoveFile", "Component_ FileName DirProperty InstallMode", (4,)) ==
            [("ApplicationFiles", "", "INSTALLFOLDER", 2)], "Unexpected MSI removal action.")
    payload = rows(database, "File", "File Component_ FileName Version")
    require(len(payload) == 1 and payload[0][:2] == ("ApplicationExe", "ApplicationFiles") and
            payload[0][2].split("|")[-1] == APP and payload[0][3] == ".".join(map(str, (*package.version, 0))),
            "Unexpected MSI payload.")
    require(set(rows(database, "RegLocator", "Signature_ Root Key Name Type", (2, 5))) ==
            {("PreviousLocation", 1, STATE_KEY, "InstallPath", 18),
             ("WindowsMajor", 2, r"SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentMajorVersionNumber", 18)},
            "Unexpected MSI registry lookup.")
    registry = rows(database, "Registry", "Root Key Component_", (1,))
    protocol_keys = {PROTOCOL, PROTOCOL + r"\DefaultIcon", PROTOCOL + r"\shell\open\command"}
    require(all(root == 1 and (
        key == STATE_KEY and component in {"ApplicationFiles", "DesktopShortcut", "StartShortcut"}
        or key in protocol_keys and component == "FootprintsProtocol")
        for root, key, component in registry), "MSI can write an unexpected registry key.")
    require(set(rows(database, "Shortcut", "Shortcut Component_ Directory_ Target")) ==
            {("StartEntry", "StartShortcut", "ProgramMenuFolder", "[INSTALLFOLDER]" + APP),
             ("DesktopEntry", "DesktopShortcut", "DesktopFolder", "[INSTALLFOLDER]" + APP)}, "Unexpected shell shortcuts.")
    components = rows(database, "Component", "Component ComponentId Directory_ Condition")
    require(dict((name, directory) for name, _, directory, _ in components) == COMPONENTS and
            all(not condition for _, _, _, condition in components), "Unexpected MSI component topology.")
    for name, original, _, _ in components:
        canonical = guid(uuid.UUID(original))
        require(original == canonical, "Unexpected MSI component identity.")
        replacement = guid(uuid.uuid5(namespace, name + canonical))
        execute(database, "UPDATE @Component@ SET @ComponentId@=?, @Condition@=? WHERE @Component@=?",
                replacement, None if name == "ApplicationFiles" else "0", name)
    execute(database, "UPDATE @Directory@ SET @DefaultDir@=? WHERE @Directory@='INSTALLFOLDER'",
            "GaoXingCheng.MSIProbe." + namespace.hex)
    execute(database, "UPDATE @RegLocator@ SET @Key@=? WHERE @Signature_@='PreviousLocation'", disposable_key)
    execute(database, "UPDATE @Registry@ SET @Key@=? WHERE @Key@=?", disposable_key, STATE_KEY)
    for name, value in {"ProductCode": product, "UpgradeCode": family, "ProductName": "GaoXingCheng MSI probe"}.items():
        execute(database, "UPDATE @Property@ SET @Value@=? WHERE @Property@=?", value, name)

    upgrades = rows(database, "Upgrade", UPGRADE_FIELDS, (5,))
    require(len(upgrades) == 2 and {row[0] for row in upgrades} == {FAMILY} and
            {row[-1] for row in upgrades} == {"WIX_UPGRADE_DETECTED", "WIX_DOWNGRADE_DETECTED"}, "Unexpected upgrade family.")
    columns = ", ".join("@" + name + "@" for name in UPGRADE_FIELDS.split())
    execute(database, "DELETE FROM @Upgrade@")
    for row in upgrades:
        execute(database, "INSERT INTO @Upgrade@ (" + columns + ") VALUES (?, ?, ?, ?, ?, ?, ?)",
                family, *(None if value == "" else value for value in row[1:]))
    summary = database.GetSummaryInformation(1)
    summary.SetProperty(msilib.PID_REVNUMBER, package_id)
    summary.Persist()
    database.Commit()
    del summary, database

    final = msilib.OpenDatabase(str(output), msilib.MSIDBOPEN_READONLY)
    expected_conditions = {name: "" if name == "ApplicationFiles" else "0" for name in COMPONENTS}
    require(properties(final)["ProductCode"] == product and properties(final)["UpgradeCode"] == family and
            dict(rows(final, "Component", "Component Condition")) == expected_conditions and
            {code for code, in rows(final, "Upgrade", "UpgradeCode")} == {family} and
            ("PreviousLocation", disposable_key) in rows(final, "RegLocator", "Signature_ Key"),
            "Could not validate cloned MSI isolation.")
    related = final.GetSummaryInformation(0).GetProperty(msilib.PID_REVNUMBER)
    require(related in (package_id, package_id.encode("ascii")), "Private MSI PackageCode was not persisted.")
    require(all(actual != original for (actual, original) in zip(
        (product, family, disposable_key), (package.product, FAMILY, STATE_KEY))), "MSI still uses a production identity.")
    return product, family, disposable_key


def product_state(product: str) -> int:
    return ctypes.windll.msi.MsiQueryProductStateW(ctypes.c_wchar_p(product))


def related_products(family: str) -> tuple[str, ...]:
    products = []
    while True:
        result = ctypes.create_unicode_buffer(39)
        status = ctypes.windll.msi.MsiEnumRelatedProductsW(ctypes.c_wchar_p(family), 0, len(products), result)
        if status == 259:
            return tuple(sorted(products))
        if status != 0:
            raise OSError(status, "MsiEnumRelatedProductsW failed")
        products.append(result.value)


def registry(key: str) -> dict | None:
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key) as handle:
            count = winreg.QueryInfoKey(handle)[1]
            return {name: (value, kind) for name, value, kind in map(lambda i: winreg.EnumValue(handle, i), range(count))}
    except FileNotFoundError:
        return None


def shell_folder(identifier: int) -> Path:
    output = ctypes.create_unicode_buffer(260)
    code = ctypes.windll.shell32.SHGetFolderPathW(None, identifier, None, 0, output)
    require(code == 0, "Could not read standard user shell directories.")
    return Path(output.value)


def production_snapshot() -> tuple:
    state = registry(STATE_KEY) or {}
    directories = {Path(r"D:\GaoSeries\GaoXingCheng"), Path(os.environ["LOCALAPPDATA"]) / "GaoXingCheng"}
    recorded = state.get("InstallPath", ("", 0))[0]
    if isinstance(recorded, str) and recorded and Path(recorded).is_absolute():
        directories.add(Path(recorded))
    paths = [directory / APP for directory in sorted(directories)]
    paths.extend(shell_folder(identifier) / "搞行程.lnk" for identifier in (2, 16))
    files = tuple((str(path), checksum(path) if path.is_file() else None) for path in paths)
    keys = [STATE_KEY, PROTOCOL, PROTOCOL + r"\DefaultIcon", PROTOCOL + r"\shell\open\command"]
    return files, tuple(registry(key) for key in keys), related_products(FAMILY)


def run_msi(root: Path, action: str, target: str, stage: str, install: Path | None = None) -> None:
    logfile = root / (stage + ".log")
    msi = str(Path(os.environ["SystemRoot"]) / "System32" / "msiexec.exe")
    command = subprocess.list2cmdline([msi, action, target, "/qn", "/norestart", "/l*v", str(logfile)])
    if install is not None:
        command += ' INSTALLFOLDER="' + str(install) + '"'
    for attempt in range(5):
        result = subprocess.run(command, timeout=90, creationflags=subprocess.CREATE_NO_WINDOW, check=False)
        if result.returncode != 1618 or attempt == 4:
            break
        time.sleep(2)
    if result.returncode != 0:
        if logfile.is_file():
            raw = logfile.read_bytes()
            encoding = "utf-16" if raw.startswith(b"\xff\xfe") else "mbcs"
            lines = [line for line in raw.decode(encoding, errors="replace").splitlines()
                     if "Return value 3" in line or "Error " in line]
            for line in lines[-8:]:
                print(line.replace(str(root), "<disposable>"), file=sys.stderr)
        raise RuntimeError(f"{stage} failed with Windows Installer exit {result.returncode}")


def file_version(path: Path) -> tuple[int, int, int, int]:
    with path.open("rb") as stream:
        require(stream.read(2) == b"MZ", "Payload is not a Windows executable.")
        stream.seek(60)
        offset, = struct.unpack("<I", stream.read(4))
        stream.seek(offset)
        require(stream.read(6) == b"PE\0\0\x64\x86", "Payload is not Windows x64.")
    library = ctypes.windll.version
    filename = ctypes.c_wchar_p(str(path))
    length = library.GetFileVersionInfoSizeW(filename, None)
    require(length > 0, "Payload version information is absent.")
    buffer = ctypes.create_string_buffer(length)
    require(library.GetFileVersionInfoW(filename, 0, length, buffer) != 0, "Payload version query failed.")
    address = ctypes.c_void_p()
    width = wintypes.UINT()
    require(library.VerQueryValueW(buffer, ctypes.c_wchar_p("\\"), ctypes.byref(address), ctypes.byref(width)) != 0 and
            width.value >= 16, "Payload fixed-file version is unavailable.")
    signature, _, high, low = ctypes.cast(address, ctypes.POINTER(wintypes.DWORD * 4)).contents
    require(signature == 0xFEEF04BD, "Payload fixed-file signature is invalid.")
    return high >> 16, high & 0xFFFF, low >> 16, low & 0xFFFF


def seed_library(profile: Path) -> tuple[Path, Path]:
    ticket = b"Disposable prior-build itinerary attachment.\n"
    sha256 = hashlib.sha256(ticket).hexdigest()
    attachment = profile / "attachments" / sha256
    attachment.parent.mkdir(parents=True)
    attachment.write_bytes(ticket)
    library = {
        "schemaVersion": 1, "revision": 7, "imports": {}, "footprints": [],
        "trips": [{
            "id": "isolated-existing-trip", "title": "旧版隔离行程", "kind": "business",
            "startDate": "2026-11-28", "endDate": "2026-11-29", "homeZone": "Asia/Shanghai", "notes": "隔离资料",
            "checklist": [{"id": "prior-check", "text": "核对车票", "done": True}],
            "items": [{
                "id": "prior-ticket", "title": "列车车票", "kind": "transit", "date": "2026-11-28",
                "startTime": "20:30", "endDate": "2026-11-29", "endTime": "01:15", "zone": "Asia/Shanghai",
                "endZone": "Asia/Tokyo", "transport": "测试车次", "venue": "", "address": "", "confirmation": "ISOLATED",
                "notes": "", "attachments": [{"name": "测试票据.txt", "sha256": sha256, "size": len(ticket)}],
            }],
        }],
    }
    model = profile / "library.json"
    model.write_text(json.dumps(library, ensure_ascii=False), encoding="utf-8")
    return model, attachment


def test_upgrade(previous: Package, candidate: Package, prepare_only: bool = False) -> dict:
    require(previous.version < candidate.version and previous.product != candidate.product,
            "Provide an older and a newer product version.")
    namespace = uuid.uuid4()
    with TemporaryDirectory(prefix="GaoXingCheng-msi-probe-") as directory:
        root = Path(directory).resolve()
        before_msi = root / "previous.msi"
        after_msi = root / "candidate.msi"
        install = root / "installed"
        profile = root / "profile"
        old_id, family, private_key = clone_package(previous, before_msi, namespace)
        new_id, new_family, new_key = clone_package(candidate, after_msi, namespace)
        require(family == new_family and private_key == new_key and old_id != new_id and family != FAMILY,
                "Isolated identities did not form a unique upgrade pair.")
        if prepare_only:
            return {"prepared": True, "previous": previous.label, "candidate": candidate.label}
        require(product_state(old_id) == -1 and product_state(new_id) == -1 and
                not related_products(family) and registry(private_key) is None, "Private MSI identities already registered.")
        production_before = production_snapshot()

        model, attachment = seed_library(profile)
        original = model.read_bytes(), attachment.read_bytes()
        assert_unchanged = lambda: require((model.read_bytes(), attachment.read_bytes()) == original,
                                           "The installer modified synthetic business data.")
        binary = install / APP
        try:
            run_msi(root, "/i", str(before_msi), "install-previous", install)
            require(product_state(old_id) == 5 and product_state(new_id) == -1 and related_products(family) == (old_id,),
                    "The isolated old product was not registered.")
            require(file_version(binary) == (*previous.version, 0), "The installed previous EXE version disagrees with the MSI.")
            original_payload = checksum(binary)
            assert_unchanged()

            # Exercise UpgradeCode and AppSearch using the previous disposable location.
            run_msi(root, "/i", str(after_msi), "major-upgrade")
            require(product_state(old_id) == -1 and product_state(new_id) == 5 and related_products(family) == (new_id,),
                    "The major upgrade did not replace the isolated old product.")
            require(file_version(binary) == (*candidate.version, 0) and checksum(binary) != original_payload,
                    "The major upgrade did not install the new EXE.")
            require((registry(private_key) or {}).get("InstallPath", ("", 0))[0].rstrip("\\") == str(install),
                    "The major upgrade installed outside the disposable location.")
            assert_unchanged()

            run_msi(root, "/x", new_id, "uninstall")
            require(product_state(new_id) == -1 and not related_products(family) and not binary.exists(),
                    "The isolated package remained installed.")
            assert_unchanged()
        finally:
            for product in (new_id, old_id):
                if product_state(product) == 5:
                    run_msi(root, "/x", product, "cleanup-" + product[1:9])
            if registry(private_key) == {}:
                winreg.DeleteKey(winreg.HKEY_CURRENT_USER, private_key)
            require(registry(private_key) is None, "The disposable MSI registry key remains.")
            require(production_snapshot() == production_before, "Production binary or shell registration changed.")
    return {"previous": previous.label, "candidate": candidate.label, "majorUpgrade": True, "uninstall": True,
            "dataPreserved": True, "productionUnchanged": True, "previousMSI": previous.sha256, "candidateMSI": candidate.sha256}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--prepare-only", action="store_true", help="Verify cloned identity metadata without installing.")
    args = parser.parse_args()
    fixture = test_upgrade(inspect_package(args.previous), inspect_package(args.candidate), args.prepare_only)
    print(json.dumps(fixture, ensure_ascii=False))


if __name__ == "__main__":
    main();

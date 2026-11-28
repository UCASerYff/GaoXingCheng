"""Read and verify the Windows Rhythm footprint journal for migration."""

from __future__ import annotations

import base64
from collections.abc import Callable
from contextlib import closing
from datetime import date
from functools import lru_cache
import gzip
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sqlite3


DATABASE_NAME = "footprints.sqlite"
PHOTO_HASH = re.compile(r"[0-9a-fA-F]{64}\Z")
ASSETS = Path(__file__).with_name("assets")
PhotoPublisher = Callable[[Path, str, int, str], dict]


class LegacyImportError(ValueError):
    """The legacy journal could not be migrated completely."""


def default_source() -> Path:
    override = os.environ.get("GAOJIEZOU_DATA_DIR")
    appdata = os.environ.get("APPDATA")
    root = Path(override) if override else (Path(appdata) if appdata else Path.home()) / "GaoSeries" / "Rhythm"
    return root / "Integration" / "Modules" / "Footprints" / DATABASE_NAME


def source_available(source: Path | None = None) -> bool:
    return _database_path(source or default_source()).is_file()


def inspect_legacy(source: Path) -> dict:
    """Return a current fingerprint and counts, after verifying every registered photo."""
    record, _, _, _ = _read_source(source)
    return {key: record[key] for key in ("source", "fingerprint", "counts")}


def verify_legacy_source(source: Path, import_record: dict) -> bool:
    """Check that a receipt covers the current journal and photo bytes."""
    try:
        proof = inspect_legacy(source)
        return proof["fingerprint"] == import_record.get("fingerprint")
    except (LegacyImportError, AttributeError):
        return False


def archived_train(record: dict):
    """Recover train data from verified 1.02 evidence, without opening the original library."""
    try:
        rows = record["rows"]
        canonical = json.dumps(sorted(rows, key=lambda row: (row["kind"], row["id"])),
                               ensure_ascii=True, separators=(",", ":")).encode("ascii")
        if hashlib.sha256(canonical).hexdigest() != record["fingerprint"]:
            raise ValueError("archive fingerprint")
        metadata, = [row for row in rows if (row["kind"], row["id"]) == ("meta", "main")]
        meta = _json_object(base64.b64decode(metadata["payloadBase64"], validate=True), "meta", "main")
        if type(meta.get("schema")) is not int or meta["schema"] != 1 or (
                json.dumps(meta, sort_keys=True, ensure_ascii=True, allow_nan=False) !=
                json.dumps(record["meta"], sort_keys=True, ensure_ascii=True, allow_nan=False)):
            raise ValueError("archive metadata")
        if "train" in meta and not isinstance(meta["train"], dict):
            raise ValueError("archive train state")
        return meta.get("train")
    except (KeyError, ValueError, TypeError, AttributeError, RecursionError) as error:
        raise LegacyImportError("历史归档未通过列车存档校验。可以重新选取旧库导入。") from error


def load_legacy(source: Path, add_photo: PhotoPublisher) -> tuple[dict, list[dict]]:
    """Load a verified snapshot and publish its indexed attachments by content hash."""
    record, visits, photo_files, journal = _read_source(source)
    footprints = [_footprint(visit, journal) for visit in visits]
    assets = {}
    for identifier, (path, name, size, sha256) in photo_files.items():
        attachment = add_photo(path, name, size, sha256)
        if not isinstance(attachment, dict) or attachment.get("sha256") != sha256 or attachment.get("size") != size:
            raise LegacyImportError(f"足迹照片未通过接收校验（{identifier}）。")
        assets[identifier] = attachment
    for footprint in footprints:
        footprint["attachments"] = [assets[identifier] for identifier in footprint["legacy"]["photoIds"]]
    record["assets"] = assets
    return record, footprints


def _database_path(source: Path) -> Path:
    source = Path(source)
    return source / DATABASE_NAME if source.is_dir() else source


def _read_source(source: Path) -> tuple[dict, list[dict], dict, dict]:
    try:
        path = _database_path(source).resolve(strict=True)
        if not path.is_file() or path.stat().st_size == 0:
            raise LegacyImportError("搞节奏足迹库为空或无法读取。")
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=5)) as connection:
            connection.execute("PRAGMA query_only = ON")
            connection.execute("BEGIN")
            if connection.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                raise LegacyImportError("搞节奏足迹库完整性校验失败。")
            rows = connection.execute(
                "SELECT kind, id, typeof(payload), CAST(payload AS BLOB) FROM items ORDER BY rowid"
            ).fetchall()
            record, visits, photo_files, journal = _read_rows(path, rows)
        return record, visits, photo_files, journal
    except (OSError, sqlite3.Error, TypeError) as exc:
        raise LegacyImportError("无法读取搞节奏足迹库或照片。") from exc


def _read_rows(path: Path, rows: list[tuple]) -> tuple[dict, list[dict], dict, dict]:
    typed = {kind: {} for kind in ("meta", "visit", "trip", "city", "photo")}
    raw = []
    keys = set()
    for kind, identifier, storage, payload in rows:
        if not isinstance(kind, str) or not isinstance(identifier, str) or not isinstance(payload, bytes):
            raise LegacyImportError("搞节奏足迹库记录格式无效。")
        if (kind, identifier) in keys:
            raise LegacyImportError("搞节奏足迹库包含重复编号。")
        keys.add((kind, identifier))
        raw.append({"kind": kind, "id": identifier, "storage": storage, "payloadBase64": base64.b64encode(payload).decode("ascii")})
        if kind in typed and (kind != "meta" or identifier == "main"):
            value = _json_object(payload, kind, identifier)
            if kind != "meta" and value.get("id") != identifier:
                raise LegacyImportError(f"搞节奏足迹记录编号不一致（{kind}/{identifier}）。")
            typed[kind][identifier] = value

    meta = typed["meta"].get("main")
    if meta is None or type(meta.get("schema")) is not int or meta["schema"] != 1:
        raise LegacyImportError("搞节奏足迹库缺少受支持的 schema 1 元数据。")

    visits = list(typed["visit"].values())
    visit_ids = set()
    for visit in visits:
        identifier = visit["id"].lower()
        if identifier in visit_ids:
            raise LegacyImportError("搞节奏足迹库包含指向同一足迹的重复编号。")
        visit_ids.add(identifier)
        photo_ids = visit.get("photoIDs", [])
        if not isinstance(photo_ids, list) or any(not isinstance(item, str) or item not in typed["photo"] for item in photo_ids):
            raise LegacyImportError(f"足迹照片索引缺失或无效（{visit['id']}）。")

    photo_files = {
        identifier: _verify_photo(path.parent, photo)
        for identifier, photo in typed["photo"].items()
    }
    canonical = json.dumps(sorted(raw, key=lambda row: (row["kind"], row["id"])),
                           ensure_ascii=True, separators=(",", ":")).encode("ascii")
    record = {
        "source": str(path),
        "fingerprint": hashlib.sha256(canonical).hexdigest(),
        "rows": raw,
        "meta": meta,
        "trips": list(typed["trip"].values()),
        "cities": list(typed["city"].values()),
        "counts": {"visits": len(visits), "trips": len(typed["trip"]), "cities": len(typed["city"]), "photos": len(photo_files)},
    }
    return record, visits, photo_files, typed


def _json_object(payload: bytes, kind: str, identifier: str) -> dict:
    try:
        result = json.loads(payload, parse_constant=_invalid_constant)
        if isinstance(result, dict):
            return result
    except (ValueError, UnicodeError, RecursionError):
        pass
    raise LegacyImportError(f"搞节奏足迹库包含无法读取的记录（{kind}/{identifier}）。")


def _invalid_constant(value: str) -> None:
    raise ValueError(value)


def _verify_photo(directory: Path, photo: dict) -> tuple[Path, str, int, str]:
    name = photo.get("filename")
    size = photo.get("size")
    digest = photo.get("sha256")
    if (not isinstance(name, str) or not name or name in {".", ".."} or any(char in name for char in "/\\:\0")
            or type(size) is not int or size < 0 or not isinstance(digest, str) or not PHOTO_HASH.fullmatch(digest)):
        raise LegacyImportError(f"足迹照片索引无效（{photo['id']}）。")
    photos = (directory / "Photos").resolve()
    try:
        target = (photos / name).resolve(strict=True)
        if photos.parent != directory or target.parent != photos or not target.is_file() or target.stat().st_size != size:
            raise LegacyImportError(f"足迹照片路径或长度校验失败（{photo['id']}）。")
        with target.open("rb") as source:
            actual = hashlib.file_digest(source, "sha256").hexdigest()
    except OSError as exc:
        raise LegacyImportError(f"足迹照片缺失或无法读取（{photo['id']}）。") from exc
    if actual != digest.lower():
        raise LegacyImportError(f"足迹照片内容校验失败（{photo['id']}）。")
    return target, name, size, digest.lower()


@lru_cache(maxsize=1)
def _catalog() -> tuple[dict, dict]:
    try:
        with gzip.open(ASSETS / "cities.json.gz", "rt", encoding="utf-8") as stream:
            geography = json.load(stream)
        return ({city["id"]: city for city in geography["cities"]},
                {country["id"]: country for country in geography["countries"]})
    except (OSError, ValueError, KeyError, TypeError) as exc:
        raise LegacyImportError("无法加载历史足迹的离线地名目录。") from exc


def _footprint(visit: dict, journal: dict) -> dict:
    catalog, countries = _catalog()
    city_id, trip_id = visit.get("cityID"), visit.get("tripID")
    if not isinstance(city_id, str) or not city_id or not (trip_id is None or isinstance(trip_id, str)):
        raise LegacyImportError(f"历史足迹的地点或旅行编号无效（{visit['id']}）。")
    city = journal["city"].get(city_id, catalog.get(city_id, {}))
    trip = journal["trip"].get(trip_id, {})
    precision, visited_at = _visit_date(visit)
    country = countries.get(_text(city.get("countryID")), {})
    address_parts = [_text(country.get("name")), _text(city.get("province"))]
    return {
        "id": "rhythm:" + visit["id"].lower(),
        "title": _text(city.get("name")) or _text(city.get("english")) or city_id,
        "address": " · ".join(dict.fromkeys(part for part in address_parts if part)),
        "latitude": _coordinate(city.get("latitude"), 90),
        "longitude": _coordinate(city.get("longitude"), 180),
        "visitedAt": visited_at,
        "tripId": None,
        "notes": _text(visit.get("note")),
        "attachments": [],
        "legacy": {
            "platform": "windows",
            "sourceId": visit["id"],
            "datePrecision": precision,
            "cityId": city_id,
            "countryId": _text(city.get("countryID")) or None,
            "provinceId": _text(city.get("provinceID")) or None,
            "tripId": trip_id,
            "tripTitle": _text(trip.get("name")) or None,
            "createdAt": visit.get("createdAt"),
            "modifiedAt": visit.get("modifiedAt"),
            "photoIds": list(visit.get("photoIDs") or []),
        },
    }


def _text(value) -> str:
    return value if isinstance(value, str) else ""


def _coordinate(value, limit: int) -> float | None:
    if type(value) in {int, float} and -limit <= value <= limit and math.isfinite(value):
        return float(value)
    return None


def _visit_date(visit: dict) -> tuple[str, str | None]:
    fields = visit.get("date")
    try:
        precision = fields["precision"]
        if precision == "unknown":
            return precision, None
        if precision in ("year", "month", "day"):
            year = fields["year"]
            month = fields["month"] if precision in ("month", "day") else 1
            day = fields["day"] if precision == "day" else 1
            if all(type(value) is int for value in (year, month, day)):
                iso = date(year, month, day).isoformat()
                return precision, {"year": iso[:4], "month": iso[:7], "day": iso + "T00:00:00Z"}[precision]
    except (KeyError, TypeError, ValueError):
        pass
    raise LegacyImportError(f"历史足迹日期无效（{visit['id']}）。")

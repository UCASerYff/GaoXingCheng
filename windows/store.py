"""Local library, attachment storage, and repeatable Rhythm migration."""

from __future__ import annotations

from copy import deepcopy
from datetime import date
import hashlib
import json
import math
import os
from pathlib import Path, PureWindowsPath
import re
import stat
import tempfile
from threading import RLock

import legacy
import travel_train


SCHEMA = 1
HANDOFF_NAME = "footprints-windows-handoff-v2.json"
HASH = re.compile(r"[0-9a-f]{64}\Z")
CLOCK = re.compile(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]\Z")
ZONE = re.compile(r"[A-Za-z0-9_+.-]+(?:/[A-Za-z0-9_+.-]+)*\Z")
MAX_ATTACHMENT = 64 * 1024 * 1024
MAX_LIBRARY = 96 * 1024 * 1024
ASSOCIATION = ("tripId", "itemId", "day")
ITEM_KINDS = ("transit", "stay", "venue", "activity", "note")
ITEM_DETAILS = {"transport": 250, "venue": 250, "address": 250, "confirmation": 250, "notes": 3000}
ITEM_EXTRA = {"origin": 250, "destination": 250, "checkIn": 40, "checkOut": 40, "source": 500, "importKey": 220}


class LibraryError(ValueError):
    pass


def _known(value, allowed):
    return isinstance(value, str) and value in allowed


def _string(value, limit, required=False):
    return isinstance(value, str) and len(value) <= limit and (not required or bool(value.strip()))


def _iso_date(value):
    try:
        return date.fromisoformat(value).isoformat() == value
    except (TypeError, ValueError):
        return False


def _require(condition, message):
    if not condition:
        raise LibraryError(message)


def _named_file(value):
    return (_string(value, 255, True) and value not in {".", ".."} and
            not any(character in value for character in '/\\:*?"<>|\0') and not PureWindowsPath(value).is_reserved())


def _attachment(value):
    return (isinstance(value, dict) and _named_file(value.get("name")) and
            isinstance(value.get("sha256"), str) and bool(HASH.fullmatch(value["sha256"])) and
            type(value.get("size")) is int and 0 <= value["size"] <= MAX_ATTACHMENT)


def _check_rows(rows, limit):
    _require(isinstance(rows, list) and len(rows) <= limit, "资料项目的数量或结构无效。")
    ids = set()
    for row in rows:
        _require(isinstance(row, dict) and _string(row.get("id"), 200, True), "资料项目缺少有效编号。")
        _require(row["id"] not in ids, "资料项目包含重复编号。")
        ids.add(row["id"])
    return ids


def _coordinates(visit):
    for key, span in (("latitude", 90), ("longitude", 180)):
        value = visit.get(key)
        _require(value is None or (type(value) in (int, float) and -span <= value <= span and math.isfinite(value)),
                 "足迹坐标无效。")


def _validate_item(item, draft=False):
    _require(_string(item.get("title"), 180, not draft) and _known(item.get("kind"), ITEM_KINDS),
             "行程草稿或时间线项目无效。")
    if draft:
        _require(_string(item.get("date"), 10) and _string(item.get("endDate", ""), 10) and
                 _string(item.get("createdAt"), 40, True) and _string(item.get("importKey"), 220, True),
                 "收件箱草稿来源或日期无效。")
    else:
        _require(_iso_date(item.get("date")) and (not item.get("endDate") or _iso_date(item["endDate"])),
                 "时间线日期无效。")
        _require(not item.get("endTime") or bool(item.get("startTime")), "缺少开始时间。")
    for key in ("startTime", "endTime"):
        value = item.get(key)
        _require(isinstance(value, str) and (not value or CLOCK.fullmatch(value)), "时间线时间无效。")
    for key in ("zone", "endZone"):
        value = item.get(key, "")
        _require(_string(value, 100, not draft and key == "zone") and (draft or not value or ZONE.fullmatch(value)),
                 "时间线时区无效。")
    for key, size in ITEM_DETAILS.items():
        _require(_string(item.get(key), size), "时间线资料无效。")
    for key, size in ITEM_EXTRA.items():
        _require(_string(item.get(key, ""), size), "时间线扩展资料无效。")
    _validate_attachments(item)


def _validate_inbox(data):
    rows = data.get("inbox", [])
    _check_rows(rows, 2000)
    for row in rows:
        _validate_item(row, draft=True)
    templates = data.get("checklistTemplates", [])
    _check_rows(templates, 100)
    for template in templates:
        _require(_string(template.get("title"), 120, True), "清单模板名称无效。")
        _check_rows(template.get("rows"), 4000)
        for line in template["rows"]:
            _require(_string(line.get("text"), 160, True) and _string(line.get("group", ""), 60), "清单模板项目无效。")


def _validate(data):
    _require(isinstance(data, dict) and type(data.get("schemaVersion")) is int and data["schemaVersion"] == SCHEMA,
             "资料格式不受支持。")
    _require(type(data.get("revision")) is int and data["revision"] >= 0 and isinstance(data.get("imports"), dict),
             "资料版本标记损坏。")
    trip_ids = _check_rows(data.get("trips"), 10_000)
    _check_rows(data.get("footprints"), 200_000)
    _validate_inbox(data)
    item_ids = {}
    for trip in data["trips"]:
        _require(_string(trip.get("title"), 140, True) and _known(trip.get("kind"), ("travel", "business", "conference")),
                 "行程名称或类型无效。")
        _require(_iso_date(trip.get("startDate")) and _iso_date(trip.get("endDate")) and trip["startDate"] <= trip["endDate"],
                 "行程日期无效。")
        _require(_string(trip.get("homeZone"), 100, True) and ZONE.fullmatch(trip["homeZone"]) and
                 _string(trip.get("notes"), 3000), "行程时区或备注无效。")
        item_ids[trip["id"]] = _check_rows(trip.get("items"), 20_000)
        _check_rows(trip.get("checklist"), 4000)
        for line in trip["checklist"]:
            _require(_string(line.get("text"), 160, True) and type(line.get("done")) is bool and
                     _string(line.get("group", ""), 60), "行前清单资料无效。")
        for item in trip["items"]:
            _validate_item(item)
    for visit in data["footprints"]:
        original = visit.get("legacy")
        _require(original is None or (isinstance(original, dict) and visit["id"].startswith("rhythm:")),
                 "足迹来源资料无效。")
        length = 64 * 1024 if original else 3000
        _require(_string(visit.get("title"), length if original else 180, True) and
                 _string(visit.get("address"), length if original else 250) and _string(visit.get("notes"), length),
                 "足迹资料无效。")
        linked = visit.get("tripId")
        _require(linked is None or (isinstance(linked, str) and linked in trip_ids), "足迹关联的行程已不存在。")
        item = visit.get("itemId")
        day = visit.get("day")
        _require(item is None or (isinstance(item, str) and item in item_ids.get(linked, ())), "足迹停靠点已不存在。")
        _require(day is None or (linked is not None and _iso_date(day)), "足迹的计划日期无效。")
        when = visit.get("visitedAt")
        _require(when is None or (_string(when, 40) if original else _iso_date(when)), "到访日期无效。")
        _coordinates(visit)
        _validate_attachments(visit)


def _validate_attachments(owner):
    entries = owner.get("attachments", [])
    _require(isinstance(entries, list) and len(entries) <= 5000 and all(_attachment(item) for item in entries),
             "附件索引无效。")


def _decode(path: Path):
    with path.open("rb") as stream:
        _require(path.stat().st_size <= MAX_LIBRARY, "资料文件超过受支持的大小。")
        return json.load(stream, parse_constant=lambda _: (_ for _ in ()).throw(ValueError("non-finite value")))


def _write_json(path, value):
    encoded = (json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n").encode("utf-8")
    _require(len(encoded) <= MAX_LIBRARY, "资料超过受支持的大小。")
    staged = None
    try:
        with tempfile.NamedTemporaryFile(prefix="." + path.name + "-", suffix=".tmp",
                                         dir=path.parent, delete=False) as stream:
            staged = Path(stream.name)
            stream.write(encoded)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(staged, path)
    finally:
        if staged is not None:
            staged.unlink(missing_ok=True)


class Library:
    def __init__(self, directory: Path, legacy_source: Path | None = None):
        self.directory = directory
        self.path = directory / "library.json"
        self.receipt = directory / HANDOFF_NAME
        self.attachments = directory / "attachments"
        self.legacy_source = legacy_source if legacy_source is not None else legacy.default_source()
        self.lock = RLock()

    def _load(self):
        try:
            if not self.path.exists():
                if self.directory.exists() and any(self.directory.iterdir()):
                    raise LibraryError("资料目录已有内容，但找不到 library.json。请核对资料目录。")
                self.directory.mkdir(parents=True, exist_ok=True)
                fresh = {"schemaVersion": SCHEMA, "revision": 0, "trips": [], "footprints": [], "imports": {}}
                _write_json(self.path, fresh)
            data = _decode(self.path)
            _validate(data)
            return data
        except LibraryError:
            raise
        except (OSError, UnicodeError, ValueError, RecursionError) as error:
            raise LibraryError("无法读取本机行程资料。请检查资料文件。") from error

    @staticmethod
    def public(data):
        return {
            **{key: value for key, value in data.items() if key not in ("travelTrain", "travelTrainMigration")},
            "imports": {
                key: {field: record[field] for field in ("fingerprint", "counts") if field in record}
                for key, record in data["imports"].items() if isinstance(record, dict)
            },
        }

    def read(self):
        with self.lock:
            return self.public(self._load())

    def write(self, submitted, revision):
        with self.lock:
            current = self._load()
            _require(type(revision) is int and current["revision"] == revision, "资料已变化，请重新打开工作台后再试。")
            _require(isinstance(submitted, dict) and submitted.get("schemaVersion") == SCHEMA, "提交的资料格式无效。")
            updated = {**current, "revision": revision + 1, "trips": submitted.get("trips"), "footprints": submitted.get("footprints")}
            for key in ("inbox", "checklistTemplates"):
                if key in submitted:
                    updated[key] = submitted[key]
            _validate(updated)
            historic = {row["id"]: row for row in current["footprints"] if row.get("legacy")}
            for row in updated["footprints"]:
                old = historic.pop(row["id"], None)
                if old is not None:
                    original = {key: value for key, value in old.items() if key not in ASSOCIATION}
                    revised = {key: value for key, value in row.items() if key not in ASSOCIATION}
                    _require(original == revised, "历史足迹只支持更新行程、日期和停靠点。")
                else:
                    _require(not row.get("legacy") and not row["id"].startswith("rhythm:"), "请使用迁移入口添加历史足迹。")
            _require(not historic, "历史足迹需要保留。")
            self._check_index(updated)
            _write_json(self.path, updated)
            return self.public(updated)

    def _check_index(self, data):
        rows = [*data["footprints"], *data.get("inbox", []), *(item for trip in data["trips"] for item in trip["items"])]
        for row in rows:
            for entry in row.get("attachments", []):
                self.attachment_path(entry, verify=False)

    def attachment_path(self, entry, verify=True):
        _require(_attachment(entry), "附件索引无效。")
        path = self.attachments / entry["sha256"]
        try:
            if self.attachments.is_symlink() or path.is_symlink() or not stat.S_ISREG(path.stat().st_mode):
                raise LibraryError("附件路径无效。")
            _require(path.stat().st_size == entry["size"], "附件长度与资料不一致。")
            if verify:
                with path.open("rb") as stream:
                    _require(hashlib.file_digest(stream, "sha256").hexdigest() == entry["sha256"], "附件校验失败。")
            return path
        except OSError as error:
            raise LibraryError("找不到本机附件 " + entry["name"] + "。") from error

    def add_attachment(self, source: Path, name=None, expected_size=None, expected_sha=None):
        with self.lock:
            name = name or source.name
            _require(_named_file(name), "本机附件的名称无效。")
            _require(source.is_file() and source.stat().st_size <= MAX_ATTACHMENT, "请选取不超过 64 MiB 的本机文件。")
            self.attachments.mkdir(exist_ok=True)
            _require(self.attachments.resolve() == self.attachments, "附件文件夹路径无效。")
            staged = None
            try:
                digest = hashlib.sha256()
                size = 0
                with source.open("rb") as read, tempfile.NamedTemporaryFile(prefix=".attachment-", suffix=".tmp",
                        dir=self.attachments, delete=False) as stream:
                    staged = Path(stream.name)
                    for block in iter(lambda: read.read(128 * 1024), b""):
                        size += len(block)
                        _require(size <= MAX_ATTACHMENT, "附件超过 64 MiB。")
                        digest.update(block)
                        stream.write(block)
                    stream.flush()
                    os.fsync(stream.fileno())
                sha256 = digest.hexdigest()
                _require((expected_size is None or expected_size == size) and (expected_sha is None or expected_sha == sha256),
                         "迁移过程中原照片已变化，请重新核对。")
                attachment = {"name": name, "size": size, "sha256": sha256}
                final = self.attachments / sha256
                if not final.exists():
                    os.replace(staged, final)
                self.attachment_path(attachment)
                return attachment
            finally:
                if staged is not None:
                    staged.unlink(missing_ok=True)

    def train(self, action=None, payload=None):
        with self.lock:
            data = self._load()
            saved_train = deepcopy(data.get("travelTrain"))
            saved_migration = deepcopy(data.get("travelTrainMigration"))
            archived = data["imports"].get("rhythmWindows")
            if saved_migration is None and archived is not None:
                train = legacy.archived_train(archived)
                status = travel_train.import_legacy(data, {"meta": {"train": train} if train is not None else {}})
                archive_proof = self._archive_proof(data, archived, train, status)
            else:
                archive_proof = None
            if action is not None:
                travel_train.apply(data, action, payload)
            if data.get("travelTrain") != saved_train or data.get("travelTrainMigration") != saved_migration:
                # Planner drafts retain the latest native train state even when their revision is unchanged.
                _write_json(self.path, data)
            if archive_proof and self._load() == data:
                _write_json(self.receipt, archive_proof)
            return travel_train.view(data)

    def _archive_proof(self, data, record, source_train, status):
        if status == "conflict":
            self.receipt.unlink(missing_ok=True)
            return None
        visit_ids = ["rhythm:" + row["id"].lower() for row in record["rows"] if row["kind"] == "visit"]
        saved = {row["id"] for row in data["footprints"] if row.get("legacy")}
        _require(saved.issuperset(visit_ids), "接收端缺少已导入的历史足迹。")
        for asset in record["assets"].values():
            self.attachment_path(asset)
        return self._handoff_proof(record, visit_ids, "verified-import", source_train, data["travelTrainMigration"], "seeded")

    @staticmethod
    def _handoff_proof(record, visit_ids, evidence, source_train, migration, outcome):
        source_hash = None if source_train is None else migration["sourceTrainFingerprint"]
        return {"schemaVersion": 2, "platform": "windows", "sourceEvidence": evidence,
                "source": record["source"], "fingerprint": record["fingerprint"],
                "visitIds": visit_ids, "assets": list(record["assets"].values()),
                "train": {"sourceSHA256": source_hash, "receiverBaselineSHA256": migration["receiverTrainBaselineFingerprint"],
                          "archiveVerified": True, "available": True,
                          "outcome": "no-source-train" if source_hash is None else outcome}}

    def import_legacy(self, source=None):
        with self.lock:
            current = self._load()
            record, incoming = legacy.load_legacy(source or self.legacy_source, self.add_attachment)
            updated = deepcopy(current)
            present = {visit["id"]: visit for visit in updated["footprints"]}
            if any(row["id"] in present and not present[row["id"]].get("legacy") for row in incoming):
                raise LibraryError("历史足迹编号与本机记录冲突。")
            added = 0
            for row in incoming:
                old = present.get(row["id"])
                if old is not None:
                    row.update({key: old[key] for key in ASSOCIATION if key in old})
                    old.update(row)
                else:
                    updated["footprints"].append(row)
                    added += 1
            prior_source = updated.get("travelTrainMigration", {}).get("sourceTrainFingerprint")
            train_status = travel_train.import_legacy(updated, record)
            updated["imports"]["rhythmWindows"] = record
            _validate(updated)
            if current != updated:
                updated["revision"] += 1
                _write_json(self.path, updated)

            persisted = self._load()
            _require(persisted == updated, "足迹迁移结果复核失败，请重试。")
            for entry in record["assets"].values():
                self.attachment_path(entry)
            migration = persisted["travelTrainMigration"]
            if train_status in ("imported", "empty"):
                _require(legacy.verify_legacy_source(Path(record["source"]), record), "搞节奏资料在核对期间有变化，请重试。")
                train = legacy.archived_train(record)
                outcome = "retained" if prior_source == migration["sourceTrainFingerprint"] else "seeded"
                proof = self._handoff_proof(record, [row["id"] for row in incoming], "sqlite", train, migration, outcome)
                _write_json(self.receipt, proof)
            else:
                self.receipt.unlink(missing_ok=True)
            return self.public(persisted), {"added": added, "total": len(incoming), "transferred": True,
                                            "trainStatus": train_status}

    def legacy_transferred(self):
        with self.lock:
            try:
                current = self._load()
                proof = _decode(self.receipt)
                source_train = current["imports"]["rhythmWindows"]["meta"].get("train")
                return (proof.get("schemaVersion") == 2 and proof.get("fingerprint") == current["imports"]["rhythmWindows"]["fingerprint"]
                        and proof["train"]["sourceSHA256"] == (None if source_train is None else current["travelTrainMigration"]["sourceTrainFingerprint"])
                        and current["travelTrainMigration"]["status"] in ("imported", "empty"))
            except (KeyError, OSError, TypeError, ValueError, AttributeError):
                return False

    def verify_legacy_handoff(self):
        """Read-only preflight. The caller must keep both applications stopped during retirement."""
        with self.lock:
            if not self.path.is_file() or self.path.is_symlink() or self.receipt.is_symlink():
                raise LibraryError("找不到已落盘的搞行程资料或足迹交接回执。")
            try:
                data = self._load()
                proof = _decode(self.receipt)
                _require(proof.get("sourceEvidence") == "sqlite", "归档恢复回执不可用于校验当前旧库。")
                archived = data["imports"]["rhythmWindows"]
                migration = data["travelTrainMigration"]
                source = Path(archived["source"])
                selected = self.legacy_source
                expected = (selected / legacy.DATABASE_NAME if selected.is_dir() else selected).resolve(strict=True)
                _require(source == expected and proof["source"] == archived["source"], "交接回执与当前旧库路径不一致。")

                def verify_asset(path, name, size, sha256):
                    attachment = {"name": name, "size": size, "sha256": sha256}
                    self.attachment_path(attachment)
                    return attachment

                record, visits = legacy.load_legacy(expected, verify_asset)
                _require(record == archived, "接收端归档与现有旧库或照片不一致。")
                seed = {}
                travel_train.import_legacy(seed, record)
                template = seed["travelTrainMigration"]
                _require(migration == template, "旧列车存档尚未进入可回查的接收基线。")
                travel_train.validate(data["travelTrain"])
                train = legacy.archived_train(record)
                outcome = proof["train"]["outcome"]
                _require(outcome in (("no-source-train",) if train is None else ("seeded", "retained")),
                         "旅行列车迁入状态无效。")
                expected_proof = self._handoff_proof(record, [row["id"] for row in visits], "sqlite", train, template, outcome)
                _require(proof == expected_proof, "足迹或列车交接回执不完整。")
                by_id = {row["id"]: row for row in data["footprints"]}
                for row in visits:
                    saved = {key: value for key, value in by_id[row["id"]].items() if key not in ASSOCIATION}
                    original = {key: value for key, value in row.items() if key not in ASSOCIATION}
                    _require(saved == original, "已保存的历史足迹与旧记录不一致。")
                _require(legacy.verify_legacy_source(expected, archived), "旧足迹库或照片在核对期间有变化。")
                return True
            except (KeyError, OSError, TypeError, AttributeError) as failure:
                raise LibraryError("无法核对已保存的足迹交接资料。") from failure

import base64
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from windows.legacy import LegacyImportError, default_source, inspect_legacy, load_legacy, source_available, verify_legacy_source


class WindowsLegacyTests(unittest.TestCase):
    visit_id = "CA53B284-D0ED-4E30-AF62-C51F9193C835"
    trip_id = "87D22FC3-6013-450F-8AC1-1FFE0F1B2521"
    photo_bytes = b"synthetic legacy photo contents"

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.data = self.root / "Integration" / "Modules" / "Footprints"
        self.photos = self.data / "Photos"
        self.photos.mkdir(parents=True)
        self.source = self.data / "footprints.sqlite"
        self.received = {}
        self.meta = {
            "schema": 1, "datasetVersion": "2026-09-21.1", "modifiedAt": 817460312.25,
            "footprintModifiedAt": 817460312, "residentCityID": "cn-420100",
            "train": {"materials": 22, "lifetimeMaterials": 176, "claimedVisitIDs": [self.visit_id],
                      "cruiseCount": 11, "carriageLevels": {"garden": 2}},
            "preferences": {"ownerName": "离线测试", "soundEnabled": False, "animationEnabled": True},
            "futureExtension": {"样例": True},
        }
        with closing(sqlite3.connect(self.source)) as connection, connection:
            connection.execute("CREATE TABLE items (kind TEXT NOT NULL, id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(kind, id))")
            connection.execute("INSERT INTO items VALUES (?, ?, ?)", ("meta", "main", json.dumps(self.meta, ensure_ascii=False)))
            connection.execute("INSERT INTO items VALUES (?, ?, ?)", ("future", "abc", b"\0unparsed\xff"))
        self._put("trip", {"id": self.trip_id, "name": "武汉出差", "note": "以前的会议", "createdAt": 800000000})
        self._put("city", {"id": "custom-test", "name": "临时会场", "english": "Conference hall", "aliases": "入口",
                           "countryID": "CHN", "province": "湖北省", "continent": "亚洲", "isCustom": True,
                           "longitude": 114.2, "latitude": 30.2})
        self._photo("photo-shared", "one.heic", self.photo_bytes)
        self._photo("photo-orphan", "two.jpg", b"registered earlier and now unlinked")
        for identifier, city_id, day in (
            (self.visit_id, "cn-420100", {"precision": "day", "year": 2026, "month": 10, "day": 18}),
            ("month-visit", "custom-test", {"precision": "month", "year": 2025, "month": 7}),
            ("year-visit", "cn-110000", {"precision": "year", "year": 2020}),
            ("unknown-visit", "unknown-catalog-entry", {"precision": "unknown"}),
        ):
            self._put("visit", {"id": identifier, "cityID": city_id, "tripID": self.trip_id,
                                "date": day, "note": "航站楼和到访记录", "createdAt": 817460312,
                                "modifiedAt": 817460312.25, "photoIDs": ["photo-shared"]})

    def _put(self, kind, record):
        with closing(sqlite3.connect(self.source)) as connection, connection:
            connection.execute("INSERT OR REPLACE INTO items VALUES (?, ?, ?)",
                               (kind, record["id"], json.dumps(record, ensure_ascii=False).encode("utf-8")))

    def _photo(self, identifier, name, data):
        (self.photos / name).write_bytes(data)
        self._put("photo", {"id": identifier, "filename": name, "size": len(data),
                            "sha256": hashlib.sha256(data).hexdigest()})

    def _publish(self, source, name, size, sha256):
        content = source.read_bytes()
        self.assertEqual(hashlib.sha256(content).hexdigest(), sha256)
        self.assertEqual(len(content), size)
        self.received.setdefault(sha256, content)
        return {"name": name, "sha256": sha256, "size": size}

    def test_keeps_verbatim_rows_dates_photos_locations_and_train_progress(self):
        original = self.source.read_bytes()
        record, footprints = load_legacy(self.data, self._publish)
        by_precision = {entry["legacy"]["datePrecision"]: entry for entry in footprints}

        self.assertEqual(record["counts"], {"visits": 4, "trips": 1, "cities": 1, "photos": 2})
        self.assertEqual(record["meta"], self.meta)
        self.assertEqual(record["trips"][0]["note"], "以前的会议")
        self.assertEqual(record["cities"][0]["aliases"], "入口")
        self.assertEqual(set(record["assets"]), {"photo-shared", "photo-orphan"})
        self.assertEqual(len(self.received), 2)
        future = next(row for row in record["rows"] if row["kind"] == "future")
        self.assertEqual(base64.b64decode(future["payloadBase64"]), b"\0unparsed\xff")
        self.assertEqual(next(row for row in record["rows"] if row["kind"] == "meta")["storage"], "text")

        day = by_precision["day"]
        self.assertEqual(day["id"], "rhythm:" + self.visit_id.lower())
        self.assertEqual(day["title"], "武汉市")
        self.assertEqual(day["latitude"], 30.584355)
        self.assertEqual(day["longitude"], 114.298572)
        self.assertEqual(day["visitedAt"], "2026-10-18T00:00:00Z")
        self.assertEqual(day["notes"], "航站楼和到访记录")
        self.assertIsNone(day["tripId"])
        self.assertEqual(day["legacy"]["tripId"], self.trip_id)
        self.assertEqual(day["legacy"]["tripTitle"], "武汉出差")
        self.assertEqual(day["legacy"]["modifiedAt"], 817460312.25)
        self.assertEqual(day["attachments"][0], record["assets"]["photo-shared"])

        month = by_precision["month"]
        self.assertEqual(month["visitedAt"], "2025-07")
        self.assertEqual((month["title"], month["latitude"], month["longitude"]), ("临时会场", 30.2, 114.2))
        self.assertEqual(by_precision["year"]["visitedAt"], "2020")
        self.assertIsNone(by_precision["unknown"]["visitedAt"])
        self.assertEqual(by_precision["unknown"]["title"], "unknown-catalog-entry")
        self.assertIsNone(by_precision["unknown"]["latitude"])
        self.assertEqual(self.source.read_bytes(), original)

    def test_receipt_validates_current_contents_and_photo_bytes(self):
        proof = inspect_legacy(self.source)
        self.assertTrue(verify_legacy_source(self.source, proof))
        path = self.photos / "one.heic"
        path.write_bytes(self.photo_bytes[:-1] + b"x")
        self.assertFalse(verify_legacy_source(self.source, proof))
        path.write_bytes(self.photo_bytes)
        self.assertTrue(verify_legacy_source(self.source, proof))
        with closing(sqlite3.connect(self.source)) as connection, connection:
            connection.execute("UPDATE items SET payload = ? WHERE kind = 'future'", (b"new binary value",))
        self.assertFalse(verify_legacy_source(self.source, proof))

    def test_missing_and_corrupt_photos_stop_before_publication_then_allow_retry(self):
        path = self.photos / "two.jpg"
        original = path.read_bytes()
        path.unlink()
        with self.assertRaises(LegacyImportError):
            load_legacy(self.source, self._publish)
        self.assertEqual(self.received, {})
        path.write_bytes(b"x" * len(original))
        with self.assertRaises(LegacyImportError):
            load_legacy(self.source, self._publish)
        self.assertEqual(self.received, {})
        path.write_bytes(original)
        record, footprints = load_legacy(self.source, self._publish)
        rerun, footprint_rerun = load_legacy(self.source, self._publish)
        self.assertEqual(record, rerun)
        self.assertEqual(footprints, footprint_rerun)
        self.assertEqual(len(self.received), 2)

    def test_publisher_failure_is_retryable_with_stable_attachments(self):
        def flaky(source, name, size, digest):
            if name == "two.jpg":
                raise OSError("synthetic interruption")
            return self._publish(source, name, size, digest)

        with self.assertRaises(OSError):
            load_legacy(self.source, flaky)
        self.assertEqual(len(self.received), 1)
        record, footprints = load_legacy(self.source, self._publish)
        self.assertEqual(record["counts"]["visits"], len(footprints))
        self.assertEqual(len(self.received), 2)

    def test_rejects_escaped_photo_path_without_visiting_other_directories(self):
        self._put("photo", {"id": "photo-orphan", "filename": "../outside.jpg", "size": 4, "sha256": "c" * 64})
        with self.assertRaisesRegex(LegacyImportError, "照片索引"):
            load_legacy(self.source, self._publish)
        self.assertEqual(self.received, {})

    def test_uses_windows_rhythm_override_and_leaves_missing_database_missing(self):
        with patch.dict(os.environ, {"GAOJIEZOU_DATA_DIR": str(self.root)}):
            self.assertEqual(default_source(), self.source)
            self.assertTrue(source_available())
            self.source.unlink()
            self.assertFalse(source_available())
            with self.assertRaises(LegacyImportError):
                load_legacy(default_source(), self._publish)
            self.assertFalse(self.source.exists())


if __name__ == "__main__":
    unittest.main()

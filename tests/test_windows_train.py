from contextlib import closing
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))
import legacy
from store import Library, LibraryError
import travel_train as train


def library(*visits, trips=()):
    return {"trips": [{"id": key} for key in trips], "footprints": list(visits), "imports": {}}


def footprint(key, title, lat, lon, note="", trip=None, photos=()):
    return {
        "id": key, "title": title, "latitude": lat, "longitude": lon, "notes": note,
        "tripId": trip, "attachments": [{"sha256": digest} for digest in photos],
    }


def station(key, title, lat, lon, country="CHN"):
    return {"id": key, "name": title, "latitude": lat, "longitude": lon, "countryID": country}


class WindowsTravelTrainTests(unittest.TestCase):
    time = 817_460_312

    def action(self, data, action, offset=0, **args):
        return train.apply(data, action, args, train.COCOA_EPOCH + self.time + offset)

    def test_settles_each_category_once_and_keeps_station_visit_links(self):
        one_photo = "a" * 64
        data = library(
            footprint("a", "第一站", -0.0, 120.000001, " 留下一段回忆 ", "trip-1", [one_photo]),
            footprint("b", "同一站", 0.0, 120.000002, "短句", "trip-1", [one_photo]),
            footprint("c", "未知位置", None, None), trips=["trip-1"],
        )
        state = train.fresh_train()
        state["carriageLevels"] = {"garden": 2, "observation": 3, "library": 4}
        data["travelTrain"] = state
        self.assertFalse(self.action(data, "sync"))
        result = train.view(data)
        self.assertEqual(result["train"]["materials"], 21)  # 3 visits + 5 city + 6 memory + 4 photo + 3 trip.
        self.assertEqual(result["train"]["claimedPhotoIDs"], ["sha256:" + one_photo])
        self.assertEqual(result["train"]["claimedNoteIDs"], ["a"])
        self.assertEqual(result["train"]["claimedTripIDs"], ["trip-1"])
        self.assertEqual(result["stations"][0]["count"], 2)
        self.assertEqual(result["stations"][0]["visitIds"], ["a", "b"])
        self.assertEqual(result["train"]["currentStation"]["id"], "local:0.00000,120.00000")
        self.assertNotIn("visitIds", result["train"]["currentStation"])
        self.action(data, "sync", 1)
        self.assertEqual(train.view(data), result)

    def test_reorders_upgrade_costs_and_finishes_shortest_path_once(self):
        data = library(
            footprint("east", "东岸", 35.0, 179.9), footprint("west", "西岸", 35.0, -179.9),
        )
        state = train.fresh_train()
        state.update({"materials": 160, "lifetimeMaterials": 160})
        data["travelTrain"] = state
        self.action(data, "sync")
        for _ in range(4):
            self.assertTrue(self.action(data, "upgrade", carriage="sleeper"))
        self.assertFalse(self.action(data, "upgrade", carriage="sleeper"))
        self.assertTrue(self.action(data, "upgrade", carriage="dining"))
        self.assertEqual(data["travelTrain"]["materials"], 92)  # 160 + 6 - (6 + 12 + 20 + 30 + 6).
        self.assertTrue(self.action(data, "reorder", carriage="dining", slot=-1))
        self.assertEqual(data["travelTrain"]["carriageOrder"], ["dining", "sleeper"])
        before = deepcopy(data["travelTrain"])
        self.assertFalse(self.action(data, "route", destinationID="unvisited"))
        self.assertEqual(data["travelTrain"], before)
        with self.assertRaisesRegex(train.TrainError, "车厢位置"):
            self.action(data, "reorder", carriage="garden", slot=0)
        next_station = before["routeCityID"]
        self.assertTrue(self.action(data, "depart", destinationID=next_station))
        voyage = data["travelTrain"]["journey"]
        self.assertEqual(voyage["destination"]["id"], next_station)
        self.assertLess(voyage["arrivesAt"] - voyage["startedAt"], 130)
        self.assertEqual(voyage["reward"], 3)
        self.assertFalse(self.action(data, "arrive", 100))
        self.assertFalse(self.action(data, "route", 110, destinationID=""))
        self.assertFalse(self.action(data, "depart", 110))
        self.assertTrue(self.action(data, "sync", 130))
        self.assertFalse(self.action(data, "arrive", 131))
        finished = data["travelTrain"]
        self.assertEqual(finished["materials"], 95)
        self.assertEqual(finished["cruiseCount"], 1)
        self.assertEqual(finished["currentStation"]["id"], next_station)
        self.assertTrue(self.action(data, "depart", 16 * 3600 - 200))
        self.assertEqual(data["travelTrain"]["journey"]["reward"], 0)
        self.assertTrue(self.action(data, "arrive", 16 * 3600 - 1))
        self.assertTrue(self.action(data, "depart", 16 * 3600))
        self.assertEqual(data["travelTrain"]["journey"]["reward"], 3)

    def test_migrates_an_active_journey_from_readonly_old_sqlite_then_resumes_it(self):
        origin = station("custom-a", "旧出发站", 36.0, 120.0)
        destination = station("custom-b", "旧终到站", 36.0, 121.0)
        active = train.fresh_train()
        active.update({
            "materials": 14, "lifetimeMaterials": 80, "cruiseCount": 2,
            "currentStation": origin, "routeCityID": destination["id"], "lastCruiseAt": self.time,
            "claimedVisitIDs": ["OLD-VISIT-A", "OLD-VISIT-B"], "claimedCityIDs": [origin["id"], destination["id"]],
            "claimedPhotoIDs": ["old-photo"], "claimedTripIDs": ["old-trip"], "claimedNoteIDs": ["OLD-VISIT-A"],
            "carriageLevels": {"dining": 3, "sleeper": 2}, "carriageOrder": ["dining", "sleeper"],
            "journey": {"id": "historic-cruise", "origin": origin, "destination": destination, "reward": 5,
                        "startedAt": self.time, "arrivesAt": self.time + 137, "completed": False},
            "extraField": {"旧扩展": "须保留"},
        })
        photo = b"synthetic historical train photo"
        digest = hashlib.sha256(photo).hexdigest()
        with tempfile.TemporaryDirectory() as directory:
            database = Path(directory) / "footprints.sqlite"
            album = database.parent / "Photos"
            album.mkdir()
            (album / "original.heic").write_bytes(photo)
            rows = [
                ("meta", "main", {"schema": 1, "train": active}),
                ("city", origin["id"], origin), ("city", destination["id"], destination),
                ("trip", "old-trip", {"id": "old-trip", "name": "历史旅行"}),
                ("photo", "old-photo", {"id": "old-photo", "filename": "original.heic", "sha256": digest, "size": len(photo)}),
                ("visit", "OLD-VISIT-A", {"id": "OLD-VISIT-A", "cityID": origin["id"], "tripID": "old-trip", "note": "一段以前的备注",
                                         "date": {"precision": "unknown"}, "photoIDs": ["old-photo"]}),
                ("visit", "OLD-VISIT-B", {"id": "OLD-VISIT-B", "cityID": destination["id"],
                                         "date": {"precision": "unknown"}, "photoIDs": []}),
            ]
            with closing(sqlite3.connect(database)) as db, db:
                db.execute("CREATE TABLE items (kind TEXT, id TEXT, payload BLOB, PRIMARY KEY(kind, id))")
                db.executemany("INSERT INTO items VALUES (?, ?, ?)",
                               [(kind, key, json.dumps(payload, ensure_ascii=False).encode()) for kind, key, payload in rows])
            original = database.read_bytes()

            def publish(path, name, size, expected):
                self.assertEqual(path.read_bytes(), photo)
                self.assertEqual(expected, digest)
                return {"name": name, "size": size, "sha256": expected}

            record, visits = legacy.load_legacy(database, publish)
            self.assertEqual(legacy.archived_train(record), active)
            tampered = deepcopy(record)
            tampered["meta"]["train"]["materials"] += 1
            with self.assertRaisesRegex(legacy.LegacyImportError, "归档"):
                legacy.archived_train(tampered)
            data = library(*visits)
            data["imports"]["rhythmWindows"] = record
            self.assertEqual(train.import_legacy(data, record), "imported")
            self.assertEqual(data["travelTrain"], active)
            self.assertEqual(data["travelTrainMigration"], {
                "status": "imported", "sourceTrainFingerprint": train.legacy_fingerprint(active),
                "receiverTrainBaselineFingerprint": train.baseline_fingerprint(active),
            })
            self.assertFalse(self.action(data, "sync", 136))
            restored = json.loads(json.dumps(data))
            self.assertTrue(self.action(restored, "sync", 137))
            self.assertEqual(restored["travelTrain"]["currentStation"], destination)
            self.assertEqual(restored["travelTrain"]["materials"], 19)
            self.assertEqual(restored["travelTrain"]["cruiseCount"], 3)
            before = deepcopy(restored)
            self.assertEqual(train.import_legacy(restored, record), "imported")
            self.assertEqual(restored, before)
            self.assertEqual(database.read_bytes(), original)
            self.assertEqual((album / "original.heic").read_bytes(), photo)

            receiver = Library(database.parent / "receiver", database)
            receiver.import_legacy()
            persisted = json.loads(receiver.path.read_bytes())
            persisted.pop("travelTrain")
            persisted.pop("travelTrainMigration")
            receiver.path.write_text(json.dumps(persisted, ensure_ascii=False), encoding="utf-8")
            current_proof = json.loads(receiver.receipt.read_bytes())
            old_receipt = {key: current_proof[key] for key in ("source", "fingerprint", "visitIds", "assets")}
            old_receipt["schemaVersion"] = 1
            v1 = receiver.directory / "footprints-windows-handoff.json"
            v1.write_text(json.dumps(old_receipt, ensure_ascii=False), encoding="utf-8")
            receiver.receipt.unlink()

            receiver = Library(receiver.directory, database)
            self.assertFalse(receiver.legacy_transferred())
            with self.assertRaises(LibraryError):
                receiver.verify_legacy_handoff()
            offline = database.with_suffix(".archived")
            database.rename(offline)
            try:
                self.assertEqual(receiver.train()["train"], active)
                verified_import = json.loads(receiver.receipt.read_bytes())
                self.assertEqual(verified_import["sourceEvidence"], "verified-import")
                self.assertEqual(verified_import["train"]["outcome"], "seeded")
                with self.assertRaisesRegex(LibraryError, "归档恢复回执"):
                    receiver.verify_legacy_handoff()
            finally:
                offline.rename(database)
            planner = receiver.read()
            self.assertNotIn("travelTrain", planner)
            _, result = receiver.import_legacy()
            self.assertEqual(result["trainStatus"], "imported")
            self.assertTrue(receiver.legacy_transferred())
            proof = json.loads(receiver.receipt.read_bytes())
            self.assertEqual(proof["schemaVersion"], 2)
            self.assertEqual(proof["platform"], "windows")
            self.assertEqual(proof["sourceEvidence"], "sqlite")
            self.assertEqual(proof["train"], {
                "sourceSHA256": train.legacy_fingerprint(active), "receiverBaselineSHA256": train.baseline_fingerprint(active),
                "archiveVerified": True, "available": True, "outcome": "retained",
            })
            self.assertTrue(receiver.verify_legacy_handoff())
            photo_copy = receiver.attachment_path(record["assets"]["old-photo"])
            photo_copy.write_bytes(bytes([photo[0] ^ 1]) + photo[1:])
            try:
                with self.assertRaisesRegex(LibraryError, "附件校验失败"):
                    receiver.verify_legacy_handoff()
            finally:
                photo_copy.write_bytes(photo)
            self.assertTrue(receiver.verify_legacy_handoff())

            with patch.object(train.time, "time", return_value=train.COCOA_EPOCH + self.time + 137):
                played = receiver.train("sync", {})["train"]
            self.assertEqual(played["materials"], 19)
            self.assertEqual(receiver.read()["revision"], planner["revision"])
            receiver.write(planner, planner["revision"])
            receiver = Library(receiver.directory, database)
            self.assertEqual(receiver.train()["train"], played)
            _, result = receiver.import_legacy()
            self.assertEqual(result["trainStatus"], "imported")
            self.assertEqual(receiver.train()["train"], played)
            self.assertEqual(json.loads(receiver.receipt.read_bytes()), proof)

            old_arrival = deepcopy(active)
            old_arrival["materials"] += 6
            old_arrival["lifetimeMaterials"] += 6
            with closing(sqlite3.connect(database)) as db, db:
                db.execute("UPDATE items SET payload = ? WHERE kind = 'meta' AND id = 'main'", (
                    json.dumps({"schema": 1, "train": old_arrival}, ensure_ascii=False).encode(),
                ))
            changed_source = database.read_bytes()
            _, result = receiver.import_legacy()
            self.assertEqual(result["trainStatus"], "conflict")
            self.assertEqual(receiver.train()["train"], played)
            self.assertFalse(receiver.receipt.exists())
            self.assertFalse(receiver.legacy_transferred())
            conflicted = json.loads(receiver.path.read_bytes())
            self.assertEqual(conflicted["imports"]["rhythmWindows"]["meta"]["train"], old_arrival)
            self.assertEqual(conflicted["travelTrainMigration"]["sourceTrainFingerprint"], proof["train"]["sourceSHA256"])
            self.assertEqual(database.read_bytes(), changed_source)
            self.assertEqual(json.loads(v1.read_bytes()), old_receipt)

    def test_changed_old_snapshot_updates_untouched_receiver_and_conflicts_after_play(self):
        data = library()
        source = {"meta": {"train": {"materials": 30, "lifetimeMaterials": 30}}}
        self.assertEqual(train.import_legacy(data, source), "imported")
        source["meta"]["train"]["materials"] = 24
        source["meta"]["train"]["carriageLevels"] = {"library": 1}
        self.assertEqual(train.import_legacy(data, source), "imported")
        self.assertEqual(data["travelTrain"]["carriageLevels"], {"library": 1})
        self.assertTrue(self.action(data, "upgrade", carriage="sleeper"))
        active = deepcopy(data["travelTrain"])
        accepted = deepcopy(data["travelTrainMigration"])

        changed = {"meta": {"train": {"materials": 6, "lifetimeMaterials": 38, "carriageLevels": {"garden": 1}}}}
        self.assertEqual(train.import_legacy(data, changed), "conflict")
        self.assertEqual(data["travelTrain"], active)
        self.assertEqual(data["travelTrainMigration"]["sourceTrainFingerprint"], accepted["sourceTrainFingerprint"])
        self.assertEqual(data["travelTrainMigration"]["receiverTrainBaselineFingerprint"], accepted["receiverTrainBaselineFingerprint"])
        self.assertEqual(data["travelTrainMigration"]["conflictingSourceTrainFingerprint"], train.legacy_fingerprint(changed["meta"]["train"]))
        self.assertEqual(train.import_legacy(data, changed), "conflict")
        self.assertEqual(train.import_legacy(data, source), "imported")
        self.assertEqual(data["travelTrainMigration"], accepted)

    def test_empty_old_state_does_not_overwrite_local_train_and_invalid_state_can_retry(self):
        data = library(footprint("here", "车站", 30.0, 100.0))
        self.action(data, "sync")
        current = deepcopy(data["travelTrain"])
        self.assertEqual(train.import_legacy(data, {"meta": {}}), "empty")
        self.assertEqual(data["travelTrain"], current)
        self.assertEqual(data["travelTrainMigration"]["sourceTrainFingerprint"], train.legacy_fingerprint(None))
        expected = hashlib.sha256(br'{"name":2,"\u8def\u7ebf":4}').hexdigest()
        self.assertEqual(train.legacy_fingerprint({"路线": 4, "name": 2}), expected)
        self.assertEqual(train.legacy_fingerprint({"name": 2, "路线": 4}), expected)
        self.assertNotEqual(train.legacy_fingerprint(None), train.legacy_fingerprint({}))
        before = deepcopy(data)
        with self.assertRaisesRegex(train.TrainError, "物资或车厢"):
            train.import_legacy(data, {"meta": {"train": {"materials": 2000, "lifetimeMaterials": 12}}})
        with self.assertRaisesRegex(train.TrainError, "无法读取"):
            train.import_legacy(data, {"meta": {"train": None}})
        self.assertEqual(data, before)
        self.assertEqual(train.import_legacy(data, {"meta": {}}), "empty")
        self.assertEqual(data["travelTrain"], current)

    def test_disappeared_or_zeroed_old_train_reports_conflict_when_both_have_changed(self):
        data = library()
        source = {"meta": {"train": {"materials": 30, "lifetimeMaterials": 30}}}
        train.import_legacy(data, source)
        self.assertTrue(self.action(data, "upgrade", carriage="sleeper"))
        live = deepcopy(data["travelTrain"])
        source_digest = train.legacy_fingerprint(source["meta"]["train"])
        for emptied in ({}, {"train": {}}, {"train": train.fresh_train()}):
            with self.subTest(emptied=emptied):
                self.assertEqual(train.import_legacy(data, {"meta": emptied}), "conflict")
                self.assertEqual(data["travelTrain"], live)
                self.assertEqual(data["travelTrainMigration"]["sourceTrainFingerprint"], source_digest)

        no_progress = library()
        self.assertEqual(train.import_legacy(no_progress, {"meta": {"train": {}}}), "imported")
        self.assertEqual(no_progress["travelTrain"], train.fresh_train())
        self.assertEqual(no_progress["travelTrainMigration"]["sourceTrainFingerprint"], train.legacy_fingerprint({}))
        self.assertEqual(train.import_legacy(no_progress, {"meta": {"train": train.fresh_train()}}), "imported")
        self.assertEqual(train.import_legacy(no_progress, {"meta": {}}), "empty")

    def test_legacy_library_without_train_issues_null_proof_and_keeps_a_standalone_game(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "footprints.sqlite"
            with closing(sqlite3.connect(source)) as db, db:
                db.execute("CREATE TABLE items (kind TEXT, id TEXT, payload BLOB, PRIMARY KEY(kind, id))")
                db.execute("INSERT INTO items VALUES (?, ?, ?)", ("meta", "main", b'{"schema":1}'))
            receiver = Library(source.parent / "receiver", source)
            planner = receiver.read()
            planner["footprints"].append({**footprint("standalone", "自己的车站", 30.0, 100.0), "address": "", "visitedAt": None})
            receiver.write(planner, planner["revision"])
            standalone = receiver.train("sync", None)
            self.assertEqual(standalone["train"]["materials"], 3)
            for _ in range(2):
                _, result = receiver.import_legacy()
                self.assertEqual(result["trainStatus"], "empty")
                self.assertEqual(receiver.train(), standalone)
                proof = json.loads(receiver.receipt.read_bytes())
                self.assertIsNone(proof["train"]["sourceSHA256"])
                self.assertEqual(proof["train"]["outcome"], "no-source-train")
                self.assertTrue(proof["train"]["available"])
                self.assertTrue(receiver.verify_legacy_handoff())

    def test_sqlite_handoff_includes_a_committed_uncheckpointed_wal_transaction(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "footprints.sqlite"
            with closing(sqlite3.connect(source)) as db, db:
                db.execute("CREATE TABLE items (kind TEXT, id TEXT, payload BLOB, PRIMARY KEY(kind, id))")
                db.execute("INSERT INTO items VALUES (?, ?, ?)", ("meta", "main", b'{"schema":1}'))
            with closing(sqlite3.connect(source)) as writer:
                self.assertEqual(writer.execute("PRAGMA journal_mode = WAL").fetchone(), ("wal",))
                writer.execute("PRAGMA wal_autocheckpoint = 0")
                main_file = source.read_bytes()
                state = {"materials": 35, "lifetimeMaterials": 48, "claimedVisitIDs": ["WAL-VISIT"]}
                with writer:
                    writer.execute("UPDATE items SET payload = ? WHERE id = 'main'",
                                   (json.dumps({"schema": 1, "train": state}).encode(),))
                    writer.execute("INSERT INTO items VALUES (?, ?, ?)", ("visit", "WAL-VISIT", json.dumps({
                        "id": "WAL-VISIT", "cityID": "cn-420100", "date": {"precision": "unknown"}, "photoIDs": [],
                    }).encode()))
                wal = source.with_name(source.name + "-wal")
                committed_wal = wal.read_bytes()
                self.assertGreater(len(committed_wal), 32)
                self.assertEqual(source.read_bytes(), main_file)

                receiver = Library(source.parent / "receiver", source)
                received, result = receiver.import_legacy()
                self.assertEqual(result["trainStatus"], "imported")
                self.assertEqual([entry["id"] for entry in received["footprints"]], ["rhythm:wal-visit"])
                self.assertEqual(receiver.train()["train"]["materials"], 35)
                proof = json.loads(receiver.receipt.read_bytes())
                self.assertEqual(proof["sourceEvidence"], "sqlite")
                self.assertEqual(proof["train"]["sourceSHA256"], train.legacy_fingerprint(state))
                self.assertEqual(proof["train"]["outcome"], "seeded")
                self.assertTrue(receiver.verify_legacy_handoff())
                self.assertEqual(source.read_bytes(), main_file)
                self.assertEqual(wal.read_bytes(), committed_wal)


if __name__ == "__main__":
    unittest.main()

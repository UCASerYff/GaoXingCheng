import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))
from store import Library, LibraryError
import test_windows_legacy as legacy_fixture


class LibraryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name).resolve() / "travel"
        self.library = Library(self.directory, Path(temp.name) / "absent.sqlite")

    def create_trip(self):
        data = self.library.read()
        old_revision = data["revision"]
        data["trips"].append({
            "id": "trip", "title": "航班与酒店", "kind": "business",
            "startDate": "2026-11-28", "endDate": "2026-11-30", "homeZone": "Asia/Shanghai", "notes": "",
            "items": [], "checklist": [{"id": "check", "text": "核对车票", "done": True}],
        })
        return self.library.write(data, old_revision)

    def test_preserves_related_attachments_across_reopen(self):
        data = self.create_trip()
        ticket = self.directory.parent / "车票.txt"
        ticket.write_bytes(b"synthetic ticket")
        attachment = self.library.add_attachment(ticket)
        self.assertEqual(attachment, self.library.add_attachment(ticket))
        data["trips"][0]["items"] = [{
            "id": "ticket", "title": "车票", "kind": "transit", "date": "2026-11-28", "startTime": "22:00",
            "endDate": "2026-11-29", "endTime": "10:00", "zone": "Asia/Shanghai", "endZone": "Asia/Tokyo",
            "transport": "列车", "venue": "车站", "address": "站前路", "confirmation": "XYZ123", "notes": "",
            "attachments": [attachment],
        }]
        saved = self.library.write(data, data["revision"])
        reloaded = Library(self.directory)
        self.assertEqual(reloaded.read(), saved)
        self.assertEqual(reloaded.attachment_path(attachment).read_bytes(), b"synthetic ticket")
        with self.assertRaisesRegex(LibraryError, "资料已变化"):
            reloaded.write(saved, saved["revision"] - 1)

    def test_keeps_invalid_file_and_directory_unchanged(self):
        self.directory.mkdir()
        marker = self.directory / "unknown-schema"
        marker.write_bytes(b"keep me")
        with self.assertRaises(LibraryError):
            self.library.read()
        self.assertFalse(self.library.path.exists())
        self.assertEqual(marker.read_bytes(), b"keep me")
        self.library.path.write_bytes(b'{"schemaVersion":99}')
        with self.assertRaises(LibraryError):
            self.library.read()
        self.assertEqual(self.library.path.read_bytes(), b'{"schemaVersion":99}')

    def test_migration_retries_receipt_then_keeps_history_and_trip_link(self):
        fixture = legacy_fixture.WindowsLegacyTests()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        self.library.legacy_source = fixture.source
        self.create_trip()
        original = fixture.source.read_bytes()

        import store
        original_write = store._write_json

        def interrupt(path, value):
            if path == self.library.receipt:
                raise OSError("synthetic receipt interruption")
            return original_write(path, value)

        with patch.object(store, "_write_json", interrupt), self.assertRaises(OSError):
            self.library.import_legacy()
        self.assertFalse(self.library.receipt.exists())
        first = self.library.read()
        self.assertEqual(len(first["footprints"]), 4)
        self.assertNotIn("rows", first["imports"]["rhythmWindows"])

        first["footprints"][0]["tripId"] = "trip"
        edited = self.library.write(first, first["revision"])
        second, result = self.library.import_legacy()
        self.assertEqual(second, edited)
        self.assertEqual(result, {"added": 0, "total": 4, "transferred": True, "trainStatus": "imported"})
        payload = json.loads(self.library.path.read_text(encoding="utf-8"))
        receipt = json.loads(self.library.receipt.read_text(encoding="utf-8"))
        self.assertEqual(receipt["fingerprint"], payload["imports"]["rhythmWindows"]["fingerprint"])
        self.assertEqual(len(receipt["assets"]), 2)
        self.assertEqual(len(receipt["visitIds"]), 4)
        self.assertEqual(receipt["schemaVersion"], 2)
        self.assertTrue(self.library.verify_legacy_handoff())
        self.assertEqual(fixture.source.read_bytes(), original)

        second["footprints"][0]["notes"] = "source edit attempt"
        with self.assertRaisesRegex(LibraryError, "历史足迹"):
            self.library.write(second, second["revision"])


if __name__ == "__main__":
    unittest.main()

"""Publish synthetic Rhythm data for the packaged GUI acceptance run."""

import base64
from contextlib import closing
import json
from pathlib import Path
import shutil
import sqlite3
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import test_windows_legacy


# Same 96×64 synthetic two-color still as the source application's HEIC test.
HEIC = base64.b64decode(
    "AAAAHGZ0eXBoZWljAAAAAG1pZjFoZWljbWlhZgAAAVZtZXRhAAAAAAAAACFoZGxyAAAAAAAA"
    "AABwaWN0AAAAAAAAAAAAAAAAAAAAACJpbG9jAAAAAERAAAEAAQAAAAABegABAAAAAAAAAJUA"
    "AAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAA5waXRtAAAAAAABAAAA1mlw"
    "cnAAAAC3aXBjbwAAAHhodmNDAQNwAAAAkAAAAAAAHvAA/P34+AAADwNgAAEAGEABDAH//wNw"
    "AAADAJAAAAMAAAMAHroCQGEAAQArQgEBA3AAAAMAkAAAAwAAAwAeoDCBBZbqSSmubgIaDAgA"
    "AAMAyAAAAwAIQGIAAQAHRAHBcrAiQAAAABNjb2xybmNseAABAA0ABoAAAAAUaXNwZQAAAAAA"
    "AABgAAAAQAAAABBwaXhpAAAAAAMICAgAAAAXaXBtYQAAAAAAAAABAAEEgQIDBAAAAJ1tZGF0"
    "AAAAkSgBrwa4Y7Dc/9L0v//+26Pof7VKtBfJ69/zI/33QQ//+jYtyHhb051EvZh0eJaZwaY"
    "1wb/DJONiyPs/Vu7VXMQ7RzShQLX8FYAdJk2kCEkGxH6Sogtb1bsPdsN7mnZNm6N6Xzn0fq"
    "bR2eqTA1CxwVr+EPDOwwxQozGebDGCONDfQNW8c7YdXv8z1m/7IhfOhOA="
)
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")

fixture = test_windows_legacy.WindowsLegacyTests()
try:
    fixture.setUp()
    fixture._photo("photo-shared", "one.heic", HEIC)
    fixture._photo("photo-png", "legacy.png", PNG)
    with closing(sqlite3.connect(fixture.source)) as connection:
        visit = json.loads(connection.execute("SELECT payload FROM items WHERE kind = 'visit' AND id = ?",
                                             (fixture.visit_id,)).fetchone()[0])
    visit["photoIDs"].append("photo-png")
    fixture._put("visit", visit)
    shutil.copytree(fixture.data, Path(sys.argv[1]))
    print(json.dumps({"sourceId": fixture.visit_id, "id": "rhythm:" + fixture.visit_id.lower()}))
finally:
    fixture.doCleanups()

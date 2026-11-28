"""Publish synthetic Rhythm data for the packaged GUI acceptance run."""

from pathlib import Path
import shutil
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import test_windows_legacy


fixture = test_windows_legacy.WindowsLegacyTests()
try:
    fixture.setUp()
    shutil.copytree(fixture.data, Path(sys.argv[1]))
finally:
    fixture.doCleanups()

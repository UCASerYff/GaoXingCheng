"""Build the offline Mac catalog from the checked-in, redistributable receiver assets."""

import gzip
import hashlib
import json
import sys
from pathlib import Path


def json_bytes(value):
    return (json.dumps(value, ensure_ascii=False, separators=(",", ":")) + "\n").encode()


def generate(project, destination):
    cities_path = project / "windows/assets/cities.json.gz"
    atlas_path = project / "app/footprint-atlas-data.js"
    catalog = json.loads(gzip.decompress(cities_path.read_bytes()))
    assignment = "globalThis.GaoFootprintAtlas = "
    atlas_text = atlas_path.read_text(encoding="utf-8").strip()
    if not (atlas_text.startswith(assignment) and atlas_text.endswith(";")):
        raise ValueError("Invalid checked-in footprint atlas")
    atlas = json.loads(atlas_text[len(assignment):-1])
    cities = catalog["cities"]
    countries = catalog["countries"]
    if len({city["id"] for city in cities}) != len(cities) or len({country["id"] for country in countries}) != len(countries):
        raise ValueError("The footprint catalog contains duplicate IDs")
    # Use the receiver's Natural Earth and geoBoundaries geometry, since it carries the redistributable map attribution.
    china = [dict(region, countryID="CHN") for region in atlas["china"]]
    geography = dict(countries=countries, cities=cities, world=atlas["world"], china=china)
    geography_bytes = json_bytes(geography)
    destination.mkdir(parents=True, exist_ok=True)
    (destination / "Geography.json").write_bytes(geography_bytes)
    (destination / "DatasetManifest.json").write_bytes(json_bytes({
        "version": catalog["datasetVersion"],
        "countries": len(countries),
        "cities": len(cities),
        "worldRegions": len(atlas["world"]),
        "chinaRegions": len(china),
        "sha256": hashlib.sha256(geography_bytes).hexdigest(),
        "sources": [
            {"file": str(path.relative_to(project)), "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
            for path in (cities_path, atlas_path)
        ],
    }))


if __name__ == "__main__":
    generate(Path(__file__).resolve().parents[2], Path(sys.argv[1]))

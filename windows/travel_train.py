"""Travel train rules migrated from the Windows Rhythm footprint journal."""

from __future__ import annotations

from copy import deepcopy
from datetime import datetime
import hashlib
import json
import math
import time
import uuid

from legacy import _catalog


COCOA_EPOCH = 978_307_200
LIMIT = 1_000_000
CARRIAGES = ("sleeper", "dining", "observation", "garden", "library")
UPGRADE_COSTS = (6, 12, 20, 30)
CLAIMS = ("claimedVisitIDs", "claimedCityIDs", "claimedPhotoIDs", "claimedTripIDs", "claimedNoteIDs")


class TrainError(ValueError):
    """Invalid travel train state or action."""


def fresh_train() -> dict:
    return {
        "materials": 0, "lifetimeMaterials": 0, "carriageLevels": {},
        **{category: [] for category in CLAIMS},
        "cruiseCount": 0, "carriageOrder": [], "routeCityID": "",
    }


def legacy_fingerprint(train_or_none) -> str:
    content = json.dumps(train_or_none, sort_keys=True, ensure_ascii=True,
                         separators=(",", ":"), allow_nan=False).encode("ascii")
    return hashlib.sha256(content).hexdigest()


def baseline_fingerprint(train: dict) -> str:
    return legacy_fingerprint(train)


def _number(value, minimum=-math.inf, maximum=math.inf) -> bool:
    return (type(value) in (int, float) and minimum <= value <= maximum
            and (type(value) is int or math.isfinite(value)))


def _identifier(value) -> bool:
    return isinstance(value, str) and 0 < len(value) < 200


def _valid_station(city) -> bool:
    return (isinstance(city, dict) and _identifier(city.get("id")) and _identifier(city.get("countryID"))
            and _number(city.get("latitude"), -90, 90) and _number(city.get("longitude"), -180, 180))


def _valid_journey(journey, current) -> bool:
    if not isinstance(journey, dict) or not _identifier(journey.get("id")):
        return False
    origin, destination = journey.get("origin"), journey.get("destination")
    started, arrives = journey.get("startedAt"), journey.get("arrivesAt")
    reward, completed = journey.get("reward"), journey.get("completed")
    return (_valid_station(origin) and _valid_station(destination) and origin["id"] != destination["id"]
            and _number(started) and _number(arrives) and 1 <= arrives - started <= 3600
            and type(reward) is int and 0 <= reward <= 6 and type(completed) is bool
            and current is not None and current["id"] == (destination if completed else origin)["id"])


def validate(train: dict) -> None:
    if not isinstance(train, dict):
        raise TrainError("旅行列车存档格式无效。")
    amounts = (train.get("materials"), train.get("lifetimeMaterials"), train.get("cruiseCount"))
    levels, order, route = (train.get(key) for key in ("carriageLevels", "carriageOrder", "routeCityID"))
    if (not all(type(amount) is int and 0 <= amount <= LIMIT for amount in amounts)
            or amounts[0] > amounts[1] or not isinstance(levels, dict)
            or any(key not in CARRIAGES or type(level) is not int or not 0 <= level <= 4 for key, level in levels.items())
            or not isinstance(order, list) or any(not isinstance(key, str) or key not in CARRIAGES for key in order)
            or len(order) != len(set(order)) or not isinstance(route, str) or len(route) >= 200):
        raise TrainError("旅行列车的物资或车厢资料无效。")
    for category in CLAIMS:
        claimed = train.get(category)
        if (not isinstance(claimed, list) or not all(_identifier(key) for key in claimed)
                or len(claimed) != len(set(claimed))):
            raise TrainError("旅行列车的领奖记录无效。")
    current, journey = train.get("currentStation"), train.get("journey")
    last_cruise = train.get("lastCruiseAt")
    if ((current is not None and not _valid_station(current))
            or (journey is not None and not _valid_journey(journey, current))
            or (last_cruise is not None and not _number(last_cruise))):
        raise TrainError("旅行列车的站点或巡游存档无效。")


def _normalize(source) -> dict:
    train = fresh_train()
    if source is not None:
        if not isinstance(source, dict):
            raise TrainError("无法读取搞节奏的旅行列车存档。")
        train.update(deepcopy(source))
    for key in ("currentStation", "journey", "lastCruiseAt"):
        if train.get(key) is None:
            train.pop(key, None)
    validate(train)
    return train


def import_legacy(library: dict, record: dict) -> str:
    """Seed the receiver once, or advance an untouched receiver to a changed old save."""
    meta = record.get("meta", {})
    source = meta.get("train")
    if "train" in meta and not isinstance(source, dict):
        raise TrainError("无法读取搞节奏的旅行列车存档。")
    incoming = _normalize(source)
    fingerprint = legacy_fingerprint(source)
    baseline = baseline_fingerprint(incoming)
    previous = library.get("travelTrainMigration", {})
    fresh = fresh_train()
    live = library.get("travelTrain", fresh)
    accepted_fingerprint = previous.get("sourceTrainFingerprint")
    if fingerprint != accepted_fingerprint and (accepted_fingerprint is not None or incoming != fresh):
        unchanged_receiver = (baseline_fingerprint(live) == previous.get("receiverTrainBaselineFingerprint")
                              if accepted_fingerprint is not None else live == fresh)
        if not unchanged_receiver and live != incoming:
            library["travelTrainMigration"] = {
                **previous, "status": "conflict", "conflictingSourceTrainFingerprint": fingerprint,
            }
            return "conflict"
        library["travelTrain"] = incoming
    elif "travelTrain" not in library:
        library["travelTrain"] = incoming
    status = "empty" if source is None else "imported"
    library["travelTrainMigration"] = {
        "sourceTrainFingerprint": fingerprint, "receiverTrainBaselineFingerprint": baseline, "status": status,
    }
    return status


def _spot_key(value: float) -> str:
    digits = f"{value:.5f}"
    return "0.00000" if digits == "-0.00000" else digits


def _location(visit: dict, old_city: dict) -> tuple[str | None, dict | None]:
    latitude, longitude = visit.get("latitude"), visit.get("longitude")
    legacy = visit.get("legacy") or {}
    key = legacy.get("cityId")
    if not _number(latitude, -90, 90) or not _number(longitude, -180, 180):
        return key, None
    key = key or f"local:{_spot_key(latitude)},{_spot_key(longitude)}"
    station = {
        "id": key, "name": visit["title"], "english": old_city.get("english") or "",
        "aliases": old_city.get("aliases") or "", "countryID": legacy.get("countryId") or "LOCAL",
        "provinceID": old_city.get("provinceID") or "", "province": old_city.get("province") or "",
        "continent": old_city.get("continent") or "", "longitude": longitude, "latitude": latitude,
        "isCustom": bool(old_city.get("isCustom", not legacy)),
    }
    return key, station if _valid_station(station) else None


def _journal(library: dict) -> tuple[list[dict], dict]:
    archive = library.get("imports", {}).get("rhythmWindows", {})
    city_overrides = {city["id"]: city for city in archive.get("cities", [])}
    old_photos = {photo["sha256"]: key for key, photo in archive.get("assets", {}).items()}
    trip_ids = {trip["id"] for trip in archive.get("trips", [])}
    trip_ids.update(trip["id"] for trip in library["trips"])
    cities = _catalog()[0] if any((visit.get("legacy") or {}).get("cityId") for visit in library["footprints"]) else {}
    visits, stations = [], {}
    for visit in library["footprints"]:
        legacy = visit.get("legacy") or {}
        city_id = legacy.get("cityId")
        city_id, station = _location(visit, city_overrides.get(city_id, cities.get(city_id, {})))
        photos = legacy.get("photoIds")
        if photos is None:
            photos = [old_photos.get(asset["sha256"], "sha256:" + asset["sha256"]) for asset in visit["attachments"]]
        visits.append({
            "id": legacy.get("sourceId") or legacy.get("id") or visit["id"], "cityID": city_id,
            "photos": photos, "note": visit["notes"],
            "trips": [key for key in (legacy.get("tripId"), visit.get("tripId")) if key in trip_ids],
        })
        if station is not None:
            station = stations.setdefault(city_id, {**station, "count": 0, "visitIds": []})
            station["count"] += 1
            station["visitIds"].append(visit["id"])
    return visits, dict(sorted(stations.items()))


def _credit(train: dict, amount: int) -> None:
    gained = min(amount, LIMIT - train["lifetimeMaterials"])
    train["materials"] += gained
    train["lifetimeMaterials"] += gained


def _settle(train: dict, visits: list[dict]) -> None:
    claimed = {category: set(train[category]) for category in CLAIMS}
    levels = train["carriageLevels"]

    def claim(category, key, amount):
        if _identifier(key) and key not in claimed[category]:
            claimed[category].add(key)
            train[category].append(key)
            return amount
        return 0

    gained = 0
    for visit in visits:
        gained += claim("claimedVisitIDs", visit["id"], 1)
        gained += claim("claimedCityIDs", visit["cityID"], 2 + levels.get("observation", 0))
        if len(visit["note"].strip()) >= 4:
            gained += claim("claimedNoteIDs", visit["id"], 2 + levels.get("library", 0))
        for photo in visit["photos"]:
            gained += claim("claimedPhotoIDs", photo, 2 + levels.get("garden", 0))
        for trip in visit["trips"]:
            gained += claim("claimedTripIDs", trip, 3)
    _credit(train, gained)


def _snapshot(station: dict) -> dict:
    return {key: value for key, value in station.items() if key not in ("count", "visitIds")}


def _moving(train: dict) -> bool:
    journey = train.get("journey")
    return journey is not None and not journey["completed"]


def _prepare(train: dict, stations: dict) -> None:
    current = train.get("currentStation")
    if not current or (train.get("journey") is None and current["id"] not in stations and not train["cruiseCount"]):
        current = ((stations.get(train["routeCityID"]) if train["cruiseCount"] else None)
                   or next(iter(stations.values()), None))
        if current:
            train["currentStation"] = _snapshot(current)
        else:
            train.pop("currentStation", None)
    if not _moving(train):
        current_id = (current or {}).get("id")
        if train["routeCityID"] not in stations or train["routeCityID"] == current_id:
            train["routeCityID"] = next((key for key in stations if key != current_id), "")


def _arrive(train: dict, now: float) -> bool:
    if not _moving(train) or now < train["journey"]["arrivesAt"]:
        return False
    journey = train["journey"]
    journey["completed"] = True
    train["currentStation"] = deepcopy(journey["destination"])
    _credit(train, journey["reward"])
    train["cruiseCount"] = min(LIMIT, train["cruiseCount"] + 1)
    return True


def _distance(left: dict, right: dict) -> float:
    lat = math.radians(right["latitude"] - left["latitude"])
    lon = math.radians(right["longitude"] - left["longitude"])
    h = (math.sin(lat / 2) ** 2 + math.cos(math.radians(left["latitude"]))
         * math.cos(math.radians(right["latitude"])) * math.sin(lon / 2) ** 2)
    return 6371 * 2 * math.asin(math.sqrt(min(1, max(0, h))))


def _depart(train: dict, destination: dict | None, now: float) -> bool:
    origin = train.get("currentStation")
    if _moving(train) or not origin or not destination or origin["id"] == destination["id"]:
        return False
    levels = train["carriageLevels"]
    last = train.get("lastCruiseAt")
    reward_ready = last is None or now >= last + (24 - 2 * levels.get("sleeper", 0)) * 3600
    duration = min(600, max(120, 120 + _distance(origin, destination) / 8))
    train["journey"] = {
        "id": str(uuid.uuid4()).upper(), "origin": deepcopy(origin), "destination": _snapshot(destination),
        "startedAt": now, "arrivesAt": now + duration, "reward": 2 + levels.get("dining", 0) if reward_ready else 0,
        "completed": False,
    }
    if reward_ready:
        train["lastCruiseAt"] = now
    train["routeCityID"] = destination["id"]
    return True


def _upgrade(train: dict, carriage) -> bool:
    if not isinstance(carriage, str) or carriage not in CARRIAGES:
        raise TrainError("没有这节车厢。")
    level = train["carriageLevels"].get(carriage, 0)
    if level >= len(UPGRADE_COSTS) or train["materials"] < UPGRADE_COSTS[level]:
        return False
    train["materials"] -= UPGRADE_COSTS[level]
    train["carriageLevels"][carriage] = level + 1
    return True


def _reorder(train: dict, carriage, slot) -> bool:
    if not isinstance(carriage, str) or not train["carriageLevels"].get(carriage) or type(slot) is not int:
        raise TrainError("车厢位置无效。")
    order = [key for key in dict.fromkeys([*train["carriageOrder"], *CARRIAGES])
             if key != carriage and train["carriageLevels"].get(key)]
    order.insert(min(max(slot, 0), len(order)), carriage)
    train["carriageOrder"] = order
    return True


def _cocoa(now) -> float:
    unix_time = time.time() if now is None else now.timestamp() if isinstance(now, datetime) else now
    if not _number(unix_time):
        raise TrainError("列车时间无效。")
    return unix_time - COCOA_EPOCH


def view(library: dict) -> dict:
    """Build the private host's selected train and station payload for the UI."""
    _, stations = _journal(library)
    return {"train": deepcopy(library.get("travelTrain", fresh_train())), "stations": list(stations.values())}


def apply(library: dict, action: str, args: dict | None, now=None) -> bool:
    """Apply an action to the receiver's train. The caller commits the library atomically."""
    if args is None:
        args = {}
    if not isinstance(args, dict):
        raise TrainError("旅行列车操作格式无效。")
    visits, stations = _journal(library)
    train = deepcopy(library.get("travelTrain", fresh_train()))
    moment = _cocoa(now)
    if action in ("depart", "sync"):
        _settle(train, visits)
        arrived = _arrive(train, moment)
        _prepare(train, stations)
    if action == "sync":
        changed = arrived
    elif action == "depart":
        destination = args.get("destinationID", args.get("destination")) or train["routeCityID"]
        changed = isinstance(destination, str) and _depart(train, stations.get(destination), moment)
    elif action == "arrive":
        changed = _arrive(train, moment)
        if changed:
            _prepare(train, stations)
    elif action == "upgrade":
        changed = _upgrade(train, args.get("carriage"))
    elif action == "reorder":
        changed = _reorder(train, args.get("carriage"), args.get("slot"))
    elif action == "route":
        destination = args.get("destinationID", args.get("destination", ""))
        current_id = (train.get("currentStation") or {}).get("id")
        changed = (not _moving(train) and isinstance(destination, str)
                   and (not destination or (destination in stations and destination != current_id)))
        if changed:
            train["routeCityID"] = destination
    else:
        raise TrainError("无法识别旅行列车操作。")
    validate(train)
    library["travelTrain"] = train
    return changed

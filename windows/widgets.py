"""The standalone footprint map card for the GaoXingCheng tray."""

from __future__ import annotations

import gzip
import json
import math
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
import threading
import tkinter as tk
from tkinter import ttk

ATLAS_PREFIX = "globalThis.GaoFootprintAtlas = "
CATALOG = Path(__file__).with_name("assets") / "cities.json.gz"
PAPER, PANEL, INK, MUTED = "#ebe0bd", "#fcf9ed", "#3d352b", "#74634a"
LAND, VISITED, COAST, MARKER, HOME = "#d8cfae", "#b88250", "#a99b7f", "#653e22", "#2c645b"


@dataclass(frozen=True)
class Place:
    id: str
    country: str
    province: str
    coordinates: tuple[float, float] | None


@dataclass(frozen=True)
class Snapshot:
    visits: int
    places: tuple[Place, ...]
    countries: frozenset[str]
    continents: int
    china: int
    china_units: int
    china_total: int
    home: tuple[str, Place] | None


def _project(lon, lat, scope):
    if scope == "china":
        n = (math.sin(math.radians(25)) + math.sin(math.radians(47))) / 2
        c = math.cos(math.radians(25)) ** 2 + 2 * n * math.sin(math.radians(25))
        theta = n * math.radians(lon - 105)
        radius = math.sqrt(c - 2 * n * math.sin(math.radians(lat))) / n
        return 100 * radius * math.sin(theta), 100 * (radius * math.cos(theta) - math.sqrt(c) / n)
    p2 = math.radians(lat) ** 2
    p4 = p2 * p2
    return (lon * (0.8707 - 0.131979 * p2 + p4 * (-0.013791 + p4 * (0.003971 * p2 - 0.001529 * p4))),
            -lat * (1.007226 + p2 * (0.015085 + p4 * (-0.044475 + 0.028874 * p2 - 0.005916 * p4))))


def _bounds(points):
    x, y = zip(*points)
    return min(x), min(y), max(x), max(y)


def _parts(ring):
    piece = []
    for lon, lat in ring:
        if piece and abs(lon - piece[-1][0]) > 180:
            if len(piece) >= 3:
                yield piece
            piece = []
        piece.append((lon, lat))
    if len(piece) >= 3:
        yield piece


def _bin(coordinate):
    return math.floor(coordinate / 10)


def _contains(ring, lon, lat):
    inside = False
    x1, y1 = ring[-1]
    for x2, y2 in ring:
        if (y1 > lat) != (y2 > lat) and lon < (x2 - x1) * (lat - y1) / (y2 - y1) + x1:
            inside = not inside
        x1, y1 = x2, y2
    return inside


class Atlas:
    def __init__(self, datum):
        self.shapes = {}
        self.bounds = {}
        self.index = {}
        for scope in ("world", "china"):
            index = defaultdict(list)
            shapes = []
            for region in datum[scope]:
                identifier = region["countryID"] if scope == "world" else region["id"]
                for ring in region["rings"]:
                    for part in _parts(ring):
                        west, south, east, north = _bounds(part)
                        for bx in range(_bin(west), _bin(east) + 1):
                            for by in range(_bin(south), _bin(north) + 1):
                                index[bx, by].append((identifier, part, (west, south, east, north)))
                        shapes.append((identifier, [_project(*point, scope) for point in part]))
            self.index[scope] = index
            self.shapes[scope] = shapes
            self.bounds[scope] = _bounds(point for _, ring in shapes for point in ring)

    @classmethod
    def load(cls, path):
        source = path.read_text(encoding="utf-8").strip()
        if not source.startswith(ATLAS_PREFIX) or not source.endswith(";"):
            raise ValueError("无法读取足迹地图资源。")
        return cls(json.loads(source[len(ATLAS_PREFIX):-1]))

    def region(self, coordinates, scope):
        lon, lat = coordinates
        matches = set()
        for identifier, ring, (west, south, east, north) in self.index[scope].get((_bin(lon), _bin(lat)), ()):
            if west <= lon <= east and south <= lat <= north and _contains(ring, lon, lat):
                matches.symmetric_difference_update((identifier,))
        return next(iter(matches)) if len(matches) == 1 else ""


def _coordinates(visit):
    lon, lat = visit.get("longitude"), visit.get("latitude")
    if type(lon) in {float, int} and type(lat) in {float, int} and -180 <= lon <= 180 and -90 <= lat <= 90:
        return lon, lat
    return None


def _catalog(path):
    with gzip.open(path, "rt", encoding="utf-8") as handle:
        data = json.load(handle)
    continents = {row["id"]: row["continent"] for row in data["countries"]}
    cities = {row["id"]: (row["countryID"], row.get("provinceID", "")) for row in data["cities"]}
    return continents, cities


def footprint_snapshot(library, atlas, catalog):
    countries_by_id, cities = catalog
    rows = library["footprints"]
    places = {}
    for visit in rows:
        legacy = visit.get("legacy") or {}
        city_id = visit.get("cityId") or legacy.get("cityId")
        key = city_id or (visit["title"] + "|" + (visit.get("address") or "")).lower()
        previous = places.get(key)
        coords = _coordinates(visit)
        if previous and (previous.coordinates or not coords):
            continue
        country, province = cities.get(city_id, ("", ""))
        country = visit.get("countryId") or legacy.get("countryId") or country or (atlas.region(coords, "world") if coords else "")
        province = visit.get("provinceId") or legacy.get("provinceId") or province
        if not province and coords and country == "CHN":
            province = atlas.region(coords, "china")
        places[key] = Place(key, country, province, coords)
    countries = frozenset(place.country for place in places.values() if place.country and place.country != "ATA")
    continents = {countries_by_id[country] for country in countries if countries_by_id.get(country)}
    home = None
    residence = library.get("footprintHome")
    if isinstance(residence, dict) and residence.get("name") and (coords := _coordinates(residence)):
        country = residence.get("countryID") or atlas.region(coords, "world")
        home = residence["name"], Place(residence.get("id", ""), country, residence.get("provinceID", ""), coords)
    return Snapshot(len(rows), tuple(places.values()), countries, len(continents),
                    sum(place.country == "CHN" for place in places.values()),
                    sum(cities.get(place.id, ("", ""))[0] == "CHN" for place in places.values()),
                    sum(country == "CHN" for country, _ in cities.values()), home)


class FootprintWidget:
    """Keep Tk on the same worker thread for the entire widget lifetime."""

    def __init__(self, library, atlas_path, icon_path, open_map):
        self.library = library
        self.atlas_path = Path(atlas_path)
        self.icon_path = Path(icon_path)
        self.open_map = open_map
        self.requested = threading.Event()
        self.stopped = threading.Event()
        self.lock = threading.Lock()
        self.thread = None

    def show(self):
        with self.lock:
            if self.stopped.is_set():
                return
            self.requested.set()
            if self.thread is None or not self.thread.is_alive():
                self.thread = threading.Thread(target=self._run, name="GaoXingChengWidgets", daemon=True)
                self.thread.start()

    def close(self):
        with self.lock:
            self.stopped.set()
        if self.thread is not None and self.thread is not threading.current_thread():
            self.thread.join(timeout=2)

    def _run(self):
        root = tk.Tk()
        try:
            root.withdraw()
            widget = _MapWidget(root, self)
            widget.run()
        finally:
            root.destroy()


class _MapWidget:
    def __init__(self, root, owner):
        self.root = root
        self.owner = owner
        self.atlas = self.catalog = self.snapshot = self.last_file = None
        self.visible = False
        self.scope = tk.StringVar(master=root, value="world")
        self.counts = tk.StringVar(master=root, value="")
        root.title("搞行程 · 点亮地图")
        root.configure(background=PANEL)
        root.attributes("-toolwindow", True)
        root.protocol("WM_DELETE_WINDOW", self.hide)
        try:
            root.iconbitmap(default=owner.icon_path.as_posix())
        except tk.TclError:
            pass
        root.minsize(self.px(420), self.px(285))
        root.geometry(f"{self.px(520)}x{self.px(345)}")
        body = tk.Frame(root, background=PANEL, padx=self.px(14), pady=self.px(12))
        body.pack(fill="both", expand=True)
        tk.Label(body, text="点亮地图", background=PANEL, foreground=INK,
                 font=("Microsoft YaHei UI", 14, "bold"), anchor="w").pack(fill="x")
        tk.Label(body, textvariable=self.counts, background=PANEL, foreground=MUTED,
                 font=("Microsoft YaHei UI", 9), anchor="w", justify="left", wraplength=self.px(375)).pack(fill="x", pady=(0, self.px(6)))
        self.canvas = tk.Canvas(body, background=PAPER, borderwidth=0, highlightthickness=0, cursor="hand2")
        self.canvas.pack(fill="both", expand=True)
        self.canvas.bind("<Configure>", self.draw)
        self.canvas.bind("<ButtonRelease-1>", lambda event: self.open())
        actions = ttk.Frame(body)
        actions.pack(fill="x", pady=(self.px(8), 0))
        for value, label in (("world", "世界"), ("china", "中国")):
            ttk.Radiobutton(actions, text=label, value=value, variable=self.scope, command=self.draw).pack(side="left")
        ttk.Button(actions, text="打开足迹地图", command=self.open).pack(side="right")

    def px(self, size):
        return max(1, round(size * self.root.winfo_fpixels("1i") / 96))

    def run(self):
        self.tick()
        self.root.mainloop()

    def tick(self):
        if self.owner.stopped.is_set():
            self.root.quit()
            return
        if self.owner.requested.is_set():
            self.owner.requested.clear()
            self.visible = True
            self.root.deiconify()
            self.root.lift()
        if self.visible:
            self.refresh()
        self.root.after(240, self.tick)

    def hide(self):
        self.visible = False
        self.root.withdraw()

    def open(self):
        self.owner.open_map(self.scope.get())

    def refresh(self):
        try:
            library_file = self.owner.library.path
            stat = library_file.stat() if library_file.exists() else None
            file = (stat.st_ino, stat.st_size, stat.st_mtime_ns) if stat else None
            if file is not None and self.last_file == file:
                return
            data = self.owner.library.read()
            if self.atlas is None:
                self.atlas = Atlas.load(self.owner.atlas_path)
            if self.catalog is None:
                self.catalog = _catalog(CATALOG)
            self.snapshot = footprint_snapshot(data, self.atlas, self.catalog)
            self.last_file = file
        except (OSError, ValueError):
            self.last_file = None
            self.snapshot = None
            self.counts.set("当前无法读取足迹资料。")
        else:
            item = self.snapshot
            counts = (f"{len(item.places)} 个地点 · {len(item.countries)} 个国家或地区 · {item.continents} 个大洲"
                      f"\n中国地点 {item.china} · 城市图鉴 {item.china_units}/{item.china_total}")
            if item.home:
                counts += f" · 常驻 {item.home[0]}"
            if not item.visits:
                counts = "打开足迹地图，记录第一次到访。"
            self.counts.set(counts)
        self.draw()

    def draw(self, _event=None):
        board = self.canvas
        board.delete("all")
        width, height = board.winfo_width(), board.winfo_height()
        if self.atlas is None or width < 2 or height < 2:
            return
        scope = self.scope.get()
        west, north, east, south = self.atlas.bounds[scope]
        scale = min(max(1, width - self.px(14)) / (east - west), max(1, height - self.px(14)) / (south - north))
        center_x = width / 2 - scale * (east + west) / 2
        center_y = height / 2 - scale * (south + north) / 2
        item = self.snapshot
        lit = set() if item is None else (item.countries if scope == "world" else {place.province for place in item.places if place.province})

        def pixel(point):
            return center_x + point[0] * scale, center_y + point[1] * scale

        for identifier, ring in self.atlas.shapes[scope]:
            board.create_polygon(*(coordinate for point in ring for coordinate in pixel(point)),
                                 fill=VISITED if identifier in lit else LAND, outline=COAST, width=1)
        if item is None:
            return
        markers = {(place.coordinates, False) for place in item.places
                   if place.coordinates and (scope == "world" or place.country == "CHN")}
        if item.home and (scope == "world" or item.home[1].country == "CHN"):
            markers.add((item.home[1].coordinates, True))
        plotted = set()
        for coordinates, is_home in sorted(markers, key=lambda marker: marker[1]):
            x, y = pixel(_project(*coordinates, scope))
            grid = (round(x / 4), round(y / 4))
            radius = self.px(4 if is_home else 2.5)
            if 0 <= x <= width and 0 <= y <= height and (is_home or grid not in plotted):
                board.create_oval(x - radius, y - radius, x + radius, y + radius,
                                  fill=HOME if is_home else MARKER, outline=PANEL, width=1)
                plotted.add(grid)

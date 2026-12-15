#!/usr/bin/env python3
"""Builds Contour/Engine/TransitData.swift: the offline rail and subway index used to name the line a trip rode
(issue #9) and as corridor evidence for the transport classifier.

Route relations (train, subway, light rail, monorail, tram) inside a fixed Greater Tokyo box come from Overpass.
Only that box is sent; nothing about anyone's own trips. Each line keeps its English and local names, its track
simplified to 12 m (Google encoded polylines) and its stations. The response is cached in the given folder, so
running it again is offline and gives the same file.

Geometry and names © OpenStreetMap contributors, available under the Open Database Licence (ODbL).

Usage: python3 -I scripts/build_transit_index.py [cache folder, default /tmp/contour-osm]
"""
import hashlib
import json
import math
import os
import sys
import time
import unicodedata
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Contour", "Engine", "TransitData.swift")
CACHE = sys.argv[1] if len(sys.argv) > 1 else "/tmp/contour-osm"
AGENT = {"User-Agent": "contour-transit-builder/1.0"}
OVERPASS = ["https://overpass-api.de/api/interpreter", "https://overpass.private.coffee/api/interpreter",
            "https://maps.mail.ru/osm/tools/overpass/api/interpreter"]
# Greater Tokyo: Tokyo, Kanagawa's east, Saitama's south, Chiba's west (south, west, north, east).
BOX = (35.30, 139.10, 36.05, 140.25)
TOLERANCE = 12.0
KINDS = {"train": "train", "light_rail": "train", "subway": "subway", "monorail": "monorail", "tram": "tram"}


def overpass(query, cache_name):
    path = os.path.join(CACHE, cache_name)
    if os.path.exists(path):
        return json.load(open(path))
    last = None
    for attempt in range(4):
        for url in OVERPASS:
            try:
                req = urllib.request.Request(url, data=urllib.parse.urlencode({"data": query}).encode(),
                                             headers=AGENT)
                raw = urllib.request.urlopen(req, timeout=600).read()
                data = json.loads(raw)
                if data.get("remark"):
                    raise ValueError(data["remark"])
                os.makedirs(CACHE, exist_ok=True)
                json.dump(data, open(path, "w"))
                time.sleep(1.5)  # be gentle with the public servers
                return data
            except Exception as err:  # busy or timed out: the next server, then a pause and again
                last = err
        time.sleep(20 * (attempt + 1))
    raise SystemExit(f"Overpass failed for {cache_name}: {last}")


def fetch_relations():
    """The route relations in the box: their ids and tags first (small), then their geometry in batches."""
    s, w, n, e = BOX
    listing = overpass(f"""[out:json][timeout:300];
relation["type"="route"]["route"~"^(train|subway|light_rail|monorail|tram)$"]({s},{w},{n},{e});
out tags;""", "transit-list.json")
    ids = sorted(el["id"] for el in listing.get("elements", []))
    print(f"{len(ids)} route relations", flush=True)
    elements = []
    for k in range(0, len(ids), 12):
        batch = ids[k:k + 12]
        data = overpass(f"""[out:json][timeout:300];
relation(id:{",".join(map(str, batch))});
out geom;""", f"transit-geom-{batch[0]}-{batch[-1]}.json")
        elements += data.get("elements", [])
        print(f"  {min(k + 12, len(ids))}/{len(ids)}", flush=True)
    return {"elements": elements}


def station_tags(refs):
    """out geom embeds stop coordinates but not tags. Fetch each stop once, with its named stop area."""
    ids = sorted(refs)
    tags = {}
    for i in range(0, len(ids), 750):
        batch = ",".join(map(str, ids[i:i + 750]))
        key = hashlib.sha256(batch.encode()).hexdigest()[:16]
        data = overpass(f"""[out:json][timeout:180];
node(id:{batch})->.stops;
.stops out tags;
rel(bn.stops)["public_transport"="stop_area"]["name"];
out body;""", f"transit-stops-{key}.json")
        for element in data["elements"]:
            t = element.get("tags", {})
            if element["type"] == "node" and (t.get("name") or t.get("name:ja") or t.get("name:en")):
                tags[element["id"]] = t
            elif element["type"] == "relation":
                for m in element["members"]:
                    if m["type"] == "node" and m["ref"] in refs:
                        tags.setdefault(m["ref"], t)
    return tags


def meters(a, b):
    lat = math.radians((a[0] + b[0]) / 2)
    return math.hypot((b[0] - a[0]) * 111_320, (b[1] - a[1]) * 111_320 * math.cos(lat))


def simplify(points, tolerance):
    if len(points) <= 2:
        return points
    lat0 = math.radians(points[0][0])
    xy = [((p[1] - points[0][1]) * 111_320 * math.cos(lat0), (p[0] - points[0][0]) * 111_320) for p in points]
    keep = [False] * len(points)
    keep[0] = keep[-1] = True
    stack = [(0, len(points) - 1)]
    while stack:
        s, e = stack.pop()
        if e <= s + 1:
            continue
        ax, ay = xy[s]
        bx, by = xy[e]
        dx, dy = bx - ax, by - ay
        length2 = dx * dx + dy * dy
        best, index = 0.0, s
        for i in range(s + 1, e):
            px, py = xy[i]
            t = 0 if length2 == 0 else max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / length2))
            d = math.hypot(px - (ax + t * dx), py - (ay + t * dy))
            if d > best:
                best, index = d, i
        if best > tolerance:
            keep[index] = True
            stack += [(s, index), (index, e)]
    return [p for p, k in zip(points, keep) if k]


def encode(points):
    out, last_lat, last_lon = [], 0, 0
    for lat, lon in points:
        ilat, ilon = round(lat * 1e5), round(lon * 1e5)
        for value in (ilat - last_lat, ilon - last_lon):
            v = ~(value << 1) if value < 0 else value << 1
            while v >= 0x20:
                out.append(chr((0x20 | (v & 0x1F)) + 63))
                v >>= 5
            out.append(chr(v + 63))
        last_lat, last_lon = ilat, ilon
    return "".join(out)


def chain(ways):
    """Joins ways that share end points into as few polylines as possible."""
    pieces = [list(w) for w in ways if len(w) >= 2]
    joined = True
    while joined:
        joined = False
        for i in range(len(pieces)):
            for j in range(len(pieces)):
                if i == j or not pieces[i] or not pieces[j]:
                    continue
                a, b = pieces[i], pieces[j]
                if meters(a[-1], b[0]) < 1:
                    pieces[i] = a + b[1:]
                elif meters(a[-1], b[-1]) < 1:
                    pieces[i] = a + b[-2::-1]
                elif meters(a[0], b[-1]) < 1:
                    pieces[i] = b + a[1:]
                elif meters(a[0], b[0]) < 1:
                    pieces[i] = b[::-1] + a[1:]
                else:
                    continue
                pieces[j] = []
                joined = True
        pieces = [p for p in pieces if p]
    return pieces


def clean(text):
    return " ".join((text or "").replace("\t", " ").replace(";", ",").split())


def add_members(line, rel):
    for m in rel.get("members", []):
        if m.get("type") == "way" and m.get("role", "") in ("", "forward", "backward") and m.get("geometry"):
            line["ways"][m["ref"]] = [(g["lat"], g["lon"]) for g in m["geometry"]]
        elif m.get("type") == "node" and m.get("role", "").startswith("stop") and "lat" in m:
            line["stations"].setdefault(m["ref"], (m["lat"], m["lon"]))


class TrackIndex:
    """Track segments in ~100 m cells, to ask how much of another track runs along them (within 25 m)."""

    CELL = 100.0

    def __init__(self, ways):
        self.cells = {}
        for way in ways:
            for a, b in zip(way, way[1:]):
                for key in self._cells(a, b):
                    self.cells.setdefault(key, []).append((a, b))

    def _key(self, p):
        return (int(p[0] * 111_320 // self.CELL), int(p[1] * 90_000 // self.CELL))

    def _cells(self, a, b):
        ka, kb = self._key(a), self._key(b)
        return [(y, x) for y in range(min(ka[0], kb[0]) - 1, max(ka[0], kb[0]) + 2)
                for x in range(min(ka[1], kb[1]) - 1, max(ka[1], kb[1]) + 2)]

    def near(self, p, limit=25.0):
        lat = math.radians(p[0])
        for a, b in self.cells.get(self._key(p), []):
            ax, ay = (a[1] - p[1]) * 111_320 * math.cos(lat), (a[0] - p[0]) * 111_320
            bx, by = (b[1] - p[1]) * 111_320 * math.cos(lat), (b[0] - p[0]) * 111_320
            dx, dy = bx - ax, by - ay
            l2 = dx * dx + dy * dy
            t = 0 if l2 == 0 else max(0, min(1, -(ax * dx + ay * dy) / l2))
            if math.hypot(ax + t * dx, ay + t * dy) <= limit:
                return True
        return False

    def uncovered(self, ways, minimum):
        """The stretches of these ways that no indexed track runs along, each at least `minimum` metres."""
        out = []
        for way in ways:
            run = []
            for a, b in zip(way, way[1:]):
                mid = ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
                if self.near(a) and self.near(mid) and self.near(b):
                    if run:
                        out.append(run)
                    run = []
                    continue
                run = run + [b] if run else [a, b]
            if run:
                out.append(run)
        return [r for r in out if sum(meters(p, q) for p, q in zip(r, r[1:])) >= minimum]

    def covered_share(self, ways):
        total = covered = 0.0
        for way in ways:
            for a, b in zip(way, way[1:]):
                d = meters(a, b)
                steps = max(1, int(d // 20))
                for k in range(steps):
                    f = (k + 0.5) / steps
                    p = (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f)
                    total += d / steps
                    covered += d / steps if self.near(p) else 0
        return covered / total if total else 1.0


# Service words at the end of a route relation's name: one physical line carries locals, rapids and expresses,
# and OSM keeps a relation for each. They are folded into the line, so one track has one name.
SERVICE_EN = {"local", "rapid", "express", "semi-express", "semi", "section", "commuter", "special", "limited",
              "ltd", "ltd.exp", "exp", "comm", "comm.exp", "haneda", "airport", "liner", "through", "service",
              "eastbound", "westbound", "northbound", "southbound", "inner", "outer"}
SERVICE_JA = {"各駅停車", "各停", "普通", "快速急行", "快速特急", "快速", "急行", "準急", "区間準急", "通勤準急",
              "通勤急行", "通勤快速", "特急", "特別快速", "通勤特快", "特快", "中央特快", "青梅特快", "快特",
              "エアポート快特", "アクセス特急", "エアポート急行", "ライナー", "直通"}
COMPOSITE = ("&", "＆", "/", "・", "→", "直通", " - ", "Bypass", "bypass")
# OSM spellings that would otherwise be a second name for one line.
ALIASES = {"Sotestu": "Sotetsu", "Noda Line": "Tobu Urban Park Line"}


def ascii_name(text):
    """English names without macrons ("Ōedo" → "Oedo"), as the operators write them, so one line has one name."""
    folded = unicodedata.normalize("NFKD", text)
    folded = "".join(c for c in folded if not unicodedata.combining(c))
    for wrong, right in ALIASES.items():
        folded = folded.replace(wrong, right)
    return folded


def strip_service(name, words, is_line):
    """The line's own name without trailing service words, or None when nothing line-like would be left
    ("JR Narita Express" is a train service, not a line)."""
    tokens = name.split()
    had = False
    while tokens and tokens[-1].lower().rstrip(".") in words:
        tokens.pop()
        had = True
    rest = " ".join(tokens)
    if not had:
        return name, False
    return (rest, True) if rest and is_line(rest) else (None, True)


def is_line_en(text):
    return any(t.lower() in ("line", "lines", "monorail") for t in text.split())


def is_line_ja(text):
    return any(k in text for k in ("線", "モノレール", "鉄道", "新交通"))


# Passenger services with their own relation names. Keep the usual coverage check for through trains
# (in particular Odoriko) so they cannot add a second name to other lines' tracks.
SERVICE_LINES = {
    "Nozomi": ("Tokaido Shinkansen", "東海道新幹線"),
    "Kodama": ("Tokaido Shinkansen", "東海道新幹線"),
    "Hakutaka": ("Hokuriku Shinkansen", "北陸新幹線"),
    "Kagayaki": ("Hokuriku Shinkansen", "北陸新幹線"),
    "Asama": ("Hokuriku Shinkansen", "北陸新幹線"),
    "Tanigawa": ("Joetsu Shinkansen", "上越新幹線"),
    "Toki": ("Joetsu Shinkansen", "上越新幹線"),
    "JR Shinkansen": ("Tohoku Shinkansen", "東北新幹線"),
    "Odoriko": ("JR Tokaido Main Line", "JR東海道本線"),
}
EXCLUDED = {"京葉臨海鉄道臨海本線", "神奈川臨海鉄道本牧線", "神奈川臨海鉄道浮島線", "西武安比奈線",
            "相鉄厚木線", "Western River Railway", "Taiyo-No-Megumi Railway Park Line", "Echo Lift"}


def main():
    data = fetch_relations()
    relations = []
    for rel in data.get("elements", []):
        tags = rel.get("tags", {})
        kind = KINDS.get(tags.get("route"))
        if not kind:
            continue
        local = clean(tags.get("name:ja") or tags.get("name"))
        english = ascii_name(clean(tags.get("name:en") or ""))
        # A route relation's name often carries its direction ("Odakyu Line: Shinjuku => Odawara"); keep the line.
        for sep in (":", "（", "("):
            if sep in english:
                english = english.split(sep)[0].strip()
            if sep in local:
                local = local.split(sep)[0].strip()
        en, en_service = strip_service(english, SERVICE_EN, is_line_en) if english else ("", False)
        ja, ja_service = strip_service(local, SERVICE_JA, is_line_ja) if local else ("", False)
        composite = any(c in (en or english) for c in COMPOSITE) or any(c in (ja or local) for c in COMPOSITE) \
            or "lines" in (en or english).lower().split()
        # A through service or a named train ("JR Narita Express", "Keisei Skyliner") runs over other lines'
        # track: it keeps only the track no real line covers (decided below).
        named_train = (not is_line_en(en or english)) if english else (not is_line_ja(ja or local))
        service = composite or named_train or (english and en is None) or (not english and local and ja is None)
        relations.append({"kind": kind, "en": en or english, "ja": ja or local, "service": service, "rel": rel})
    # Relations named only in Japanese take the English name other relations give the same line.
    english_for = {}
    for r in relations:
        if r["en"] and r["ja"] and not r["service"]:
            english_for.setdefault((r["kind"], r["ja"]), r["en"])
    lines = {}
    services = []
    for r in relations:
        name = r["en"] or english_for.get((r["kind"], r["ja"])) or r["ja"]
        if not name or name in EXCLUDED or r["ja"] in EXCLUDED:
            continue
        local = r["ja"] if r["ja"] != name else ""
        if name in SERVICE_LINES:
            name, local = SERVICE_LINES[name]
        elif name.startswith("JR中央線・青梅線 立川"):
            name, local = "JR Ome Line", "JR青梅線"
        elif name == "Tokyu Setagaya Line":
            local = "東急電鉄世田谷線"
        if r["service"]:
            services.append((r, name, local))
            continue
        add_members(lines.setdefault((r["kind"], name), {"kind": r["kind"], "name": name, "local": local,
                                                          "ways": {}, "stations": {}}), r["rel"])
    # Stationless tracks (including freight and duplicate relations) must not mask passenger services.
    lines = {key: line for key, line in lines.items() if line["stations"]}
    # Services: dropped when real lines already cover 80 % of their track, otherwise they keep only the track
    # no line covers (a branch only they name), so one track never carries two names.
    index = TrackIndex([w for line in lines.values() for w in line["ways"].values()])
    dropped = 0
    for r, name, local in services:
        probe = {"ways": {}, "stations": {}}
        add_members(probe, r["rel"])
        ways = list(probe["ways"].values())
        if index.covered_share(ways) >= 0.8:
            dropped += 1
            continue
        own = index.uncovered(ways, minimum=300)
        if not own:
            dropped += 1
            continue
        line = lines.setdefault((r["kind"], name), {"kind": r["kind"], "name": name, "local": local,
                                                    "ways": {}, "stations": {}})
        for k, piece in enumerate(own):
            line["ways"][f"{r['rel']['id']}-{k}"] = piece
        for k, v in probe["stations"].items():
            line["stations"].setdefault(k, v)
    print(f"{len(relations)} relations -> {len(lines)} lines ({len(services)} services, {dropped} covered by lines)")
    named_nodes = station_tags({ref for line in lines.values() for ref in line["stations"]})
    unnamed = set()
    rows = []
    stations_total = 0
    for (kind, name), line in sorted(lines.items(), key=lambda kv: (kv[0][0], kv[0][1])):
        paths = [simplify(p, TOLERANCE) for p in chain(line["ways"].values())]
        paths = [p for p in paths if len(p) >= 2 and sum(meters(a, b) for a, b in zip(p, p[1:])) > 200]
        if not paths or not line["stations"]:
            continue
        stops = []
        for ref, (lat, lon) in line["stations"].items():
            if ref not in named_nodes:
                unnamed.add(ref)
                continue
            if any(meters((lat, lon), (s[0], s[1])) < 150 for s in stops):
                continue
            tags = named_nodes.get(ref, {})
            stops.append((lat, lon, clean(tags.get("name:en") or ""), clean(tags.get("name:ja") or tags.get("name") or "")))
        if not stops:
            print(f"Skipping {name}: no named stops")
            continue
        stations_total += len(stops)
        rows.append("\t".join([
            kind, name, line["local"], " ".join(encode(p) for p in paths), encode([(s[0], s[1]) for s in stops]),
            ";".join(s[2] for s in stops), ";".join(s[3] for s in stops),
        ]))
    print(f"{len(unnamed)} stop nodes without a name or named stop area")
    if not rows:
        raise SystemExit("No passenger lines with named stops")
    body = "\n".join(rows)
    with open(OUT, "w") as f:
        f.write(f'''import Foundation

// Generated by scripts/build_transit_index.py. Do not edit by hand.
// Rail, subway, monorail and tram lines in Greater Tokyo with their stations.
// Geometry and names © OpenStreetMap contributors, available under the Open Database Licence (ODbL).

/// The bundled transit lines: {len(rows)} lines, {stations_total} stations, track simplified to {int(TOLERANCE)} m.
enum TransitData {{
    /// Decodes the table below (one line per row; tab-separated: kind, name, local name, encoded paths separated
    /// by spaces, encoded station points, English and local station names separated by semicolons).
    static func lines() -> [TransitLine] {{
        table.split(separator: "\\n").enumerated().compactMap {{ index, row in
            let f = row.split(separator: "\\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7, let kind = TransitLine.Kind(rawValue: f[0]) else {{ return nil }}
            let points = Geo.decodePolyline(f[4])
            let english = f[5].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            let local = f[6].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            let stations = points.enumerated().map {{ i, p in
                let en = i < english.count ? english[i] : "", ja = i < local.count ? local[i] : ""
                return TransitStation(name: en.isEmpty ? ja : en, localName: ja.isEmpty ? nil : ja, point: p)
            }}
            return TransitLine(id: index + 1, name: f[1], localName: f[2].isEmpty ? nil : f[2], kind: kind,
                               paths: f[3].split(separator: " ").map {{ Geo.decodePolyline(String($0)) }},
                               stations: stations)
        }}
    }}

    private static let table = #"""
{body}
"""#
}}
''')
    size = os.path.getsize(OUT)
    print(f"{len(rows)} lines, {stations_total} stations, {size / 1024:.0f} KB -> {OUT}")


if __name__ == "__main__":
    main()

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
import json
import math
import os
import sys
import time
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


def main():
    data = fetch_relations()
    lines = {}
    for rel in data.get("elements", []):
        tags = rel.get("tags", {})
        kind = KINDS.get(tags.get("route"))
        if not kind:
            continue
        local = clean(tags.get("name:ja") or tags.get("name"))
        english = clean(tags.get("name:en") or "")
        # A route relation's name often carries its direction ("Odakyu Line: Shinjuku => Odawara"); keep the line.
        for sep in (":", "（", "("):
            if sep in english:
                english = english.split(sep)[0].strip()
            if sep in local:
                local = local.split(sep)[0].strip()
        name = english or local
        if not name:
            continue
        key = (kind, name)
        line = lines.setdefault(key, {"kind": kind, "name": name, "local": local if local != name else "",
                                      "ways": {}, "stations": {}})
        for m in rel.get("members", []):
            if m.get("type") == "way" and m.get("role", "") in ("", "forward", "backward") and m.get("geometry"):
                line["ways"][m["ref"]] = [(g["lat"], g["lon"]) for g in m["geometry"]]
            elif m.get("type") == "node" and m.get("role", "").startswith("stop") and "lat" in m:
                line["stations"].setdefault(m["ref"], (m["lat"], m["lon"]))
    # Station names come from stop nodes' own tags when Overpass gives them; otherwise the nearest named node.
    named_nodes = {}
    for rel in data.get("elements", []):
        for m in rel.get("members", []):
            if m.get("type") == "node" and m.get("tags", {}).get("name"):
                named_nodes[m["ref"]] = m["tags"]
    rows = []
    stations_total = 0
    for (kind, name), line in sorted(lines.items(), key=lambda kv: (kv[0][0], kv[0][1])):
        paths = [simplify(p, TOLERANCE) for p in chain(line["ways"].values())]
        paths = [p for p in paths if len(p) >= 2 and sum(meters(a, b) for a, b in zip(p, p[1:])) > 200]
        if not paths:
            continue
        stops = []
        for ref, (lat, lon) in line["stations"].items():
            if any(meters((lat, lon), (s[0], s[1])) < 150 for s in stops):
                continue
            tags = named_nodes.get(ref, {})
            stops.append((lat, lon, clean(tags.get("name:en") or ""), clean(tags.get("name") or "")))
        stations_total += len(stops)
        rows.append("\t".join([
            kind, name, line["local"], " ".join(encode(p) for p in paths), encode([(s[0], s[1]) for s in stops]),
            ";".join(s[2] for s in stops), ";".join(s[3] for s in stops),
        ]))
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

#!/usr/bin/env python3
"""Builds Contour/Engine/DemoRoutes.swift: real paths for the demo days, taken from OpenStreetMap.

Streets and footpaths come from OSRM (routing.openstreetmap.de: foot, bike and car profiles); the Yamanote line and
the Happo-one gondola, chairlift and pistes come from Overpass. Only the demo's public landmark coordinates are sent.
Responses are cached in the given folder, so running it again is offline and gives the same file.

Geometry © OpenStreetMap contributors, available under the Open Database Licence (ODbL).

Usage: python3 -I scripts/build_demo_routes.py [cache folder, default /tmp/contour-osm]
"""
import json
import math
import os
import sys
import time
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Contour", "Engine", "DemoRoutes.swift")
CACHE = sys.argv[1] if len(sys.argv) > 1 else "/tmp/contour-osm"
AGENT = {"User-Agent": "contour-demo-builder/1.0"}
OVERPASS = ["https://maps.mail.ru/osm/tools/overpass/api/interpreter", "https://overpass-api.de/api/interpreter",
            "https://overpass.private.coffee/api/interpreter"]

# Public landmarks only (lat, lon).
YOYOGI = (35.6716, 139.6949)
YOYOGI_GATE = (35.6719, 139.6953)
SHIBUYA = (35.6582, 139.7014)
SHIBUYA_EXIT = (35.6584, 139.7012)
SHINJUKU = (35.6896, 139.7006)
GYOEN = (35.6852, 139.7101)
TMG = (35.6896, 139.6917)
BUS_STOP = (35.68757, 139.69937)  # on the road south of Shinjuku station's west side
SCRAMBLE = (35.6585, 139.7022)
SCRAMBLE_STOP = (35.6587, 139.7022)
ROPPONGI_HILLS = (35.6605, 139.7292)
ROPPONGI = (35.6627, 139.7313)
HAPPO_BASE = (36.6985, 137.8405)
# Points on named roads, so the bus and the drive take the obvious streets (Meiji-dori, Yoyogi-koen-dori).
MEIJI_SHINJUKU = (35.68825, 139.70550)
MEIJI_JINGUMAE = (35.67042, 139.70564)
PARK_ROAD = (35.66844, 139.69853)


def cached(name, fetch):
    path = os.path.join(CACHE, name)
    if os.path.exists(path):
        return json.load(open(path))
    data = fetch()
    os.makedirs(CACHE, exist_ok=True)
    json.dump(data, open(path, "w"))
    time.sleep(1.2)  # be gentle with the public servers
    return data


def get_json(url, data=None):
    req = urllib.request.Request(url, data=data, headers=AGENT)
    return json.loads(urllib.request.urlopen(req, timeout=90).read())


def overpass(name, query):
    def fetch():
        body = urllib.parse.urlencode({"data": query}).encode()
        for attempt in range(4):
            for ep in OVERPASS:
                try:
                    return get_json(ep, body)
                except Exception as e:  # busy mirror: try the next one, then back off
                    print("overpass", ep, str(e)[:60], file=sys.stderr)
            time.sleep(8 * (attempt + 1))
        raise SystemExit("Overpass unavailable")
    return cached(name, fetch)


def osrm(name, profile, points, spur=160.0):
    coords = ";".join(f"{lon:.6f},{lat:.6f}" for lat, lon in points)
    url = (f"https://routing.openstreetmap.de/routed-{profile}/route/v1/driving/{coords}"
           "?overview=full&geometries=geojson&continue_straight=false")
    data = cached(name, lambda: get_json(url))
    if data.get("code") != "Ok":
        raise SystemExit(f"OSRM {name}: {data.get('code')}")
    path = [(lat, lon) for lon, lat in data["routes"][0]["geometry"]["coordinates"]]
    return without_spurs(path, reach=spur, gap=25.0 if spur > 300 else 10.0)


def without_spurs(path, reach=160.0, gap=10.0):
    """Drops out-and-back detours (a route touching a waypoint off its line and coming straight back)."""
    out = list(path)
    i = 0
    while i < len(out):
        travelled, cut = 0.0, None
        for j in range(i + 1, len(out)):
            travelled += dist(out[j - 1], out[j])
            if travelled > reach:
                break
            if travelled > 3 * gap and dist(out[i], out[j]) < gap:
                cut = j
        if cut is not None:
            del out[i + 1:cut]
        i += 1
    return out


# --- geometry -------------------------------------------------------------------------------------------------

def dist(a, b):
    dy = (b[0] - a[0]) * 111_132.0
    dx = (b[1] - a[1]) * 111_320.0 * math.cos(math.radians((a[0] + b[0]) / 2))
    return math.hypot(dx, dy)


def length(path):
    return sum(dist(a, b) for a, b in zip(path, path[1:]))


def simplify(path, tolerance):
    """Douglas–Peucker in local metres."""
    if len(path) < 3:
        return path
    lat0 = path[0][0]
    xy = [((p[1] - path[0][1]) * 111_320 * math.cos(math.radians(lat0)), (p[0] - path[0][0]) * 111_132) for p in path]
    keep = [False] * len(path)
    keep[0] = keep[-1] = True
    stack = [(0, len(path) - 1)]
    while stack:
        i, j = stack.pop()
        (x1, y1), (x2, y2) = xy[i], xy[j]
        dx, dy = x2 - x1, y2 - y1
        norm = math.hypot(dx, dy)
        best, index = 0.0, -1
        for k in range(i + 1, j):
            if norm < 1e-6:  # a closed loop: measure from the shared end point
                d = math.hypot(xy[k][0] - x1, xy[k][1] - y1)
            else:
                d = abs(dy * (xy[k][0] - x1) - dx * (xy[k][1] - y1)) / norm
            if d > best:
                best, index = d, k
        if best > tolerance:
            keep[index] = True
            stack += [(i, index), (index, j)]
    return [p for p, k in zip(path, keep) if k]


def join(*parts):
    out = []
    for part in parts:
        for p in part:
            if not out or dist(out[-1], p) > 0.5:
                out.append(p)
    return out


def between(path, start, end):
    """The stretch of `path` from the vertex nearest `start` to the vertex nearest `end`, with both ends exact."""
    i = min(range(len(path)), key=lambda k: dist(path[k], start))
    j = min(range(len(path)), key=lambda k: dist(path[k], end))
    part = path[i:j + 1] if i <= j else list(reversed(path[j:i + 1]))
    return join([start], part, [end])


def encode(path):
    """Google's encoded polyline format, 1e-5 degrees (about 1 m)."""
    out, last = [], (0, 0)
    for lat, lon in path:
        cur = (round(lat * 1e5), round(lon * 1e5))
        for delta in (cur[0] - last[0], cur[1] - last[1]):
            v = ~(delta << 1) if delta < 0 else delta << 1
            while v >= 0x20:
                out.append(chr((0x20 | (v & 0x1F)) + 63))
                v >>= 5
            out.append(chr(v + 63))
        last = cur
    return "".join(out)


# --- the routes -------------------------------------------------------------------------------------------------

def yoyogi_loop():
    """A lap of the paths inside the park's main (northern) area, through points well inside its outline."""
    park = overpass("osm_park.json", '[out:json][timeout:25];relation["leisure"="park"]["name"="代々木公園"]'
                                 '(35.660,139.685,35.680,139.705);out geom;')
    outer = max((m["geometry"] for e in park["elements"] for m in e.get("members", []) if m["role"] == "outer"),
                key=lambda g: max(p["lat"] for p in g))
    ring = [(p["lat"], p["lon"]) for p in outer]
    c = (sum(p[0] for p in ring) / len(ring), sum(p[1] for p in ring) / len(ring))

    def bearing(p):
        return math.degrees(math.atan2((p[1] - c[1]) * math.cos(math.radians(c[0])), p[0] - c[0])) % 360

    waypoints = []
    for k in range(8):  # every 45°, clockwise from north: 62 % of the way from the middle to the outline
        edge = min(ring, key=lambda p: min(abs(bearing(p) - k * 45), 360 - abs(bearing(p) - k * 45)))
        waypoints.append((c[0] + (edge[0] - c[0]) * 0.62, c[1] + (edge[1] - c[1]) * 0.62))
    lap = osrm("run_lap.json", "foot", waypoints + [waypoints[0]])
    start = osrm("run_in.json", "foot", [YOYOGI, waypoints[0]])
    back = osrm("run_out.json", "foot", [waypoints[0], YOYOGI])
    return join([YOYOGI], start, lap, lap, back, [YOYOGI])


def yamanote():
    """Centre line of the Yamanote tracks from Shibuya to Shinjuku (the two tracks averaged every 20 m)."""
    rail = overpass("osm_yamanote.json", '[out:json][timeout:25];way["railway"="rail"]["name"="山手線"]'
                                 '(35.655,139.696,35.692,139.708);out geom;')
    pts = [(p["lat"], p["lon"]) for e in rail["elements"] if e.get("tags", {}).get("name") == "山手線"
           for p in e["geometry"]]
    pts = [p for p in pts if SHIBUYA[0] - 0.0005 <= p[0] <= SHINJUKU[0] + 0.0005]
    step = 0.00018
    bins = {}
    for lat, lon in pts:
        bins.setdefault(int((lat - SHIBUYA[0]) / step), []).append((lat, lon))
    line = [(sum(p[0] for p in b) / len(b), sum(p[1] for p in b) / len(b)) for _, b in sorted(bins.items())]
    return join([SHIBUYA], between(line, SHIBUYA, SHINJUKU)[1:-1], [SHINJUKU])


def ski_ways():
    data = overpass("osm_ski.json", '[out:json][timeout:30];(way["aerialway"](36.685,137.790,36.712,137.845);'
                                'way["piste:type"="downhill"](36.685,137.790,36.712,137.845););out tags geom;')

    def way(name, start, end, named=True):
        """The way (by name, or any unnamed piste) whose ends are nearest the given points."""
        found = [e for e in data["elements"]
                 if (e["tags"].get("name") == name if named else ("piste:type" in e["tags"] and not e["tags"].get("name")))]
        if not found:
            raise SystemExit(f"no way named {name}")
        best = min(found, key=lambda e: dist((e["geometry"][0]["lat"], e["geometry"][0]["lon"]), start)
                   + dist((e["geometry"][-1]["lat"], e["geometry"][-1]["lon"]), end))
        return [(p["lat"], p["lon"]) for p in best["geometry"]]

    gondola = way("八方ゴンドラリフト「アダム」", (36.7018, 137.8370), (36.6975, 137.8158))
    alpen = way("アルペンクワッドリフト", (36.6979, 137.8146), (36.6983, 137.8064))
    riesen_top = way("リーゼンスラロームコース", (36.6983, 137.8064), (36.6968, 137.8159))
    usagi = way("兎平ゲレンデ", (36.6981, 137.8073), (36.6977, 137.8156))
    panorama = way("パノラマコース", (36.6977, 137.8156), (36.7026, 137.8211))
    link = way(None, (36.7026, 137.8211), (36.7008, 137.8239), named=False)
    central = way("セントラルコース", (36.7008, 137.8239), (36.7019, 137.8318))
    shirakaba = way("白樺ゲレンデ南", (36.7019, 137.8318), (36.7024, 137.8363))
    return {
        "gondola": gondola,
        "alpenQuad": alpen,
        "upperRunA": join([alpen[-1]], riesen_top, [alpen[0]]),
        "upperRunB": join([alpen[-1]], usagi, [alpen[0]]),
        "lowerRun": join([gondola[-1]], panorama, link, central, shirakaba, [gondola[0]]),
    }


def main():
    routes = {
        "run": yoyogi_loop(),
        "walkToShibuya": join([YOYOGI_GATE], osrm("walk_shibuya.json", "foot", [YOYOGI_GATE, SHIBUYA_EXIT]),
                              [SHIBUYA_EXIT]),
        "yamanote": yamanote(),
        "walkToGyoen": join([SHINJUKU], osrm("walk_gyoen.json", "foot", [SHINJUKU, GYOEN]), [GYOEN]),
        "walkToTMG": join([GYOEN], osrm("walk_tmg.json", "foot", [GYOEN, TMG]), [TMG]),
        "walkToBusStop": join([TMG], osrm("walk_station_stop.json", "foot", [TMG, BUS_STOP]), [BUS_STOP]),
        "bus": join([BUS_STOP], osrm("bus_station.json", "car", [BUS_STOP, MEIJI_SHINJUKU, MEIJI_JINGUMAE,
                                                                 SCRAMBLE_STOP], spur=900), [SCRAMBLE_STOP]),
        "cycle": join([SCRAMBLE], osrm("cycle.json", "bike", [SCRAMBLE, YOYOGI]), [YOYOGI]),
        "drive": join([YOYOGI], osrm("drive_park_east.json", "car", [PARK_ROAD, ROPPONGI_HILLS], spur=900),
                      [ROPPONGI_HILLS]),
        "walkToRoppongi": join([ROPPONGI_HILLS], osrm("walk_roppongi.json", "foot", [ROPPONGI_HILLS, ROPPONGI]),
                               [ROPPONGI]),
    }
    ski = ski_ways()
    routes["walkToGondola"] = join([HAPPO_BASE], osrm("walk_gondola.json", "foot", [HAPPO_BASE, ski["gondola"][0]]),
                                   [ski["gondola"][0]])
    routes.update(ski)

    lines = [
        "import Foundation",
        "",
        "// Generated by scripts/build_demo_routes.py. Do not edit by hand.",
        "// Geometry © OpenStreetMap contributors, available under the Open Database Licence (ODbL):",
        "// streets and paths routed with OSRM (routing.openstreetmap.de), rail lines, lifts and pistes from Overpass.",
        "",
        "/// Real paths between the demo's public landmarks, as Google encoded polylines (1e-5 degrees).",
        "enum DemoRoutes {",
    ]
    for name, path in routes.items():
        simple = simplify(path, 1.5)
        print(f"{name:15s} {len(path):5d} -> {len(simple):4d} points, {length(simple):7.0f} m", file=sys.stderr)
        lines.append(f"    /// {length(simple):.0f} m, {len(simple)} points.")
        lines.append(f'    static let {name} = Geo.decodePolyline(#"{encode(simple)}"#)')
    lines.append("}")
    lines.append("")
    open(OUT, "w").write("\n".join(lines))
    print("wrote", OUT, file=sys.stderr)


if __name__ == "__main__":
    main()

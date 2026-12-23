#!/usr/bin/env python3
"""
Actualiza las pistas, remontes y servicios OSM de una estación
en assets/data/osm_resorts.json.gz usando la API oficial de OSM v0.6
con respaldo automático en Overpass API (solo librería estándar).

Ejemplos desde la raíz del proyecto:
  python scripts/update_osm_resort.py --resort puerto-navacerrada --dry-run
  python scripts/update_osm_resort.py --resort puerto-navacerrada --keep-existing-pois
"""

from __future__ import annotations

import argparse
import gzip
import json
import math
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESORTS_JSON = ROOT / "assets" / "data" / "resorts.json"
OSM_GZ = ROOT / "assets" / "data" / "osm_resorts.json.gz"

USER_AGENT = "COTA-OSM-Updater/1.1 (https://github.com/Aisasii12/cota-snow-tracker)"

OVERPASS_URLS = [
    "https://overpass.private.coffee/api/interpreter",
    "https://overpass-api.de/api/interpreter",
    "https://lz4.overpass-api.de/api/interpreter",
    "https://z.overpass-api.de/api/interpreter",
]

# Caja ajustada (south, west, north, east) para no mezclar trazados vecinos
CUSTOM_BBOX: dict[str, tuple[float, float, float, float]] = {
    "puerto-navacerrada": (40.7810, -4.0220, 40.7940, -3.9835),
}


def pt_dist_m(a: list[float], b: list[float]) -> float:
    lat_avg = (a[1] + b[1]) * 0.5 * math.pi / 180.0
    dx = (a[0] - b[0]) * 111320.0 * max(0.1, math.cos(lat_avg))
    dy = (a[1] - b[1]) * 111320.0
    return math.hypot(dx, dy)


def polyline_length_km(coords: list[list[float]]) -> float:
    if len(coords) < 2:
        return 0.0
    total_m = sum(pt_dist_m(coords[i - 1], coords[i]) for i in range(1, len(coords)))
    return round(total_m / 1000.0, 2)


def is_closed_polygon(coords: list[list[float]]) -> bool:
    return len(coords) >= 4 and pt_dist_m(coords[0], coords[-1]) <= 1.0


def map_difficulty(raw: str) -> str:
    d = (raw or "").strip().lower()
    if d in ("novice", "green"):
        return "green"
    if d in ("easy", "blue"):
        return "blue"
    if d in ("intermediate", "red"):
        return "red"
    if d in ("advanced", "expert", "freeride", "extreme", "black"):
        return "black"
    return "blue"


def map_lift_type(aerialway: str) -> str:
    t = (aerialway or "").strip().lower()
    if t in ("gondola", "cable_car", "mixed_lift"):
        return "gondola"
    if t in ("chair_lift",):
        return "chair"
    if t in ("drag_lift", "t-bar", "j-bar", "platter", "rope_tow"):
        return "drag"
    if t in ("magic_carpet",):
        return "carpet"
    return "chair"


def map_poi_type(tags: dict) -> tuple[str, str] | None:
    amenity = tags.get("amenity", "")
    shop = tags.get("shop", "")
    sport = tags.get("sport", "")
    if amenity == "toilets":
        return ("wc", tags.get("name") or "Baños")
    if amenity in ("cafe", "restaurant", "fast_food", "bar", "pub"):
        return ("cafe", tags.get("name") or "Cafetería")
    if amenity == "parking":
        return ("parking", tags.get("name") or "Parking")
    if amenity in ("clinic", "hospital", "first_aid") or tags.get("emergency") == "first_aid":
        return ("medical", tags.get("name") or "Enfermería")
    if shop in ("ski", "sports") or tags.get("rental") in ("ski", "yes"):
        return ("rental", tags.get("name") or "Alquiler")
    if amenity == "ski_school" or (amenity == "school" and "ski" in sport):
        return ("school", tags.get("name") or "Escuela de esquí")
    return None


def _hydrate_osm_v06_geometries(raw: dict) -> dict:
    """Convierte ways de /api/0.6/map.json (IDs de nodos) al formato con 'geometry'."""
    elements = raw.get("elements", [])
    nodes_by_id: dict[int, tuple[float, float]] = {}
    for el in elements:
        if el.get("type") == "node" and "lat" in el and "lon" in el:
            nodes_by_id[int(el["id"])] = (float(el["lat"]), float(el["lon"]))

    hydrated: list[dict] = []
    for el in elements:
        if el.get("type") == "way" and "geometry" not in el:
            geom = [
                {"lat": pt[0], "lon": pt[1]}
                for nid in (el.get("nodes") or [])
                if (pt := nodes_by_id.get(int(nid))) is not None
            ]
            if geom:
                el = dict(el)
                el["geometry"] = geom
        hydrated.append(el)
    return {"elements": hydrated}


def fetch_osm_api_v06(bbox: tuple[float, float, float, float]) -> dict | None:
    """Descarga directa desde la API oficial de OpenStreetMap (rápida y sin Overpass)."""
    s, w, n, e = bbox
    if abs(n - s) * abs(e - w) > 0.20:
        return None
    url = (
        f"https://api.openstreetmap.org/api/0.6/map.json"
        f"?bbox={w:.5f},{s:.5f},{e:.5f},{n:.5f}"
    )
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "application/json",
        },
    )
    try:
        print("  Consultando API oficial OSM v0.6...")
        with urllib.request.urlopen(req, timeout=30) as resp:
            if resp.status == 200:
                raw = json.loads(resp.read().decode("utf-8"))
                return _hydrate_osm_v06_geometries(raw)
    except Exception as exc:
        print(f"  WARN OSM API v0.6: {exc}")
    return None


def build_overpass_query(
    bbox: tuple[float, float, float, float], include_disused: bool
) -> str:
    s, w, n, e = bbox
    box = f"{s:.5f},{w:.5f},{n:.5f},{e:.5f}"
    disused_block = ""
    if include_disused:
        disused_block = f"""
  way["disused:piste:type"~"downhill|sled"]({box});
  way["abandoned:piste:type"~"downhill|sled"]({box});
  way["was:piste:type"~"downhill|sled"]({box});
  relation["disused:route"="piste"]({box});
"""
    return f"""
[out:json][timeout:45];
(
  way["piste:type"~"downhill|nordic"]({box});
  relation["route"="piste"]({box});
  way["aerialway"~"gondola|cable_car|mixed_lift|chair_lift|drag_lift|t-bar|j-bar|platter|rope_tow|magic_carpet"]({box});
  nwr["amenity"~"toilets|cafe|restaurant|fast_food|parking|clinic|first_aid|ski_school"]({box});
  nwr["shop"="ski"]({box});
{disused_block}
);
out body geom;
"""


def fetch_overpass(query: str) -> dict:
    payload = urllib.parse.urlencode({"data": query}).encode("utf-8")
    last_err: Exception | None = None
    for url in OVERPASS_URLS:
        req = urllib.request.Request(
            url,
            data=payload,
            headers={
                "User-Agent": USER_AGENT,
                "Content-Type": "application/x-www-form-urlencoded",
                "Accept": "application/json",
            },
        )
        try:
            print(f"  Probando Overpass ({url})...")
            with urllib.request.urlopen(req, timeout=50) as resp:
                body = resp.read().decode("utf-8", errors="replace").strip()
                if resp.status == 200 and body.startswith("{"):
                    return json.loads(body)
                raise RuntimeError(f"Respuesta no JSON (HTTP {resp.status}): {body[:120]}")
        except Exception as exc:
            last_err = exc
            print(f"  WARN {url}: {exc}")
            time.sleep(1.0)
    raise RuntimeError(f"No se pudo consultar OSM/Overpass API: {last_err}")


def extract_resort_osm(raw: dict, include_disused: bool = True) -> dict:
    elements = raw.get("elements", [])

    # 1) Hereda nombres y dificultades definidos en relaciones route=piste
    rel_info_by_way: dict[int, tuple[str, str]] = {}
    for el in elements:
        if el.get("type") != "relation":
            continue
        tags = el.get("tags") or {}
        route_val = tags.get("route") or (
            (tags.get("disused:route") or tags.get("was:route")) if include_disused else None
        )
        if route_val != "piste":
            continue
        rel_name = (
            tags.get("piste:name")
            or tags.get("name")
            or tags.get("piste:ref")
            or tags.get("ref")
            or ""
        ).strip()
        rel_diff = (tags.get("piste:difficulty") or "").strip()
        if not rel_name and not rel_diff:
            continue
        for mem in el.get("members") or []:
            if mem.get("type") == "way" and "ref" in mem:
                rel_info_by_way[int(mem["ref"])] = (rel_name, rel_diff)

    pistes: list[dict] = []
    lifts: list[dict] = []
    pois: list[dict] = []
    seen_piste_ids: set[str] = set()
    seen_lift_ids: set[str] = set()
    seen_poi_keys: set[tuple] = set()

    for el in elements:
        etype = el.get("type")
        tags = el.get("tags") or {}
        if not tags:
            continue

        # Pistas (solo líneas, descartando polígonos area=yes)
        piste_type = tags.get("piste:type") or ""
        if not piste_type and include_disused:
            piste_type = (
                tags.get("disused:piste:type")
                or tags.get("abandoned:piste:type")
                or tags.get("was:piste:type")
                or ""
            )

        if etype == "way" and piste_type in ("downhill", "nordic", "sled"):
            if tags.get("area") == "yes":
                continue
            geom = el.get("geometry") or []
            coords = [
                [round(float(pt["lon"]), 5), round(float(pt["lat"]), 5)]
                for pt in geom
                if "lon" in pt and "lat" in pt
            ]
            if len(coords) < 2:
                continue
            if piste_type != "nordic" and is_closed_polygon(coords):
                continue

            wid = int(el["id"])
            sid = str(wid)
            if sid in seen_piste_ids:
                continue
            seen_piste_ids.add(sid)

            rel_name, rel_diff = rel_info_by_way.get(wid, ("", ""))
            name = (
                tags.get("piste:name")
                or tags.get("name")
                or rel_name
                or tags.get("piste:ref")
                or tags.get("ref")
                or ""
            ).strip()
            raw_diff = (
                tags.get("piste:difficulty")
                or tags.get("disused:piste:difficulty")
                or tags.get("abandoned:piste:difficulty")
                or tags.get("was:piste:difficulty")
                or rel_diff
                or ""
            )
            pistes.append(
                {
                    "id": sid,
                    "n": name,
                    "d": map_difficulty(raw_diff),
                    "l": polyline_length_km(coords),
                    "c": coords,
                }
            )
            continue

        # Remontes
        aerialway = tags.get("aerialway")
        if etype == "way" and aerialway in (
            "gondola",
            "cable_car",
            "mixed_lift",
            "chair_lift",
            "drag_lift",
            "t-bar",
            "j-bar",
            "platter",
            "rope_tow",
            "magic_carpet",
        ):
            geom = el.get("geometry") or []
            coords = [
                [round(float(pt["lon"]), 5), round(float(pt["lat"]), 5)]
                for pt in geom
                if "lon" in pt and "lat" in pt
            ]
            if len(coords) < 2:
                continue
            sid = str(el["id"])
            if sid in seen_lift_ids:
                continue
            seen_lift_ids.add(sid)
            lifts.append(
                {
                    "id": sid,
                    "n": (tags.get("name") or "").strip(),
                    "t": map_lift_type(aerialway),
                    "c": coords,
                }
            )
            continue

        # POIs (cafeterías, alquiler, baños, parking, escuela, enfermería)
        poi_info = map_poi_type(tags)
        if poi_info:
            lon = el.get("lon")
            lat = el.get("lat")
            if lon is None or lat is None:
                geom = el.get("geometry") or []
                if geom:
                    lon = sum(float(p["lon"]) for p in geom) / len(geom)
                    lat = sum(float(p["lat"]) for p in geom) / len(geom)
            if lon is None or lat is None:
                continue
            ptype, pname = poi_info
            rx, ry = round(float(lon), 5), round(float(lat), 5)
            key = (ptype, pname, round(rx, 4), round(ry, 4))
            if key in seen_poi_keys:
                continue
            seen_poi_keys.add(key)
            pois.append({"t": ptype, "n": pname, "x": rx, "y": ry})

    return {"pistes": pistes, "lifts": lifts, "pois": pois}


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Actualiza una estación en assets/data/osm_resorts.json.gz desde OSM/Overpass."
    )
    parser.add_argument(
        "--resort",
        default="puerto-navacerrada",
        help="ID de la estación en assets/data/resorts.json (por defecto: puerto-navacerrada)",
    )
    parser.add_argument(
        "--radius-km",
        type=float,
        default=3.5,
        help="Radio de búsqueda si la estación no tiene bbox personalizada (por defecto: 3.5 km)",
    )
    parser.add_argument(
        "--no-disused",
        action="store_true",
        help="No incluir pistas marcadas como disused/abandoned/was en OSM",
    )
    parser.add_argument(
        "--keep-existing-pois",
        action="store_true",
        help="Mantener los POIs actuales del archivo si la nueva consulta devuelve menos",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Solo muestra lo encontrado en OSM sin sobrescribir osm_resorts.json.gz",
    )
    args = parser.parse_args()

    resorts = json.loads(RESORTS_JSON.read_text(encoding="utf-8"))
    resort_map = {r["id"]: r for r in resorts}
    if args.resort not in resort_map:
        raise SystemExit(f"Estación '{args.resort}' no encontrada en {RESORTS_JSON}")

    with gzip.open(OSM_GZ, "rb") as f:
        osm_index = json.loads(f.read().decode("utf-8"))

    r = resort_map[args.resort]
    if args.resort in CUSTOM_BBOX:
        bbox = CUSTOM_BBOX[args.resort]
    else:
        lat, lon = float(r["lat"]), float(r["lon"])
        dlat = args.radius_km / 111.32
        dlon = args.radius_km / (111.32 * max(0.2, math.cos(math.radians(lat))))
        bbox = (lat - dlat, lon - dlon, lat + dlat, lon + dlon)

    print(f"Descargando datos OSM para '{args.resort}' (bbox={bbox})...")
    raw = fetch_osm_api_v06(bbox)
    if raw is None:
        query = build_overpass_query(bbox, include_disused=not args.no_disused)
        raw = fetch_overpass(query)

    extracted = extract_resort_osm(raw, include_disused=not args.no_disused)

    prev = osm_index.get(args.resort, {})
    if args.keep_existing_pois and len(extracted["pois"]) < len(prev.get("pois", [])):
        extracted["pois"] = prev["pois"]

    print(
        f"\nResultado OSM para {args.resort}: "
        f"{len(extracted['pistes'])} pistas, "
        f"{len(extracted['lifts'])} remontes, "
        f"{len(extracted['pois'])} POIs"
    )
    for p in extracted["pistes"]:
        print(f"  - id={p['id']:>10} | [{p['d']:5s}] {p['n'] or '<sin nombre>':28s} | {p['l']:.2f} km")

    if args.dry_run:
        print("\nModo --dry-run: no se modificó assets/data/osm_resorts.json.gz.")
        return

    osm_index[args.resort] = extracted
    encoded = json.dumps(osm_index, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    with gzip.open(OSM_GZ, "wb", compresslevel=9) as f:
        f.write(encoded)
    print(f"\nGuardado correctamente en {OSM_GZ} ({len(encoded) / 1024:.1f} KB sin comprimir).")


if __name__ == "__main__":
    main()
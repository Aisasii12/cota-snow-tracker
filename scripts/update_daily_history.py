#!/usr/bin/env python3
"""
Descarga los partes oficiales diarios de Infonieve (hoy + histórico diario)
y mantiene los últimos 35 días en data/daily_history.json para COTA.
"""
from __future__ import annotations

import argparse
import html as html_lib
import json
import re
import time
import urllib.request
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

TZ = ZoneInfo("Europe/Madrid")
ROOT = Path(__file__).resolve().parent.parent
RESORTS_JSON = ROOT / "assets" / "data" / "resorts.json"
OUT_JSON = ROOT / "data" / "daily_history.json"

HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"
    ),
    "Referer": "https://www.infonieve.es/",
}

# Mapeo inverso de slug de Infonieve -> id interno en COTA (cuando difieren)
SLUG_TO_ID = {
    "espot": "espot-esqui",
    "puerto-de-navacerrada": "puerto-navacerrada",
    "sierra-de-bejar": "sierra-bejar",
    "vallter": "vallter-2000",
    "punto-de-nieve-santa-ines": "punto-nieve-santa-ines",
    "lles-de-cerdanya": "llessui-lles",
    "puerto-de-la-ragua": "puerto-la-ragua",
    "le-somport": "somport-candanchu",
    "balneario-de-panticosa": "balneario-panticosa",
    "puerto-de-navafria": "navafria",
}


def strip_tags(raw: str) -> str:
    text = re.sub(r"<[^>]+>", " ", raw)
    return re.sub(r"\s+", " ", html_lib.unescape(text)).strip()


def parse_pair(cell_html: str) -> tuple[float | None, float | None]:
    txt = strip_tags(cell_html).replace(",", ".")
    m = re.search(r"([\d.]+|-)\s*/\s*([\d.]+)", txt)
    if m:
        open_val = None if m.group(1) == "-" else float(m.group(1))
        tot_val = float(m.group(2))
        return open_val, tot_val
    m_single = re.search(r"([\d.]+)", txt)
    if m_single:
        return float(m_single.group(1)), None
    return None, None


def fetch_html(url: str) -> str | None:
    req = urllib.request.Request(url, headers=HEADERS)
    for attempt in range(2):
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                if resp.status == 200:
                    return resp.read().decode("utf-8", errors="replace")
        except Exception:
            if attempt == 0:
                time.sleep(1.5)
    return None


def parse_infonieve_page(body: str, valid_ids: set[str]) -> dict[str, dict]:
    parsed: dict[str, dict] = {}
    chunks = body.split('<div class="tr">')[1:]

    for chunk in chunks:
        end_idx = chunk.find('<a class="td tdxgo"')
        if end_idx != -1:
            chunk = chunk[:end_idx]

        slug_m = re.search(r"(?:estacion-esqui|espacio-nordico)/([a-z0-9\-]+)/", chunk)
        if not slug_m:
            continue
        slug = slug_m.group(1)
        resort_id = SLUG_TO_ID.get(slug, slug)
        if resort_id not in valid_ids or resort_id in parsed:
            continue

        def get_cell(cls_name: str) -> str:
            m = re.search(
                rf'<a class="td {cls_name}[^"]*"[^>]*>(.*?)</a>', chunk, re.S
            )
            return m.group(1) if m else ""

        tdx2 = get_cell("tdx2")
        tdx4 = get_cell("tdx4")
        tdx5 = get_cell("tdx5")
        tdx6 = get_cell("tdx6")

        titles = re.findall(r'title="([^"]+)"', tdx2)
        status_raw = (titles[-1] if titles else strip_tags(tdx2)).lower()
        is_open = "abierta" in status_raw or status_raw.strip() == "a"

        pistes_open, _ = parse_pair(tdx4)
        km_open, _ = parse_pair(tdx5)

        tdx6_txt = strip_tags(tdx6)
        depth_max: int | None = None
        m_range = re.search(r"(\d+)\s*[/\-]\s*(\d+)\s*CM", tdx6_txt, re.I)
        if m_range:
            depth_max = max(int(m_range.group(1)), int(m_range.group(2)))
        else:
            m_single = re.search(r"(\d+)\s*CM", tdx6_txt, re.I)
            if m_single:
                depth_max = int(m_single.group(1))

        pistes_int = int(round(pistes_open)) if pistes_open is not None else 0
        closed = (not is_open) and pistes_int == 0 and (km_open is None or km_open <= 0)

        entry: dict = {
            "pistes": pistes_int,
            "closed": closed,
        }
        # Solo guardamos depth cuando Infonieve publica un dato real (no "- CM")
        if depth_max is not None and (depth_max > 0 or not closed):
            entry["depth"] = depth_max
        if km_open is not None:
            entry["km"] = round(km_open, 1)
        elif closed:
            entry["km"] = 0.0

        parsed[resort_id] = entry

    return parsed


def merge_day_entry(prev: dict | None, new: dict, is_today: bool) -> dict:
    if not prev or not is_today:
        return new
    # Para el día en curso, conservar el mejor valor real registrado
    prev_depth = None if prev.get("depthInterpolated") else prev.get("depth")
    new_depth = new.get("depth")
    if prev_depth is not None and new_depth is not None:
        best_depth: int | None = max(int(prev_depth), int(new_depth))
    else:
        raw_d = new_depth if new_depth is not None else prev_depth
        best_depth = int(raw_d) if raw_d is not None else None

    best_pistes = max(int(prev.get("pistes", 0)), int(new.get("pistes", 0)))
    prev_km = prev.get("km")
    new_km = new.get("km")
    if prev_km is not None and new_km is not None:
        best_km = round(max(float(prev_km), float(new_km)), 1)
    else:
        best_km = new_km if new_km is not None else prev_km

    closed = bool(new.get("closed")) and best_pistes == 0 and (best_km is None or best_km <= 0)
    out: dict = {
        "pistes": best_pistes,
        "closed": closed,
    }
    if best_depth is not None and (best_depth > 0 or not closed):
        out["depth"] = best_depth
    if best_km is not None:
        out["km"] = best_km
    return out


def fill_closed_depth_gaps(
    resorts_map: dict[str, dict[str, dict]], max_gap_days: int = 10
) -> None:
    """
    Evita caídas artificiales a 0 cm cuando Infonieve publica '- CM' en días cerrados:
    - Si hay un cierre temporal entre dos días con espesor real > 0 (hasta max_gap_days),
      interpola linealmente el espesor y lo marca con 'depthInterpolated': True.
    - Fuera de esos huecos (p. ej. antes de abrir temporada), omite 'depth' para que
      COTA use el espesor meteorológico de Open-Meteo en vez de forzar 0 cm.
    """
    for days_map in resorts_map.values():
        if not days_map:
            continue
        sorted_isos = sorted(days_map.keys())

        # Limpia interpolaciones previas y antiguos "depth": 0 de días cerrados
        for iso in sorted_isos:
            entry = days_map[iso]
            if entry.get("depthInterpolated"):
                entry.pop("depth", None)
                entry.pop("depthInterpolated", None)
            elif entry.get("closed") and entry.get("depth") == 0:
                entry.pop("depth", None)

        # Días con espesor oficial real > 0
        anchors: list[tuple[int, date, float]] = []
        for idx, iso in enumerate(sorted_isos):
            d = days_map[iso].get("depth")
            if isinstance(d, (int, float)) and d > 0:
                anchors.append((idx, date.fromisoformat(iso), float(d)))

        # Interpola los huecos de cierre temporal entre anclas cercanas
        for a_i in range(len(anchors) - 1):
            idx1, dt1, val1 = anchors[a_i]
            idx2, dt2, val2 = anchors[a_i + 1]
            span_days = (dt2 - dt1).days
            if span_days <= 1 or span_days > max_gap_days:
                continue
            for idx in range(idx1 + 1, idx2):
                iso = sorted_isos[idx]
                entry = days_map[iso]
                if entry.get("depth") is None:
                    dt_cur = date.fromisoformat(iso)
                    ratio = (dt_cur - dt1).days / span_days
                    entry["depth"] = int(round(val1 + (val2 - val1) * ratio))
                    entry["depthInterpolated"] = True


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--days", type=int, default=30, help="Días hacia atrás a cubrir")
    parser.add_argument("--force-backfill", action="store_true", help="Re-descarga todos los días")
    args = parser.parse_args()

    resorts_data = json.loads(RESORTS_JSON.read_text(encoding="utf-8"))
    valid_ids = {r["id"] for r in resorts_data}

    existing: dict[str, dict[str, dict]] = {}
    if OUT_JSON.exists():
        try:
            raw = json.loads(OUT_JSON.read_text(encoding="utf-8"))
            existing = raw.get("resorts", {})
        except Exception:
            existing = {}

    now = datetime.now(TZ)
    today = now.date()

    covered_dates: dict[str, int] = {}
    for days_map in existing.values():
        for iso in days_map:
            covered_dates[iso] = covered_dates.get(iso, 0) + 1

    for days_ago in range(args.days - 1, -1, -1):
        target = today - timedelta(days=days_ago)
        iso = target.isoformat()

        if not args.force_backfill and days_ago >= 2 and covered_dates.get(iso, 0) >= 20:
            continue

        if days_ago == 0:
            url = "https://www.infonieve.es/parte-de-nieve/"
        else:
            url = f"https://www.infonieve.es/parte-de-nieve/{target.strftime('%d-%m-%Y')}/"

        print(f"Fetching {iso} -> {url}")
        body = fetch_html(url)
        if not body:
            print(f"  WARN: no se pudo descargar {iso}")
            continue

        day_reports = parse_infonieve_page(body, valid_ids)
        print(f"  Parsed {len(day_reports)} resorts for {iso}")

        for rid, entry in day_reports.items():
            rmap = existing.setdefault(rid, {})
            rmap[iso] = merge_day_entry(rmap.get(iso), entry, is_today=(days_ago == 0))

        if days_ago > 0:
            time.sleep(0.8)

    cutoff = (today - timedelta(days=34)).isoformat()
    cleaned: dict[str, dict[str, dict]] = {}
    for rid in sorted(valid_ids):
        rmap = existing.get(rid, {})
        kept = {d: rmap[d] for d in sorted(rmap) if d >= cutoff}
        if kept:
            cleaned[rid] = kept

    fill_closed_depth_gaps(cleaned, max_gap_days=10)

    OUT_JSON.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "updatedAt": now.isoformat(timespec="seconds"),
        "resorts": cleaned,
    }
    OUT_JSON.write_text(
        json.dumps(payload, ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8",
    )
    print(f"Saved {OUT_JSON} ({len(cleaned)} resorts).")


if __name__ == "__main__":
    main()
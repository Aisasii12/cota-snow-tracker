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
    "formigal": "formigal-panticosa",
    "panticosa": "formigal-panticosa",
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


def _latest_depth_on_or_before(daily_map: dict[str, dict], iso_day: str) -> int | None:
    best_day = ""
    best_depth: int | None = None
    for d_iso, snap in daily_map.items():
        if not isinstance(snap, dict) or d_iso > iso_day:
            continue
        depth = snap.get("depth")
        if isinstance(depth, (int, float)) and depth > 0 and d_iso >= best_day:
            best_day = d_iso
            best_depth = int(round(depth))
    return best_depth


def _nearest_snap_on_or_before(daily_map: dict[str, dict], iso_day: str) -> dict:
    best_day = ""
    best_snap: dict = {}
    for d_iso, snap in daily_map.items():
        if isinstance(snap, dict) and d_iso <= iso_day and d_iso >= best_day:
            best_day = d_iso
            best_snap = snap
    return best_snap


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


def fetch_open_meteo_daily_snow(resorts_batch: list[dict], past_days: int) -> list[dict]:
    if not resorts_batch:
        return []
    lats = ",".join(f"{r['lat']:.4f}" for r in resorts_batch)
    lons = ",".join(f"{r['lon']:.4f}" for r in resorts_batch)
    elevs = ",".join(str(r["elevationMid"]) for r in resorts_batch)
    url = (
        "https://api.open-meteo.com/v1/forecast"
        f"?latitude={lats}&longitude={lons}&elevation={elevs}"
        f"&daily=snowfall_sum&past_days={past_days}&forecast_days=1&timezone=Europe%2FMadrid"
    )
    req = urllib.request.Request(url, headers={"User-Agent": "COTA-History-Bot/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            if resp.status != 200:
                return []
            decoded = json.loads(resp.read().decode("utf-8"))
            return decoded if isinstance(decoded, list) else [decoded]
    except Exception as exc:
        print(f"  WARN Open-Meteo ({past_days}d): {exc}")
        return []


def fetch_open_meteo_hourly_snow(
    resorts_batch: list[dict], past_days: int
) -> list[dict]:
    if not resorts_batch:
        return []
    days = max(1, min(30, int(past_days)))
    lats = ",".join(f"{r['lat']:.4f}" for r in resorts_batch)
    lons = ",".join(f"{r['lon']:.4f}" for r in resorts_batch)
    elevs = ",".join(str(r["elevationMid"]) for r in resorts_batch)
    url = (
        "https://api.open-meteo.com/v1/forecast"
        f"?latitude={lats}&longitude={lons}&elevation={elevs}"
        f"&hourly=snowfall&past_days={days}&forecast_days=1&timezone=Europe%2FMadrid"
    )
    req = urllib.request.Request(url, headers={"User-Agent": "COTA-History-Bot/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            if resp.status != 200:
                return []
            decoded = json.loads(resp.read().decode("utf-8"))
            return decoded if isinstance(decoded, list) else [decoded]
    except Exception as exc:
        print(f"  WARN Open-Meteo hourly ({days}d): {exc}")
        return []


def _build_last_snowfall_payload(
    *,
    start_iso: str,
    end_iso: str,
    peak_hour: int,
    duration_hours: int,
    cm_rounded: int,
    daily_map: dict[str, dict],
    today: date,
) -> dict:
    start_day = start_iso[:10]
    end_day = end_iso[:10]
    end_dt = date.fromisoformat(end_day)
    days_ago = max(0, (today - end_dt).days)

    after_snap = _nearest_snap_on_or_before(daily_map, end_day)
    before_day = (date.fromisoformat(start_day) - timedelta(days=1)).isoformat()
    before_snap = _nearest_snap_on_or_before(daily_map, before_day)

    logged_after_depth = _latest_depth_on_or_before(daily_map, end_day)
    depth_after = (
        max(logged_after_depth, cm_rounded)
        if logged_after_depth is not None
        else cm_rounded
    )
    depth_before = max(0, depth_after - cm_rounded)

    pistes_after = int(after_snap.get("pistes") or 0)
    pistes_before = int(before_snap.get("pistes") or 0)
    if pistes_before > pistes_after:
        pistes_before = pistes_after
    pistes_gained = max(0, pistes_after - pistes_before)

    km_after = round(float(after_snap.get("km") or 0.0), 1)
    km_before = round(float(before_snap.get("km") or 0.0), 1)
    if km_before > km_after:
        km_before = km_after
    km_gained = round(max(0.0, km_after - km_before), 1)

    return {
        "daysAgo": days_ago,
        "peakHour": peak_hour,
        "durationHours": duration_hours,
        "newSnowCm": cm_rounded,
        "depthBeforeCm": depth_before,
        "depthAfterCm": depth_after,
        "pistesBefore": pistes_before,
        "pistesAfter": pistes_after,
        "pistesGained": pistes_gained,
        "kmBefore": km_before,
        "kmAfter": km_after,
        "kmGained": km_gained,
        "resultingQuality": "Polvo",
        "isRealData": True,
        "startTimeIso": start_iso,
        "endTimeIso": end_iso,
    }


def detect_last_snowfall_entry(
    resort: dict,
    times: list[str],
    snow_sums: list,
    daily_map: dict[str, dict],
    today: date,
) -> dict | None:
    if not times or not snow_sums:
        return None
    today_iso = today.isoformat()
    last_idx = len(times) - 1
    while last_idx >= 0 and times[last_idx] > today_iso:
        last_idx -= 1
    if last_idx < 0:
        return None

    end_idx = -1
    start_idx = -1
    total_cm = 0.0
    for i in range(last_idx, -1, -1):
        val = float(snow_sums[i] or 0.0) if i < len(snow_sums) else 0.0
        if end_idx == -1 and val >= 2.0:
            end_idx = i
            start_idx = i
            total_cm = val
        elif end_idx != -1 and i == start_idx - 1 and val >= 1.5:
            start_idx = i
            total_cm += val
        elif end_idx != -1:
            break

    if end_idx == -1:
        return None

    cm_rounded = max(2, int(round(total_cm)))
    storm_days = (end_idx - start_idx) + 1
    return _build_last_snowfall_payload(
        start_iso=times[start_idx],
        end_iso=times[end_idx],
        peak_hour=12,
        duration_hours=max(4, min(36, storm_days * 9)),
        cm_rounded=cm_rounded,
        daily_map=daily_map,
        today=today,
    )


def detect_last_snowfall_from_hourly(
    times: list[str],
    hourly_snow: list,
    daily_map: dict[str, dict],
    now: datetime,
) -> dict | None:
    length = min(len(times), len(hourly_snow))
    if length < 24:
        return None

    now_naive = now.replace(tzinfo=None)
    today = now.date()

    last_past_idx = length - 1
    for idx in range(length - 1, -1, -1):
        try:
            dt = datetime.fromisoformat(times[idx])
        except ValueError:
            continue
        if dt <= now_naive:
            last_past_idx = idx
            break

    i = last_past_idx
    while i >= 0:
        val = float(hourly_snow[i] or 0.0)
        if val < 0.15:
            i -= 1
            continue

        event_end_idx = i
        event_start_idx = i
        total_cm = 0.0
        peak_rate = 0.0
        peak_hour = 12
        dry_gap = 0

        j = i
        while j >= 0:
            sv = float(hourly_snow[j] or 0.0)
            if sv >= 0.1:
                event_start_idx = j
                total_cm += sv
                dry_gap = 0
                if sv > peak_rate:
                    peak_rate = sv
                    t_str = times[j]
                    if len(t_str) >= 13 and t_str[11:13].isdigit():
                        peak_hour = int(t_str[11:13])
            else:
                dry_gap += 1
                if dry_gap > 3:
                    break
            j -= 1

        # Si acaba de empezar una nevada mínima (< 2 cm) en las últimas 2 h, buscamos la anterior completa
        is_tiny_ongoing = (last_past_idx - event_end_idx <= 2) and total_cm < 2.0
        if total_cm >= 1.5 and not is_tiny_ongoing:
            start_iso = times[event_start_idx]
            try:
                end_dt = datetime.fromisoformat(times[event_end_idx]) + timedelta(hours=1)
                end_iso = end_dt.strftime("%Y-%m-%dT%H:00")
            except ValueError:
                end_iso = times[event_end_idx]

            duration_hours = max(1, min(96, (event_end_idx - event_start_idx) + 1))
            cm_rounded = max(2, int(round(total_cm)))

            return _build_last_snowfall_payload(
                start_iso=start_iso,
                end_iso=end_iso,
                peak_hour=peak_hour,
                duration_hours=duration_hours,
                cm_rounded=cm_rounded,
                daily_map=daily_map,
                today=today,
            )

        i = j - 1

    return None


def update_last_snowfalls(
    resorts_data: list[dict],
    cleaned_daily: dict[str, dict[str, dict]],
    existing_last: dict[str, dict],
    now: datetime,
) -> dict[str, dict]:
    today = now.date()
    updated = {k: dict(v) for k, v in existing_last.items() if isinstance(v, dict)}

    def merge_candidate(rid: str, cand: dict | None) -> None:
        if not cand:
            return
        prev = updated.get(rid)
        if not prev:
            updated[rid] = cand
            return
        prev_end = str(prev.get("endTimeIso") or "")
        cand_end = str(cand.get("endTimeIso") or "")
        prev_day = prev_end[:10]
        cand_day = cand_end[:10]
        if cand_day > prev_day:
            updated[rid] = cand
            return
        if cand_day < prev_day:
            return
        # Mismo día: priorizar siempre el registro con hora exacta ("T") frente al diario
        prev_has_time = "T" in prev_end
        cand_has_time = "T" in cand_end
        if cand_has_time and not prev_has_time:
            updated[rid] = cand
        elif prev_has_time and not cand_has_time:
            return
        elif cand_end > prev_end or cand["newSnowCm"] >= int(prev.get("newSnowCm") or 0):
            updated[rid] = cand

    # 1) Consulta diaria ligera de últimos 30 días para todas las estaciones
    entries_30 = fetch_open_meteo_daily_snow(resorts_data, past_days=30)
    for r, entry in zip(resorts_data, entries_30):
        daily = entry.get("daily") if isinstance(entry, dict) else None
        if not isinstance(daily, dict):
            continue
        cand = detect_last_snowfall_entry(
            r,
            daily.get("time") or [],
            daily.get("snowfall_sum") or [],
            cleaned_daily.get(r["id"], {}),
            today,
        )
        merge_candidate(r["id"], cand)

    # 2) Enriquecimiento horario exacto (inicio, fin y duración real) en lotes de 10
    # Solo para estaciones con nevada reciente sin hora exacta aún (o de hoy/ayer)
    need_hourly: list[tuple[dict, int]] = []
    for r in resorts_data:
        cur = updated.get(r["id"])
        if not cur:
            continue
        end_iso = str(cur.get("endTimeIso") or "")
        if len(end_iso) < 10:
            continue
        try:
            days_ago = max(0, (today - date.fromisoformat(end_iso[:10])).days)
        except ValueError:
            continue
        if days_ago > 28:
            continue
        has_exact_time = "T" in end_iso and "T" in str(cur.get("startTimeIso") or "")
        if not has_exact_time or days_ago <= 1:
            need_hourly.append((r, days_ago))

    if need_hourly:
        need_hourly.sort(key=lambda item: item[1])
        batch_size = 10
        for start in range(0, len(need_hourly), batch_size):
            chunk = need_hourly[start : start + batch_size]
            batch_resorts = [item[0] for item in chunk]
            max_days = max(item[1] for item in chunk)
            past_days = min(30, max(5, max_days + 4))
            time.sleep(0.5)
            hourly_entries = fetch_open_meteo_hourly_snow(batch_resorts, past_days=past_days)
            for r, entry in zip(batch_resorts, hourly_entries):
                hourly = entry.get("hourly") if isinstance(entry, dict) else None
                if not isinstance(hourly, dict):
                    continue
                cand = detect_last_snowfall_from_hourly(
                    hourly.get("time") or [],
                    hourly.get("snowfall") or [],
                    cleaned_daily.get(r["id"], {}),
                    now,
                )
                merge_candidate(r["id"], cand)

    # 3) Backfill único (90 días) solo para estaciones que aún no tengan ninguna nevada guardada
    missing = [r for r in resorts_data if r["id"] not in updated]
    if missing:
        time.sleep(0.6)
        entries_90 = fetch_open_meteo_daily_snow(missing, past_days=90)
        for r, entry in zip(missing, entries_90):
            daily = entry.get("daily") if isinstance(entry, dict) else None
            if not isinstance(daily, dict):
                continue
            cand = detect_last_snowfall_entry(
                r,
                daily.get("time") or [],
                daily.get("snowfall_sum") or [],
                cleaned_daily.get(r["id"], {}),
                today,
            )
            merge_candidate(r["id"], cand)

    # Refresca daysAgo en todos los registros guardados respecto a hoy
    for entry in updated.values():
        end_iso = str(entry.get("endTimeIso") or "")
        if len(end_iso) >= 10:
            try:
                entry["daysAgo"] = max(0, (today - date.fromisoformat(end_iso[:10])).days)
            except ValueError:
                pass

    return updated


def _ddmmyyyy_to_iso(token: str) -> str | None:
    m = re.match(r"^(\d{1,2})/(\d{1,2})/(\d{4})$", token.strip())
    if not m:
        return None
    d, mo, y = int(m.group(1)), int(m.group(2)), int(m.group(3))
    try:
        return date(y, mo, d).isoformat()
    except ValueError:
        return None


def parse_season_dates_html(body: str, valid_ids: set[str]) -> dict[str, dict]:
    parsed: dict[str, dict] = {}
    cut = body.find("Histórico de apertura")
    if cut != -1:
        body = body[:cut]
    row_blocks = re.split(r'<tr\b|<div class="tr"', body, flags=re.I)[1:]
    for block in row_blocks:
        slug_m = re.search(r"(?:estacion-esqui|espacio-nordico)/([a-z0-9\-]+)/", block)
        if not slug_m:
            continue
        slug = slug_m.group(1)
        rid = SLUG_TO_ID.get(slug, slug)
        if rid not in valid_ids or rid in parsed:
            continue

        cells = re.findall(r"<(?:td|div|a)[^>]*>(.*?)</(?:td|div|a)>", block, flags=re.S | re.I)
        tokens: list[str | None] = []
        for cell in cells:
            txt = strip_tags(cell).lower()
            if not txt:
                continue
            dm = re.search(r"(\d{1,2}/\d{1,2}/\d{4})", txt)
            if dm:
                iso = _ddmmyyyy_to_iso(dm.group(1))
                if iso:
                    tokens.append(iso)
            elif "sin determinar" in txt:
                tokens.append(None)

        if not tokens:
            for m in re.finditer(r"(\d{1,2}/\d{1,2}/\d{4})|sin determinar", block, flags=re.I):
                if m.group(1):
                    tokens.append(_ddmmyyyy_to_iso(m.group(1)))
                else:
                    tokens.append(None)

        if len(tokens) >= 4:
            compact: list[str | None] = []
            i = 0
            while i < len(tokens):
                compact.append(tokens[i])
                if i + 1 < len(tokens) and tokens[i + 1] == tokens[i]:
                    i += 2
                else:
                    i += 1
            tokens = compact

        entry: dict = {}
        if len(tokens) >= 1 and tokens[0]:
            entry["open"] = tokens[0]
        if len(tokens) >= 2 and tokens[1]:
            entry["close"] = tokens[1]
        if entry:
            parsed[rid] = entry
    return parsed


def fetch_season_dates(
    valid_ids: set[str], existing: dict[str, dict]
) -> dict[str, dict]:
    merged = {k: dict(v) for k, v in existing.items() if isinstance(v, dict)}
    urls = [
        "https://www.infonieve.es/estaciones-esqui/fecha-inicio-fin-temporada/",
        "https://www.infonieve.es/esqui-de-fondo/fecha-inicio-fin-temporada/",
    ]
    for url in urls:
        body = fetch_html(url)
        if not body:
            continue
        found = parse_season_dates_html(body, valid_ids)
        for rid, entry in found.items():
            cur = merged.setdefault(rid, {})
            if entry.get("open"):
                cur["open"] = entry["open"]
            if entry.get("close"):
                cur["close"] = entry["close"]
        time.sleep(0.5)
    return merged


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--days", type=int, default=30, help="Días hacia atrás a cubrir")
    parser.add_argument("--force-backfill", action="store_true", help="Re-descarga todos los días")
    args = parser.parse_args()

    resorts_data = json.loads(RESORTS_JSON.read_text(encoding="utf-8"))
    valid_ids = {r["id"] for r in resorts_data}

    existing: dict[str, dict[str, dict]] = {}
    existing_last_snowfalls: dict[str, dict] = {}
    existing_season_dates = {}
    if OUT_JSON.exists():
        try:
            raw = json.loads(OUT_JSON.read_text(encoding="utf-8"))
            existing = raw.get("resorts", {})
            existing_last_snowfalls = raw.get("lastSnowfalls", {})
            existing_season_dates = raw.get("seasonDates", {})
        except Exception:
            existing = {}
            existing_last_snowfalls = {}
            existing_season_dates = {}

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

    last_snowfalls = update_last_snowfalls(
        resorts_data, cleaned, existing_last_snowfalls, now
    )

    season_dates = fetch_season_dates(valid_ids, existing_season_dates)

    OUT_JSON.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "updatedAt": now.isoformat(timespec="seconds"),
        "resorts": cleaned,
        "lastSnowfalls": last_snowfalls,
        "seasonDates": season_dates,
    }
    OUT_JSON.write_text(
        json.dumps(payload, ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8",
    )
    print(f"Saved {OUT_JSON} ({len(cleaned)} resorts).")


if __name__ == "__main__":
    main()
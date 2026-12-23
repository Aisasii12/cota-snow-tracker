#!/usr/bin/env python3
"""
Genera data/daily_forfaits.json cada día para COTA.

- Determina si la fecha actual corresponde a temporada alta o baja en España/Andorra.
- Comprueba tarifas publicadas en Infonieve con timeout corto y fallback seguro.
- Escribe data/daily_forfaits.json para que la app lo descargue una vez al día.
"""

from __future__ import annotations

import json
import re
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path

OUT_PATH = Path("data/daily_forfaits.json")
USER_AGENT = "COTA-Forfait-Bot/1.4.0 (+https://github.com/Aisasii12/cota-snow-tracker)"


def is_high_season(d: date) -> bool:
    if d.weekday() >= 5:
        return True
    if d.month == 12 and 5 <= d.day <= 8:
        return True
    if (d.month == 12 and d.day >= 23) or (d.month == 1 and d.day <= 6):
        return True
    return False


def fetch_text(url: str, timeout: int = 8) -> str | None:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if resp.status == 200:
                return resp.read().decode("utf-8", errors="ignore")
    except Exception:
        return None
    return None


def scrape_infonieve_tariffs(slug: str, is_nordic: bool = False) -> tuple[float | None, float | None]:
    section = "espacio-nordico" if is_nordic else "estacion-esqui"
    html = fetch_text(f"https://www.infonieve.es/{section}/{slug}/")
    if not html:
        return None, None
    adult = None
    child = None
    m_a = re.search(
        r"Forfait\s+adulto[^0-9]{0,60}(\d+(?:[.,]\d{1,2})?)\s*€",
        html,
        re.IGNORECASE | re.DOTALL,
    )
    if m_a:
        adult = float(m_a.group(1).replace(",", "."))
    m_c = re.search(
        r"Forfait\s+infantil[^0-9]{0,60}(\d+(?:[.,]\d{1,2})?)\s*€",
        html,
        re.IGNORECASE | re.DOTALL,
    )
    if m_c:
        child = float(m_c.group(1).replace(",", "."))
    return adult, child


LIVE_CHECK_SLUGS = {
    "baqueira-beret": ("baqueira-beret", False),
    "grandvalira": ("grandvalira", False),
    "ordino-arcalis": ("ordino-arcalis", False),
    "pal-arinsal": ("pal-arinsal", False),
    "sierra-nevada": ("sierra-nevada", False),
    "formigal-panticosa": ("formigal-panticosa", False),
    "cerler": ("cerler", False),
    "la-molina": ("la-molina", False),
    "masella": ("masella", False),
    "boi-taull": ("boi-taull", False),
    "port-aine": ("port-aine", False),
    "espot-esqui": ("espot", False),
    "astun": ("astun", False),
    "candanchu": ("candanchu", False),
}


def main() -> None:
    today = date.today()
    high = is_high_season(today)
    resorts_out: dict[str, dict] = {}

    for rid, (slug, is_nordic) in LIVE_CHECK_SLUGS.items():
        adult, child = scrape_infonieve_tariffs(slug, is_nordic)
        entry: dict = {}
        if adult is not None and 5.0 <= adult <= 120.0:
            entry["adult"] = round(adult, 2)
        if child is not None and 2.0 <= child <= 100.0:
            entry["child"] = round(child, 2)
        if entry:
            entry["source"] = "infonieve"
            resorts_out[rid] = entry

    payload = {
        "date": today.isoformat(),
        "updatedAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "seasonMode": "high" if high else "low",
        "resorts": resorts_out,
    }

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_PATH.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {OUT_PATH} ({len(resorts_out)} live checks, season={payload['seasonMode']})")


if __name__ == "__main__":
    main()
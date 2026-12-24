#!/usr/bin/env python3
"""
Actualizador diario de tarifas oficiales de forfaits para COTA.

- En temporada: consulta las webs oficiales de tarifas/compra de cada estación
  (usando Chromium vía Playwright para tiendas JS dinámicas si se pasa --use-browser)
  y guarda tanto los precios del día (`tiers`) como el estándar (`lastSeasonStandard`).
- Fuera de temporada: congela y sirve la tarifa estándar de la última temporada activa
  (`mode: "off_season_standard"`), evitando precios de verano/bikepark o vacíos.
"""

from __future__ import annotations

import argparse
import html as html_lib
import json
import re
import ssl
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Any

OUT_PATH = Path("data/daily_forfaits.json")
HISTORY_PATH = Path("data/daily_history.json")
USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 COTA-Forfait-Bot/1.4.2"
)


def current_season_label(d: date) -> str:
    start_y = d.year if d.month >= 10 else d.year - 1
    return f"{start_y}-{start_y + 1}"


def is_high_season(d: date) -> bool:
    if d.weekday() >= 5:
        return True
    if d.month == 12 and 5 <= d.day <= 8:
        return True
    if (d.month == 12 and d.day >= 23) or (d.month == 1 and d.day <= 6):
        return True
    return False


def is_resort_off_season(rid: str, today: date, season_dates: dict[str, Any]) -> bool:
    info = season_dates.get(rid)
    if isinstance(info, dict):
        open_raw = str(info.get("open") or "")[:10]
        close_raw = str(info.get("close") or "")[:10]
        try:
            if len(close_raw) == 10 and today > date.fromisoformat(close_raw):
                return True
        except ValueError:
            pass
        try:
            if len(open_raw) == 10 and today < date.fromisoformat(open_raw):
                return True
        except ValueError:
            pass
        if len(open_raw) == 10 or len(close_raw) == 10:
            return False
    return 5 <= today.month <= 10


def fetch_html(url: str, timeout: int = 12) -> str | None:
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "es-ES,es;q=0.9,ca;q=0.8",
        },
    )
    ctx = ssl.create_default_context()
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            if resp.status == 200:
                return resp.read().decode("utf-8", errors="ignore")
    except Exception:
        return None
    return None


def clean_text(raw_html: str) -> str:
    no_scripts = re.sub(
        r"<(script|style|noscript)[^>]*>.*?</\1>", " ", raw_html, flags=re.I | re.S
    )
    text = re.sub(r"<[^>]+>", " ", no_scripts)
    text = html_lib.unescape(text)
    return re.sub(r"\s+", " ", text).strip()


def parse_euro(raw: str) -> float | None:
    try:
        val = float(raw.replace(".", "").replace(",", ".")) if "," in raw else float(raw)
        return round(val, 2)
    except ValueError:
        return None


def find_price_after(
    text: str, pattern: str, min_v: float = 1.0, max_v: float = 120.0
) -> float | None:
    m = re.search(pattern + r"[^€]{0,80}?(\d{1,3}(?:[.,]\d{1,2})?)\s*€", text, re.I)
    if not m:
        return None
    val = parse_euro(m.group(1))
    if val is not None and min_v <= val <= max_v:
        return val
    return None


def find_two_prices_after(
    text: str, pattern: str, min_v: float = 1.0, max_v: float = 120.0
) -> tuple[float | None, float | None]:
    m = re.search(
        pattern
        + r"[^€]{0,80}?(\d{1,3}(?:[.,]\d{1,2})?)\s*€[^€]{0,40}?(\d{1,3}(?:[.,]\d{1,2})?)\s*€",
        text,
        re.I,
    )
    if not m:
        return None, None
    a = parse_euro(m.group(1))
    b = parse_euro(m.group(2))
    a = a if (a is not None and min_v <= a <= max_v) else None
    b = b if (b is not None and min_v <= b <= max_v) else None
    return a, b


def scrape_baqueira() -> dict[str, Any] | None:
    raw = fetch_html("https://www.baqueira.es/es/tarifas")
    if not raw:
        return None
    txt = clean_text(raw)
    adult_pass, _ = find_two_prices_after(txt, r"1\s*D[ÍI]A\s+ADULTO", 30, 110)
    if adult_pass is None:
        adult_pass = find_price_after(txt, r"1\s*D[ÍI]A\s+ADULTO", 30, 110)
    child_pass, _ = find_two_prices_after(txt, r"1\s*D[ÍI]A\s+INFANTIL", 20, 90)
    if child_pass is None:
        child_pass = find_price_after(txt, r"1\s*D[ÍI]A\s+INFANTIL", 20, 90)
    tiers: dict[str, float] = {}
    if adult_pass:
        tiers["adulto"] = adult_pass
    if child_pass:
        tiers["infantil"] = child_pass
    return {"tiers": tiers, "source": "baqueira.es"} if tiers else None


def scrape_fgc_pirineu365(slug: str) -> dict[str, Any] | None:
    urls = [
        f"https://pirineu365.cat/es/{slug}/estacion/tarifas/",
        f"https://pirineu365.cat/{slug}/estacio/tarifes/",
    ]
    txt = None
    for u in urls:
        raw = fetch_html(u)
        if raw:
            txt = clean_text(raw)
            if "1 d" in txt.lower():
                break
    if not txt:
        return None
    m = re.search(r"1\s*d[íi]a\b(.*?)(?:2\s*d[íi][ae]s|$)", txt, re.I)
    block = m.group(1) if m else txt
    tiers: dict[str, float] = {}
    adult = find_price_after(block, r"Adult[oa]?\s*\(25", 15, 90)
    youth = find_price_after(block, r"Jov[ea]n?\s*\(12", 12, 85)
    child = find_price_after(block, r"Infant(?:il)?\s*\(7", 10, 75)
    vet1 = find_price_after(block, r"Veter[aà]n?o?\s*I\s*\(65", 10, 75)
    minor = find_price_after(block, r"Menor\s*\((?:hasta|fins)", 1, 25)
    if adult:
        tiers["adulto"] = adult
    if youth:
        tiers["joven"] = youth
    if child:
        tiers["infantil"] = child
    if vet1:
        tiers["veterano i"] = vet1
    if minor:
        tiers["menor"] = minor
    return {"tiers": tiers, "source": "pirineu365.cat"} if tiers else None


def scrape_masella(high: bool) -> dict[str, Any] | None:
    raw = fetch_html("https://www.masella.com/es/paginas/forfait")
    if not raw:
        return None
    txt = clean_text(raw)
    m = re.search(r"FORFAIT\s+DE\s+UN\s+D[ÍI]A(.*?)(?:PACKS\s+FIDELIZACI|$)", txt, re.I)
    block = m.group(1) if m else txt
    tiers: dict[str, float] = {}
    adult = find_price_after(block, r"Adulto\*?", 25, 90)
    youth = find_price_after(block, r"Joven\*?", 20, 85)
    child = find_price_after(block, r"Infantil\*?", 15, 80)
    minor = find_price_after(block, r"Menores", 2, 25)
    vet1 = find_price_after(
        block,
        r"Veterano\s+I\s*\(S[áa]bados" if high else r"Veterano\s+I\*{0,2}\s*\(Lunes",
        15,
        75,
    )
    vet2 = find_price_after(block, r"Veterano\s+II", 2, 25)
    if adult:
        tiers["adulto"] = adult
    if youth:
        tiers["joven"] = youth
    if child:
        tiers["infantil"] = child
    if minor:
        tiers["menor"] = minor
    if vet1:
        tiers["veterano i"] = vet1
    if vet2:
        tiers["veterano ii"] = vet2
    return {"tiers": tiers, "source": "masella.com"} if tiers else None


def scrape_astun_candanchu() -> dict[str, Any] | None:
    raw = fetch_html("https://candanchu.com/es/forfaits")
    if not raw:
        return None
    txt = clean_text(raw)
    adult = find_price_after(txt, r"Ast[úu]n\s*\+\s*Candanch[úu]", 30, 90)
    child = find_price_after(txt, r"infantil\s*\(6\s*a\s*11", 20, 80)
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
        tiers["sénior"] = child
    return {"tiers": tiers, "source": "candanchu.com"} if tiers else None


def scrape_alto_campoo() -> dict[str, Any] | None:
    raw = fetch_html("https://altocampoo.com/tarifas/")
    if not raw:
        return None
    txt = clean_text(raw)
    a_off, a_web = find_two_prices_after(txt, r"Adulto\s+D[íi]a", 15, 75)
    c_off, c_web = find_two_prices_after(txt, r"Infantil\s+D[íi]a", 10, 60)
    m_off, m_web = find_two_prices_after(txt, r"Menor\s+de\s+7", 1, 20)
    s_off, s_web = find_two_prices_after(txt, r"Mayor\s+de\s+70", 1, 20)
    tiers: dict[str, float] = {}
    if a_web or a_off:
        tiers["adulto"] = a_web or a_off  # type: ignore[assignment]
    if c_web or c_off:
        tiers["infantil"] = c_web or c_off  # type: ignore[assignment]
    if m_web or m_off:
        tiers["menor"] = m_web or m_off  # type: ignore[assignment]
    if s_web or s_off:
        tiers["mayor +70"] = s_web or s_off  # type: ignore[assignment]
    return {"tiers": tiers, "source": "altocampoo.com"} if tiers else None


def scrape_asturias(url: str, high: bool, source: str) -> dict[str, Any] | None:
    raw = fetch_html(url)
    if not raw:
        return None
    txt = clean_text(raw)
    pat = r"D[íi]a(?:\s+en)?\s+temporada\s+alta" if high else r"D[íi]a(?:\s+en)?\s+temporada\s+baja"
    adult, child = find_two_prices_after(txt, pat, 10, 60)
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
        tiers["veterano"] = child
    return {"tiers": tiers, "source": source} if tiers else None


def scrape_leon(url: str, high: bool, source: str) -> dict[str, Any] | None:
    raw = fetch_html(url)
    if not raw:
        return None
    txt = clean_text(raw)
    a_hi, a_lo = find_two_prices_after(txt, r"1\s*D[íi]a\s+Adulto", 8, 55)
    c_hi, c_lo = find_two_prices_after(txt, r"1\s*D[íi]a\s+Infantil", 5, 50)
    adult = a_hi if high else a_lo
    child = c_hi if high else c_lo
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
        tiers["veterano"] = child
    return {"tiers": tiers, "source": source} if tiers else None


def scrape_valdezcaray(high: bool) -> dict[str, Any] | None:
    raw = fetch_html("https://www.valdezcaray.es/tarifas-y-calendario/")
    if not raw:
        return None
    txt = clean_text(raw)
    marker = (
        r"Abono\s+de\s+d[íi]a\s*[–-]\s*Temporada\s+alta"
        if high
        else r"Abono\s+de\s+d[íi]a\s*[–-]\s*Temporada\s+baja"
    )
    m = re.search(
        marker + r"(.*?)(?:Abono\s+de\s+d[íi]a|Mi[ée]rcoles|Abono\s+de\s+temporada|$)",
        txt,
        re.I,
    )
    block = m.group(1) if m else txt
    adult = find_price_after(block, r"Adulto\b", 12, 55)
    child = find_price_after(block, r"Infantil\b", 8, 45)
    vet = find_price_after(block, r"Mayores\s+65", 1, 35)
    minor = find_price_after(block, r"menores\s+de\s+4", 1, 20)
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
    if vet:
        tiers["veterano"] = vet
    if minor:
        tiers["menor"] = minor
    return {"tiers": tiers, "source": "valdezcaray.es"} if tiers else None


def find_all_prices_after(
    text: str, pattern: str, count: int = 3, min_v: float = 1.0, max_v: float = 120.0
) -> list[float]:
    m = re.search(pattern, text, re.I)
    if not m:
        return []
    window = text[m.end() : m.end() + 160]
    found: list[float] = []
    for raw in re.findall(r"(\d{1,3}(?:[.,]\d{1,2})?)\s*€", window):
        val = parse_euro(raw)
        if val is not None and min_v <= val <= max_v:
            found.append(val)
            if len(found) >= count:
                break
    return found


def scrape_valdesqui(high: bool) -> dict[str, Any] | None:
    raw = fetch_html("https://valdesqui.es/forfait-de-dia/")
    if not raw:
        return None
    txt = clean_text(raw)
    a_vals = find_all_prices_after(txt, r"Adultos?\s+13[\-–]64", 3, 20, 75)
    c_vals = find_all_prices_after(txt, r"Ni[ñn]os?\s+3[\-–]12", 3, 15, 65)
    v_vals = find_all_prices_after(txt, r"Veteranos?\s+mayores\s+de\s+65", 3, 15, 65)
    tiers: dict[str, float] = {}
    if a_vals:
        tiers["adulto"] = a_vals[0] if high else a_vals[-1]
    if c_vals:
        tiers["infantil"] = c_vals[0] if high else c_vals[-1]
    if v_vals:
        tiers["veterano"] = v_vals[0] if high else v_vals[-1]
    return {"tiers": tiers, "source": "valdesqui.es"} if tiers else None

def scrape_tavascan(high: bool) -> dict[str, Any] | None:
    raw = fetch_html(
        "https://www.tavascan365.com/estacio-de-muntanya-de-tavascan/venda-de-forfets-per-a-lestacio-de-tavascan/"
    )
    if not raw:
        return None
    txt = clean_text(raw)
    m_a = re.search(r"Adults\s*\(12\s*a\s*64(.*?)Infantils", txt, re.I)
    m_c = re.search(r"Infantils\s*\(6\s*a\s*11(.*?)(?:Cinta|Promocions|$)", txt, re.I)
    adult = find_price_after(m_a.group(1), r"1\s*dia" if high else r"Laborable", 10, 50) if m_a else None
    child = find_price_after(m_c.group(1), r"1\s*dia" if high else r"Laborable", 8, 40) if m_c else None
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
    return {"tiers": tiers, "source": "tavascan365.com"} if tiers else None


def scrape_tot_nordic() -> dict[str, Any] | None:
    raw = fetch_html("https://www.totnordic.com/es/venta-del-forfait-de-temporada-y-otras-tarifas/")
    if not raw:
        return None
    txt = clean_text(raw)
    m_a = re.search(r"Forfait\s+adulto(.*?)Forfait\s+infantil", txt, re.I)
    m_c = re.search(r"Forfait\s+infantil(.*?)(?:Alquiler|$)", txt, re.I)
    adult = find_price_after(m_a.group(1), r"D[íi]a\s+de\s+esqu[íi]", 6, 35) if m_a else None
    child = find_price_after(m_c.group(1), r"D[íi]a\s+de\s+esqu[íi]", 3, 25) if m_c else None
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
        tiers["veterano"] = child
    return {"tiers": tiers, "source": "totnordic.com"} if tiers else None


def scrape_somport() -> dict[str, Any] | None:
    raw = fetch_html("https://lesomport.com/es/tarifas-espace-somport/")
    if not raw:
        return None
    txt = clean_text(raw)
    adult = find_price_after(txt, r"TARIFAS\s+JORNADA.*?Adulto", 5, 30)
    return {"tiers": {"adulto": adult}, "source": "lesomport.com"} if adult else None


class _BrowserSession:
    def __init__(self, enabled: bool) -> None:
        self.enabled = enabled
        self._pw = None
        self._browser = None

    def fetch_text(self, url: str, wait_ms: int = 3000) -> str | None:
        if not self.enabled:
            return None
        try:
            if self._browser is None:
                from playwright.sync_api import sync_playwright  # type: ignore

                self._pw = sync_playwright().start()
                self._browser = self._pw.chromium.launch(headless=True)
            page = self._browser.new_page(locale="es-ES", user_agent=USER_AGENT)
            try:
                page.goto(url, wait_until="domcontentloaded", timeout=20000)
                page.wait_for_timeout(wait_ms)
                return re.sub(r"\s+", " ", page.inner_text("body")).strip()
            finally:
                page.close()
        except Exception:
            return None

    def close(self) -> None:
        try:
            if self._browser is not None:
                self._browser.close()
            if self._pw is not None:
                self._pw.stop()
        except Exception:
            pass


def scrape_aramon_dynamic(slug: str, browser: _BrowserSession) -> dict[str, Any] | None:
    url = f"https://www.aramon.com/{slug}/comprar-forfait-{slug}"
    txt = browser.fetch_text(url)
    if not txt:
        raw = fetch_html(url)
        txt = clean_text(raw) if raw else None
    if not txt:
        return None
    adult = find_price_after(txt, r"Precio\s+adulto\s*:", 30, 85)
    return {"tiers": {"adulto": adult}, "source": "aramon.com"} if adult else None


def scrape_dynamic_browser_generic(
    url: str,
    source: str,
    browser: _BrowserSession,
    min_v: float = 35.0,
    max_v: float = 95.0,
) -> dict[str, Any] | None:
    txt = browser.fetch_text(url, wait_ms=3500)
    if not txt:
        return None
    adult = find_price_after(
        txt,
        r"(?:Forfait\s+(?:de\s+)?1\s*d[íi]a|1\s*d[íi]a\s+adulto|Adulto\s*\([^)]*\))",
        min_v,
        max_v,
    )
    return {"tiers": {"adulto": adult}, "source": source} if adult else None

def load_json_safe(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Actualiza data/daily_forfaits.json desde las webs oficiales."
    )
    parser.add_argument(
        "--use-browser",
        action="store_true",
        help="Usa Playwright Chromium para las tiendas dinámicas JS si está instalado.",
    )
    args = parser.parse_args()

    today = date.today()
    today_iso = today.isoformat()
    high = is_high_season(today)
    season_lbl = current_season_label(today)

    history_data = load_json_safe(HISTORY_PATH)
    season_dates = history_data.get("seasonDates")
    if not isinstance(season_dates, dict):
        season_dates = {}

    prev_payload = load_json_safe(OUT_PATH)
    prev_resorts = prev_payload.get("resorts")
    if not isinstance(prev_resorts, dict):
        prev_resorts = {}

    shared_cache: dict[str, dict[str, Any] | None] = {}

    def get_shared(key: str, fn) -> dict[str, Any] | None:
        if key not in shared_cache:
            shared_cache[key] = fn()
        return shared_cache[key]

    browser = _BrowserSession(args.use_browser)
    scrapers: dict[str, Any] = {
        "baqueira-beret": scrape_baqueira,
        "la-molina": lambda: scrape_fgc_pirineu365("lamolina"),
        "boi-taull": lambda: scrape_fgc_pirineu365("boitaull"),
        "port-aine": lambda: scrape_fgc_pirineu365("portaine"),
        "espot-esqui": lambda: scrape_fgc_pirineu365("espotesqui"),
        "vallter-2000": lambda: scrape_fgc_pirineu365("vallter"),
        "vall-de-nuria": lambda: scrape_fgc_pirineu365("valldenuria"),
        "masella": lambda: scrape_masella(high),
        "astun": lambda: get_shared("astun_candanchu", scrape_astun_candanchu),
        "candanchu": lambda: get_shared("astun_candanchu", scrape_astun_candanchu),
        "alto-campoo": scrape_alto_campoo,
        "fuentes-de-invierno": lambda: scrape_asturias(
            "https://fuentesdeinvierno.com/es/37/tarifas.html", high, "fuentesdeinvierno.com"
        ),
        "valgrande-pajares": lambda: scrape_asturias(
            "https://www.valgrande-pajares.com/tarifas-y-calendario/", high, "valgrande-pajares.com"
        ),
        "san-isidro": lambda: scrape_leon(
            "https://www.nieveleonsanisidro.com/tarifas_forfaits_abonos_alquiler/forfaits/",
            high,
            "nieveleonsanisidro.com",
        ),
        "valle-laciana-leitariegos": lambda: scrape_leon(
            "https://www.nieveleonleitariegos.com/tarifas_forfaits_abonos_alquiler/forfaits/",
            high,
            "nieveleonleitariegos.com",
        ),
        "valdezcaray": lambda: scrape_valdezcaray(high),
        "valdesqui": lambda: scrape_valdesqui(high),
        "tavascan": lambda: scrape_tavascan(high),
        "tuixent-la-vansa": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "aransa": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "llessui-lles": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "guils-fontanera": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "somport-candanchu": scrape_somport,
        "formigal-panticosa": lambda: scrape_aramon_dynamic("formigal-panticosa", browser),
        "cerler": lambda: scrape_aramon_dynamic("cerler", browser),
        "javalambre": lambda: scrape_aramon_dynamic("javalambre", browser),
        "valdelinares": lambda: scrape_aramon_dynamic("valdelinares", browser),
        "grandvalira": lambda: scrape_dynamic_browser_generic(
            "https://www.grandvalira.com/es/forfait/dia", "grandvalira.com", browser
        ),
        "ordino-arcalis": lambda: scrape_dynamic_browser_generic(
            "https://www.ordinoarcalis.com/es/forfait/dia", "ordinoarcalis.com", browser
        ),
        "pal-arinsal": lambda: scrape_dynamic_browser_generic(
            "https://www.palarinsal.com/es/forfait/forfait-dia", "palarinsal.com", browser
        ),
        "sierra-nevada": lambda: scrape_dynamic_browser_generic(
            "https://centrocomercio.sierranevada.es/forfait-dias-consecutivos",
            "sierranevada.es",
            browser,
        ),
    }

    resorts_out: dict[str, dict[str, Any]] = {}
    live_count = 0
    off_season_count = 0

    all_ids = sorted(set(scrapers.keys()) | set(prev_resorts.keys()))
    try:
        for rid in all_ids:
            prev = prev_resorts.get(rid) if isinstance(prev_resorts.get(rid), dict) else {}
            prev_standard = prev.get("lastSeasonStandard")
            if not isinstance(prev_standard, dict):
                prev_standard = prev.get("tiers") if isinstance(prev.get("tiers"), dict) else None

            if is_resort_off_season(rid, today, season_dates):
                off_season_count += 1
                if prev_standard:
                    resorts_out[rid] = {
                        "mode": "off_season_standard",
                        "season": prev.get("season") or season_lbl,
                        "source": prev.get("source") or "official",
                        "tiers": prev_standard,
                        "lastSeasonStandard": prev_standard,
                        "updatedDate": prev.get("updatedDate") or today_iso,
                    }
                continue

            scraped = None
            if rid in scrapers:
                try:
                    scraped = scrapers[rid]()
                except Exception:
                    scraped = None

            if scraped and isinstance(scraped.get("tiers"), dict) and scraped["tiers"]:
                live_count += 1
                merged_standard = dict(prev_standard) if isinstance(prev_standard, dict) else {}
                if high or not merged_standard:
                    merged_standard.update(scraped["tiers"])
                else:
                    for k, v in scraped["tiers"].items():
                        merged_standard.setdefault(k, v)
                resorts_out[rid] = {
                    "mode": "live_official",
                    "season": season_lbl,
                    "seasonMode": "high" if high else "low",
                    "source": scraped.get("source") or "official",
                    "tiers": scraped["tiers"],
                    "lastSeasonStandard": merged_standard,
                    "updatedDate": today_iso,
                }
            elif prev:
                kept = dict(prev)
                kept["stale"] = True
                resorts_out[rid] = kept
    finally:
        browser.close()

    payload = {
        "date": today_iso,
        "updatedAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "season": season_lbl,
        "seasonMode": "high" if high else "low",
        "resorts": resorts_out,
    }

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_PATH.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(
        f"Wrote {OUT_PATH} (live_official={live_count}, off_season={off_season_count}, "
        f"total={len(resorts_out)}, seasonMode={payload['seasonMode']})"
    )


if __name__ == "__main__":
    main()
#!/usr/bin/env python3
"""
Actualizador diario de tarifas oficiales de forfaits para COTA.

- En temporada:
  1. Consulta webs oficiales HTML (Baqueira, Masella, Astún/Candanchú, Alto Campoo,
     Asturias, León, Valdezcaray, Valdesquí, Tavascan, Tot Nòrdic, Somport y tablas
     de respaldo de Pirineu365).
  2. Con `--use-browser` (Playwright Chromium), interactúa con las 4 tiendas dinámicas
     (Aramón, Grandvalira Resorts, Sierra Nevada y Pirineu365/FGC Turisme): acepta
     cookies, selecciona 1 día para HOY e intercepta tanto JSON de red como el DOM.
- Fuera de temporada:
  Congela la tarifa estándar de la última temporada activa (`mode: "off_season_standard"`).
"""

from __future__ import annotations

import argparse
import html as html_lib
import json
import re
import os
import ssl
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Any

OUT_PATH = Path("data/daily_forfaits.json")
HISTORY_PATH = Path("data/daily_history.json")
USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 COTA-Forfait-Bot/1.4.3"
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
        s = raw.strip().replace("€", "").strip()
        if "," in s and "." in s:
            s = s.replace(".", "").replace(",", ".")
        elif "," in s:
            s = s.replace(",", ".")
        val = float(s)
        return round(val, 2)
    except ValueError:
        return None


def find_price_after(
    text: str,
    pattern: str,
    min_v: float = 1.0,
    max_v: float = 120.0,
    max_gap: int = 85,
) -> float | None:
    m = re.search(
        pattern + r"[^€]{0," + str(max_gap) + r"}?(\d{1,3}(?:[.,]\d{1,2})?)\s*€",
        text,
        re.I,
    )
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


def extract_tiers_from_json_payloads(
    payloads: list[Any], today_iso: str, min_adult: float = 20.0, max_adult: float = 110.0
) -> dict[str, float]:
    """Escanea respuestas JSON interceptadas buscando tarifas de 1 día para HOY."""
    tiers: dict[str, float] = {}
    dmy_slash = f"{today_iso[8:10]}/{today_iso[5:7]}/{today_iso[0:4]}"
    dmy_dash = f"{today_iso[8:10]}-{today_iso[5:7]}-{today_iso[0:4]}"
    date_tokens = {today_iso, dmy_slash, dmy_dash}

    def classify_label(label: str) -> str | None:
        s = label.lower()
        if any(
            bad in s
            for bad in (
                "temporada", "season", "alquiler", "rental", "hotel", "pack",
                "seguro", "insurance", "medio", "tarde", "half",
                "2 d", "3 d", "4 d", "5 d", "nocturn", "peaton", "peatón", "debutant",
            )
        ):
            return None
        if any(k in s for k in ("adulto", "adult")):
            return "adulto"
        if any(k in s for k in ("joven", "jove", "junior", "júnior", "juvenil")):
            return "joven"
        if any(k in s for k in ("infantil", "child", "niño", "nino", "infant")):
            return "infantil"
        if any(k in s for k in ("chiquit", "menor", "baby", "benjam")):
            return "menor"
        if "veterano ii" in s or "veterà ii" in s or "70" in s or "75" in s:
            return "veterano ii"
        if any(k in s for k in ("veterano", "veterà", "senior", "sénior")):
            return "veterano"
        return None

    def num_val(v: Any) -> float | None:
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            return round(float(v), 2)
        if isinstance(v, str):
            return parse_euro(v)
        return None

    def walk(node: Any, ctx_label: str = "", date_matched: bool = False) -> None:
        if isinstance(node, dict):
            node_dates = [
                str(node.get(k) or "")[:10]
                for k in ("date", "fecha", "day", "dia", "startDate", "from", "validFrom")
                if node.get(k) is not None
            ]
            if node_dates:
                if any(any(tok in nd for tok in date_tokens) for nd in node_dates):
                    date_matched = True
                elif any(re.match(r"^\d{4}-\d{2}-\d{2}$", nd) for nd in node_dates):
                    return

            for dk in ("days", "dias", "numDays", "duration", "num_days"):
                dv = node.get(dk)
                if isinstance(dv, (int, float)) and dv != 1:
                    return

            label_parts = [
                str(node.get(k) or "")
                for k in (
                    "name", "title", "label", "tariff", "tarifa", "category",
                    "categoria", "type", "tipo", "ageGroup", "description",
                )
                if isinstance(node.get(k), str)
            ]
            local_label = " ".join(label_parts).strip() or ctx_label
            tier = classify_label(local_label)

            for pk in (
                "price", "pvp", "amount", "onlinePrice", "webPrice",
                "finalPrice", "precio", "importe", "rate",
            ):
                pv = num_val(node.get(pk))
                if pv is not None and pv > 0:
                    if tier == "adulto" and min_adult <= pv <= max_adult:
                        tiers.setdefault("adulto", pv)
                    elif tier and tier != "adulto" and 1.0 <= pv <= max_adult:
                        tiers.setdefault(tier, pv)
                    elif date_matched and min_adult <= pv <= max_adult and "adulto" not in tiers:
                        tiers.setdefault("adulto", pv)

            for k, v in node.items():
                ks = str(k)
                if ks[:10] in date_tokens:
                    pv = num_val(v)
                    if pv is not None and min_adult <= pv <= max_adult:
                        tiers.setdefault("adulto", pv)
                    else:
                        walk(v, local_label, True)
                else:
                    walk(v, local_label, date_matched)
        elif isinstance(node, list):
            for item in node[:120]:
                walk(item, ctx_label, date_matched)

    for payload in payloads:
        walk(payload)
    return tiers


class _BrowserSession:
    def __init__(self, enabled: bool, debug: bool = False) -> None:
        self.enabled = enabled
        self.debug = debug
        self._pw = None
        self._browser = None
        self._failed = False

    def _ensure_browser(self):
        if not self.enabled or self._failed:
            return None
        if self._browser is None:
            try:
                from playwright.sync_api import sync_playwright  # type: ignore

                self._pw = sync_playwright().start()
                launch_args = [
                    "--disable-blink-features=AutomationControlled",
                    "--no-sandbox",
                    "--disable-dev-shm-usage",
                ]
                chrome_paths = [
                    "/usr/bin/google-chrome",
                    "/usr/bin/google-chrome-stable",
                    "/usr/bin/chromium-browser",
                    "/usr/bin/chromium",
                ]
                exe = next((p for p in chrome_paths if os.path.exists(p)), None)
                if exe:
                    self._browser = self._pw.chromium.launch(
                        headless=True,
                        executable_path=exe,
                        args=launch_args,
                    )
                    if self.debug:
                        print(f"  [BROWSER] Chrome del sistema arrancado ({exe})")
                else:
                    self._browser = self._pw.chromium.launch(
                        headless=True,
                        args=launch_args,
                    )
                    if self.debug:
                        print("  [BROWSER] Chromium Playwright arrancado")
                if self.debug:
                    print("  [BROWSER] Chromium headless arrancado correctamente")
            except Exception as exc:
                self._failed = True
                print(f"  [BROWSER ERROR] No se pudo arrancar Playwright/Chromium: {exc}")
                return None
        return self._browser

    def new_page(self):
        browser = self._ensure_browser()
        if browser is None:
            return None
        context = browser.new_context(
            locale="es-ES",
            timezone_id="Europe/Madrid",
            user_agent=USER_AGENT,
            viewport={"width": 1366, "height": 900},
        )
        page = context.new_page()
        page.set_default_timeout(15000)
        return context, page

    @staticmethod
    def latest_page(context, fallback_page):
        pages = context.pages
        return pages[-1] if pages else fallback_page

    @staticmethod
    def dismiss_cookies(page) -> None:
        selectors = [
            "#onetrust-accept-btn-handler",
            "button:has-text('Aceptar todas')",
            "button:has-text('Aceptar todo')",
            "button:has-text('Aceptar y cerrar')",
            "button:has-text('Aceptar')",
            "button:has-text('Acceptar')",
            "button:has-text('Accept all')",
            "button:has-text('Accept')",
            "[id*='cookie'] button",
            "[class*='cookie'] button",
        ]
        for sel in selectors:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=600):
                    loc.click(timeout=1500)
                    page.wait_for_timeout(400)
                    return
            except Exception:
                continue

    @staticmethod
    def attach_json_collector(context) -> tuple[list[Any], list[str]]:
        collected: list[Any] = []
        interesting_urls: list[str] = []

        def on_response(resp) -> None:
            try:
                if resp.status != 200:
                    return
                ctype = (resp.headers.get("content-type") or "").lower()
                if "json" not in ctype:
                    return
                url_l = resp.url.lower()
                if any(
                    skip in url_l
                    for skip in (
                        "google-analytics", "googletagmanager", "facebook",
                        "hotjar", "sentry", "clarity", "cookie", "consent",
                    )
                ):
                    return
                if any(
                    kw in url_l
                    for kw in ("price", "precio", "tarif", "forfait", "pass", "calendar", "product", "ticket", "ski")
                ):
                    if len(interesting_urls) < 8:
                        interesting_urls.append(resp.url[:140])
                if len(collected) >= 50:
                    return
                collected.append(resp.json())
            except Exception:
                pass

        context.on("response", on_response)
        return collected, interesting_urls

    def log_miss_details(self, tag: str, page, json_urls: list[str]) -> None:
        if not self.debug:
            return
        try:
            title = (page.title() or "").strip()
            body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            euro_hits = re.findall(r".{0,20}\d{1,3}(?:[.,]\d{1,2})?\s*€.{0,12}", body)[:6]
            print(f"  [DEBUG {tag}] url={page.url} | title={title!r} | json={json_urls}")
            print(f"  [DEBUG {tag}] euros={euro_hits} | sample={body[:220]!r}")
        except Exception as exc:
            print(f"  [DEBUG {tag}] sin lectura DOM: {exc}")

    def close(self) -> None:
        try:
            if self._browser is not None:
                self._browser.close()
            if self._pw is not None:
                self._pw.stop()
        except Exception:
            pass

# ── EXTRACTORES HTML OFICIALES ───────────────────────────────────────────────

def scrape_baqueira(browser: _BrowserSession) -> dict[str, Any] | None:
    url = "https://www.baqueira.es/es/tarifas"
    raw = fetch_html(url)
    txt = clean_text(raw) if raw else ""

    if "1 DÍA ADULTO" not in txt.upper() and "1 DIA ADULTO" not in txt.upper():
        pair = browser.new_page()
        if pair is not None:
            ctx, page = pair
            try:
                page.goto(url, wait_until="domcontentloaded", timeout=22000)
                page.wait_for_timeout(2500)
                browser.dismiss_cookies(page)
                txt = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            except Exception as exc:
              if browser.debug:
                  print(f"  [DEBUG baqueira EXC] {type(exc).__name__}: {exc}")
            finally:
                try:
                    ctx.close()
                except Exception:
                    pass

    if not txt:
        return None
    adult_pass, _ = find_two_prices_after(txt, r"1\s*D[ÍI]A\s+ADULTO", 30, 110)
    if adult_pass is None:
        adult_pass = find_price_after(txt, r"1\s*D[ÍI]A\s+ADULTO", 30, 110)
    child_pass, _ = find_two_prices_after(txt, r"1\s*D[ÍI]A\s+INFANTIL", 20, 90)
    if child_pass is None:
        child_pass = find_price_after(txt, r"1\s*D[ÍI]A\s+INFANTIL", 20, 90)
    m_esp = re.search(r"ESPECIALES(.*?)(?:SEGUROS|$)", txt, re.I)
    senior_day = find_price_after(m_esp.group(1), r"SENIOR", 1, 30) if m_esp else None
    baby_day = find_price_after(m_esp.group(1), r"BABY", 1, 30) if m_esp else None

    tiers: dict[str, float] = {}
    if adult_pass:
        tiers["adulto"] = adult_pass
    if child_pass:
        tiers["infantil"] = child_pass
    if senior_day:
        tiers["sénior"] = senior_day
    if baby_day:
        tiers["baby"] = baby_day
    if not tiers and browser.debug:
      print(f"  [DEBUG baqueira] len(txt)={len(txt)} | sample={txt[:240]!r}")
    return {"tiers": tiers, "source": "baqueira.es"} if tiers else None

def scrape_fgc_static_table(slug: str) -> dict[str, Any] | None:
    if slug == "valldenuria":
        urls = [
            "https://pirineu365.cat/es/valldenuria/experiencias/esqui-alpino-vall-de-nuria/",
            "https://pirineu365.cat/es/valldenuria/estacion/tarifas/",
        ]
        for u in urls:
            raw = fetch_html(u)
            if not raw:
                continue
            txt = clean_text(raw)
            m = re.search(
                r"(?:Ver\s+tarifas|Ver\s+tarifes)?\s*1\s*d[íi]a\s+(?:Tipo|Tipus)\s+(?:Precio|Preu)(.*?)(?:Desde\s+\d|Des\s+de\s+\d|2\s*d[íi][ae]s|1\s*tarde|1\s*tarda|1\s*d[íi]a\s*[–-]|$)",
                txt,
                re.I,
            )
            block = m.group(1) if m else txt
            tiers: dict[str, float] = {}
            adult = find_price_after(block, r"Adulto\s*\(de\s*14", 20, 70)
            child = find_price_after(block, r"Infantil\s*\(4\s*a\s*13", 15, 60)
            minor = find_price_after(block, r"Menor\s*\(hasta\s*3", 1, 20)
            if adult:
                tiers["adulto"] = adult
            if child:
                tiers["infantil"] = child
                tiers["veterano i"] = child
            if minor:
                tiers["menor"] = minor
                tiers["veterano ii"] = minor
            if tiers:
                return {"tiers": tiers, "source": "pirineu365.cat"}
        return None

    urls = [
        f"https://pirineu365.cat/es/{slug}/estacion/tarifas/",
        f"https://pirineu365.cat/{slug}/estacio/tarifes/",
    ]
    txt = None
    for u in urls:
        raw = fetch_html(u)
        if raw:
            cand = clean_text(raw)
            if re.search(r"\b1\s*d[íi]a\b", cand, re.I):
                txt = cand
                break
    if not txt:
        return None

    m = re.search(
        r"(?:Ver\s+tarifas|Ver\s+tarifes)?\s*1\s*d[íi]a\s+(?:Tipo|Tipus)\s+(?:Precio|Preu)(.*?)(?:2\s*d[íi][ae]s|1\s*tarde|1\s*tarda|1\s*d[íi]a\s*[–-]|$)",
        txt,
        re.I,
    )
    if not m:
        return None
    block_clean = re.sub(
        r"(?:Adult[oa]?|Jov[ea]n?|Infant(?:il)?|Veter[aà]n?o?\s*I)\s*\([^)]*\)\s*[−–-]\s*Persona\s+con\s+discapacidad[^€]{0,30}\d+[.,]\d+\s*€",
        " ",
        m.group(1),
        flags=re.I,
    )
    tiers: dict[str, float] = {}
    adult = find_price_after(block_clean, r"Adult[oa]?\s*\(25", 18, 90)
    youth = find_price_after(block_clean, r"Jov[ea]n?\s*\(12", 15, 85)
    child = find_price_after(block_clean, r"Infant(?:il)?\s*\(7", 12, 75)
    vet1 = find_price_after(block_clean, r"Veter[aà]n?o?\s*I\s*\(65", 12, 75)
    minor = find_price_after(block_clean, r"Menor\s*\((?:hasta|fins)", 1, 25)
    vet2 = find_price_after(block_clean, r"Veter[aà]n?o?\s*II", 1, 25, max_gap=145)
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
    if vet2 and minor and vet2 > minor:
        vet2 = None
    if vet2:
        tiers["veterano ii"] = vet2
    return {"tiers": tiers, "source": "pirineu365.cat"} if tiers else None


def scrape_fgc_pirineu365(slug: str, browser: _BrowserSession, today: date) -> dict[str, Any] | None:
    """Consulta la tienda dinámica de Pirineu365 (FGC) para HOY y cae a la tabla oficial si falla."""
    today_iso = today.isoformat()
    if browser.enabled:
        url = f"https://pirineu365.cat/es/{slug}/estacion/tarifas/"
        pair = None
        try:
            pair = browser.new_page()
            if pair is not None:
                ctx, page = pair
                json_hits, json_urls = browser.attach_json_collector(ctx)
                page.goto(url, wait_until="domcontentloaded", timeout=20000)
                page.wait_for_timeout(1800)
                browser.dismiss_cookies(page)

                clicked = False
                for sel in [
                    "a:has-text('Comprar ahora')",
                    "button:has-text('Comprar ahora')",
                    "a:has-text('Compra')",
                    "a:has-text('Tienda')",
                ]:
                    try:
                        loc = page.locator(sel).first
                        if loc.is_visible(timeout=1200):
                            loc.click(timeout=2500)
                            clicked = True
                            break
                    except Exception:
                        continue

                if clicked:
                    page.wait_for_timeout(3500)
                    page = browser.latest_page(ctx, page)
                    browser.dismiss_cookies(page)
                    day_str = str(today.day)
                    for cal_sel in [
                        f"[data-date='{today_iso}']",
                        "td[aria-current='date']",
                        f"button[aria-label*='{today.day}']:not([disabled])",
                        f"button:text-is('{day_str}'):not([disabled])",
                    ]:
                        try:
                            cloc = page.locator(cal_sel).first
                            if cloc.is_visible(timeout=800):
                                cloc.click(timeout=1500)
                                page.wait_for_timeout(2000)
                                break
                        except Exception:
                            continue

                    dyn_tiers = extract_tiers_from_json_payloads(json_hits, today_iso, 18.0, 90.0)
                    if not dyn_tiers:
                        body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
                        a = find_price_after(body, r"Adult[oa]?\s*\(25", 18, 90)
                        y = find_price_after(body, r"Jov[ea]n?\s*\(12", 15, 85)
                        c = find_price_after(body, r"Infant(?:il)?\s*\(7", 12, 75)
                        if a:
                            dyn_tiers["adulto"] = a
                        if y:
                            dyn_tiers["joven"] = y
                        if c:
                            dyn_tiers["infantil"] = c
                    if dyn_tiers:
                        return {"tiers": dyn_tiers, "source": "pirineu365.cat (dinámico)"}
                    browser.log_miss_details(f"fgc-{slug}", page, json_urls)
        except Exception as exc:
            if browser.debug:
                print(f"  [DEBUG fgc-{slug} EXC] {type(exc).__name__}: {exc}")
        finally:
            if pair is not None:
                try:
                    pair[0].close()
                except Exception:
                    pass

    return scrape_fgc_static_table(slug)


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


# ── EXTRACTORES INTERACTIVOS PARA TIENDAS DINÁMICAS ──────────────────────────

def scrape_aramon_dynamic(slug: str, browser: _BrowserSession, today: date) -> dict[str, Any] | None:
    """Acepta cookies, pulsa 'Un día' -> 'Hoy' y lee el precio real sustituyendo el 310€."""
    if not browser.enabled:
        return None
    url = f"https://www.aramon.com/{slug}/comprar-forfait-{slug}"
    today_iso = today.isoformat()
    pair = None
    try:
        pair = browser.new_page()
        if pair is None:
            return None
        ctx, page = pair
        json_hits, json_urls = browser.attach_json_collector(ctx)
        page.goto(url, wait_until="domcontentloaded", timeout=22000)
        page.wait_for_timeout(1800)
        browser.dismiss_cookies(page)

        for ok_sel in ["button:has-text('Entendido')", "button:has-text('Cerrar')"]:
            try:
                loc = page.locator(ok_sel).first
                if loc.is_visible(timeout=500):
                    loc.click(timeout=1000)
                    page.wait_for_timeout(300)
            except Exception:
                pass

        for sel in ["text=Un día", "button:has-text('Un día')", "label:has-text('Un día')"]:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=1000):
                    loc.click(timeout=2000)
                    page.wait_for_timeout(600)
                    break
            except Exception:
                continue

        for sel in ["button:has-text('Hoy')", "label:has-text('Hoy')", "text=/^Hoy$/i"]:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=1200):
                    loc.click(timeout=2000)
                    break
            except Exception:
                continue

        adult_price: float | None = None
        for _ in range(12):
            page.wait_for_timeout(500)
            body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            cand = find_price_after(body, r"Precio\s+adulto\s*:", 20.0, 95.0)
            if cand is not None:
                adult_price = cand
                break

        tiers = extract_tiers_from_json_payloads(json_hits, today_iso, 20.0, 95.0)
        if adult_price is not None:
            tiers["adulto"] = adult_price

        if adult_price is not None:
            try:
                cont = page.locator("button:has-text('Continuar')").first
                if cont.is_visible(timeout=1000):
                    cont.click(timeout=2000)
                    page.wait_for_timeout(2200)
                    step2_body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
                    inf = find_price_after(step2_body, r"Infantil", 12.0, 80.0)
                    chiq = find_price_after(step2_body, r"Chiquit[íi]n", 1.0, 35.0)
                    vet = find_price_after(step2_body, r"Veterano", 12.0, 80.0)
                    if inf:
                        tiers.setdefault("infantil", inf)
                    if chiq:
                        tiers.setdefault("chiquitín", chiq)
                    if vet:
                        tiers.setdefault("veterano", vet)
                    for k, v in extract_tiers_from_json_payloads(json_hits, today_iso, 20.0, 95.0).items():
                        tiers.setdefault(k, v)
            except Exception:
                pass

        if not tiers:
            browser.log_miss_details(slug, page, json_urls)
        return {"tiers": tiers, "source": "aramon.com (hoy)"} if tiers else None
    except Exception as exc:
        if browser.debug:
            print(f"  [DEBUG {slug} EXC] {type(exc).__name__}: {exc}")
        return None
    finally:
        if pair is not None:
            try:
                pair[0].close()
            except Exception:
                pass


def scrape_grandvalira_resorts_dynamic(
    url: str,
    source: str,
    browser: _BrowserSession,
    today: date,
    min_adult: float,
    max_adult: float,
) -> dict[str, Any] | None:
    if not browser.enabled:
        return None
    today_iso = today.isoformat()
    pair = None
    try:
        pair = browser.new_page()
        if pair is None:
            return None
        ctx, page = pair
        json_hits, json_urls = browser.attach_json_collector(ctx)
        page.goto(url, wait_until="domcontentloaded", timeout=22000)
        page.wait_for_timeout(1800)
        browser.dismiss_cookies(page)

        for sel in [
            "a:has-text('Compra forfait')",
            "button:has-text('Compra forfait')",
            "a:has-text('Comprar forfait')",
            "button:has-text('Comprar forfait')",
            "a:has-text('Comprar ahora')",
        ]:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=1200):
                    loc.click(timeout=2500)
                    page.wait_for_timeout(3500)
                    break
            except Exception:
                continue

        page = browser.latest_page(ctx, page)
        browser.dismiss_cookies(page)
        day_str = str(today.day)
        for sel in [
            f"[data-date='{today_iso}']",
            "td.today:not(.disabled)",
            f"button:text-is('{day_str}'):not([disabled])",
        ]:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=1000):
                    loc.click(timeout=1500)
                    page.wait_for_timeout(2200)
                    break
            except Exception:
                continue

        tiers = extract_tiers_from_json_payloads(json_hits, today_iso, min_adult, max_adult)
        body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
        if "adulto" not in tiers:
            a = find_price_after(body, r"Adulto\s*(?:\(18[^)]*\))?", min_adult, max_adult)
            if a:
                tiers["adulto"] = a
        if "joven" not in tiers:
            j = find_price_after(body, r"J[úu]nior\s*(?:\(12[^)]*\))?", min_adult * 0.65, max_adult)
            if j:
                tiers["júnior"] = j
        if "infantil" not in tiers:
            i = find_price_after(body, r"Infantil\s*(?:\(6[^)]*\))?", min_adult * 0.5, max_adult)
            if i:
                tiers["infantil"] = i


        if not tiers:
            browser.log_miss_details(source, page, json_urls)
        return {"tiers": tiers, "source": f"{source} (hoy)"} if tiers else None
    except Exception as exc:
        if browser.debug:
            print(f"  [DEBUG {source} EXC] {type(exc).__name__}: {exc}")
        return None
    finally:
        if pair is not None:
            try:
                pair[0].close()
            except Exception:
                pass


def scrape_sierra_nevada_dynamic(browser: _BrowserSession, today: date) -> dict[str, Any] | None:
    if not browser.enabled:
        return None
    url = "https://centrocomercio.sierranevada.es/forfait-dias-consecutivos"
    today_iso = today.isoformat()
    pair = None
    try:
        pair = browser.new_page()
        if pair is None:
            return None
        ctx, page = pair
        json_hits, json_urls = browser.attach_json_collector(ctx)
        page.goto(url, wait_until="domcontentloaded", timeout=22000)
        page.wait_for_timeout(2500)
        browser.dismiss_cookies(page)

        day_str = str(today.day)
        for sel in [
            f"[data-date='{today_iso}']",
            ".today:not(.disabled)",
            f"button:text-is('{day_str}'):not([disabled])",
            f"td:text-is('{day_str}'):not(.disabled)",
        ]:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=1000):
                    loc.click(timeout=1500)
                    page.wait_for_timeout(2200)
                    break
            except Exception:
                continue

        tiers = extract_tiers_from_json_payloads(json_hits, today_iso, 32.0, 95.0)
        body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
        if "adulto" not in tiers:
            a = find_price_after(body, r"Adulto\s*(?:\(16[^)]*\))?", 32.0, 95.0)
            if a:
                tiers["adulto"] = a
        if "joven" not in tiers:
            j = find_price_after(body, r"Juvenil\s*(?:\(13[^)]*\))?", 25.0, 85.0)
            if j:
                tiers["juvenil"] = j
        if "infantil" not in tiers:
            i = find_price_after(body, r"Infantil\s*(?:\(6[^)]*\))?", 20.0, 75.0)
            if i:
                tiers["infantil"] = i
        if "veterano" not in tiers:
            s = find_price_after(body, r"S[ée]nior\s*(?:\(65[^)]*\))?", 25.0, 85.0)
            if s:
                tiers["sénior"] = s

        if not tiers:
            browser.log_miss_details("sierra-nevada", page, json_urls)
        return {"tiers": tiers, "source": "sierranevada.es (hoy)"} if tiers else None
    except Exception as exc:
        if browser.debug:
            print(f"  [DEBUG sierra-nevada EXC] {type(exc).__name__}: {exc}")
        return None
    finally:
        if pair is not None:
            try:
                pair[0].close()
            except Exception:
                pass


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
        help="Usa Playwright Chromium para las tiendas dinámicas JS.",
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="Imprime el detalle estación por estación en los logs.",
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

    browser = _BrowserSession(args.use_browser, debug=args.debug)
    scrapers: dict[str, Any] = {
        "baqueira-beret": lambda: scrape_baqueira(browser),
        "la-molina": lambda: scrape_fgc_pirineu365("lamolina", browser, today),
        "boi-taull": lambda: scrape_fgc_pirineu365("boitaull", browser, today),
        "port-aine": lambda: scrape_fgc_pirineu365("portaine", browser, today),
        "espot-esqui": lambda: scrape_fgc_pirineu365("espotesqui", browser, today),
        "vallter-2000": lambda: scrape_fgc_pirineu365("vallter", browser, today),
        "vall-de-nuria": lambda: scrape_fgc_pirineu365("valldenuria", browser, today),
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
        "formigal-panticosa": lambda: scrape_aramon_dynamic("formigal-panticosa", browser, today),
        "cerler": lambda: scrape_aramon_dynamic("cerler", browser, today),
        "javalambre": lambda: scrape_aramon_dynamic("javalambre", browser, today),
        "valdelinares": lambda: scrape_aramon_dynamic("valdelinares", browser, today),
        "grandvalira": lambda: scrape_grandvalira_resorts_dynamic(
            "https://www.grandvalira.com/es/forfait/dia", "grandvalira.com", browser, today, 45.0, 95.0
        ),
        "ordino-arcalis": lambda: scrape_grandvalira_resorts_dynamic(
            "https://www.ordinoarcalis.com/es/forfait/dia", "ordinoarcalis.com", browser, today, 38.0, 90.0
        ),
        "pal-arinsal": lambda: scrape_grandvalira_resorts_dynamic(
            "https://www.palarinsal.com/es/forfait/forfait-dia", "palarinsal.com", browser, today, 38.0, 90.0
        ),
        "sierra-nevada": lambda: scrape_sierra_nevada_dynamic(browser, today),
    }

    resorts_out: dict[str, dict[str, Any]] = {}
    live_count = 0
    off_season_count = 0
    failed_ids: list[str] = []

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
                if args.debug:
                    print(f"  [OFF_SEASON] {rid}")
                continue

            scraped = None
            if rid in scrapers:
                try:
                    scraped = scrapers[rid]()
                except Exception as exc:
                    if args.debug:
                        print(f"  [ERROR] {rid}: {exc}")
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
                if args.debug:
                    print(f"  [OK] {rid} ({scraped.get('source')}): {scraped['tiers']}")
            else:
                failed_ids.append(rid)
                if args.debug:
                    print(f"  [MISS] {rid} -> mantiene fallback/previo")
                if prev:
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
        f"missed={len(failed_ids)}, total={len(resorts_out)}, seasonMode={payload['seasonMode']})"
    )
    if failed_ids:
        print("Missed resorts:", ", ".join(failed_ids))


if __name__ == "__main__":
    main()
#!/usr/bin/env python3
"""
Actualizador diario de tarifas oficiales de forfaits para COTA.

- Regla de cambio de día (hora peninsular Europe/Madrid):
  * De 00:00 a 16:59 -> consulta y guarda el precio de HOY (re-actualizando por si cambió
    desde la tarde anterior).
  * A partir de las 17:00 (fin de la jornada de esquí) -> consulta y guarda el precio de
    MAÑANA (`targetDate = mañana`, `targetDay = "tomorrow"`).
- En temporada:
  1. Consulta webs oficiales HTML (Baqueira/La Molina con respaldo Infonieve si hay 403 o
     bloqueo de datacenter, Masella, Astún/Candanchú, Alto Campoo, Asturias, León,
     Valdezcaray, Valdesquí, Tavascan, Tot Nòrdic, Somport y tablas oficiales de Pirineu365).
  2. Con `--use-browser` (Playwright + Chrome preinstalado en GitHub Actions), interactúa
     con las plataformas dinámicas (Aramón, Grandvalira Resorts, Sierra Nevada y Pirineu365):
     acepta cookies, selecciona la fecha objetivo (HOY o MAÑANA) e intercepta JSON + DOM.
- Fuera de temporada:
  Congela la tarifa estándar de la última temporada activa (`mode: "off_season_standard"`).
"""

from __future__ import annotations

import argparse
import html as html_lib
import json
import os
import re
import socket
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

OUT_PATH = Path("data/daily_forfaits.json")
HISTORY_PATH = Path("data/daily_history.json")
MADRID_TZ = ZoneInfo("Europe/Madrid")
SKI_DAY_CUTOFF_HOUR = 17
USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)

SPANISH_MONTHS = {
    1: "enero",
    2: "febrero",
    3: "marzo",
    4: "abril",
    5: "mayo",
    6: "junio",
    7: "julio",
    8: "agosto",
    9: "septiembre",
    10: "octubre",
    11: "noviembre",
    12: "diciembre",
}


def compute_target_date(now_madrid: datetime | None = None) -> tuple[date, date, bool]:
    """Devuelve (madrid_today, target_date, is_for_tomorrow)."""
    now_es = now_madrid or datetime.now(MADRID_TZ)
    madrid_today = now_es.date()
    is_tomorrow = now_es.hour >= SKI_DAY_CUTOFF_HOUR
    target = madrid_today + timedelta(days=1) if is_tomorrow else madrid_today
    return madrid_today, target, is_tomorrow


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


def is_resort_off_season(rid: str, ref_date: date, season_dates: dict[str, Any]) -> bool:
    info = season_dates.get(rid)
    if isinstance(info, dict):
        open_raw = str(info.get("open") or "")[:10]
        close_raw = str(info.get("close") or "")[:10]
        try:
            if len(close_raw) == 10 and ref_date > date.fromisoformat(close_raw):
                return True
        except ValueError:
            pass
        try:
            if len(open_raw) == 10 and ref_date < date.fromisoformat(open_raw):
                return True
        except ValueError:
            pass
        if len(open_raw) == 10 or len(close_raw) == 10:
            return False
    return 5 <= ref_date.month <= 10


_ATTEMPT_DIAG: list[tuple[str, str]] = []


def _reset_diag() -> None:
    _ATTEMPT_DIAG.clear()


def _record_diag(category: str, reason: str) -> None:
    clean = re.sub(r"\s+", " ", str(reason)).strip().replace("|", "/")
    if len(clean) > 150:
        clean = clean[:147] + "..."
    _ATTEMPT_DIAG.append((category, clean))


def _summarize_miss_diag() -> tuple[str, str]:
    """Devuelve (category, reason) más específico para una estación en MISS."""
    if not _ATTEMPT_DIAG:
        return ("unknown", "Sin respuesta ni detalle de error")
    non_ok = [item for item in _ATTEMPT_DIAG if item[0] != "http_ok"]
    if non_ok:
        for pref in ("no_sale", "parse_change", "browser", "blocked", "network"):
            matches = [item for item in non_ok if item[0] == pref]
            if matches:
                return matches[-1]
        return non_ok[-1]
    hosts: list[str] = []
    for _, host in _ATTEMPT_DIAG:
        if host not in hosts:
            hosts.append(host)
    host_txt = ", ".join(hosts[-2:])
    return (
        "parse_change",
        f"HTML 200 OK sin coincidencia de precio en {host_txt} (posible cambio en web)",
    )


def fetch_html(url: str, timeout: int = 14, retries: int = 2) -> str | None:
    host = urllib.parse.urlparse(url).netloc or url
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "es-ES,es;q=0.9,ca;q=0.8",
        },
    )
    ctx = ssl.create_default_context()
    attempts = max(1, retries)
    for attempt in range(1, attempts + 1):
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
                if resp.status == 200:
                    body = resp.read().decode("utf-8", errors="ignore")
                    if len(body.strip()) >= 100:
                        _record_diag("http_ok", host)
                        return body
                    if attempt < attempts:
                        time.sleep(2.5)
                        continue
                    _record_diag("parse_change", f"HTTP 200 vacío en {host}")
                    return None
                _record_diag("network", f"HTTP {resp.status} inesperado en {host}")
                return None
        except urllib.error.HTTPError as exc:
            code = exc.code
            if code in (429, 500, 502, 503, 504) and attempt < attempts:
                time.sleep(2.5)
                continue
            if code in (401, 403, 429):
                _record_diag("blocked", f"HTTP {code} (bloqueo WAF/IP) en {host}")
            elif code == 404:
                _record_diag("parse_change", f"HTTP 404 (URL no encontrada) en {host}")
            else:
                _record_diag("network", f"HTTP {code} en {host}")
            return None
        except (TimeoutError, socket.timeout):
            if attempt < attempts:
                time.sleep(2.5)
                continue
            _record_diag("network", f"Timeout (>{timeout}s) tras {attempts} intentos en {host}")
            return None
        except urllib.error.URLError as exc:
            reason_obj = exc.reason
            reason_str = str(reason_obj)
            is_timeout = isinstance(reason_obj, (TimeoutError, socket.timeout)) or (
                "timed out" in reason_str.lower()
            )
            if attempt < attempts:
                time.sleep(2.5)
                continue
            if is_timeout:
                _record_diag("network", f"Timeout (>{timeout}s) tras {attempts} intentos en {host}")
            elif isinstance(reason_obj, ssl.SSLError) or "ssl" in reason_str.lower():
                _record_diag("network", f"Error SSL en {host}")
            else:
                _record_diag("network", f"Error de red ({reason_str[:70]}) en {host}")
            return None
        except Exception as exc:
            if attempt < attempts:
                time.sleep(2.5)
                continue
            _record_diag("network", f"{type(exc).__name__} en {host}: {str(exc)[:60]}")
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
    payloads: list[Any], target_iso: str, min_adult: float = 20.0, max_adult: float = 110.0
) -> dict[str, float]:
    """Escanea respuestas JSON interceptadas buscando tarifas de 1 día para target_iso."""
    tiers: dict[str, float] = {}
    dmy_slash = f"{target_iso[8:10]}/{target_iso[5:7]}/{target_iso[0:4]}"
    dmy_dash = f"{target_iso[8:10]}-{target_iso[5:7]}-{target_iso[0:4]}"
    ymd_compact = target_iso.replace("-", "")
    date_tokens = {target_iso, dmy_slash, dmy_dash, ymd_compact}

    def classify_label(label: str) -> str | None:
        s = label.lower()
        if any(
            bad in s
            for bad in (
                "temporada", "season", "alquiler", "rental", "hotel", "pack",
                "seguro", "insurance", "medio", "tarde", "half", "alp2500",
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
                for k in ("date", "fecha", "day", "dia", "startDate", "from", "validFrom", "fechaInicio")
                if node.get(k) is not None
            ]
            if node_dates:
                if any(any(tok in nd for tok in date_tokens) for nd in node_dates):
                    date_matched = True
                elif any(re.match(r"^\d{4}-\d{2}-\d{2}$", nd) for nd in node_dates):
                    return

            for dk in ("days", "dias", "numDays", "duration", "num_days", "numDias"):
                dv = node.get(dk)
                if isinstance(dv, (int, float)) and dv != 1:
                    return

            label_parts = [
                str(node.get(k) or "")
                for k in (
                    "name", "title", "label", "tariff", "tarifa", "category",
                    "categoria", "type", "tipo", "ageGroup", "description", "nombre",
                )
                if isinstance(node.get(k), str)
            ]
            local_label = " ".join(label_parts).strip() or ctx_label
            tier = classify_label(local_label)

            for pk in (
                "price", "pvp", "amount", "onlinePrice", "webPrice",
                "finalPrice", "precio", "importe", "rate", "precioWeb", "precioAdulto",
            ):
                pv = num_val(node.get(pk))
                if pv is not None and pv > 0:
                    if pk == "precioAdulto" and min_adult <= pv <= max_adult:
                        tiers.setdefault("adulto", pv)
                    elif tier == "adulto" and min_adult <= pv <= max_adult:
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
            for item in node[:150]:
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
        self.unreachable_hosts: set[str] = set()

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
            except Exception as exc:
                self._failed = True
                print(f"  [BROWSER ERROR] No se pudo arrancar navegador: {exc}")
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
    def dismiss_cookies(page) -> None:
        selectors = [
            "#onetrust-accept-btn-handler",
            "#CybotCookiebotDialogBodyLevelButtonLevelOptinAllowAll",
            "button:has-text('Aceptar todas')",
            "button:has-text('Aceptar todo')",
            "button:has-text('Aceptar cookies')",
            "button:has-text('Aceptar y cerrar')",
            "button:has-text('Aceptar y continuar')",
            "button:has-text('Permitir todas')",
            "button:has-text('Aceptar')",
            "button:has-text('Acceptar')",
            "button:has-text('Accept all')",
            "button:has-text('Accept')",
            "a:has-text('Aceptar todas')",
            "a:has-text('Aceptar')",
            "[id*='cookie'] button",
            "[class*='cookie'] button",
        ]
        for sel in selectors:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=400):
                    loc.click(timeout=1500, force=True)
                    page.wait_for_timeout(400)
                    return
            except Exception:
                continue

        click_js = r"""() => {
            const re = /^(aceptar(\s+(todas|todo|cookies|y\s+continuar|y\s+cerrar))?|accept(\s+all)?|acceptar(\s+tot)?|permitir\s+todas|estoy\s+de\s+acuerdo)$/i;
            const els = Array.from(document.querySelectorAll('button, a, input[type="button"], input[type="submit"], [role="button"], div, span, p, label'));
            for (const el of els) {
                if (el.children.length > 2) continue;
                const t = (el.innerText || el.value || el.textContent || '').trim().replace(/\s+/g, ' ');
                if (!t || t.length > 35) continue;
                if (re.test(t)) {
                    const s = window.getComputedStyle(el);
                    const r = el.getBoundingClientRect();
                    if (s.display !== 'none' && s.visibility !== 'hidden' && parseFloat(s.opacity || '1') > 0.1 && r.width > 15 && r.height > 12) {
                        el.click();
                        return t;
                    }
                }
            }
            return null;
        }"""
        for frame in page.frames:
            try:
                clicked = frame.evaluate(click_js)
                if clicked:
                    page.wait_for_timeout(500)
                    return
            except Exception:
                continue

    @staticmethod
    def attach_json_collector(context) -> tuple[list[Any], list[str]]:
        collected: list[Any] = []
        api_urls: list[str] = []

        skip_hosts = (
            "google-analytics", "googletagmanager", "doubleclick", "facebook",
            "hotjar", "sentry", "clarity", "cookiebot", "onetrust", "oct8ne",
            "cookielaw", "bing.com", "tiktok", "linkedin", "gstatic", "fonts.",
            "recaptcha", "hubspot", "intercom", "zendesk", "outbrain.com",
            "visualwebsiteoptimizer", "google.com/rmkt", "google.com/measurement",
            "google.com/gmp", "bzrcdn.openai.com", "maps.googleapis.com",
            "run.app/events",
        )

        def on_response(resp) -> None:
            try:
                url_l = resp.url.lower()
                if any(skip in url_l for skip in skip_hosts):
                    return
                ctype = (resp.headers.get("content-type") or "").lower()
                is_json_ct = "json" in ctype
                is_xhr = resp.request.resource_type in ("xhr", "fetch")
                if not is_json_ct and not is_xhr:
                    return
                entry = f"{resp.status} {resp.url[:140]}"
                if len(api_urls) < 16 and entry not in api_urls:
                    api_urls.append(entry)
                if resp.status != 200 or len(collected) >= 60:
                    return
                if is_json_ct:
                    collected.append(resp.json())
                else:
                    body = resp.text().strip()
                    if body.startswith("{") or body.startswith("["):
                        collected.append(json.loads(body))
            except Exception:
                pass

        context.on("response", on_response)
        return collected, api_urls

    def log_miss_details(self, tag: str, page, api_urls: list[str], extra: str = "") -> None:
        if not self.debug:
            return
        try:
            title = (page.title() or "").strip()
            body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            euro_hits = re.findall(r".{0,25}\d{1,3}(?:[.,]\d{1,2})?\s*€.{0,12}", body)[:6]
            btns = page.evaluate(
                r"""() => Array.from(document.querySelectorAll('button, a, [role="button"], input[type="button"], input[type="submit"]'))
                    .filter(el => {
                        const s = window.getComputedStyle(el);
                        const r = el.getBoundingClientRect();
                        return s.display !== 'none' && s.visibility !== 'hidden' && parseFloat(s.opacity || '1') > 0 && r.width > 10 && r.height > 10;
                    })
                    .map(el => ((el.innerText || el.value || '').trim().replace(/\s+/g, ' ').slice(0, 40) +
                                (el.href ? ' -> ' + el.href.slice(0, 75) : '')))
                    .filter(s => s.length > 1)
                    .slice(0, 10)"""
            )
            print(f"  [DEBUG {tag}] url={page.url} | title={title!r}")
            print(f"  [DEBUG {tag}] apis={api_urls[:8]}")
            print(f"  [DEBUG {tag}] euros={euro_hits} | visible_btns={btns[:8]}")
            if extra:
                print(f"  [DEBUG {tag}] extra={extra}")
            print(f"  [DEBUG {tag}] sample={body[:280]!r}")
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

def scrape_infonieve_ficha(
    slug: str,
    label: str,
    section: str = "estacion-esqui",
    min_adult: float = 6.0,
    min_child: float = 3.0,
) -> dict[str, Any] | None:
    info_raw = fetch_html(f"https://www.infonieve.es/{section}/{slug}/ficha-tecnica/")
    if not info_raw:
        return None
    itxt = clean_text(info_raw)
    adult = find_price_after(itxt, r"Adulto\s+1\s*d[íi]a\s*:", min_adult, 110)
    child = find_price_after(itxt, r"Infantil\s+1\s*d[íi]a\s*:", min_child, 90)
    tiers: dict[str, float] = {}
    if adult:
        tiers["adulto"] = adult
    if child:
        tiers["infantil"] = child
    return {"tiers": tiers, "source": f"infonieve.es ({label})"} if tiers else None


def scrape_port_del_comte(high: bool) -> dict[str, Any] | None:
    raw = fetch_html("https://portdelcomte.net/tarifes-generals/")
    if raw:
        txt = clean_text(raw)
        season_pat = r"Temporada\s+Alta" if high else r"Temporada\s+Baixa"
        m_a = re.search(r"adult\s+" + season_pat + r"(.*?)(?:adult|Infantil|Asseguran|$)", txt, re.I)
        m_c = re.search(r"Infantil\s+" + season_pat + r"(.*?)(?:Infantil|Menor|Veter|Asseguran|$)", txt, re.I)
        adult = find_price_after(m_a.group(1), r"1\s*dia", 25, 70) if m_a else None
        child = find_price_after(m_c.group(1), r"1\s*dia", 18, 60) if m_c else None
        tiers: dict[str, float] = {}
        if adult:
            tiers["adulto"] = adult
        if child:
            tiers["infantil"] = child
            tiers["veterano"] = child
        if tiers:
            return {"tiers": tiers, "source": "portdelcomte.net"}
    return scrape_infonieve_ficha("port-del-comte", "port-del-comte")


def scrape_puerto_navacerrada() -> dict[str, Any] | None:
    raw = fetch_html("https://puertonavacerrada.com/esqui/tarifas/")
    if raw:
        txt = clean_text(raw)
        adult, child = find_two_prices_after(txt, r"INDIVIDUAL\s+ADULTO\s+KIDS\s+F\.F\.\s*D[íi]a", 15, 60)
        if adult is None:
            adult, child = find_two_prices_after(txt, r"F\.F\.\s*D[íi]a", 15, 60)
        tiers: dict[str, float] = {}
        if adult:
            tiers["adulto"] = adult
        if child:
            tiers["infantil"] = child
            tiers["veterano"] = child
        if tiers:
            return {"tiers": tiers, "source": "puertonavacerrada.com"}
    return scrape_infonieve_ficha("puerto-de-navacerrada", "puerto-navacerrada")


def scrape_sierra_bejar(high: bool) -> dict[str, Any] | None:
    raw = fetch_html("http://www.sierradebejar-lacovatilla.com/tarifas-forfait/")
    if raw:
        txt = clean_text(raw)
        a_hi, a_lo = find_two_prices_after(txt, r"Forfait\s+Diario", 12, 55)
        m_inf = re.search(r"INFANTIL(.*?)(?:FAMILIA|ABONO|$)", txt, re.I)
        c_hi, c_lo = find_two_prices_after(m_inf.group(1), r"Forfait\s+Diario", 10, 45) if m_inf else (None, None)
        adult = a_hi if high else (a_lo or a_hi)
        child = c_hi if high else (c_lo or c_hi)
        tiers: dict[str, float] = {}
        if adult:
            tiers["adulto"] = adult
        if child:
            tiers["infantil"] = child
            tiers["veterano"] = child
        if tiers:
            return {"tiers": tiers, "source": "sierradebejar-lacovatilla.com"}
    return scrape_infonieve_ficha("sierra-de-bejar", "sierra-bejar")


def scrape_larra_belagua() -> dict[str, Any] | None:
    raw = fetch_html("https://www.esquilarrabelagua.com/entrada-de-dia/")
    if raw:
        txt = clean_text(raw)
        m = re.search(r"Precios\s+d[íi]a\s+completo(.*?)(?:Precios\s+media\s+jornada|$)", txt, re.I)
        block = m.group(1) if m else txt
        adult = find_price_after(block, r"Adulto/a", 6, 30)
        child = find_price_after(block, r"Infantil", 3, 25)
        vet = find_price_after(block, r"Senior", 3, 25)
        tiers: dict[str, float] = {}
        if adult:
            tiers["adulto"] = adult
        if child:
            tiers["infantil"] = child
        if vet:
            tiers["veterano"] = vet
        if tiers:
            return {"tiers": tiers, "source": "esquilarrabelagua.com"}
    return scrape_infonieve_ficha("larra-belagua", "larra-belagua", section="espacio-nordico")


def sanitize_tiers(tiers: dict[str, Any] | None) -> dict[str, float]:
    """Limpia precios corruptos o imposibles (p. ej. joven > adulto o senior igual al adulto por fallo de clic)."""
    if not isinstance(tiers, dict):
        return {}
    clean: dict[str, float] = {}
    for k, v in tiers.items():
        if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0:
            clean[str(k)] = round(float(v), 2)
    adult = clean.get("adulto")
    if adult and adult > 0:
        for sub in ("joven", "júnior", "juvenil", "infantil", "veterano", "veterano i", "sénior"):
            if sub in clean and clean[sub] > adult + 0.01:
                del clean[sub]
        if "sénior" in clean and abs(clean["sénior"] - adult) < 0.01:
            del clean["sénior"]
        ref_child = clean.get("infantil") or adult
        if "veterano ii" in clean and clean["veterano ii"] > min(ref_child, 20.0):
            del clean["veterano ii"]
        if (
            "menor" in clean
            and "veterano ii" in clean
            and clean["menor"] > 0
            and clean["veterano ii"] > clean["menor"] + 4.0
        ):
            del clean["veterano ii"]
    return clean


def is_resort_temporarily_closed(
    rid: str, today_iso: str, history_resorts: dict[str, Any]
) -> bool:
    """Devuelve True si el último parte diario oficial en daily_history.json marca la estación cerrada."""
    days = history_resorts.get(rid)
    if not isinstance(days, dict) or not days:
        return False
    today_entry = days.get(today_iso)
    if isinstance(today_entry, dict):
        return bool(today_entry.get("closed"))
    latest_iso = max(days.keys())
    latest = days.get(latest_iso)
    if isinstance(latest, dict):
        try:
            age_days = (date.fromisoformat(today_iso) - date.fromisoformat(latest_iso)).days
            if 0 <= age_days <= 2:
                return bool(latest.get("closed"))
        except ValueError:
            pass
    return False


def scrape_baqueira(browser: _BrowserSession) -> dict[str, Any] | None:
    url = "https://www.baqueira.es/es/tarifas"
    raw = fetch_html(url)
    txt = clean_text(raw) if raw else ""

    if "1 DÍA ADULTO" not in txt.upper() and "1 DIA ADULTO" not in txt.upper():
        pair = browser.new_page()
        if pair is not None:
            ctx, page = pair
            try:
                page.goto(url, wait_until="domcontentloaded", timeout=15000)
                page.wait_for_timeout(1500)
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

    tiers: dict[str, float] = {}
    if txt and "403 FORBIDDEN" not in txt.upper():
        adult_pass, _ = find_two_prices_after(txt, r"1\s*D[ÍI]A\s+ADULTO", 30, 110)
        if adult_pass is None:
            adult_pass = find_price_after(txt, r"1\s*D[ÍI]A\s+ADULTO", 30, 110)
        child_pass, _ = find_two_prices_after(txt, r"1\s*D[ÍI]A\s+INFANTIL", 20, 90)
        if child_pass is None:
            child_pass = find_price_after(txt, r"1\s*D[ÍI]A\s+INFANTIL", 20, 90)
        m_esp = re.search(r"ESPECIALES(.*?)(?:SEGUROS|$)", txt, re.I)
        senior_day = find_price_after(m_esp.group(1), r"SENIOR", 1, 30) if m_esp else None
        baby_day = find_price_after(m_esp.group(1), r"BABY", 1, 30) if m_esp else None
        if adult_pass:
            tiers["adulto"] = adult_pass
        if child_pass:
            tiers["infantil"] = child_pass
        if senior_day:
            tiers["sénior"] = senior_day
        if baby_day:
            tiers["baby"] = baby_day
        if tiers:
            return {"tiers": tiers, "source": "baqueira.es"}

    return scrape_infonieve_ficha("baqueira-beret", "baqueira")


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
                r"FORFAIT\s+DE\s+D[ÍI]A\s*\+\s*CREMALLERA(.*?)(?:Tarifas|Comprar|$)",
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

    block = None
    for m in re.finditer(
        r"(?:Ver\s+tarifas|Ver\s+tarifes)?\s*1\s*d[íi]a\s+(?:Tipo|Tipus)\s+(?:Precio|Preu)(.*?)(?:Desde\s+\d|Des\s+de\s+\d|2\s*d[íi][ae]s|1\s*tarde|1\s*tarda|1\s*d[íi]a\s*[–-]|$)",
        txt,
        re.I,
    ):
        prefix = txt[max(0, m.start() - 70) : m.start()].lower()
        if any(
            bad in prefix
            for bad in ("alp2500", "alp 2500", "pack familiar", "debutant", "snowpark", "numerosa", "discapacidad")
        ):
            continue
        block = m.group(1)
        break
    if not block:
        if slug == "lamolina":
            return scrape_infonieve_ficha("la-molina", "la-molina")
        return None

    block_clean = re.sub(
        r"(?:Adult[oa]?|Jov[ea]n?|Infant(?:il)?|Veter[aà]n?o?\s*I)\s*\([^)]*\)\s*[−–-]\s*Persona\s+con\s+discapacidad[^€]{0,30}\d+[.,]\d+\s*€",
        " ",
        block,
        flags=re.I,
    )
    tiers: dict[str, float] = {}
    adult = find_price_after(block_clean, r"Adult[oa]?\s*\(25", 18, 90)
    youth = find_price_after(block_clean, r"Jov[ea]n?\s*\(12", 15, 85)
    child = find_price_after(block_clean, r"Infant(?:il)?\s*\(7", 12, 75)
    vet1 = find_price_after(block_clean, r"Veter[aà]n?o?\s*I\s*\(65", 12, 75)
    minor = find_price_after(block_clean, r"Menor\s*\((?:hasta|fins)", 1, 25)
    vet2 = find_price_after(block_clean, r"Veter[aà]n?o?\s*II", 1, 25, max_gap=145)
    if vet2 and minor and vet2 > minor:
        vet2 = None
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
    if vet2:
        tiers["veterano ii"] = vet2
    return {"tiers": tiers, "source": "pirineu365.cat"} if tiers else None


FGC_ECOMMERCE_URLS = {
    "boitaull": "https://ecommerce.pirineu365.cat/es/Products/Tickets/Filter/6cbdc07d-1f18-4863-b1fb-059ed73b5ac9",
    "espotesqui": "https://ecommerce.pirineu365.cat/es/Products/Tickets/Filter/6b397244-5721-4e53-9a86-d5b83a7eca8c",
    "lamolina": "https://ecommerce.pirineu365.cat/es/Products/Tickets/Filter/11ef737e-8dca-4e1d-b309-216f17653412",
    "portaine": "https://ecommerce.pirineu365.cat/es/Products/Tickets/Filter/d544ff4d-4681-4c71-bfd6-3839533d3f07",
    "vallter": "https://ecommerce.pirineu365.cat/es/Products/Tickets/Filter/a097f625-ee0c-4b13-abe2-4f5ab59c6051",
    "valldenuria": "https://vol.valldenuria.cat/es/Home",
}


def scrape_fgc_pirineu365(
    slug: str, browser: _BrowserSession, target_date: date, day_tag: str
) -> dict[str, Any] | None:
    target_iso = target_date.isoformat()
    shop_url = FGC_ECOMMERCE_URLS.get(slug)
    host = urllib.request.urlparse(shop_url).netloc if shop_url else ""

    if browser.enabled and shop_url and host not in browser.unreachable_hosts:
        pair = None
        try:
            pair = browser.new_page()
            if pair is not None:
                ctx, page = pair
                json_hits, api_urls = browser.attach_json_collector(ctx)
                page.goto(shop_url, wait_until="domcontentloaded", timeout=8000)
                page.wait_for_timeout(2500)
                browser.dismiss_cookies(page)

                day_str = str(target_date.day)
                for cal_sel in [
                    f"[data-date='{target_iso}']",
                    f"button[aria-label*='{target_date.day}']:not([disabled])",
                    f"button:text-is('{day_str}'):not([disabled])",
                ]:
                    try:
                        cloc = page.locator(cal_sel).first
                        if cloc.is_visible(timeout=800):
                            cloc.click(timeout=1500, force=True)
                            page.wait_for_timeout(1800)
                            break
                    except Exception:
                        continue

                dyn_tiers = extract_tiers_from_json_payloads(json_hits, target_iso, 15.0, 90.0)
                if not dyn_tiers:
                    body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
                    a = find_price_after(body, r"Adult[oa]?\s*(?:\(25|\(14)?", 15, 90)
                    y = find_price_after(body, r"Jov[ea]n?\s*(?:\(12)?", 12, 85)
                    c = find_price_after(body, r"Infant(?:il)?\s*(?:\(7|\(4)?", 10, 75)
                    if a:
                        dyn_tiers["adulto"] = a
                    if y:
                        dyn_tiers["joven"] = y
                    if c:
                        dyn_tiers["infantil"] = c
                if dyn_tiers:
                    return {"tiers": dyn_tiers, "source": f"ecommerce.pirineu365.cat ({day_tag})"}
                browser.log_miss_details(f"fgc-{slug}", page, api_urls)
        except Exception as exc:
            if "Timeout" in type(exc).__name__ or "Timeout" in str(exc):
                browser.unreachable_hosts.add(host)
                if browser.debug:
                    print(f"  [DEBUG fgc-{slug}] {host} bloquea/timeout desde CI -> usa tabla oficial pirineu365.cat")
            elif browser.debug:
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

def scrape_aramon_dynamic(
    slug: str, browser: _BrowserSession, target_date: date, is_tomorrow: bool
) -> dict[str, Any] | None:
    """
    Flujo real en aramon.com:
    - Cierra TODOS los avisos 'Entendido' realmente visibles (usando Playwright is_visible).
    - Pulsa 'Un día' y después el botón visible 'Hoy' o 'Mañana' para leer el precio real.
    """
    if not browser.enabled:
        _record_diag("browser", "Navegador Playwright desactivado")
        return None
    url = f"https://www.aramon.com/{slug}/comprar-forfait-{slug}"
    target_iso = target_date.isoformat()
    day_label = "Mañana" if is_tomorrow else "Hoy"
    day_tag = "mañana" if is_tomorrow else "hoy"
    pair = None

    def close_aramon_popups(page) -> int:
        closed = 0
        for _ in range(3):
            found_this_pass = False
            for sel in [
                "button:has-text('Entendido')",
                "a:has-text('Entendido')",
                "button:has-text('No, seguir comprando')",
            ]:
                try:
                    locs = page.locator(sel)
                    cnt = locs.count()
                    for idx in range(cnt):
                        item = locs.nth(idx)
                        if item.is_visible(timeout=250):
                            item.click(timeout=1500, force=True)
                            page.wait_for_timeout(450)
                            closed += 1
                            found_this_pass = True
                except Exception:
                    continue
            if not found_this_pass:
                break
        return closed

    def click_visible_button(page, exact_text: str) -> str | None:
        for sel in [
            f"button:text-is('{exact_text}')",
            f"[role='button']:text-is('{exact_text}')",
            f"label:text-is('{exact_text}')",
        ]:
            try:
                locs = page.locator(sel)
                for idx in range(locs.count()):
                    item = locs.nth(idx)
                    if item.is_visible(timeout=300):
                        item.scroll_into_view_if_needed(timeout=1500)
                        item.click(timeout=2000)
                        return f"{sel}#{idx}"
            except Exception:
                continue

        rect = page.evaluate(
            r"""(needle) => {
                const low = needle.toLowerCase();
                const all = Array.from(document.querySelectorAll('button, label, div, li, span, p, h3, h4, a'));
                const matches = [];
                for (const el of all) {
                    const s = window.getComputedStyle(el);
                    if (s.display === 'none' || s.visibility === 'hidden' || parseFloat(s.opacity || '1') <= 0.1) continue;
                    const t = (el.innerText || '').trim().replace(/\s+/g, ' ');
                    if (!t || t.length > 65) continue;
                    const tl = t.toLowerCase();
                    if (tl === low || tl.startsWith(low + ' ')) {
                        const r = el.getBoundingClientRect();
                        if (r.width > 18 && r.height > 14) {
                            matches.push({el, len: t.length, exact: tl === low, t});
                        }
                    }
                }
                if (!matches.length) return null;
                matches.sort((a, b) => (b.exact - a.exact) || (a.len - b.len));
                const pick = matches[0].el;
                pick.scrollIntoView({block: 'center'});
                const r = pick.getBoundingClientRect();
                return {x: r.left + r.width / 2, y: r.top + r.height / 2, t: matches[0].t, tag: pick.tagName};
            }""",
            exact_text,
        )
        if not rect:
            return None
        page.mouse.click(rect["x"], rect["y"])
        return f"{rect['tag']}:{rect['t']}"

    try:
        pair = browser.new_page()
        if pair is None:
            _record_diag("browser", "No se pudo abrir página en Playwright/Chrome")
            return None
        ctx, page = pair
        json_hits, api_urls = browser.attach_json_collector(ctx)
        page.goto(url, wait_until="domcontentloaded", timeout=22000)
        page.wait_for_timeout(2500)
        browser.dismiss_cookies(page)

        try:
            page.evaluate(
                r"""() => {
                    for (const el of document.querySelectorAll('[id*="cookie" i], [class*="cookie" i]')) {
                        const s = window.getComputedStyle(el);
                        if (s.position === 'fixed' || s.position === 'sticky' || parseInt(s.zIndex || '0', 10) > 50) {
                            el.style.display = 'none';
                        }
                    }
                }"""
            )
            page.wait_for_timeout(300)
        except Exception:
            pass

        popups_closed = close_aramon_popups(page)

        clicked_1d = click_visible_button(page, "Un día")
        page.wait_for_timeout(1200)
        popups_closed += close_aramon_popups(page)

        if not page.locator(f"button:has-text('{day_label}')").first.is_visible(timeout=400):
            clicked_1d = click_visible_button(page, "Un día") or clicked_1d
            page.wait_for_timeout(1200)
            popups_closed += close_aramon_popups(page)

        clicked_day = click_visible_button(page, day_label)
        page.wait_for_timeout(1000)
        popups_closed += close_aramon_popups(page)

        adult_price: float | None = None
        saw_zero = False
        for _ in range(16):
            page.wait_for_timeout(500)
            body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            for m in re.finditer(r"Precio\s+adulto\s*:\s*(\d{1,3}(?:[.,]\d{1,2})?)\s*€", body, re.I):
                val = parse_euro(m.group(1))
                if val == 0:
                    saw_zero = True
                elif val is not None and 20.0 <= val <= 95.0:
                    adult_price = val
                    break
            if adult_price is not None:
                break

        tiers = extract_tiers_from_json_payloads(json_hits, target_iso, 20.0, 95.0)
        if adult_price is not None:
            tiers["adulto"] = adult_price

        if adult_price is not None:
            try:
                if click_visible_button(page, "Continuar"):
                    page.wait_for_timeout(2500)
                    close_aramon_popups(page)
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
                    for k, v in extract_tiers_from_json_payloads(json_hits, target_iso, 20.0, 95.0).items():
                        tiers.setdefault(k, v)
            except Exception:
                pass

        if not tiers:
            note = f"popups={popups_closed}, clicked_1d={clicked_1d!r}, clicked_day={clicked_day!r}, saw_zero={saw_zero}"
            browser.log_miss_details(slug, page, api_urls, extra=note)
            if saw_zero:
                _record_diag("no_sale", f"Aramón devolvió 0 € para {day_tag} (sin venta activa para esa fecha)")
            elif clicked_day is None:
                _record_diag("parse_change", f"Botón '{day_label}' no encontrado en aramon.com (posible cambio en web)")
            else:
                _record_diag("parse_change", f"Sin precios visibles en aramon.com para {day_tag} (posible cambio en web)")
        return {"tiers": tiers, "source": f"aramon.com ({day_tag})"} if tiers else None
    except Exception as exc:
        if "Timeout" in type(exc).__name__ or "Timeout" in str(exc):
            _record_diag("network", f"Timeout de Playwright en aramon.com/{slug}")
        else:
            _record_diag("network", f"Error Playwright ({type(exc).__name__}) en aramon.com/{slug}")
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
    assistant_url: str,
    source: str,
    browser: _BrowserSession,
    target_date: date,
    day_tag: str,
    min_adult: float,
    max_adult: float,
) -> dict[str, Any] | None:
    if not browser.enabled:
        _record_diag("browser", "Navegador Playwright desactivado")
        return None
    target_iso = target_date.isoformat()
    month_es = SPANISH_MONTHS[target_date.month]
    year_str = str(target_date.year)
    day_str = str(target_date.day)
    pair = None
    try:
        pair = browser.new_page()
        if pair is None:
            _record_diag("browser", "No se pudo abrir página en Playwright/Chrome")
            return None
        ctx, page = pair
        json_hits, api_urls = browser.attach_json_collector(ctx)
        page.goto(assistant_url, wait_until="domcontentloaded", timeout=25000)
        page.wait_for_timeout(2500)
        browser.dismiss_cookies(page)

        try:
            page.wait_for_function(
                r"""() => {
                    const t = (document.body && document.body.innerText) || '';
                    return t.includes('Lun') || t.includes('€') || t.includes('Paso');
                }""",
                timeout=12000,
            )
            page.wait_for_timeout(1000)
        except Exception:
            pass

        day_rect = page.evaluate(
            r"""({monthEs, yearStr, dayStr, isoDate}) => {
                const pickRect = (el, tag) => {
                    el.scrollIntoView({block: 'center'});
                    const r = el.getBoundingClientRect();
                    return {x: r.left + r.width / 2, y: r.top + r.height / 2, tag};
                };
                const direct = document.querySelector(`[data-date="${isoDate}"]:not(.disabled):not([disabled])`);
                if (direct) return pickRect(direct, 'data-date');

                const monthKey = (monthEs + yearStr).toLowerCase();
                const monthSpace = (monthEs + ' ' + yearStr).toLowerCase();
                const all = Array.from(document.querySelectorAll('section, div, table'));
                const monthContainers = all.filter(el => {
                    const txt = (el.innerText || '').toLowerCase().replace(/\s+/g, '');
                    const raw = (el.innerText || '').toLowerCase();
                    return (txt.includes(monthKey) || raw.includes(monthSpace)) &&
                           raw.includes('lun') && raw.includes('dom') &&
                           (el.innerText || '').length < 480;
                }).sort((a, b) => (a.innerText || '').length - (b.innerText || '').length);

                const root = monthContainers[0] || document;
                const cells = Array.from(root.querySelectorAll('button, td, a, div, span'));
                for (const el of cells) {
                    if (el.children.length > 1) continue;
                    const t = (el.innerText || '').trim();
                    if (t !== dayStr) continue;
                    const s = window.getComputedStyle(el);
                    if (s.display === 'none' || s.visibility === 'hidden' || s.pointerEvents === 'none') continue;
                    const cls = (el.className || '').toString().toLowerCase();
                    const pCls = (el.parentElement && el.parentElement.className || '').toString().toLowerCase();
                    if (el.disabled || el.getAttribute('aria-disabled') === 'true' ||
                        cls.includes('disabled') || cls.includes('inactive') || cls.includes('past') ||
                        pCls.includes('disabled') || pCls.includes('inactive')) {
                        continue;
                    }
                    const r = el.getBoundingClientRect();
                    if (r.width >= 14 && r.height >= 14) {
                        return pickRect(el, `${el.tagName}:${dayStr}@${monthEs}`);
                    }
                }
                return null;
            }""",
            {"monthEs": month_es, "yearStr": year_str, "dayStr": day_str, "isoDate": target_iso},
        )

        picked_info = "not-found"
        if day_rect:
            picked_info = day_rect["tag"]
            page.mouse.click(day_rect["x"], day_rect["y"])
            page.wait_for_timeout(1200)

        step_trace: list[str] = []
        for _step in range(4):
            body_now = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            m_paso = re.search(r"Paso\s+\d+\s+de\s+\d+", body_now)
            if m_paso:
                step_trace.append(m_paso.group(0))
            if re.search(r"\d{2}(?:[.,]\d{1,2})?\s*€", body_now):
                break

            clicked_action = page.evaluate(
                r"""() => {
                    const visible = (el) => {
                        const s = window.getComputedStyle(el);
                        if (s.display === 'none' || s.visibility === 'hidden' || parseFloat(s.opacity || '1') <= 0.05) return false;
                        const r = el.getBoundingClientRect();
                        if (r.width < 15 || r.height < 12) return false;
                        const inLogin = el.closest('[class*="login" i], [id*="login" i], [class*="auth" i], [class*="modal" i]');
                        if (inLogin && (inLogin.innerText || '').toLowerCase().includes('contraseña')) return false;
                        return !el.disabled && el.getAttribute('aria-disabled') !== 'true';
                    };
                    const els = Array.from(document.querySelectorAll('button, a, [role="button"]')).filter(visible);
                    for (const el of els) {
                        const t = (el.innerText || '').trim().toLowerCase();
                        if (/^1\s*d[íi]a$/.test(t)) {
                            el.click();
                            return 'click:' + t;
                        }
                    }
                    const nextRe = /^(continuar|siguiente|confirmar|seleccionar|ver precios|buscar|avanzar)/i;
                    const nextBtns = els.filter(el => nextRe.test((el.innerText || '').trim()));
                    if (nextBtns.length > 0) {
                        const btn = nextBtns[nextBtns.length - 1];
                        btn.scrollIntoView({block: 'center'});
                        btn.click();
                        return 'next:' + (btn.innerText || '').trim().slice(0, 30);
                    }
                    return null;
                }"""
            )
            if not clicked_action:
                if _step == 0 and day_rect:
                    page.mouse.click(day_rect["x"], day_rect["y"])
                    page.wait_for_timeout(1200)
                    step_trace.append("reclick-day")
                    continue
                break
            step_trace.append(clicked_action)
            page.wait_for_timeout(2400)

        tiers = extract_tiers_from_json_payloads(json_hits, target_iso, min_adult, max_adult)
        body = re.sub(r"\s+", " ", page.inner_text("body")).strip()
        if "adulto" not in tiers:
            a = find_price_after(body, r"Adulto\s*(?:\(18[^)]*\))?", min_adult, max_adult)
            if a:
                tiers["adulto"] = a
        if "joven" not in tiers and "júnior" not in tiers:
            j = find_price_after(body, r"J[úu]nior\s*(?:\(12[^)]*\))?", min_adult * 0.6, max_adult)
            if j:
                tiers["júnior"] = j
        if "infantil" not in tiers:
            i = find_price_after(body, r"(?:Infantil|Ni[ñn]o|Infant)\s*(?:\(6[^)]*\))?", min_adult * 0.45, max_adult)
            if i:
                tiers["infantil"] = i

        if not tiers:
            browser.log_miss_details(
                source, page, api_urls, extra=f"calendar={picked_info} | steps={step_trace}"
            )
            if picked_info == "not-found":
                _record_diag(
                    "no_sale",
                    f"Día {day_str} {month_es} deshabilitado o no disponible en calendario de {source}",
                )
            else:
                _record_diag(
                    "parse_change",
                    f"Calendario OK ({picked_info}) pero sin precios en {source} (posible cambio en web)",
                )
        return {"tiers": tiers, "source": f"{source} ({day_tag})"} if tiers else None
    except Exception as exc:
        if "Timeout" in type(exc).__name__ or "Timeout" in str(exc):
            _record_diag("network", f"Timeout de Playwright en {source}")
        else:
            _record_diag("network", f"Error Playwright ({type(exc).__name__}) en {source}")
        if browser.debug:
            print(f"  [DEBUG {source} EXC] {type(exc).__name__}: {exc}")
        return None
    finally:
        if pair is not None:
            try:
                pair[0].close()
            except Exception:
                pass


def scrape_sierra_nevada_dynamic(
    browser: _BrowserSession, target_date: date, madrid_today: date, day_tag: str
) -> dict[str, Any] | None:
    if not browser.enabled:
        _record_diag("browser", "Navegador Playwright desactivado")
        return None
    url = "https://centrocomercio.sierranevada.es/forfait-dias-consecutivos"
    target_iso = target_date.isoformat()
    pair = None
    try:
        pair = browser.new_page()
        if pair is None:
            _record_diag("browser", "No se pudo abrir página en Playwright/Chrome")
            return None
        ctx, page = pair
        json_hits, api_urls = browser.attach_json_collector(ctx)
        page.goto(url, wait_until="domcontentloaded", timeout=25000)
        page.wait_for_timeout(2000)
        browser.dismiss_cookies(page)

        try:
            page.wait_for_function(
                r"""() => {
                    const t = (document.body && document.body.innerText) || '';
                    const loadingCount = (t.match(/Cargando\.\.\./g) || []).length;
                    return loadingCount < 2 && (t.includes('€') || t.includes('beneficiarios'));
                }""",
                timeout=18000,
            )
            page.wait_for_timeout(1500)
        except Exception:
            page.wait_for_timeout(4000)

        if target_date.month != madrid_today.month:
            for next_m in ["button[aria-label*='Siguiente']", "button[aria-label*='Next']", ".next", "button:has-text('>')"]:
                try:
                    loc = page.locator(next_m).first
                    if loc.is_visible(timeout=600):
                        loc.click(timeout=1200, force=True)
                        page.wait_for_timeout(800)
                        break
                except Exception:
                    continue

        day_str = str(target_date.day)
        for sel in [
            f"[data-date='{target_iso}']",
            f"button:text-is('{day_str}'):not([disabled])",
            f"td:text-is('{day_str}'):not(.disabled)",
        ]:
            try:
                loc = page.locator(sel).first
                if loc.is_visible(timeout=1000):
                    loc.click(timeout=1500, force=True)
                    page.wait_for_timeout(2200)
                    break
            except Exception:
                continue

        def read_displayed_price(min_v: float, max_v: float) -> float | None:
            b = re.sub(r"\s+", " ", page.inner_text("body")).strip()
            p = find_price_after(b, r"tipos\s+de\s+beneficiarios", min_v, max_v, max_gap=120)
            if p is None:
                p = find_price_after(b, r"Adulto\s*\(de\s*16", min_v, max_v, max_gap=200)
            return p

        tiers = extract_tiers_from_json_payloads(json_hits, target_iso, 32.0, 95.0)

        adult_p = read_displayed_price(32.0, 95.0)
        if adult_p is not None:
            tiers["adulto"] = adult_p

        for key, label_pat, min_v, max_v in [
            ("juvenil", r"Juvenil\s*\(de\s*6", 20.0, 75.0),
            ("infantil", r"Infantil\s*\(de\s*0|Infantil", 3.0, 20.0),
            ("sénior", r"S[ée]nior\s*\(de\s*65|Senior\s*\(mayor\s+de\s+65", 25.0, 85.0),
        ]:
            try:
                clicked = page.evaluate(
                    r"""(reStr) => {
                        const re = new RegExp(reStr, 'i');
                        const els = Array.from(document.querySelectorAll('button, label, div, span, li, a'));
                        for (const el of els) {
                            if (el.children.length > 2) continue;
                            const t = (el.innerText || '').trim().replace(/\s+/g, ' ');
                            if (t.length < 40 && re.test(t)) {
                                const r = el.getBoundingClientRect();
                                if (r.width > 15 && r.height > 12) {
                                    el.click();
                                    return t;
                                }
                            }
                        }
                        return null;
                    }""",
                    label_pat,
                )
                if clicked:
                    page.wait_for_timeout(1600)
                    val = read_displayed_price(min_v, max_v)
                    if val is not None and val != tiers.get("adulto"):
                        tiers[key] = val
            except Exception:
                continue

        if not tiers:
            browser.log_miss_details("sierra-nevada", page, api_urls)
            _record_diag(
                "parse_change",
                f"Sin precios detectados para {target_iso} en sierranevada.es (posible cambio o sin venta)",
            )
        return {"tiers": tiers, "source": f"sierranevada.es ({day_tag})"} if tiers else None
    except Exception as exc:
        if "Timeout" in type(exc).__name__ or "Timeout" in str(exc):
            _record_diag("network", "Timeout de Playwright en sierranevada.es")
        else:
            _record_diag("network", f"Error Playwright ({type(exc).__name__}) en sierranevada.es")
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
        help="Usa Playwright + Chrome para las tiendas dinámicas JS.",
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="Imprime el detalle estación por estación en los logs.",
    )
    args = parser.parse_args()

    now_madrid = datetime.now(MADRID_TZ)
    madrid_today, target_date, is_tomorrow = compute_target_date(now_madrid)
    today_iso = madrid_today.isoformat()
    target_iso = target_date.isoformat()
    day_tag = "mañana" if is_tomorrow else "hoy"
    high = is_high_season(target_date)
    season_lbl = current_season_label(target_date)

    if args.debug:
        print(
            f"Hora Madrid: {now_madrid.strftime('%Y-%m-%d %H:%M %Z')} | "
            f"targetDate={target_iso} ({day_tag}) | seasonMode={'high' if high else 'low'}"
        )

    history_data = load_json_safe(HISTORY_PATH)
    season_dates = history_data.get("seasonDates")
    if not isinstance(season_dates, dict):
        season_dates = {}
    history_resorts = history_data.get("resorts")
    if not isinstance(history_resorts, dict):
        history_resorts = {}

    prev_payload = load_json_safe(OUT_PATH)
    prev_resorts = prev_payload.get("resorts")
    if not isinstance(prev_resorts, dict):
        prev_resorts = {}

    shared_cache: dict[str, tuple[dict[str, Any] | None, list[tuple[str, str]]]] = {}

    def get_shared(key: str, fn) -> dict[str, Any] | None:
        if key not in shared_cache:
            _reset_diag()
            res = fn()
            shared_cache[key] = (res, list(_ATTEMPT_DIAG))
        else:
            _ATTEMPT_DIAG.extend(shared_cache[key][1])
        return shared_cache[key][0]

    dynamic_browser_ids = {
        "formigal-panticosa",
        "cerler",
        "javalambre",
        "valdelinares",
        "grandvalira",
        "ordino-arcalis",
        "pal-arinsal",
        "sierra-nevada",
    }

    browser = _BrowserSession(args.use_browser, debug=args.debug)
    scrapers: dict[str, Any] = {
        "baqueira-beret": lambda: scrape_baqueira(browser),
        "la-molina": lambda: scrape_fgc_pirineu365("lamolina", browser, target_date, day_tag),
        "boi-taull": lambda: scrape_fgc_pirineu365("boitaull", browser, target_date, day_tag),
        "port-aine": lambda: scrape_fgc_pirineu365("portaine", browser, target_date, day_tag),
        "espot-esqui": lambda: scrape_fgc_pirineu365("espotesqui", browser, target_date, day_tag),
        "vallter-2000": lambda: scrape_fgc_pirineu365("vallter", browser, target_date, day_tag),
        "vall-de-nuria": lambda: scrape_fgc_pirineu365("valldenuria", browser, target_date, day_tag),
        "masella": lambda: scrape_masella(high),
        "port-del-comte": lambda: scrape_port_del_comte(high),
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
        "manzaneda": lambda: scrape_infonieve_ficha("manzaneda", "manzaneda"),
        "valdezcaray": lambda: scrape_valdezcaray(high),
        "valdesqui": lambda: scrape_valdesqui(high),
        "puerto-navacerrada": scrape_puerto_navacerrada,
        "la-pinilla": lambda: scrape_infonieve_ficha("la-pinilla", "la-pinilla"),
        "sierra-bejar": lambda: scrape_sierra_bejar(high),
        "tavascan": lambda: scrape_tavascan(high),
        "larra-belagua": scrape_larra_belagua,
        "llanos-del-hospital": lambda: scrape_infonieve_ficha(
            "llanos-del-hospital", "llanos-del-hospital", section="espacio-nordico"
        ),
        "balneario-panticosa": lambda: scrape_infonieve_ficha(
            "balneario-de-panticosa", "balneario-panticosa", section="espacio-nordico"
        ),
        "navafria": lambda: scrape_infonieve_ficha(
            "puerto-de-navafria", "navafria", section="espacio-nordico"
        ),
        "tuixent-la-vansa": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "aransa": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "llessui-lles": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "guils-fontanera": lambda: get_shared("tot_nordic", scrape_tot_nordic),
        "somport-candanchu": scrape_somport,
        "formigal-panticosa": lambda: scrape_aramon_dynamic("formigal-panticosa", browser, target_date, is_tomorrow),
        "cerler": lambda: scrape_aramon_dynamic("cerler", browser, target_date, is_tomorrow),
        "javalambre": lambda: scrape_aramon_dynamic("javalambre", browser, target_date, is_tomorrow),
        "valdelinares": lambda: scrape_aramon_dynamic("valdelinares", browser, target_date, is_tomorrow),
        "grandvalira": lambda: scrape_grandvalira_resorts_dynamic(
            "https://assistant.grandvalira.com/assistant/forfait?step=seleccionfecha",
            "grandvalira.com",
            browser,
            target_date,
            day_tag,
            45.0,
            95.0,
        ),
        "ordino-arcalis": lambda: scrape_grandvalira_resorts_dynamic(
            "https://assistant.ordinoarcalis.com/oa/assistant/forfait?step=seleccionfecha",
            "ordinoarcalis.com",
            browser,
            target_date,
            day_tag,
            38.0,
            90.0,
        ),
        "pal-arinsal": lambda: scrape_grandvalira_resorts_dynamic(
            "https://assistant.palarinsal.com/pa/assistant/forfait?step=seleccionfecha",
            "palarinsal.com",
            browser,
            target_date,
            day_tag,
            38.0,
            90.0,
        ),
        "sierra-nevada": lambda: scrape_sierra_nevada_dynamic(browser, target_date, madrid_today, day_tag),
    }

    resorts_out: dict[str, dict[str, Any]] = {}
    live_count = 0
    off_season_count = 0
    skipped_closed_ids: list[str] = []
    failed_ids: list[str] = []
    miss_details: list[dict[str, Any]] = []

    all_ids = sorted(set(scrapers.keys()) | set(prev_resorts.keys()))
    try:
        for rid in all_ids:
            prev = prev_resorts.get(rid) if isinstance(prev_resorts.get(rid), dict) else {}
            prev_standard = sanitize_tiers(prev.get("lastSeasonStandard"))
            if not prev_standard:
                prev_standard = sanitize_tiers(prev.get("tiers"))

            if is_resort_off_season(rid, target_date, season_dates):
                off_season_count += 1
                if prev_standard:
                    resorts_out[rid] = {
                        "mode": "off_season_standard",
                        "season": prev.get("season") or season_lbl,
                        "source": prev.get("source") or "official",
                        "tiers": prev_standard,
                        "lastSeasonStandard": prev_standard,
                        "targetDate": prev.get("targetDate") or target_iso,
                        "updatedDate": prev.get("updatedDate") or today_iso,
                        "consecutiveMisses": 0,
                    }
                if args.debug:
                    print(f"  [OFF_SEASON] {rid}")
                continue

            scraped = None
            if rid in scrapers:
                _reset_diag()
                try:
                    scraped = scrapers[rid]()
                except Exception as exc:
                    _record_diag("network", f"Excepción {type(exc).__name__}: {str(exc)[:80]}")
                    if args.debug:
                        print(f"  [ERROR] {rid}: {exc}")
                    scraped = None

                # Reintento único para tiendas dinámicas JS si falló por carga/red puntual
                if (
                    scraped is None
                    and rid in dynamic_browser_ids
                    and browser.enabled
                    and not browser._failed
                ):
                    first_cat, _ = _summarize_miss_diag()
                    if first_cat != "no_sale":
                        if args.debug:
                            print(f"  [RETRY] {rid} tras 3s ({first_cat})...")
                        time.sleep(3.0)
                        _reset_diag()
                        try:
                            scraped = scrapers[rid]()
                        except Exception as exc:
                            _record_diag("network", f"Excepción en reintento {type(exc).__name__}: {str(exc)[:70]}")
                            scraped = None

            clean_tiers = sanitize_tiers(scraped.get("tiers") if isinstance(scraped, dict) else None)
            if scraped and clean_tiers:
                live_count += 1
                merged_standard = dict(prev_standard)
                if high or not merged_standard:
                    merged_standard.update(clean_tiers)
                else:
                    for k, v in clean_tiers.items():
                        merged_standard.setdefault(k, v)
                merged_standard = sanitize_tiers(merged_standard)
                resorts_out[rid] = {
                    "mode": "live_official",
                    "season": season_lbl,
                    "seasonMode": "high" if high else "low",
                    "source": scraped.get("source") or "official",
                    "tiers": clean_tiers,
                    "lastSeasonStandard": merged_standard,
                    "targetDate": target_iso,
                    "updatedDate": today_iso,
                    "consecutiveMisses": 0,
                }
                if args.debug:
                    print(f"  [OK] {rid} ({scraped.get('source')}): {clean_tiers}")
            elif (
                rid in dynamic_browser_ids
                and not is_tomorrow
                and now_madrid.hour >= 14
                and prev.get("mode") == "live_official"
                and prev.get("targetDate") == today_iso
                and not prev.get("stale")
                and sanitize_tiers(prev.get("tiers"))
            ):
                # Por la tarde (14:00-16:59) algunas tiendas dinámicas (Aramón/Grandvalira)
                # cierran la venta del forfait del mismo día: conservamos el precio real
                # obtenido esta mañana sin disparar una falsa alarma.
                live_count += 1
                kept = dict(prev)
                kept["consecutiveMisses"] = 0
                resorts_out[rid] = kept
                if args.debug:
                    print(f"  [AFTERNOON_KEEP] {rid} (venta del mismo día cerrada por la tarde -> mantiene precio de hoy)")
            elif rid in dynamic_browser_ids and is_resort_temporarily_closed(
                rid, today_iso, history_resorts
            ):
                # Estación cerrada temporalmente hoy (p. ej. sin nieve o viento): la tienda
                # no vende forfait de día para una jornada cerrada -> NO es fallo del scraper.
                skipped_closed_ids.append(rid)
                if args.debug:
                    print(f"  [CLOSED_TODAY] {rid} (cerrada en parte oficial) -> sin alerta de fallo")
                if prev_standard:
                    resorts_out[rid] = {
                        "mode": "temporarily_closed",
                        "season": prev.get("season") or season_lbl,
                        "source": prev.get("source") or "official",
                        "tiers": prev_standard,
                        "lastSeasonStandard": prev_standard,
                        "targetDate": prev.get("targetDate") or target_iso,
                        "updatedDate": prev.get("updatedDate") or today_iso,
                        "consecutiveMisses": 0,
                    }
            else:
                failed_ids.append(rid)
                prev_misses = int(prev.get("consecutiveMisses") or 0)
                misses_now = prev_misses + 1
                miss_cat, miss_reason = _summarize_miss_diag()
                last_ok_date = prev.get("updatedDate") or "sin datos"
                miss_details.append({
                    "id": rid,
                    "consecutiveMisses": misses_now,
                    "lastOkDate": last_ok_date,
                    "category": miss_cat,
                    "reason": miss_reason,
                })
                if args.debug:
                    print(
                        f"  [MISS] {rid} (fallos seguidos={misses_now}) | {miss_reason}"
                    )
                kept = dict(prev) if prev else {}
                if prev_standard:
                    kept["lastSeasonStandard"] = prev_standard
                kept["stale"] = True
                kept["consecutiveMisses"] = misses_now
                if kept:
                    resorts_out[rid] = kept
    finally:
        browser.close()

    payload = {
        "date": today_iso,
        "targetDate": target_iso,
        "targetDay": "tomorrow" if is_tomorrow else "today",
        "updatedAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "season": season_lbl,
        "seasonMode": "high" if high else "low",
        "resorts": resorts_out,
    }

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_PATH.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    # Reporte de salud para alerta automática en GitHub Actions (fuera del repo git)
    persistent_misses = [d for d in miss_details if d["consecutiveMisses"] >= 3]

    browser_failed = bool(args.use_browser and browser._failed)
    alert_needed = browser_failed or len(persistent_misses) > 0 or len(failed_ids) >= 3
    alert_report = {
        "alertNeeded": alert_needed,
        "browserFailed": browser_failed,
        "targetDate": target_iso,
        "madridTime": now_madrid.strftime("%Y-%m-%d %H:%M %Z"),
        "liveCount": live_count,
        "offSeasonCount": off_season_count,
        "skippedClosedCount": len(skipped_closed_ids),
        "skippedClosed": skipped_closed_ids,
        "missedCount": len(failed_ids),
        "currentMisses": failed_ids,
        "persistentMisses": persistent_misses,
        "missDetails": miss_details,
    }
    try:
        alert_path = Path("/tmp/forfaits_alert.json") if os.name != "nt" else Path(os.environ.get("TEMP", ".")) / "forfaits_alert.json"
        alert_path.write_text(
            json.dumps(alert_report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
    except Exception:
        pass

    print(
        f"Wrote {OUT_PATH} (live_official={live_count}, off_season={off_season_count}, "
        f"closed_skipped={len(skipped_closed_ids)}, missed={len(failed_ids)}, "
        f"total={len(resorts_out)}, targetDate={target_iso}, "
        f"seasonMode={payload['seasonMode']}, alertNeeded={alert_needed})"
    )
    if skipped_closed_ids:
        print("Closed (skipped):", ", ".join(skipped_closed_ids))
    if failed_ids:
        print("Missed resorts:", ", ".join(failed_ids))


if __name__ == "__main__":
    main()
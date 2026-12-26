#!/usr/bin/env python3
"""Generate or update docs/altstore-source.json for SideStore / AltStore iOS updates.

Usage (called automatically by .github/workflows/build_mobile.yml on every v* release):
    python3 scripts/update_altstore_source.py \
        --tag v1.4.14 \
        --ipa-path ios-assets/cota-ios-v1.4.14.ipa \
        --repo Aisasii12/cota-snow-tracker
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
from pathlib import Path
from typing import Any

BUNDLE_ID = "com.cota.snow.cotaSnow"
SOURCE_ID = "com.cota.snow.source"
MIN_OS_VERSION = "15.0"
TINT_COLOR = "#18181B"
MAX_VERSIONS = 15

APP_DESCRIPTION = (
    "Sigue en tiempo real las nevadas y el estado de 44 estaciones de esquí de España y Andorra.\n\n"
    "• Partes de nieve reales: espesor, pistas por colores, remontes y km esquiables.\n"
    "• Mapa 3D interactivo con pistas abiertas en vivo, remontes, servicios y caché offline.\n"
    "• Grupos de amigos en pista: localiza a tu grupo en el mapa 3D con ahorro inteligente de batería.\n"
    "• Meteorología por 3 cotas (Base, Media y Cima), histórico de 30 días, webcams, carreteras y precios de forfaits.\n"
    "• Tema oscuro y Modo Nieve."
)

APP_PERMISSIONS = {
    "entitlements": [],
    "privacy": {
        "NSLocationWhenInUseUsageDescription": (
            "COTA usa tu ubicación para mostrar tu marcador en el mapa 3D cuando estás en una estación."
        ),
        "NSLocationAlwaysAndWhenInUseUsageDescription": (
            "COTA usa tu ubicación en segundo plano solo cuando estás dentro de una estación de esquí "
            "para compartir tu posición con tu grupo aunque tengas el móvil bloqueado."
        ),
    },
}


def parse_pubspec_version(pubspec_path: Path) -> tuple[str | None, str | None]:
    if not pubspec_path.is_file():
        return None, None
    text = pubspec_path.read_text(encoding="utf-8")
    m = re.search(r"^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?", text, re.M)
    if not m:
        return None, None
    return m.group(1), m.group(2)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def normalize_tag_version(tag: str) -> str:
    clean = tag.strip().lstrip("vV")
    return clean.split("+", 1)[0].split("-", 1)[0]


def version_sort_key(ver: str) -> tuple[int, ...]:
    parts = []
    for tok in normalize_tag_version(ver).split("."):
        try:
            parts.append(int(tok))
        except ValueError:
            parts.append(0)
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)


def build_source_payload(
    *,
    repo: str,
    tag: str,
    version: str,
    build_version: str,
    ipa_name: str,
    ipa_size: int,
    ipa_sha256: str | None,
    release_date: str,
    notes: str,
    existing: dict[str, Any] | None = None,
) -> dict[str, Any]:
    raw_base = f"https://raw.githubusercontent.com/{repo}/main"
    source_url = f"{raw_base}/docs/altstore-source.json"
    icon_url = f"{raw_base}/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png"
    download_url = f"https://github.com/{repo}/releases/download/{tag}/{ipa_name}"

    new_entry: dict[str, Any] = {
        "version": version,
        "buildVersion": build_version,
        "date": release_date,
        "localizedDescription": notes,
        "downloadURL": download_url,
        "size": ipa_size,
        "minOSVersion": MIN_OS_VERSION,
    }
    if ipa_sha256:
        new_entry["sha256"] = ipa_sha256

    prev_versions: list[dict[str, Any]] = []
    if existing and isinstance(existing.get("apps"), list):
        for app in existing["apps"]:
            if isinstance(app, dict) and app.get("bundleIdentifier") == BUNDLE_ID:
                if isinstance(app.get("versions"), list):
                    prev_versions = [
                        v for v in app["versions"]
                        if isinstance(v, dict) and v.get("version") != version
                    ]
                break

    merged_versions = [new_entry, *prev_versions]
    merged_versions.sort(
        key=lambda v: (
            version_sort_key(str(v.get("version", "0.0.0"))),
            int(v.get("buildVersion", 0)) if str(v.get("buildVersion", "")).isdigit() else 0,
        ),
        reverse=True,
    )
    merged_versions = merged_versions[:MAX_VERSIONS]
    latest = merged_versions[0]

    app_obj: dict[str, Any] = {
        "name": "COTA",
        "bundleIdentifier": BUNDLE_ID,
        "developerName": "COTA",
        "subtitle": "Partes de nieve, mapa 3D, forfaits y amigos en pista",
        "localizedDescription": APP_DESCRIPTION,
        "iconURL": icon_url,
        "tintColor": TINT_COLOR,
        "category": "weather",
        # Legacy top-level mirrors for broader Feather / ESign / AltStore Classic compatibility
        "version": latest["version"],
        "versionDate": latest["date"],
        "versionDescription": latest["localizedDescription"],
        "downloadURL": latest["downloadURL"],
        "size": latest["size"],
        "versions": merged_versions,
        "appPermissions": APP_PERMISSIONS,
    }

    return {
        "name": "COTA Snow Tracker",
        "identifier": SOURCE_ID,
        "sourceURL": source_url,
        "subtitle": "Actualizaciones automáticas de COTA para iPhone (SideStore / AltStore)",
        "description": (
            "Fuente oficial de COTA para recibir nuevas versiones directamente en SideStore y AltStore "
            "con 1 toque y sin conectar el iPhone al ordenador."
        ),
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "tintColor": TINT_COLOR,
        "featuredApps": [BUNDLE_ID],
        "apps": [app_obj],
        "news": [
            {
                "title": f"COTA v{latest['version']} disponible",
                "identifier": f"cota-release-{latest['version']}",
                "caption": latest["localizedDescription"].splitlines()[0][:160],
                "date": latest["date"],
                "tintColor": TINT_COLOR,
                "appID": BUNDLE_ID,
                "notify": False,
            }
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Update docs/altstore-source.json for iOS updates.")
    parser.add_argument("--tag", required=True, help="Release tag (e.g. v1.4.14)")
    parser.add_argument("--repo", default="Aisasii12/cota-snow-tracker", help="GitHub owner/repo")
    parser.add_argument("--ipa-path", default="", help="Path to built .ipa file")
    parser.add_argument("--ipa-name", default="", help="Override .ipa asset filename")
    parser.add_argument("--ipa-size", type=int, default=0, help="Fallback .ipa size in bytes")
    parser.add_argument("--build-version", default="", help="Override CFBundleVersion")
    parser.add_argument("--date", default="", help="ISO-8601 UTC release date")
    parser.add_argument("--notes", default="", help="Release description")
    parser.add_argument("--pubspec", default="pubspec.yaml", help="Path to pubspec.yaml")
    parser.add_argument("--output", default="docs/altstore-source.json", help="Output JSON path")
    args = parser.parse_args()

    tag = args.tag.strip()
    if not tag.startswith("v"):
        tag = f"v{tag}"
    version = normalize_tag_version(tag)

    pub_ver, pub_build = parse_pubspec_version(Path(args.pubspec))
    build_version = args.build_version.strip() or (pub_build if pub_ver == version and pub_build else None) or "1"

    ipa_path = Path(args.ipa_path) if args.ipa_path else None
    ipa_sha256: str | None = None
    if ipa_path and ipa_path.is_file():
        ipa_size = ipa_path.stat().st_size
        ipa_name = args.ipa_name.strip() or ipa_path.name
        ipa_sha256 = sha256_file(ipa_path)
    else:
        ipa_size = args.ipa_size
        ipa_name = args.ipa_name.strip() or f"cota-ios-{tag}.ipa"
        if ipa_size <= 0:
            raise SystemExit(f"IPA file not found ({args.ipa_path}) and --ipa-size not provided.")

    release_date = (
        args.date.strip()
        or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    )
    notes = args.notes.strip() or (
        f"Nueva versión v{version} de COTA con mejoras y datos actualizados de estaciones de España y Andorra."
    )

    out_path = Path(args.output)
    existing: dict[str, Any] | None = None
    if out_path.is_file():
        try:
            existing = json.loads(out_path.read_text(encoding="utf-8"))
        except Exception:
            existing = None

    payload = build_source_payload(
        repo=args.repo.strip(),
        tag=tag,
        version=version,
        build_version=build_version,
        ipa_name=ipa_name,
        ipa_size=ipa_size,
        ipa_sha256=ipa_sha256,
        release_date=release_date,
        notes=notes,
        existing=existing,
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Updated {out_path} with COTA v{version} (build {build_version}, {ipa_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Check every city in countries_data.py against OpenStreetMap (Nominatim reverse geocoding).

A point passes when OSM places it in the expected country (or an accepted alias). Respects the
Nominatim usage policy: one request per second, identifying User-Agent. Takes ~4 minutes.

Usage:  python ios/tools/verify_countries_online.py [--json report.json]
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import requests

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from countries_data import COUNTRIES, COUNTRY_CODE_ALIASES  # noqa: E402

URL = "https://nominatim.openstreetmap.org/reverse"
HEADERS = {"User-Agent": "LocSim-data-check/1.0 (country catalog validation)", "Accept-Language": "en"}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--json", help="write a machine-readable report here")
    args = parser.parse_args()

    session = requests.Session()
    session.headers.update(HEADERS)
    results = []
    failures = 0
    for code, name, _region, cities in COUNTRIES:
        accepted = {code.lower()} | COUNTRY_CODE_ALIASES.get(code, set())
        for city, lat, lon in cities:
            time.sleep(1.05)
            try:
                r = session.get(URL, params={"lat": lat, "lon": lon, "format": "jsonv2", "zoom": 10}, timeout=20)
                data = r.json()
                got = (data.get("address") or {}).get("country_code", "")
                label = data.get("display_name", data.get("error", ""))
            except Exception as e:  # noqa: BLE001
                got, label = "", f"request failed: {e}"
            ok = got in accepted
            failures += not ok
            results.append({"code": code, "city": city, "lat": lat, "lon": lon, "osm_country": got, "ok": ok,
                            "label": label})
            print(f"{'OK  ' if ok else 'FAIL'} {code} {city:<22} -> {got or '?':<3} {label[:70]}", flush=True)
    total = len(results)
    print(f"\n{total - failures}/{total} points are inside the expected country.")
    if args.json:
        Path(args.json).write_text(json.dumps(results, ensure_ascii=False, indent=1), encoding="utf-8")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())

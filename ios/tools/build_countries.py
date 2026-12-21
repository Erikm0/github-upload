"""Validate countries_data.py and write Locus/Resources/Countries.json for the app bundle.

Usage:  python ios/tools/build_countries.py
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from countries_data import AFRICA_MIDDLE_EAST, AMERICAS, ASIA_PACIFIC, COUNTRIES, EUROPE  # noqa: E402

OUTPUT = HERE.parent / "Locus" / "Resources" / "Countries.json"
REGIONS = [EUROPE, AMERICAS, ASIA_PACIFIC, AFRICA_MIDDLE_EAST]


def validate(countries=COUNTRIES) -> list[str]:
    """Return a list of problems (empty when the data is consistent)."""
    problems: list[str] = []
    codes: set[str] = set()
    for entry in countries:
        if len(entry) != 4:
            problems.append(f"malformed entry: {entry!r}")
            continue
        code, name, region, cities = entry
        if not (isinstance(code, str) and len(code) == 2 and code.isalpha() and code.isupper()):
            problems.append(f"{name}: country code {code!r} is not ISO 3166-1 alpha-2")
        if code in codes:
            problems.append(f"duplicate country code {code}")
        codes.add(code)
        if region not in REGIONS:
            problems.append(f"{code}: unknown region {region!r}")
        if not cities:
            problems.append(f"{code}: no cities")
        seen_cities: set[str] = set()
        for city in cities:
            if len(city) != 3:
                problems.append(f"{code}: malformed city {city!r}")
                continue
            city_name, lat, lon = city
            if city_name in seen_cities:
                problems.append(f"{code}: duplicate city {city_name}")
            seen_cities.add(city_name)
            if not (isinstance(lat, (int, float)) and isinstance(lon, (int, float))):
                problems.append(f"{code}/{city_name}: non-numeric coordinate")
                continue
            if not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180):
                problems.append(f"{code}/{city_name}: coordinate out of range ({lat}, {lon})")
    return problems


def to_json(countries=COUNTRIES) -> list[dict]:
    rows = []
    for code, name, region, cities in sorted(countries, key=lambda c: c[1]):
        rows.append(
            {
                "code": code,
                "name": name,
                "region": region,
                "cities": [{"name": c, "latitude": round(lat, 5), "longitude": round(lon, 5)} for c, lat, lon in cities],
            }
        )
    return rows


def main() -> int:
    problems = validate()
    if problems:
        for p in problems:
            print("ERROR:", p)
        return 1
    rows = to_json()
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    # Always LF, so the file is byte-identical whether generated on Windows or on the macOS build runner.
    OUTPUT.write_text(json.dumps(rows, ensure_ascii=False, indent=1) + "\n", encoding="utf-8", newline="\n")
    cities = sum(len(r["cities"]) for r in rows)
    print(f"Wrote {OUTPUT} ({len(rows)} countries, {cities} cities)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

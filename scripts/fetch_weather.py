#!/usr/bin/env python3
"""Save Open-Meteo daily forecasts for every Dreamflows gauge to a JSON file.

Run once a day by .github/workflows/weather.yml; WwHub.Weather reads the result.
Standard library only. Usage: fetch_weather.py OUTPUT_PATH
"""

import json
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone

DREAMFLOWS = "https://www.dreamflows.com/flows.php?page=fant&zone=canv&form=norm"
OPEN_METEO = "https://api.open-meteo.com/v1/forecast"
HEADERS = {"User-Agent": "wwHub/0.1 (personal flow calendar)"}
# The calendar shows 10 days; the extras keep it full if a daily run or two fails.
DAYS = 14
CHUNK = 50
# Fail rather than publish a file that is missing most gauges.
MIN_GAUGES = 50


def get(url):
    for attempt in range(4):
        try:
            request = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read()
        except OSError as error:  # includes HTTP errors and timeouts
            if attempt == 3:
                raise
            delay = 15 * 2**attempt
            print(f"{error}; retrying in {delay}s", file=sys.stderr)
            time.sleep(delay)


def gauge_coords():
    html = get(DREAMFLOWS).decode("latin-1")
    pattern = r'openWeather\("[^"]*","[^"]*","(-?[\d.]+)","(-?[\d.]+)"'
    coords = {(float(lat), float(lon)) for lat, lon in re.findall(pattern, html)}
    if len(coords) < MIN_GAUGES:
        sys.exit(f"Only found {len(coords)} gauges on Dreamflows; has the page changed?")
    return sorted(coords)


def forecasts(coords):
    query = urllib.parse.urlencode(
        {
            "latitude": ",".join(str(lat) for lat, _ in coords),
            "longitude": ",".join(str(lon) for _, lon in coords),
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,"
            "precipitation_sum,precipitation_probability_max",
            "temperature_unit": "fahrenheit",
            "precipitation_unit": "inch",
            "timezone": "America/Los_Angeles",
            "forecast_days": DAYS,
        }
    )
    body = json.loads(get(f"{OPEN_METEO}?{query}"))
    # A single location comes back as an object rather than a list.
    results = body if isinstance(body, list) else [body]
    if len(results) != len(coords):
        sys.exit(f"Asked for {len(coords)} forecasts, got {len(results)}")
    return [
        {"lat": lat, "lon": lon, "daily": result["daily"]}
        for (lat, lon), result in zip(coords, results)
    ]


def main():
    coords = gauge_coords()
    locations = []
    for i in range(0, len(coords), CHUNK):
        locations += forecasts(coords[i : i + CHUNK])

    generated_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with open(sys.argv[1], "w") as f:
        json.dump({"generated_at": generated_at, "locations": locations}, f)
    print(f"Saved forecasts for {len(locations)} gauges")


if __name__ == "__main__":
    main()

# wwHub — Flow Calendar

A single-page, auto-refreshing whitewater calendar built with Phoenix LiveView.
It combines the [Dreamflows](https://www.dreamflows.com) "Fantasy" (future) flow
report with daily weather from [Open-Meteo](https://open-meteo.com) into a
10-day grid of which runs will be in.

- **Flows:** Dreamflows' 4-day forecast for ~100 California/Nevada (and southern
  Oregon) reaches, colored by Dreamflows' own low / okay / high classification.
- **Today = actual:** today's column shows the latest gauge reading from
  Dreamflows' realtime report (with its time, and "est" for estimated flows),
  with the fantasy forecast in small text underneath. Gauges without a realtime
  reading (the Oregon reaches) show the forecast, labeled as such.
- **NWS low–high:** where Dreamflows links a reach to an NWS River Forecast
  Center point (~75 reaches), each forecast day also shows the NWS forecast's
  daily low–high in small text — including days past Dreamflows' 4-day window
  (up to ~5 days in California, ~7 in Oregon).
- **Weather:** 10-day daily forecast at each gauge's coordinates, saved once a
  day by a GitHub Action. Days 5–10 are
  weather-only since flow forecasts stop at 4 days.
- **Live:** `WwHub.Conditions` refreshes gauges every 15 minutes (NWS
  hourly) and pushes updates to every open browser over PubSub — no reloads.
- **Near me:** show only gauges within 25–150 miles (straight-line), nearest
  first, using the browser's location or a typed town / ZIP.
- **Favorites:** star runs to pin them to the top; stored in your browser.
- Filter by region, search by name, or show only runs that are okay at some
  point in the forecast.

## Running

```sh
mix setup
mix phx.server
```

Then open <http://localhost:4000>. No database or API keys required.

## Layout

| Module | Role |
| --- | --- |
| `WwHub.Dreamflows` | Fetches and parses the Fantasy report and realtime CSV |
| `WwHub.Nws` | NWS forecast series → daily low–high (Pacific days) |
| `WwHub.Geo` | Distance math and town / ZIP lookup |
| `WwHub.Weather` | Reads the saved Open-Meteo daily forecasts |
| `WwHub.Conditions` | Refresh loop, ETS snapshot, PubSub broadcast |
| `WwHubWeb.CalendarLive` | The calendar UI |

Flow status is Dreamflows' general classification; check a guidebook for your
craft and skill level before choosing a run.

## Weather data

`.github/workflows/weather.yml` runs `scripts/fetch_weather.py` every morning
and saves the result to `weather.json` on the `weather-data` branch, which the
app reads. This keeps the site off Open-Meteo's daily request limit, which
Render's free servers otherwise hit. To update it now, run the **Daily weather**
workflow from the Actions tab (or `gh workflow run weather.yml`).

## Deploying (Render, free)

The repo includes a `Dockerfile` and a `render.yaml` Blueprint.

1. Sign in to [Render](https://render.com) and connect GitHub (install the
   Render GitHub app on this repo).
2. **New → Blueprint**, pick this repo, and apply. Render builds the Docker
   image, generates `SECRET_KEY_BASE`, and serves the app at
   `https://<name>.onrender.com`. Pushes to `main` redeploy automatically.

Live at <https://ww-hub.onrender.com>.

Free instances sleep after 15 minutes without traffic (an open tab keeps it
awake) and take about a minute to wake; data is fetched fresh on boot.

To test the production image locally:

```sh
docker build -t ww-hub .
docker run -p 4001:10000 -e PORT=10000 -e PHX_HOST=localhost \
  -e SECRET_KEY_BASE="$(mix phx.gen.secret)" ww-hub
```

# wwHub — Flow Calendar

A single-page, auto-refreshing whitewater calendar built with Phoenix LiveView.
It combines the [Dreamflows](https://www.dreamflows.com) "Fantasy" (future) flow
report with daily weather from [Open-Meteo](https://open-meteo.com) into a
10-day grid of which runs will be in.

- **Flows:** Dreamflows' 4-day forecast for ~100 California/Nevada (and southern
  Oregon) reaches, colored by Dreamflows' own low / okay / high classification.
- **Weather:** 10-day daily forecast at each gauge's coordinates. Days 5–10 are
  weather-only since flow forecasts stop at 4 days.
- **Live:** `WwHub.Conditions` refreshes every 30 minutes and pushes updates to
  every open browser over PubSub — no reloads.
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
| `WwHub.Dreamflows` | Fetches and parses the Fantasy flows report |
| `WwHub.Weather` | Batched Open-Meteo daily forecasts |
| `WwHub.Conditions` | Refresh loop, ETS snapshot, PubSub broadcast |
| `WwHubWeb.CalendarLive` | The calendar UI |

Flow status is Dreamflows' general classification; check a guidebook for your
craft and skill level before choosing a run.

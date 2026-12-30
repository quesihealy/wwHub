defmodule WwHubWeb.CalendarLiveTest do
  use WwHubWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias WwHub.Dreamflows.Reach

  @today ~D[2026-12-29]

  defp snapshot do
    dates = Enum.map(0..9, &Date.add(@today, &1))
    flow = fn status, text -> %{status: status, flow: nil, text: text, source: :forecast} end

    %{
      reaches: [
        %Reach{
          id: "1",
          river: "American",
          place: "Chili Bar",
          nws_id: "CBRC1",
          section: "West Sierra",
          lat: 38.77,
          lon: -120.82,
          days: %{
            @today => %{
              status: :ok,
              flow: 1500,
              text: "1,500",
              source: :actual,
              time: "15:30",
              estimate?: false,
              forecast: flow.(:ok, "1,300")
            },
            Date.add(@today, 1) => flow.(:low, "600")
          }
        },
        %Reach{
          id: "2",
          river: "Kern",
          place: "Kernville",
          section: "South Sierra",
          lat: 35.75,
          lon: -118.42,
          days: %{@today => flow.(:high, "5,000")}
        },
        %Reach{
          id: "3",
          river: "Dry Creek",
          place: "Nowhere",
          section: "West Sierra",
          lat: 38.0,
          lon: -120.0,
          days: %{@today => flow.(:unknown, "")}
        }
      ],
      nws: %{
        "CBRC1" => %{
          @today => %{low: 1200, high: 1800},
          Date.add(@today, 5) => %{low: 900, high: 950}
        }
      },
      nws_updated_at: ~U[2026-12-29 17:00:00Z],
      weather: %{
        {38.77, -120.82} => %{
          Date.add(@today, 6) => %{code: 61, high: 51.2, low: 38.0, precip: 0.42, pop: 80}
        }
      },
      dates: dates,
      report_title: "Fantasy",
      flows_updated_at: ~U[2026-12-29 17:00:00Z],
      weather_updated_at: ~U[2026-12-29 17:00:00Z],
      refreshing: false,
      errors: []
    }
  end

  test "renders a 10-day calendar with flows, open counts and weather-only days", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    send(view.pid, {:conditions, snapshot()})
    html = render(view)

    assert html =~ "1,500"
    # Today shows the gauge reading with the fantasy forecast underneath.
    assert html =~ "gauge 3:30p"
    assert html =~ "fantasy 1,300"
    assert html =~ "forecast was 1,300"
    # NWS low–high under the Dreamflows values, and on days past Dreamflows' forecast.
    assert html =~ "NWS 1.2k–1.8k"
    assert html =~ "NWS forecast 1,200–1,800 cfs"
    assert html =~ "NWS 900–950"
    assert html =~ "NWS + wx"
    # Kern has no gauge reading, so today's value is labeled as a forecast.
    assert html =~ ~r/5,000\s*<\/div>\s*<div[^>]*>\s*forecast/
    assert html =~ "5,000"
    assert html =~ "1 open"
    assert html =~ "wx only"
    assert html =~ "51°/38°"
    assert html =~ "0.4″"
    # Gauges with no forecast at all are hidden and counted.
    refute html =~ "Dry Creek"
    assert html =~ "1 gauges with no current reading or forecast"
  end

  test "filters by region, search, runnable and favorites", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    send(view.pid, {:conditions, snapshot()})

    html =
      view |> element("form[phx-change=filter]") |> render_change(%{"section" => "South Sierra"})

    assert html =~ "Kern" and not (html =~ "Chili Bar")

    html =
      view
      |> element("form[phx-change=filter]")
      |> render_change(%{"section" => "all", "runnable_only" => "true"})

    assert html =~ "Chili Bar" and not (html =~ "Kernville")

    html =
      view
      |> element("form[phx-change=filter]")
      |> render_change(%{"query" => "kern", "runnable_only" => "false"})

    assert html =~ "Kernville" and not (html =~ "Chili Bar")

    view |> element("form[phx-change=filter]") |> render_change(%{"query" => ""})
    view |> element("button[phx-value-id='2']") |> render_click()
    assert_push_event(view, "save_favorites", %{ids: ["2"]})

    html =
      view |> element("form[phx-change=filter]") |> render_change(%{"favorites_only" => "true"})

    assert html =~ "★ Favorites" and html =~ "Kernville" and not (html =~ "Chili Bar")
  end

  test "near me filters to gauges within the radius, nearest first", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    send(view.pid, {:conditions, snapshot()})

    view |> element("form[phx-change=filter]") |> render_change(%{"near_me" => "true"})
    assert_push_event(view, "request_location", %{})
    assert_push_event(view, "save_nearby", %{near_me: true, radius: 50})
    assert render(view) =~ "Getting your location"

    # Sacramento: Chili Bar is ~40 mi away, Kernville ~250 mi.
    html = render_hook(view, "location", %{"lat" => 38.58, "lon" => -121.49})
    assert html =~ "Within 50 mi of your location"
    assert html =~ "Chili Bar"
    assert html =~ ~r/>\s*\d+ mi\s*</
    refute html =~ "Kernville"

    html = view |> element("form[phx-change=filter]") |> render_change(%{"radius" => "150"})
    refute html =~ "Kernville"

    # Turning it off restores the regional grouping.
    html = view |> element("form[phx-change=filter]") |> render_change(%{"near_me" => "false"})
    assert html =~ "Kernville" and html =~ "South Sierra"
  end

  test "shows the error and a town/ZIP fallback when location is blocked", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    send(view.pid, {:conditions, snapshot()})

    view |> element("form[phx-change=filter]") |> render_change(%{"near_me" => "true"})
    html = render_hook(view, "location_error", %{"message" => "Location access was blocked"})

    assert html =~ "Location access was blocked"
    assert html =~ "Try again"
    assert html =~ "Town or ZIP"
  end

  test "restores saved near-me prefs from the browser", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    send(view.pid, {:conditions, snapshot()})

    render_hook(view, "load_prefs", %{"ids" => ["2"], "near_me" => true, "radius" => 100})
    assert_push_event(view, "request_location", %{})

    html = render(view)
    assert html =~ "★ Favorites"
    assert html =~ ~s(<option value="100" selected)
  end
end

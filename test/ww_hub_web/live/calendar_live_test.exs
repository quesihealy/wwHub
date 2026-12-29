defmodule WwHubWeb.CalendarLiveTest do
  use WwHubWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias WwHub.Dreamflows.Reach

  @today ~D[2026-12-29]

  defp snapshot do
    dates = Enum.map(0..9, &Date.add(@today, &1))
    flow = fn status, text -> %{status: status, flow: nil, text: text} end

    %{
      reaches: [
        %Reach{
          id: "1",
          river: "American",
          place: "Chili Bar",
          section: "West Sierra",
          lat: 38.77,
          lon: -120.82,
          days: %{@today => flow.(:ok, "1,500"), Date.add(@today, 1) => flow.(:low, "600")}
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
    assert html =~ "5,000"
    assert html =~ "1 open"
    assert html =~ "wx only"
    assert html =~ "51°/38°"
    assert html =~ "0.4″"
    # Gauges with no forecast at all are hidden and counted.
    refute html =~ "Dry Creek"
    assert html =~ "1 gauges with no forecast"
  end

  test "filters by region, search, runnable and favorites", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    send(view.pid, {:conditions, snapshot()})

    html = view |> element("form") |> render_change(%{"section" => "South Sierra"})
    assert html =~ "Kern" and not (html =~ "Chili Bar")

    html =
      view |> element("form") |> render_change(%{"section" => "all", "runnable_only" => "true"})

    assert html =~ "Chili Bar" and not (html =~ "Kernville")

    html =
      view |> element("form") |> render_change(%{"query" => "kern", "runnable_only" => "false"})

    assert html =~ "Kernville" and not (html =~ "Chili Bar")

    view |> element("form") |> render_change(%{"query" => ""})
    view |> element("button[phx-value-id='2']") |> render_click()
    assert_push_event(view, "save_favorites", %{ids: ["2"]})

    html = view |> element("form") |> render_change(%{"favorites_only" => "true"})
    assert html =~ "★ Favorites" and html =~ "Kernville" and not (html =~ "Chili Bar")
  end
end

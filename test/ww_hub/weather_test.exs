defmodule WwHub.WeatherTest do
  use ExUnit.Case, async: true

  alias WwHub.Weather

  test "parses the saved forecast file" do
    json =
      Jason.encode!(%{
        generated_at: "2026-12-30T12:17:00Z",
        locations: [
          %{
            lat: 42.12362,
            lon: -124.18681,
            daily: %{
              time: ["2026-12-30", "2026-12-31"],
              weather_code: [61, 3],
              temperature_2m_max: [51.2, 49.0],
              temperature_2m_min: [38.0, 36.5],
              precipitation_sum: [0.42, 0.0],
              precipitation_probability_max: [80, nil]
            }
          }
        ]
      })

    assert {:ok, %{generated_at: ~U[2026-12-30 12:17:00Z], forecasts: forecasts}} =
             Weather.parse(json)

    assert forecasts[Weather.coord_key(42.12362, -124.18681)] == %{
             ~D[2026-12-30] => %{code: 61, high: 51.2, low: 38.0, precip: 0.42, pop: 80},
             ~D[2026-12-31] => %{code: 3, high: 49.0, low: 36.5, precip: 0.0, pop: nil}
           }
  end

  test "returns an error for an invalid file" do
    assert {:error, _} = Weather.parse("404: Not Found")
    assert {:error, _} = Weather.parse("{}")
  end
end

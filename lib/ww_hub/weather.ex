defmodule WwHub.Weather do
  @moduledoc """
  Daily weather forecasts from Open-Meteo, one per gauge.

  A GitHub Action (`.github/workflows/weather.yml`) fetches them once a day and
  saves them to the repo's `weather-data` branch. Reading that file, rather than
  calling Open-Meteo from the server, means restarts cost no API calls and the
  last good forecast survives when Open-Meteo is unavailable.
  """

  @url "https://raw.githubusercontent.com/quesihealy/wwHub/weather-data/weather.json"

  @doc """
  Fetches the saved forecasts.

  Returns `{:ok, %{generated_at: DateTime, forecasts: %{{lat, lon} => %{Date => day}}}}`
  where each day has `:code`, `:high`, `:low`, `:precip` (inches) and `:pop` (% chance).
  """
  def fetch do
    case Req.get(@url, retry: :transient, retry_delay: &WwHub.retry_delay/1, decode_body: false) do
      {:ok, %{status: 200, body: body}} -> parse(body)
      {:ok, %{status: status}} -> {:error, "saved forecast returned HTTP #{status}"}
      {:error, exception} -> {:error, Exception.message(exception)}
    end
  end

  @doc "Parses the saved forecast file."
  def parse(json) do
    with {:ok, %{"generated_at" => at, "locations" => locations}} <- Jason.decode(json),
         {:ok, generated_at, _} <- DateTime.from_iso8601(at) do
      forecasts =
        Map.new(locations, fn %{"lat" => lat, "lon" => lon, "daily" => daily} ->
          {coord_key(lat, lon), parse_daily(daily)}
        end)

      {:ok, %{generated_at: generated_at, forecasts: forecasts}}
    else
      _ -> {:error, "saved forecast file is not valid"}
    end
  end

  @doc "Key for a location's forecast, rounded to ~1km."
  def coord_key(lat, lon), do: {Float.round(lat / 1, 2), Float.round(lon / 1, 2)}

  defp parse_daily(daily) do
    daily["time"]
    |> Enum.with_index()
    |> Map.new(fn {date, i} ->
      {Date.from_iso8601!(date),
       %{
         code: Enum.at(daily["weather_code"], i),
         high: Enum.at(daily["temperature_2m_max"], i),
         low: Enum.at(daily["temperature_2m_min"], i),
         precip: Enum.at(daily["precipitation_sum"], i),
         pop: Enum.at(daily["precipitation_probability_max"], i)
       }}
    end)
  end

  @doc "Maps a WMO weather code to `{emoji, description}`."
  def describe(code) do
    case code do
      0 -> {"☀️", "Clear"}
      c when c in [1, 2] -> {"🌤️", "Partly cloudy"}
      3 -> {"☁️", "Overcast"}
      c when c in [45, 48] -> {"🌫️", "Fog"}
      c when c in 51..57 -> {"🌦️", "Drizzle"}
      c when c in 61..67 or c in 80..82 -> {"🌧️", "Rain"}
      c when c in 71..77 or c in [85, 86] -> {"🌨️", "Snow"}
      c when c in 95..99 -> {"⛈️", "Thunderstorm"}
      _ -> {"·", "Unknown"}
    end
  end
end

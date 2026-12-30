defmodule WwHub.Weather do
  @moduledoc """
  Daily weather forecasts from Open-Meteo (free, no API key).

  Locations are batched into a single request per chunk; Open-Meteo returns a
  list of forecasts in the same order as the coordinates requested.
  """

  @url "https://api.open-meteo.com/v1/forecast"
  @days 10
  # Keeps the query string comfortably short.
  @chunk 50

  @doc """
  Fetches forecasts for a list of `{lat, lon}` tuples.

  Returns `{:ok, %{{lat, lon} => %{Date => day}}}` where each day has
  `:code`, `:high`, `:low`, `:precip` (inches) and `:pop` (% chance).
  """
  def fetch(coords) do
    coords
    |> Enum.uniq()
    |> Enum.chunk_every(@chunk)
    |> Enum.reduce_while({:ok, %{}}, fn chunk, {:ok, acc} ->
      case fetch_chunk(chunk) do
        {:ok, forecasts} -> {:cont, {:ok, Map.merge(acc, forecasts)}}
        error -> {:halt, error}
      end
    end)
  end

  defp fetch_chunk(coords) do
    params = [
      latitude: Enum.map_join(coords, ",", &elem(&1, 0)),
      longitude: Enum.map_join(coords, ",", &elem(&1, 1)),
      daily:
        "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,precipitation_probability_max",
      temperature_unit: "fahrenheit",
      precipitation_unit: "inch",
      timezone: "America/Los_Angeles",
      forecast_days: @days
    ]

    case Req.get(@url, params: params, retry: :transient, retry_delay: &WwHub.retry_delay/1) do
      {:ok, %{status: 200, body: body}} ->
        # A single location comes back as a map rather than a list.
        forecasts = if is_map(body), do: [body], else: body

        {:ok,
         coords
         |> Enum.zip(forecasts)
         |> Map.new(fn {coord, f} -> {coord, parse_daily(f["daily"])} end)}

      {:ok, %{status: status, body: body}} ->
        {:error, "Open-Meteo returned HTTP #{status}: #{error_reason(body)}"}

      {:error, exception} ->
        {:error, Exception.message(exception)}
    end
  end

  # Errors from a proxy in front of the API may not be JSON.
  defp error_reason(%{"reason" => reason}), do: reason
  defp error_reason(body), do: inspect(body, printable_limit: 200)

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

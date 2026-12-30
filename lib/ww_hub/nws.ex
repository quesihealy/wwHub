defmodule WwHub.Nws do
  @moduledoc """
  Hourly / 6-hourly flow forecasts from the NWS River Forecast Centers, via
  NOAA's National Water Prediction Service API (free, no key).

  Dreamflows links each reach to its NWS forecast point (e.g. `CREC1`); this
  turns that point's forecast series into a daily low/high in Pacific time.
  """

  require Logger

  @url "https://api.water.noaa.gov/nwps/v1/gauges"
  @headers [{"user-agent", "wwHub/0.1 (personal flow calendar)"}]
  @time_zone "America/Los_Angeles"

  @doc """
  Fetches forecasts for a list of NWS ids. Returns
  `{:ok, %{id => %{Date => %{low:, high:}}}}`; ids that fail or have no flow
  forecast are left out. Errors only if every request fails.
  """
  def fetch(ids) do
    results =
      ids
      |> Enum.uniq()
      |> Task.async_stream(&{&1, fetch_one(&1)},
        max_concurrency: 8,
        timeout: 30_000,
        on_timeout: :kill_task
      )
      |> Enum.map(fn
        {:ok, result} -> result
        {:exit, _} -> {nil, {:error, "timeout"}}
      end)

    ranges = for {id, {:ok, days}} <- results, days != %{}, into: %{}, do: {id, days}
    failed = Enum.count(results, &match?({_, {:error, _}}, &1))

    if failed > 0, do: Logger.warning("NWS: #{failed} of #{length(results)} forecasts failed")

    if results != [] and failed == length(results),
      do: {:error, "all #{failed} NWS forecast requests failed"},
      else: {:ok, ranges}
  end

  defp fetch_one(id) do
    case Req.get("#{@url}/#{id}/stageflow",
           headers: @headers,
           retry: :transient,
           retry_delay: &WwHub.retry_delay/1
         ) do
      {:ok, %{status: 200, body: body}} -> {:ok, daily_ranges(body)}
      {:ok, %{status: status}} -> {:error, "HTTP #{status}"}
      {:error, exception} -> {:error, Exception.message(exception)}
    end
  end

  @doc "Turns a stageflow response into `%{Date => %{low:, high:}}` in cfs, by Pacific day."
  def daily_ranges(%{"forecast" => %{"secondaryName" => "Flow", "data" => data} = forecast})
      when is_list(data) do
    multiplier = if forecast["secondaryUnits"] == "kcfs", do: 1000, else: 1

    data
    |> Enum.flat_map(fn point ->
      with flow when is_number(flow) and flow >= 0 <- point["secondary"],
           {:ok, utc, _} <- DateTime.from_iso8601(point["validTime"]) do
        [
          {utc |> DateTime.shift_zone!(@time_zone) |> DateTime.to_date(),
           round(flow * multiplier)}
        ]
      else
        _ -> []
      end
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {date, flows} -> {date, %{low: Enum.min(flows), high: Enum.max(flows)}} end)
  end

  # Stage-only forecast points, or no forecast at all.
  def daily_ranges(_body), do: %{}
end

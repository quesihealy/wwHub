defmodule WwHub.Conditions do
  @moduledoc """
  Owns the current flow + weather snapshot.

  Refreshes on a timer, stores the snapshot in ETS so readers never block on a
  fetch in progress, and broadcasts `{:conditions, snapshot}` on PubSub so every
  connected LiveView updates itself.
  """

  use GenServer
  require Logger

  alias WwHub.{Dreamflows, Nws, Weather}

  @topic "conditions"
  @table __MODULE__
  # Gauge readings change through the day; weather forecasts don't need to.
  @refresh_every :timer.minutes(15)
  @weather_every :timer.minutes(60)
  @retry_after :timer.minutes(5)
  # Ignore manual refreshes this soon after the last one, to stay polite to Dreamflows.
  @min_manual_gap :timer.minutes(2)
  @calendar_days 10

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def subscribe, do: Phoenix.PubSub.subscribe(WwHub.PubSub, @topic)

  @doc "Returns the latest snapshot (or an empty one before the first fetch completes)."
  def snapshot do
    case :ets.lookup(@table, :snapshot) do
      [{:snapshot, snapshot}] -> snapshot
      [] -> empty()
    end
  end

  @doc "Requests an immediate refresh (rate limited)."
  def refresh, do: GenServer.cast(__MODULE__, :manual_refresh)

  @doc "Weather for a reach on a date, if any."
  def weather_for(snapshot, %{lat: lat, lon: lon}, date) when is_number(lat) and is_number(lon) do
    get_in(snapshot.weather, [coord_key(lat, lon), date])
  end

  def weather_for(_snapshot, _reach, _date), do: nil

  @doc "NWS forecast low/high (cfs) for a reach on a date, if any."
  def nws_for(snapshot, %{nws_id: id}, date) when is_binary(id),
    do: get_in(snapshot.nws, [id, date])

  def nws_for(_snapshot, _reach, _date), do: nil

  # Round to ~1km so nearby gauges share one forecast.
  defp coord_key(lat, lon), do: {Float.round(lat, 2), Float.round(lon, 2)}

  ## Server

  @impl true
  def init(opts) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    :ets.insert(@table, {:snapshot, empty()})
    # Seeing this more than once per boot means the process crashed and restarted.
    Logger.info("Conditions started (#{inspect(self())})")
    if Keyword.get(opts, :auto_refresh, true), do: send(self(), :refresh)
    {:ok, %{timer: nil, last_refresh: nil}}
  end

  @impl true
  def handle_info(:refresh, state), do: {:noreply, do_refresh(state)}

  @impl true
  def handle_cast(:manual_refresh, %{last_refresh: last} = state) do
    now = System.monotonic_time(:millisecond)

    if is_nil(last) or now - last >= @min_manual_gap do
      {:noreply, do_refresh(state)}
    else
      {:noreply, state}
    end
  end

  defp do_refresh(state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    started = System.monotonic_time(:millisecond)
    Logger.info("Refresh started")
    previous = snapshot()
    broadcast(%{previous | refreshing: true})

    snapshot =
      previous
      |> refresh_flows()
      |> refresh_weather()
      |> refresh_nws()
      |> Map.put(:refreshing, false)

    :ets.insert(@table, {:snapshot, snapshot})
    broadcast(snapshot)

    delay = if snapshot.errors == [], do: @refresh_every, else: @retry_after

    Logger.info(
      "Refresh finished in #{System.monotonic_time(:millisecond) - started}ms: " <>
        "#{length(snapshot.reaches)} reaches, #{map_size(snapshot.weather)} weather points, " <>
        "#{map_size(snapshot.nws)} NWS forecasts, errors: #{inspect(snapshot.errors)}; " <>
        "next in #{div(delay, 1000)}s"
    )

    %{
      state
      | timer: Process.send_after(self(), :refresh, delay),
        last_refresh: System.monotonic_time(:millisecond)
    }
  end

  # Logs before and after each fetch, so a hang or crash shows up as a "started"
  # line with no matching "finished" or "failed" one.
  defp log_fetch(name, fun) do
    Logger.info("Fetch #{name} started")
    started = System.monotonic_time(:millisecond)
    result = fun.()
    elapsed = System.monotonic_time(:millisecond) - started

    case result do
      {:ok, _} -> Logger.info("Fetch #{name} finished in #{elapsed}ms")
      {:error, reason} -> Logger.warning("Fetch #{name} failed in #{elapsed}ms: #{reason}")
    end

    result
  end

  defp refresh_flows(snapshot) do
    snapshot =
      case log_fetch("Dreamflows forecast", &Dreamflows.fetch/0) do
        {:ok, %{reaches: reaches, title: title}} ->
          %{snapshot | forecast_reaches: reaches, report_title: title, errors: []}

        {:error, reason} ->
          %{snapshot | errors: ["Flows: #{reason}"]}
      end

    # Today's column shows the latest actual gauge reading where there is one.
    case log_fetch("Dreamflows realtime", &Dreamflows.fetch_realtime/0) do
      {:ok, realtime} ->
        %{
          snapshot
          | reaches: Dreamflows.merge_actuals(snapshot.forecast_reaches, realtime),
            flows_updated_at: DateTime.utc_now()
        }

      {:error, reason} ->
        %{
          snapshot
          | reaches: snapshot.forecast_reaches,
            errors: snapshot.errors ++ ["Gauge readings: #{reason}"]
        }
    end
  end

  defp refresh_weather(%{reaches: []} = snapshot), do: snapshot

  defp refresh_weather(snapshot) do
    if weather_stale?(snapshot), do: fetch_weather(snapshot), else: snapshot
  end

  defp weather_stale?(%{weather_updated_at: at}), do: stale?(at)

  # NWS forecasts are only reissued a few times a day, so refresh hourly too.
  defp refresh_nws(%{reaches: []} = snapshot), do: snapshot

  defp refresh_nws(snapshot) do
    if stale?(snapshot.nws_updated_at) do
      ids = for %{nws_id: id} <- snapshot.reaches, is_binary(id), uniq: true, do: id

      case log_fetch("NWS (#{length(ids)} points)", fn -> Nws.fetch(ids) end) do
        {:ok, nws} ->
          %{snapshot | nws: nws, nws_updated_at: DateTime.utc_now()}

        {:error, reason} ->
          %{snapshot | errors: snapshot.errors ++ ["NWS forecasts: #{reason}"]}
      end
    else
      snapshot
    end
  end

  defp stale?(nil), do: true

  defp stale?(at),
    do: DateTime.diff(DateTime.utc_now(), at, :millisecond) >= @weather_every - :timer.minutes(1)

  defp fetch_weather(snapshot) do
    coords =
      for %{lat: lat, lon: lon} <- snapshot.reaches, is_number(lat), is_number(lon), uniq: true do
        coord_key(lat, lon)
      end

    case log_fetch("weather (#{length(coords)} points)", fn -> Weather.fetch(coords) end) do
      {:ok, weather} ->
        %{
          snapshot
          | weather: weather,
            dates: calendar_dates(weather, snapshot),
            weather_updated_at: DateTime.utc_now()
        }

      {:error, reason} ->
        %{
          snapshot
          | dates: calendar_dates(snapshot.weather, snapshot),
            errors: snapshot.errors ++ ["Weather: #{reason}"]
        }
    end
  end

  # Open-Meteo's dates are already in Pacific time, so use them for "today".
  # Fall back to the flow report's dates if weather isn't available.
  defp calendar_dates(weather, snapshot) do
    first =
      case Enum.at(Map.values(weather), 0) do
        days when is_map(days) and map_size(days) > 0 ->
          days |> Map.keys() |> Enum.min(Date)

        _ ->
          snapshot.reaches
          |> Enum.flat_map(&Map.keys(&1.days))
          |> Enum.min(Date, fn -> Date.utc_today() end)
      end

    Enum.map(0..(@calendar_days - 1), &Date.add(first, &1))
  end

  defp broadcast(snapshot),
    do: Phoenix.PubSub.broadcast(WwHub.PubSub, @topic, {:conditions, snapshot})

  defp empty do
    %{
      reaches: [],
      forecast_reaches: [],
      weather: %{},
      nws: %{},
      nws_updated_at: nil,
      dates: [],
      report_title: nil,
      flows_updated_at: nil,
      weather_updated_at: nil,
      refreshing: true,
      errors: []
    }
  end
end

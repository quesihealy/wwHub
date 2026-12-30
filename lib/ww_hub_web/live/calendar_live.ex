defmodule WwHubWeb.CalendarLive do
  use WwHubWeb, :live_view

  alias WwHub.{Conditions, Geo, Weather}

  @radii [25, 50, 100, 150]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Conditions.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Flow Calendar", favorites: MapSet.new())
     |> assign(section: "all", query: "", favorites_only: false, runnable_only: false)
     |> assign(near_me: false, radius: 50, location: nil, location_status: nil, place: nil)
     |> assign_snapshot(Conditions.snapshot())}
  end

  @impl true
  def handle_info({:conditions, snapshot}, socket),
    do: {:noreply, assign_snapshot(socket, snapshot)}

  @impl true
  # Sent by the Prefs hook on connect with whatever this browser has saved.
  def handle_event("load_prefs", params, socket) do
    socket =
      socket
      |> assign(
        favorites: MapSet.new(List.wrap(params["ids"]), &to_string/1),
        near_me: params["near_me"] == true,
        radius: parse_radius(params["radius"], socket.assigns.radius)
      )

    socket =
      cond do
        not socket.assigns.near_me ->
          socket

        is_binary(params["place"]) and params["place"] != "" ->
          lookup_place(socket, params["place"])

        true ->
          request_location(socket)
      end

    {:noreply, assign_rows(socket)}
  end

  def handle_event("toggle_favorite", %{"id" => id}, socket) do
    favorites =
      if MapSet.member?(socket.assigns.favorites, id),
        do: MapSet.delete(socket.assigns.favorites, id),
        else: MapSet.put(socket.assigns.favorites, id)

    {:noreply,
     socket
     |> assign(favorites: favorites)
     |> assign_rows()
     |> push_event("save_favorites", %{ids: MapSet.to_list(favorites)})}
  end

  def handle_event("filter", params, socket) do
    near_me = params["near_me"] == "true"
    turned_on? = near_me and not socket.assigns.near_me

    socket =
      socket
      |> assign(
        section: params["section"] || "all",
        query: params["query"] || "",
        favorites_only: params["favorites_only"] == "true",
        runnable_only: params["runnable_only"] == "true",
        near_me: near_me,
        radius: parse_radius(params["radius"], socket.assigns.radius)
      )

    socket =
      if turned_on? and is_nil(socket.assigns.location),
        do: request_location(socket),
        else: socket

    {:noreply, socket |> save_nearby() |> assign_rows()}
  end

  def handle_event("use_my_location", _params, socket) do
    {:noreply, socket |> assign(place: nil) |> request_location() |> save_nearby()}
  end

  def handle_event("set_place", %{"place" => place}, socket) do
    {:noreply, socket |> lookup_place(place) |> save_nearby() |> assign_rows()}
  end

  # From the browser's geolocation API, via the Prefs hook.
  def handle_event("location", %{"lat" => lat, "lon" => lon}, socket)
      when is_number(lat) and is_number(lon) do
    {:noreply,
     socket
     |> assign(location: %{lat: lat, lon: lon, label: "your location"}, location_status: nil)
     |> assign_rows()}
  end

  def handle_event("location_error", %{"message" => message}, socket) do
    {:noreply, assign(socket, location_status: {:error, message})}
  end

  def handle_event("refresh", _params, socket) do
    Conditions.refresh()
    {:noreply, socket}
  end

  defp request_location(socket) do
    socket
    |> assign(location_status: :locating)
    |> push_event("request_location", %{})
  end

  defp lookup_place(socket, place) do
    case Geo.geocode(place) do
      {:ok, location} -> assign(socket, location: location, location_status: nil, place: place)
      {:error, message} -> assign(socket, location_status: {:error, message})
    end
  end

  # Only the toggle, radius and any typed place are saved, never GPS coordinates.
  defp save_nearby(socket) do
    %{near_me: near_me, radius: radius, place: place} = socket.assigns
    push_event(socket, "save_nearby", %{near_me: near_me, radius: radius, place: place})
  end

  defp parse_radius(value, default) do
    case Integer.parse(to_string(value)) do
      {radius, ""} when radius in @radii -> radius
      _ -> default
    end
  end

  defp assign_snapshot(socket, snapshot) do
    {with_data, without_data} = Enum.split_with(snapshot.reaches, &has_data?/1)

    socket
    |> assign(
      snapshot: snapshot,
      reaches: with_data,
      hidden_count: length(without_data),
      sections: with_data |> Enum.map(& &1.section) |> Enum.uniq(),
      forecast_dates: for(r <- with_data, {date, _} <- r.days, into: MapSet.new(), do: date),
      nws_dates: for({_, days} <- snapshot.nws, {date, _} <- days, into: MapSet.new(), do: date)
    )
    |> assign_rows()
  end

  defp assign_rows(socket) do
    %{reaches: reaches, section: section, query: query, favorites: favorites} = socket.assigns
    query = query |> String.trim() |> String.downcase()
    distances = distances(socket.assigns)

    visible =
      Enum.filter(reaches, fn reach ->
        (section == "all" or reach.section == section) and
          (query == "" or
             String.contains?(String.downcase("#{reach.river} #{reach.place}"), query)) and
          (not socket.assigns.favorites_only or MapSet.member?(favorites, reach.id)) and
          (not socket.assigns.runnable_only or runnable?(reach)) and
          (is_nil(distances) or within?(distances[reach.id], socket.assigns.radius))
      end)

    # Favorites float to the top in their own group. Nearby results are one
    # list sorted by distance rather than grouped by region.
    {favs, rest} = Enum.split_with(visible, &MapSet.member?(favorites, &1.id))

    {favs, rest_groups} =
      if distances do
        by_distance = &Enum.sort_by(&1, fn reach -> distances[reach.id] end)
        %{radius: radius, location: location} = socket.assigns
        {by_distance.(favs), [{"Within #{radius} mi of #{location.label}", by_distance.(rest)}]}
      else
        {favs, rest |> Enum.chunk_by(& &1.section) |> Enum.map(&{hd(&1).section, &1})}
      end

    groups = if favs == [], do: [], else: [{"★ Favorites", favs}]
    groups = groups ++ Enum.reject(rest_groups, fn {_, reaches} -> reaches == [] end)

    open_counts =
      Map.new(socket.assigns.snapshot.dates, fn date ->
        {date, Enum.count(visible, &(get_in(&1.days, [date, :status]) == :ok))}
      end)

    assign(socket,
      groups: groups,
      visible_count: length(visible),
      open_counts: open_counts,
      distances: distances || %{}
    )
  end

  # Miles from the chosen location to each gauge, or nil when not filtering by distance.
  defp distances(%{near_me: true, location: %{lat: lat, lon: lon}, reaches: reaches}) do
    for %{id: id, lat: rlat, lon: rlon} <- reaches, is_number(rlat), is_number(rlon), into: %{} do
      {id, Geo.distance_miles({lat, lon}, {rlat, rlon})}
    end
  end

  defp distances(_assigns), do: nil

  defp within?(nil, _radius), do: false
  defp within?(miles, radius), do: miles <= radius

  defp has_data?(reach), do: Enum.any?(reach.days, fn {_, day} -> day.status != :unknown end)
  defp runnable?(reach), do: Enum.any?(reach.days, fn {_, day} -> day.status == :ok end)

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="calendar"
      phx-hook="Prefs"
      class="mx-auto flex h-dvh max-w-screen-2xl flex-col gap-3 py-3 sm:gap-4 sm:py-5"
    >
      <header class="flex items-start justify-between gap-3">
        <div class="min-w-0">
          <h1 class="text-xl font-semibold tracking-tight sm:text-2xl">Flow Calendar</h1>
          <p class="text-xs text-zinc-500 sm:text-sm dark:text-zinc-400">
            <a
              href="https://www.dreamflows.com/flows.php?page=fant&zone=canv&form=norm"
              class="underline hover:text-zinc-700"
              target="_blank"
            >
              Dreamflows
            </a>
            forecasts +
            <a href="https://open-meteo.com/" class="underline hover:text-zinc-700" target="_blank">
              Open-Meteo
            </a>
            weather<span :if={@snapshot.weather_updated_at}>
              from
              <time
                id="weather-updated"
                phx-hook="LocalTime"
                data-ts={iso(@snapshot.weather_updated_at)}
              >
                —
              </time>
            </span> · gauges updated
            <time id="flows-updated" phx-hook="LocalTime" data-ts={iso(@snapshot.flows_updated_at)}>
              —
            </time>
            <span class="hidden sm:inline">
              · today is the latest gauge reading · auto-refreshes every 15 min
            </span>
          </p>
        </div>
        <button
          phx-click="refresh"
          disabled={@snapshot.refreshing}
          aria-label="Refresh"
          class="inline-flex shrink-0 items-center gap-1.5 rounded-lg border border-zinc-300 p-2 text-sm font-medium hover:bg-zinc-100 disabled:opacity-50 sm:px-3 sm:py-1.5 dark:border-zinc-700 dark:hover:bg-zinc-800"
        >
          <.icon name="hero-arrow-path" class={["h-4 w-4", @snapshot.refreshing && "animate-spin"]} />
          <span class="hidden sm:inline">
            {if @snapshot.refreshing, do: "Refreshing…", else: "Refresh"}
          </span>
        </button>
      </header>

      <div
        :for={error <- @snapshot.errors}
        class="rounded-lg bg-rose-50 px-3 py-2 text-sm text-rose-800 dark:bg-rose-950 dark:text-rose-200"
      >
        {error} — showing the last good data, retrying in a few minutes.
      </div>

      <form
        phx-change="filter"
        phx-submit="filter"
        class="flex flex-wrap items-center gap-2 text-sm sm:gap-3"
      >
        <input
          type="search"
          name="query"
          value={@query}
          placeholder="Search rivers…"
          phx-debounce="200"
          class="rounded-lg border-zinc-300 py-1.5 text-base sm:text-sm dark:border-zinc-700 dark:bg-zinc-900 min-w-0 flex-1 sm:w-48 sm:flex-none"
        />
        <select
          name="section"
          class="rounded-lg border-zinc-300 py-1.5 text-base sm:text-sm dark:border-zinc-700 dark:bg-zinc-900 w-36 sm:w-auto"
        >
          <option value="all" selected={@section == "all"}>All regions</option>
          <option :for={s <- @sections} value={s} selected={@section == s}>{s}</option>
        </select>
        <%!-- On phones, search + region share a row and the toggles start a new one. --%>
        <div class="basis-full sm:hidden"></div>
        <label class="inline-flex cursor-pointer select-none items-center gap-1 rounded-full border border-zinc-300 px-2.5 py-1 has-[:checked]:border-sky-600 has-[:checked]:bg-sky-600 has-[:checked]:text-white dark:border-zinc-700">
          <input
            type="checkbox"
            name="favorites_only"
            value="true"
            checked={@favorites_only}
            class="sr-only"
          />
          <.icon name="hero-star-mini" class="h-4 w-4" /> Favorites
        </label>
        <label
          class="inline-flex cursor-pointer select-none items-center gap-1 rounded-full border border-zinc-300 px-2.5 py-1 has-[:checked]:border-sky-600 has-[:checked]:bg-sky-600 has-[:checked]:text-white dark:border-zinc-700"
          title="Okay at some point in the flow forecast"
        >
          <input
            type="checkbox"
            name="runnable_only"
            value="true"
            checked={@runnable_only}
            class="sr-only"
          />
          <.icon name="hero-check-circle-mini" class="h-4 w-4" /> Runnable
        </label>
        <label class="inline-flex cursor-pointer select-none items-center gap-1 rounded-full border border-zinc-300 px-2.5 py-1 has-[:checked]:border-sky-600 has-[:checked]:bg-sky-600 has-[:checked]:text-white dark:border-zinc-700">
          <input type="checkbox" name="near_me" value="true" checked={@near_me} class="sr-only" />
          <.icon name="hero-map-pin-mini" class="h-4 w-4" /> Near me
        </label>
        <select
          :if={@near_me}
          name="radius"
          class="rounded-lg border-zinc-300 py-1.5 text-base sm:text-sm dark:border-zinc-700 dark:bg-zinc-900"
        >
          <option :for={r <- radii()} value={r} selected={@radius == r}>within {r} mi</option>
        </select>
        <.legend class="ml-auto hidden sm:flex" />
      </form>

      <div :if={@near_me} class="flex flex-wrap items-center gap-x-3 gap-y-2 text-xs sm:text-sm">
        <span :if={@location_status == :locating} class="text-zinc-500">
          <.icon name="hero-map-pin" class="h-4 w-4" /> Getting your location…
        </span>
        <span :if={match?({:error, _}, @location_status)} class="text-rose-700 dark:text-rose-300">
          {elem(@location_status, 1)}.
        </span>
        <span :if={@location && @location_status == nil} class="text-zinc-600 dark:text-zinc-300">
          <.icon name="hero-map-pin" class="h-4 w-4" />
          {@visible_count} gauges within {@radius} mi of {@location.label}
          <span class="text-zinc-400">(straight-line distance)</span>
        </span>
        <form phx-submit="set_place" class="inline-flex items-center gap-2">
          <input
            type="text"
            name="place"
            placeholder="Town or ZIP"
            class="rounded-lg border-zinc-300 py-1.5 text-base sm:text-sm dark:border-zinc-700 dark:bg-zinc-900 w-32 py-1 sm:w-36"
          />
          <button class="rounded-lg border border-zinc-300 px-2 py-1 hover:bg-zinc-100 dark:border-zinc-700 dark:hover:bg-zinc-800">
            Set
          </button>
        </form>
        <button
          :if={@place || match?({:error, _}, @location_status)}
          phx-click="use_my_location"
          class="text-zinc-500 underline hover:text-zinc-700"
        >
          {if @place, do: "Use my location", else: "Try again"}
        </button>
      </div>

      <div :if={@snapshot.reaches == []} class="flex-1 py-20 text-center text-zinc-500">
        {if @snapshot.refreshing,
          do: "Loading flows and weather…",
          else: "No forecast data available."}
      </div>

      <div
        :if={@snapshot.reaches != []}
        class="-mx-3 min-h-0 flex-1 overflow-auto border-y border-zinc-200 sm:mx-0 sm:rounded-lg sm:border dark:border-zinc-800"
      >
        <table class="w-full border-collapse text-sm">
          <thead>
            <tr>
              <th class="sticky left-0 top-0 z-30 w-[8.5rem] min-w-[8.5rem] max-w-[8.5rem] bg-zinc-50 px-2 py-1.5 text-left text-xs font-medium sm:w-auto sm:min-w-[13rem] sm:max-w-none sm:px-3 sm:py-2 sm:text-sm dark:bg-zinc-900">
                {@visible_count} runs
              </th>
              <th
                :for={date <- @snapshot.dates}
                class={[
                  "sticky top-0 z-20 min-w-[4.5rem] bg-zinc-50 px-1 py-1.5 text-center text-xs font-medium sm:min-w-[5.75rem] sm:px-2 sm:py-2 sm:text-sm dark:bg-zinc-900",
                  !MapSet.member?(@forecast_dates, date) && "text-zinc-400",
                  date == hd(@snapshot.dates) && "text-sky-700 dark:text-sky-400"
                ]}
              >
                <div>{Calendar.strftime(date, "%a")}</div>
                <div class="text-[11px] font-normal sm:text-xs">
                  {Calendar.strftime(date, "%b %-d")}
                </div>
                <div class={[
                  "mt-0.5 whitespace-nowrap text-[11px] font-normal sm:mt-1 sm:text-xs",
                  @open_counts[date] > 0 && "text-emerald-700 dark:text-emerald-400"
                ]}>
                  {cond do
                    MapSet.member?(@forecast_dates, date) -> "#{@open_counts[date]} open"
                    MapSet.member?(@nws_dates, date) -> "NWS + wx"
                    true -> "wx only"
                  end}
                </div>
              </th>
            </tr>
          </thead>
          <tbody :for={{name, reaches} <- @groups}>
            <tr>
              <th
                colspan={length(@snapshot.dates) + 1}
                class="bg-white pb-1 pt-3 text-left text-[11px] font-semibold uppercase tracking-wide text-zinc-500 sm:pt-4 sm:text-xs dark:bg-zinc-950"
              >
                <%!-- The th spans the whole table, so stick its label instead. --%>
                <div class="sticky left-0 w-max px-2 sm:px-3">{name}</div>
              </th>
            </tr>
            <tr :for={reach <- reaches} class="border-t border-zinc-100 dark:border-zinc-800">
              <td class="sticky left-0 z-10 w-[8.5rem] min-w-[8.5rem] max-w-[8.5rem] bg-white px-2 py-1.5 sm:w-auto sm:min-w-[13rem] sm:max-w-none sm:px-3 dark:bg-zinc-950">
                <div class="flex items-start gap-1.5 sm:gap-2">
                  <button
                    phx-click="toggle_favorite"
                    phx-value-id={reach.id}
                    title={
                      if MapSet.member?(@favorites, reach.id),
                        do: "Remove favorite",
                        else: "Add favorite"
                    }
                    class="mt-0.5 shrink-0 text-zinc-300 hover:text-amber-500"
                  >
                    <.icon
                      name={
                        if MapSet.member?(@favorites, reach.id),
                          do: "hero-star-solid",
                          else: "hero-star"
                      }
                      class={["h-4 w-4", MapSet.member?(@favorites, reach.id) && "text-amber-500"]}
                    />
                  </button>
                  <div class="min-w-0 flex-1">
                    <div class="flex items-baseline gap-1">
                      <a
                        href={"https://www.dreamflows.com/graphs/fut.#{reach.id}.php"}
                        target="_blank"
                        class="truncate text-[13px] font-medium hover:underline sm:text-sm"
                      >
                        {reach.river}
                      </a>
                      <span
                        :if={@distances[reach.id]}
                        class="shrink-0 whitespace-nowrap text-[11px] text-zinc-400"
                      >
                        {round(@distances[reach.id])} mi
                      </span>
                    </div>
                    <div class="truncate text-[11px] text-zinc-500 sm:text-xs" title={reach.note}>
                      {reach.place}<span
                        :if={reach.kind not in [nil, "fant"]}
                        class="ml-1 rounded bg-zinc-100 px-1 dark:bg-zinc-800"
                      >{reach.kind}</span>
                    </div>
                  </div>
                </div>
              </td>
              <.day_cell
                :for={date <- @snapshot.dates}
                flow={reach.days[date]}
                weather={Conditions.weather_for(@snapshot, reach, date)}
                forecast?={MapSet.member?(@forecast_dates, date)}
                today?={date == hd(@snapshot.dates)}
                nws={Conditions.nws_for(@snapshot, reach, date)}
              />
            </tr>
          </tbody>
        </table>

        <div class="space-y-2 px-3 py-3 text-xs text-zinc-500">
          <.legend class="sm:hidden" />
          <p>
            <span :if={@hidden_count > 0}>
              {@hidden_count} gauges with no current reading or forecast are hidden.
            </span>
            Flow status (low / okay / high) is Dreamflows' general classification — check a guidebook for your craft and skill.
          </p>
        </div>
      </div>
    </div>
    """
  end

  attr :flow, :map, default: nil
  attr :weather, :map, default: nil
  attr :forecast?, :boolean, default: false
  attr :today?, :boolean, default: false
  attr :nws, :map, default: nil

  defp day_cell(assigns) do
    status = if assigns.flow, do: assigns.flow.status, else: :none
    # Open-Meteo occasionally returns nulls for a day; treat that as no weather.
    weather = if assigns.weather && is_number(assigns.weather.high), do: assigns.weather

    assigns =
      assign(assigns,
        status: status,
        weather: weather,
        wx: weather && Weather.describe(weather.code),
        # Where there's a flow forecast, pin the weather to the bottom of the cell
        # so it lines up across the row regardless of how many flow lines there are.
        split?: (assigns.forecast? or not is_nil(assigns.nws)) and not is_nil(weather)
      )

    ~H"""
    <td
      class={
        [
          "border-l border-zinc-100 px-1 py-1 text-center align-top sm:px-2 sm:py-1.5 dark:border-zinc-800",
          # A 1px height lets the inner h-full stretch to the row's height.
          @split? && "h-px",
          status_class(@status)
        ]
      }
      title={tooltip(@flow, @nws, @weather, @wx)}
    >
      <div class={@split? && "flex h-full flex-col justify-between gap-1"}>
        <div>
          <%!-- Past Dreamflows' forecast days, the NWS range stands in for the flow. --%>
          <div
            :if={@forecast? or is_nil(@nws)}
            class="text-[13px] font-semibold tabular-nums sm:text-sm"
          >
            {cond do
              @flow && @flow.text != "" -> @flow.text
              @forecast? -> "?"
              true -> "—"
            end}
          </div>
          <div
            :if={@flow && @flow[:source] == :actual}
            class="whitespace-nowrap text-[10px] leading-tight opacity-70 sm:text-[11px]"
          >
            {if @flow.estimate?, do: "est", else: "gauge"} {short_time(@flow.time)}
          </div>
          <div
            :if={@flow && @flow[:source] == :actual && @flow.forecast && @flow.forecast.text != ""}
            class="whitespace-nowrap text-[10px] leading-tight opacity-60 sm:text-[11px]"
          >
            fantasy {@flow.forecast.text}
          </div>
          <div
            :if={@today? && @flow && @flow[:source] == :forecast && @flow.text != ""}
            class="text-[10px] leading-tight opacity-70 sm:text-[11px]"
          >
            forecast
          </div>
          <div
            :if={@nws}
            class={[
              "whitespace-nowrap text-[10px] leading-tight tabular-nums sm:text-[11px]",
              if(@forecast?, do: "opacity-70", else: "font-medium")
            ]}
          >
            NWS {nws_range(@nws)}
          </div>
        </div>
        <div :if={@weather}>
          <div class="whitespace-nowrap text-[11px] sm:text-xs">
            <span class="text-xs sm:text-sm">{elem(@wx, 0)}</span>
            <span class="opacity-80">{round(@weather.high)}°/{round(@weather.low)}°</span>
          </div>
          <div
            :if={@weather && is_number(@weather.precip) && @weather.precip >= 0.05}
            class="text-[11px] text-sky-700 sm:text-xs dark:text-sky-400"
          >
            {:erlang.float_to_binary(@weather.precip / 1, decimals: 1)}″
          </div>
        </div>
      </div>
    </td>
    """
  end

  attr :class, :any, default: nil

  defp legend(assigns) do
    ~H"""
    <div class={["flex items-center gap-2 text-xs", @class]}>
      <span class={["rounded px-1.5 py-0.5", status_class(:ok)]}>okay</span>
      <span class={["rounded px-1.5 py-0.5", status_class(:low)]}>low</span>
      <span class={["rounded px-1.5 py-0.5", status_class(:high)]}>high</span>
      <span class={["rounded px-1.5 py-0.5", status_class(:frozen)]}>frozen</span>
    </div>
    """
  end

  defp status_class(:ok),
    do: "bg-emerald-200 text-emerald-950 dark:bg-emerald-600/50 dark:text-white"

  defp status_class(:low),
    do: "bg-amber-50 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200"

  defp status_class(:high), do: "bg-sky-50 text-sky-800 dark:bg-sky-950/60 dark:text-sky-300"

  defp status_class(:frozen),
    do: "bg-indigo-50 text-indigo-900 dark:bg-indigo-900/40 dark:text-indigo-100"

  defp status_class(_), do: "text-zinc-400 dark:text-zinc-500"

  defp tooltip(flow, nws, weather, wx) do
    flow_part =
      cond do
        is_nil(flow) or flow.text == "" ->
          nil

        flow[:source] == :actual ->
          kind = if flow.estimate?, do: "Estimated reading", else: "Gauge reading"

          was =
            if flow.forecast && flow.forecast.text != "",
              do: " · forecast was #{flow.forecast.text}"

          "#{kind} #{flow.text} at #{short_time(flow.time)} (#{flow.status})#{was}"

        true ->
          "Forecast #{flow.text} (#{flow.status})"
      end

    wx_part =
      if weather,
        do:
          "#{elem(wx, 1)}, #{round(weather.high)}°/#{round(weather.low)}°F, #{weather.pop || 0}% chance of precip"

    nws_part =
      if nws, do: "NWS forecast #{number(nws.low)}–#{number(nws.high)} cfs"

    [flow_part, nws_part, wx_part] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  defp radii, do: @radii

  # Compact low–high for the cell: 209–736, 4.2k–7.5k, 17k–19k.
  defp nws_range(%{low: low, high: high}) when low == high, do: compact(low)
  defp nws_range(%{low: low, high: high}), do: "#{compact(low)}–#{compact(high)}"

  defp compact(n) when n < 1000, do: Integer.to_string(n)

  defp compact(n) when n < 10_000 do
    thousands = Float.round(n / 1000, 1)
    if thousands == trunc(thousands), do: "#{trunc(thousands)}k", else: "#{thousands}k"
  end

  defp compact(n), do: "#{round(n / 1000)}k"

  defp number(n),
    do:
      n
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
      |> String.reverse()

  # "15:30" -> "3:30p"
  defp short_time(time) do
    case String.split(time || "", ":") do
      [h, m] ->
        h = String.to_integer(h)
        "#{rem(h + 11, 12) + 1}:#{m}#{if h < 12, do: "a", else: "p"}"

      _ ->
        time
    end
  end

  defp iso(nil), do: nil
  defp iso(dt), do: DateTime.to_iso8601(dt)
end

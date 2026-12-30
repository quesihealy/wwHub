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
      forecast_dates: for(r <- with_data, {date, _} <- r.days, into: MapSet.new(), do: date)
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
    <div id="calendar" phx-hook="Prefs" class="mx-auto max-w-screen-2xl space-y-4">
      <header class="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">Flow Calendar</h1>
          <p class="text-sm text-zinc-500 dark:text-zinc-400">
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
            weather · gauges updated
            <time id="flows-updated" phx-hook="LocalTime" data-ts={iso(@snapshot.flows_updated_at)}>
              —
            </time>
            · today is the latest gauge reading · auto-refreshes every 15 min
          </p>
        </div>
        <button
          phx-click="refresh"
          disabled={@snapshot.refreshing}
          class="inline-flex items-center gap-1.5 rounded-lg border border-zinc-300 px-3 py-1.5 text-sm font-medium hover:bg-zinc-100 disabled:opacity-50 dark:border-zinc-700 dark:hover:bg-zinc-800"
        >
          <.icon name="hero-arrow-path" class={["h-4 w-4", @snapshot.refreshing && "animate-spin"]} />
          {if @snapshot.refreshing, do: "Refreshing…", else: "Refresh"}
        </button>
      </header>

      <div
        :for={error <- @snapshot.errors}
        class="rounded-lg bg-rose-50 px-3 py-2 text-sm text-rose-800 dark:bg-rose-950 dark:text-rose-200"
      >
        {error} — showing the last good data, retrying in a few minutes.
      </div>

      <form phx-change="filter" phx-submit="filter" class="flex flex-wrap items-center gap-3 text-sm">
        <select
          name="section"
          class="rounded-lg border-zinc-300 py-1.5 text-sm dark:border-zinc-700 dark:bg-zinc-900"
        >
          <option value="all" selected={@section == "all"}>All regions</option>
          <option :for={s <- @sections} value={s} selected={@section == s}>{s}</option>
        </select>
        <input
          type="search"
          name="query"
          value={@query}
          placeholder="Search rivers…"
          phx-debounce="200"
          class="w-48 rounded-lg border-zinc-300 py-1.5 text-sm dark:border-zinc-700 dark:bg-zinc-900"
        />
        <label class="inline-flex items-center gap-1.5">
          <input
            type="checkbox"
            name="favorites_only"
            value="true"
            checked={@favorites_only}
            class="rounded border-zinc-300"
          /> Favorites only
        </label>
        <label class="inline-flex items-center gap-1.5">
          <input
            type="checkbox"
            name="runnable_only"
            value="true"
            checked={@runnable_only}
            class="rounded border-zinc-300"
          /> Runnable in forecast
        </label>
        <label class="inline-flex items-center gap-1.5">
          <input
            type="checkbox"
            name="near_me"
            value="true"
            checked={@near_me}
            class="rounded border-zinc-300"
          /> Near me
        </label>
        <select
          :if={@near_me}
          name="radius"
          class="rounded-lg border-zinc-300 py-1.5 text-sm dark:border-zinc-700 dark:bg-zinc-900"
        >
          <option :for={r <- radii()} value={r} selected={@radius == r}>within {r} mi</option>
        </select>
        <.legend />
      </form>

      <div :if={@near_me} class="flex flex-wrap items-center gap-x-3 gap-y-2 text-sm">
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
            class="w-36 rounded-lg border-zinc-300 py-1 text-sm dark:border-zinc-700 dark:bg-zinc-900"
          />
          <button class="rounded-lg border border-zinc-300 px-2 py-1 hover:bg-zinc-100 dark:border-zinc-700 dark:hover:bg-zinc-800">
            Set
          </button>
        </form>
        <button
          :if={@place}
          phx-click="use_my_location"
          class="text-zinc-500 underline hover:text-zinc-700"
        >
          Use my location
        </button>
      </div>

      <div :if={@snapshot.reaches == []} class="py-20 text-center text-zinc-500">
        {if @snapshot.refreshing,
          do: "Loading flows and weather…",
          else: "No forecast data available."}
      </div>

      <div
        :if={@snapshot.reaches != []}
        class="overflow-x-auto rounded-lg border border-zinc-200 dark:border-zinc-800"
      >
        <table class="w-full border-collapse text-sm">
          <thead class="bg-zinc-50 dark:bg-zinc-900">
            <tr>
              <th class="sticky left-0 z-10 min-w-[13rem] bg-zinc-50 px-3 py-2 text-left font-medium dark:bg-zinc-900">
                {@visible_count} runs
              </th>
              <th
                :for={date <- @snapshot.dates}
                class={[
                  "min-w-[5.75rem] px-2 py-2 text-center font-medium",
                  !MapSet.member?(@forecast_dates, date) && "text-zinc-400",
                  date == hd(@snapshot.dates) && "text-sky-700 dark:text-sky-400"
                ]}
              >
                <div>{Calendar.strftime(date, "%a")}</div>
                <div class="text-xs font-normal">{Calendar.strftime(date, "%b %-d")}</div>
                <div class={[
                  "mt-1 text-xs font-normal",
                  @open_counts[date] > 0 && "text-emerald-700 dark:text-emerald-400"
                ]}>
                  {if MapSet.member?(@forecast_dates, date),
                    do: "#{@open_counts[date]} open",
                    else: "wx only"}
                </div>
              </th>
            </tr>
          </thead>
          <tbody :for={{name, reaches} <- @groups}>
            <tr>
              <th
                colspan={length(@snapshot.dates) + 1}
                class="sticky left-0 bg-white px-3 pb-1 pt-4 text-left text-xs font-semibold uppercase tracking-wide text-zinc-500 dark:bg-zinc-950"
              >
                {name}
              </th>
            </tr>
            <tr :for={reach <- reaches} class="border-t border-zinc-100 dark:border-zinc-800">
              <td class="sticky left-0 z-10 bg-white px-3 py-1.5 dark:bg-zinc-950">
                <div class="flex items-start gap-2">
                  <button
                    phx-click="toggle_favorite"
                    phx-value-id={reach.id}
                    title={
                      if MapSet.member?(@favorites, reach.id),
                        do: "Remove favorite",
                        else: "Add favorite"
                    }
                    class="mt-0.5 text-zinc-300 hover:text-amber-500"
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
                  <div class="min-w-0">
                    <a
                      href={"https://www.dreamflows.com/graphs/fut.#{reach.id}.php"}
                      target="_blank"
                      class="font-medium hover:underline"
                    >
                      {reach.river}
                    </a>
                    <div class="truncate text-xs text-zinc-500" title={reach.note}>
                      {reach.place}<span
                        :if={reach.kind not in [nil, "fant"]}
                        class="ml-1 rounded bg-zinc-100 px-1 dark:bg-zinc-800"
                      >{reach.kind}</span>
                      <span :if={@distances[reach.id]} class="ml-1 text-zinc-400">
                        · {round(@distances[reach.id])} mi
                      </span>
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
              />
            </tr>
          </tbody>
        </table>
      </div>

      <p :if={@hidden_count > 0} class="text-xs text-zinc-500">
        {@hidden_count} gauges with no current reading or forecast are hidden.
        Flow status (low / okay / high) is Dreamflows' general classification — check a guidebook for your craft and skill.
      </p>
    </div>
    """
  end

  attr :flow, :map, default: nil
  attr :weather, :map, default: nil
  attr :forecast?, :boolean, default: false
  attr :today?, :boolean, default: false

  defp day_cell(assigns) do
    status = if assigns.flow, do: assigns.flow.status, else: :none
    # Open-Meteo occasionally returns nulls for a day; treat that as no weather.
    weather = if assigns.weather && is_number(assigns.weather.high), do: assigns.weather

    assigns =
      assign(assigns,
        status: status,
        weather: weather,
        wx: weather && Weather.describe(weather.code),
        # In flow-forecast columns, pin the weather to the bottom of the cell so
        # it lines up across the row regardless of how many gauge lines there are.
        split?: assigns.forecast? and not is_nil(weather)
      )

    ~H"""
    <td
      class={
        [
          "border-l border-zinc-100 px-2 py-1.5 text-center align-top dark:border-zinc-800",
          # A 1px height lets the inner h-full stretch to the row's height.
          @split? && "h-px",
          status_class(@status)
        ]
      }
      title={tooltip(@flow, @weather, @wx)}
    >
      <div class={@split? && "flex h-full flex-col justify-between gap-1"}>
        <div>
          <div class="font-semibold tabular-nums">
            {cond do
              @flow && @flow.text != "" -> @flow.text
              @forecast? -> "?"
              true -> "—"
            end}
          </div>
          <div :if={@flow && @flow[:source] == :actual} class="text-[11px] leading-tight opacity-70">
            {if @flow.estimate?, do: "est", else: "gauge"} {short_time(@flow.time)}
          </div>
          <div
            :if={@flow && @flow[:source] == :actual && @flow.forecast && @flow.forecast.text != ""}
            class="text-[11px] leading-tight opacity-60"
          >
            fantasy {@flow.forecast.text}
          </div>
          <div
            :if={@today? && @flow && @flow[:source] == :forecast && @flow.text != ""}
            class="text-[11px] leading-tight opacity-70"
          >
            forecast
          </div>
        </div>
        <div :if={@weather}>
          <div class="whitespace-nowrap text-xs">
            <span class="text-sm">{elem(@wx, 0)}</span>
            <span class="opacity-80">{round(@weather.high)}°/{round(@weather.low)}°</span>
          </div>
          <div
            :if={@weather && is_number(@weather.precip) && @weather.precip >= 0.05}
            class="text-xs text-sky-700 dark:text-sky-400"
          >
            {:erlang.float_to_binary(@weather.precip / 1, decimals: 1)}″
          </div>
        </div>
      </div>
    </td>
    """
  end

  defp legend(assigns) do
    ~H"""
    <div class="ml-auto flex items-center gap-2 text-xs">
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

  defp tooltip(flow, weather, wx) do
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

    [flow_part, wx_part] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  defp radii, do: @radii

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

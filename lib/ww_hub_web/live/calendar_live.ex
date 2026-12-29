defmodule WwHubWeb.CalendarLive do
  use WwHubWeb, :live_view

  alias WwHub.{Conditions, Weather}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Conditions.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Flow Calendar", favorites: MapSet.new())
     |> assign(section: "all", query: "", favorites_only: false, runnable_only: false)
     |> assign_snapshot(Conditions.snapshot())}
  end

  @impl true
  def handle_info({:conditions, snapshot}, socket),
    do: {:noreply, assign_snapshot(socket, snapshot)}

  @impl true
  def handle_event("load_favorites", %{"ids" => ids}, socket) when is_list(ids) do
    {:noreply, socket |> assign(favorites: MapSet.new(ids, &to_string/1)) |> assign_rows()}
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
    {:noreply,
     socket
     |> assign(
       section: params["section"] || "all",
       query: params["query"] || "",
       favorites_only: params["favorites_only"] == "true",
       runnable_only: params["runnable_only"] == "true"
     )
     |> assign_rows()}
  end

  def handle_event("refresh", _params, socket) do
    Conditions.refresh()
    {:noreply, socket}
  end

  defp assign_snapshot(socket, snapshot) do
    {with_data, without_data} = Enum.split_with(snapshot.reaches, &has_forecast?/1)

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

    visible =
      Enum.filter(reaches, fn reach ->
        (section == "all" or reach.section == section) and
          (query == "" or
             String.contains?(String.downcase("#{reach.river} #{reach.place}"), query)) and
          (not socket.assigns.favorites_only or MapSet.member?(favorites, reach.id)) and
          (not socket.assigns.runnable_only or runnable?(reach))
      end)

    # Favorites float to the top in their own group.
    {favs, rest} = Enum.split_with(visible, &MapSet.member?(favorites, &1.id))
    groups = if favs == [], do: [], else: [{"★ Favorites", favs}]
    groups = groups ++ (rest |> Enum.chunk_by(& &1.section) |> Enum.map(&{hd(&1).section, &1}))

    open_counts =
      Map.new(socket.assigns.snapshot.dates, fn date ->
        {date, Enum.count(visible, &(get_in(&1.days, [date, :status]) == :ok))}
      end)

    assign(socket, groups: groups, visible_count: length(visible), open_counts: open_counts)
  end

  defp has_forecast?(reach), do: Enum.any?(reach.days, fn {_, day} -> day.status != :unknown end)
  defp runnable?(reach), do: Enum.any?(reach.days, fn {_, day} -> day.status == :ok end)

  @impl true
  def render(assigns) do
    ~H"""
    <div id="calendar" phx-hook="Favorites" class="mx-auto max-w-screen-2xl space-y-4">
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
            weather · flows updated
            <time id="flows-updated" phx-hook="LocalTime" data-ts={iso(@snapshot.flows_updated_at)}>
              —
            </time>
            · auto-refreshes every 30 min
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
        <.legend />
      </form>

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
                    </div>
                  </div>
                </div>
              </td>
              <.day_cell
                :for={date <- @snapshot.dates}
                flow={reach.days[date]}
                weather={Conditions.weather_for(@snapshot, reach, date)}
                forecast?={MapSet.member?(@forecast_dates, date)}
              />
            </tr>
          </tbody>
        </table>
      </div>

      <p :if={@hidden_count > 0} class="text-xs text-zinc-500">
        {@hidden_count} gauges with no forecast available right now are hidden.
        Flow status (low / okay / high) is Dreamflows' general classification — check a guidebook for your craft and skill.
      </p>
    </div>
    """
  end

  attr :flow, :map, default: nil
  attr :weather, :map, default: nil
  attr :forecast?, :boolean, default: false

  defp day_cell(assigns) do
    status = if assigns.flow, do: assigns.flow.status, else: :none
    # Open-Meteo occasionally returns nulls for a day; treat that as no weather.
    weather = if assigns.weather && is_number(assigns.weather.high), do: assigns.weather

    assigns =
      assign(assigns,
        status: status,
        weather: weather,
        wx: weather && Weather.describe(weather.code)
      )

    ~H"""
    <td
      class={[
        "border-l border-zinc-100 px-2 py-1.5 text-center align-top dark:border-zinc-800",
        status_class(@status)
      ]}
      title={tooltip(@flow, @weather, @wx)}
    >
      <div class="font-semibold tabular-nums">
        {cond do
          @flow && @flow.text != "" -> @flow.text
          @forecast? -> "?"
          true -> "—"
        end}
      </div>
      <div :if={@weather} class="whitespace-nowrap text-xs">
        <span class="text-sm">{elem(@wx, 0)}</span>
        <span class="opacity-80">{round(@weather.high)}°/{round(@weather.low)}°</span>
      </div>
      <div
        :if={@weather && is_number(@weather.precip) && @weather.precip >= 0.05}
        class="text-xs text-sky-700 dark:text-sky-400"
      >
        {:erlang.float_to_binary(@weather.precip / 1, decimals: 1)}″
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
    flow_part = if flow && flow.text != "", do: "#{flow.text} (#{flow.status})"

    wx_part =
      if weather,
        do:
          "#{elem(wx, 1)}, #{round(weather.high)}°/#{round(weather.low)}°F, #{weather.pop || 0}% chance of precip"

    [flow_part, wx_part] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  defp iso(nil), do: nil
  defp iso(dt), do: DateTime.to_iso8601(dt)
end

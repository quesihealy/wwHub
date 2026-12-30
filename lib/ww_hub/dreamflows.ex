defmodule WwHub.Dreamflows do
  @moduledoc """
  Fetches and parses Dreamflows flow data.

  The "Fantasy" (future) report is a single HTML table, grouped into sections
  (regions), with a 4-day forecast per reach. Each forecast cell carries a CSS
  class that is Dreamflows' own low/okay/high classification for that flow site.

  The realtime CSV has the latest actual gauge reading per site, keyed by the
  same site ids, and is used in place of the forecast for today.
  """

  @url "https://www.dreamflows.com/flows.php?page=fant&zone=canv&form=norm"
  @realtime_url "https://www.dreamflows.com/realtime.csv.php"
  @headers [{"user-agent", "wwHub/0.1 (personal flow calendar)"}]

  defmodule Reach do
    @moduledoc false
    defstruct [
      :id,
      :river,
      :place,
      :section,
      :kind,
      :lat,
      :lon,
      :time,
      :note,
      :nws_id,
      days: %{}
    ]
  end

  @statuses %{
    "FlowLo" => :low,
    "FlowOk" => :ok,
    "FlowHi" => :high,
    "FlowFz" => :frozen,
    "FlowNa" => :unknown,
    # "Optimum" in the realtime report, which is within the okay range.
    "FlowPf" => :ok
  }

  @doc "Fetches the forecast report and returns `{:ok, %{title:, reaches:}}`."
  def fetch, do: get(@url, &parse/1)

  @doc "Fetches the realtime report and returns `{:ok, %{date:, readings:}}`."
  def fetch_realtime, do: get(@realtime_url, &parse_realtime/1)

  defp get(url, parse) do
    case Req.get(url, headers: @headers, retry: :transient, retry_delay: &WwHub.retry_delay/1) do
      {:ok, %{status: 200, body: body}} -> {:ok, parse.(body)}
      {:ok, %{status: status}} -> {:error, "Dreamflows returned HTTP #{status}"}
      {:error, exception} -> {:error, Exception.message(exception)}
    end
  end

  @doc "Parses the report HTML into a title and a list of `%Reach{}`."
  def parse(html) do
    doc = html |> to_utf8() |> Floki.parse_document!()

    title =
      doc
      |> Floki.find("title")
      |> Floki.text()
      |> String.trim()

    {reaches, _section, _dates} =
      doc
      |> Floki.find("table.DataTable tr")
      |> Enum.reduce({[], nil, []}, &parse_row/2)

    # A few gauges are listed under more than one section; keep the first.
    %{title: title, reaches: reaches |> Enum.reverse() |> Enum.uniq_by(& &1.id)}
  end

  @doc """
  Parses the realtime CSV into the report date and a map of site id to the
  latest reading. Readings from before the report date are dropped as stale.
  """
  def parse_realtime(csv) do
    lines = csv |> to_utf8() |> String.split(~r/\r?\n/, trim: true)

    date =
      Enum.find_value(lines, fn line ->
        case Regex.run(~r/^Generated: (\d{4}-\d{2}-\d{2})/, line) do
          [_, date] -> Date.from_iso8601!(date)
          nil -> nil
        end
      end)

    readings =
      lines
      |> Enum.drop_while(&(not String.starts_with?(&1, "RiverId,")))
      |> Enum.drop(1)
      |> Enum.map(&parse_reading/1)
      |> Enum.reject(&(is_nil(&1) or &1.date != date))
      |> Map.new(&{&1.id, &1})

    %{date: date, readings: readings}
  end

  defp parse_reading(line) do
    case split_csv(line) do
      [
        id,
        _river,
        _place,
        date,
        time,
        confidence,
        _dev,
        flow,
        unit,
        _slope,
        gage,
        gage_unit | rest
      ] ->
        status = Map.get(@statuses, List.last(rest), :unknown)

        {flow, text} =
          cond do
            flow =~ ~r/^\d+$/ -> {String.to_integer(flow), format_flow(flow, unit)}
            # Estimates outside the model's range come through as "Low" / "High".
            flow != "" -> {nil, flow}
            gage != "" -> {nil, "#{gage} #{gage_unit}"}
            true -> {nil, nil}
          end

        if text do
          %{
            id: id,
            date: Date.from_iso8601!(date),
            time: time,
            status: status,
            flow: flow,
            text: text,
            # A percentage confidence means Dreamflows estimated the flow.
            estimate?: confidence =~ ~r/^\d+$/
          }
        end

      _ ->
        nil
    end
  end

  # Fields are comma separated, optionally double-quoted.
  defp split_csv(line) do
    ~r/(?:^|,)(?:"([^"]*)"|([^,]*))/
    |> Regex.scan(line)
    |> Enum.map(fn
      [_, quoted, unquoted] -> quoted <> unquoted
      [_, quoted] -> quoted
    end)
  end

  defp format_flow(flow, unit) do
    number =
      flow
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
      |> String.reverse()

    if unit in ["cfs", ""], do: number, else: "#{number} #{unit}"
  end

  @doc """
  Replaces each reach's forecast for the realtime report's date with the latest
  actual gauge reading, keeping the forecast alongside for reference.
  """
  def merge_actuals(reaches, %{date: date, readings: readings}) do
    Enum.map(reaches, fn reach ->
      case readings[reach.id] do
        nil ->
          reach

        reading ->
          day = %{
            status: reading.status,
            flow: reading.flow,
            text: reading.text,
            source: :actual,
            time: reading.time,
            estimate?: reading.estimate?,
            forecast: reach.days[date]
          }

          %{reach | days: Map.put(reach.days, date, day)}
      end
    end)
  end

  defp parse_row(row, {acc, section, dates} = state) do
    cond do
      (header = Floki.find(row, "th.ProdSectionName")) != [] ->
        {acc, header |> Floki.text() |> clean(), dates}

      (heads = Floki.find(row, "th.DataHead")) != [] ->
        {acc, section, Enum.map(heads, &(&1 |> Floki.text() |> parse_date()))}

      Floki.find(row, "td.RivCol") != [] ->
        {[parse_reach(row, section, dates) | acc], section, dates}

      true ->
        state
    end
  end

  defp parse_reach(row, section, dates) do
    {lat, lon} = coords(row)
    place_cell = row |> Floki.find("td.PlcCol") |> Floki.text() |> clean()

    flows =
      row
      |> Floki.children()
      |> Enum.filter(&flow_cell?/1)
      |> Enum.map(&parse_flow/1)

    %Reach{
      id:
        row
        |> Floki.find("td.RivCol a")
        |> Floki.attribute("name")
        |> List.first("")
        |> String.replace_prefix("Site", ""),
      river: row |> Floki.find("td.RivCol") |> Floki.text() |> clean(),
      place: row |> Floki.find("td.PlcCol a.Place") |> Floki.text() |> clean(),
      kind: kind(place_cell),
      section: section,
      lat: lat,
      lon: lon,
      time: row |> Floki.find("td.TimeColL") |> Floki.text() |> clean(),
      note: row |> Floki.children() |> List.last() |> Floki.text() |> clean_note(),
      nws_id: nws_id(row),
      days: dates |> Enum.zip(flows) |> Enum.reject(fn {date, _} -> is_nil(date) end) |> Map.new()
    }
  end

  # "Near Hiouchi (fant)" -> "fant"; also sched, pred and est.
  defp kind(place_cell) do
    case Regex.run(~r/\((\w+)\)\s*$/, place_cell) do
      [_, kind] -> kind
      nil -> nil
    end
  end

  defp flow_cell?({"td", attrs, _}),
    do: Map.has_key?(@statuses, :proplists.get_value("class", attrs, nil))

  defp flow_cell?(_), do: false

  defp parse_flow({"td", attrs, _} = cell) do
    text = cell |> Floki.text() |> clean()
    status = Map.fetch!(@statuses, :proplists.get_value("class", attrs))

    flow =
      case Integer.parse(String.replace(text, ",", "")) do
        {n, _} -> n
        :error -> nil
      end

    %{status: status, flow: flow, text: text, source: :forecast}
  end

  # The "River Forecast Center" link carries the NWS forecast point id, e.g.
  # cnrfc.noaa.gov/graphicalRVF.php?id=CREC1 or nwrfc.../flowplot.cgi?CHTO3
  defp nws_id(row) do
    row
    |> Floki.find("a")
    |> Floki.attribute("onclick")
    |> Enum.find_value(fn onclick ->
      if onclick =~ "selRemote" do
        case Regex.run(~r/(?:\?id=|flowplot\.cgi\?)([A-Z0-9]{5})\b/, onclick) do
          [_, id] -> id
          nil -> nil
        end
      end
    end)
  end

  defp coords(row) do
    onclick = row |> Floki.find("td.WeaCol a") |> Floki.attribute("onclick") |> List.first("")

    case Regex.run(~r/openWeather\("[^"]*","[^"]*","(-?[\d.]+)","(-?[\d.]+)"/, onclick) do
      [_, lat, lon] -> {String.to_float(lat), String.to_float(lon)}
      nil -> {nil, nil}
    end
  end

  defp parse_date(text) do
    case Regex.run(~r/(\d{2})\/(\d{2})\/(\d{2})/, text) do
      [_, m, d, y] ->
        Date.new!(2000 + String.to_integer(y), String.to_integer(m), String.to_integer(d))

      nil ->
        nil
    end
  end

  # Drop the boilerplate "Fantasy prediction - see Note 6" and keep anything useful,
  # e.g. "Expect 300 cfs until Wed Dec 30, then who knows?"
  defp clean_note(text) do
    text
    |> clean()
    |> String.split("+")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or &1 =~ ~r/see Note \d+$|^Schedule$|prediction - see/))
    |> Enum.join(" · ")
    |> case do
      "" -> nil
      note -> note
    end
  end

  defp clean(text),
    do: text |> String.replace(" ", " ") |> String.replace(~r/\s+/, " ") |> String.trim()

  # The page doesn't declare a charset and is served as latin-1.
  defp to_utf8(body) do
    if String.valid?(body), do: body, else: :unicode.characters_to_binary(body, :latin1)
  end
end

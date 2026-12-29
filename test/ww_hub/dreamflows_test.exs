defmodule WwHub.DreamflowsTest do
  use ExUnit.Case, async: true

  alias WwHub.Dreamflows

  setup_all do
    %{report: "test/fixtures/dreamflows_fantasy.html" |> File.read!() |> Dreamflows.parse()}
  end

  defp reach(report, place), do: Enum.find(report.reaches, &(&1.place == place))

  test "parses sections, coordinates and forecast days", %{report: report} do
    hiouchi = reach(report, "Near Hiouchi")

    assert hiouchi.id == "164"
    assert hiouchi.river == "So. Smith"
    assert hiouchi.section == "California North Coast"
    assert hiouchi.kind == "fant"
    assert {hiouchi.lat, hiouchi.lon} == {41.79173, -124.0256}
    assert hiouchi.days[~D[2026-12-30]] == %{status: :high, flow: 7500, text: "7,500"}
    assert map_size(hiouchi.days) == 4
  end

  test "keeps 'Low' text without a numeric flow", %{report: report} do
    assert reach(report, "Near Forks of Salmon").days[~D[2026-12-29]] == %{
             status: :low,
             flow: nil,
             text: "Low"
           }
  end

  test "scheduled releases keep their note and mark unscheduled days unknown", %{report: report} do
    lewiston = reach(report, "Below Lewiston Dam")

    assert lewiston.kind == "sched"
    assert lewiston.note == "Expect 300 cfs until Wed Dec 30, then who knows?"
    assert lewiston.days[~D[2026-12-29]].flow == 300
    assert lewiston.days[~D[2026-12-31]].status == :unknown
  end

  test "includes every section in order", %{report: report} do
    assert report.reaches |> Enum.map(& &1.section) |> Enum.uniq() == [
             "Oregon Rivers",
             "California North Coast"
           ]
  end
end

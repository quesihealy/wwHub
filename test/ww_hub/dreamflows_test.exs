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

    assert hiouchi.days[~D[2026-12-30]] ==
             %{status: :high, flow: 7500, text: "7,500", source: :forecast}

    assert map_size(hiouchi.days) == 4
  end

  test "keeps 'Low' text without a numeric flow", %{report: report} do
    assert reach(report, "Near Forks of Salmon").days[~D[2026-12-29]] == %{
             status: :low,
             flow: nil,
             text: "Low",
             source: :forecast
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

  test "picks up the NWS forecast point id from the RFC link", %{report: report} do
    assert reach(report, "Near Brookings").nws_id == "CHTO3"
    assert reach(report, "At Jedediah Smith").nws_id == "CREC1"
    assert reach(report, "Above Applegate Lake").nws_id == nil
  end

  test "dedupes gauges listed under more than one section", %{report: report} do
    ids = Enum.map(report.reaches, & &1.id)
    assert ids == Enum.uniq(ids)
  end

  describe "realtime" do
    setup do
      %{
        realtime:
          "test/fixtures/dreamflows_realtime.csv" |> File.read!() |> Dreamflows.parse_realtime()
      }
    end

    test "parses the latest reading per gauge", %{realtime: realtime} do
      assert realtime.date == ~D[2026-12-29]

      assert %{flow: 310, text: "310", time: "15:45", status: :low, estimate?: false} =
               realtime.readings["008"]

      assert %{flow: 10200, text: "10,200"} = realtime.readings["001"]
      assert realtime.readings["164"].estimate?
      assert %{flow: nil, text: "Low", status: :low} = realtime.readings["174"]
      assert %{flow: nil, text: "5.09 ft", status: :unknown} = realtime.readings["789"]
    end

    test "drops readings from before the report date", %{realtime: realtime} do
      refute Map.has_key?(realtime.readings, "065")
    end

    test "merge_actuals replaces today's forecast and keeps it for reference",
         %{report: report, realtime: realtime} do
      merged = Dreamflows.merge_actuals(report.reaches, realtime)
      hiouchi = Enum.find(merged, &(&1.id == "164"))

      assert %{source: :actual, text: "4,536", time: "15:45", estimate?: true} =
               hiouchi.days[~D[2026-12-29]]

      assert hiouchi.days[~D[2026-12-29]].forecast.text == "5,500"
      # Future days are untouched.
      assert hiouchi.days[~D[2026-12-30]].source == :forecast
      # Gauges without a reading keep their forecast for today.
      assert Enum.find(merged, &(&1.id == "210")).days[~D[2026-12-29]].source == :forecast
    end
  end
end

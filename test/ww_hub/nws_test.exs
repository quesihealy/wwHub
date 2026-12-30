defmodule WwHub.NwsTest do
  use ExUnit.Case, async: true

  alias WwHub.Nws

  test "daily_ranges buckets the forecast into Pacific days, in cfs" do
    ranges =
      "test/fixtures/nws_stageflow.json" |> File.read!() |> Jason.decode!() |> Nws.daily_ranges()

    # 22:00Z on the 29th is 2pm Pacific, so it lands on the 29th.
    assert ranges[~D[2026-12-29]] == %{low: 209, high: 736}
    assert ranges[~D[2026-12-30]] == %{low: 860, high: 1060}
    assert Map.keys(ranges) |> Enum.min(Date) == ~D[2026-12-29]
  end

  test "late-evening Pacific hours stay on the Pacific day" do
    body = %{
      "forecast" => %{
        "secondaryName" => "Flow",
        "secondaryUnits" => "cfs",
        "data" => [
          # 7:30pm and 11pm PST on Jan 1 are already Jan 2 in UTC.
          %{"validTime" => "2027-01-02T03:30:00Z", "secondary" => 500},
          %{"validTime" => "2027-01-02T07:00:00Z", "secondary" => 650},
          %{"validTime" => "2027-01-02T09:00:00Z", "secondary" => -999}
        ]
      }
    }

    # The -999 "missing" marker is dropped.
    assert Nws.daily_ranges(body) == %{~D[2027-01-01] => %{low: 500, high: 650}}
  end

  test "stage-only forecast points have no flow ranges" do
    assert Nws.daily_ranges(%{"forecast" => %{"secondaryName" => "", "data" => []}}) == %{}
    assert Nws.daily_ranges(%{}) == %{}
  end
end

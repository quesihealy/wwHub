defmodule WwHub.GeoTest do
  use ExUnit.Case, async: true

  test "distance_miles matches known distances" do
    sacramento = {38.5816, -121.4944}
    san_francisco = {37.7749, -122.4194}

    assert_in_delta WwHub.Geo.distance_miles(sacramento, san_francisco), 75.5, 1.0
    assert WwHub.Geo.distance_miles(sacramento, sacramento) == 0.0
  end
end
